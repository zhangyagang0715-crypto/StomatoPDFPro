import Foundation
import PDFKit
import UIKit

enum ServiceError: LocalizedError {
    case invalidURL, badResponse, http(Int), noResults, noPDF, missingAPIKey, invalidAIResponse
    var errorDescription: String? {
        switch self {
        case .invalidURL: return "服务地址无效。"
        case .badResponse: return "服务器返回内容无法识别。"
        case .http(let code): return "网络请求失败（HTTP \(code)）。"
        case .noResults: return "没有找到符合条件的文献。"
        case .noPDF: return "该文献暂未找到可用的开放获取 PDF 链接。"
        case .missingAPIKey: return "请先在设置中填写 AI API Key。"
        case .invalidAIResponse: return "AI 返回内容为空或格式不正确。"
        }
    }
}

// MARK: - 谷歌翻译（免 Key）

/// 免 Key 的 Google Translate 通道。
/// 使用 translate.googleapis.com 的 gtx 非官方端点：无配额保证、可能被限流，
/// 因此做了分块（约 1500 字符）、超时与错误处理；失败时上层回退原文。
struct GoogleTranslateService {
    /// 翻译为简体中文。长文本按段落/句号切成约 1500 字符的块逐块请求后拼接。
    func translateToChinese(_ text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // 已是中文为主的文本直接返回，避免无谓请求与误译术语。
        if Self.isMostlyChinese(trimmed) { return trimmed }
        var parts: [String] = []
        for chunk in Self.chunks(of: trimmed, maxLength: 1500) {
            parts.append(try await translateChunk(chunk))
        }
        return parts.joined(separator: "\n")
    }

    private func translateChunk(_ chunk: String) async throws -> String {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: "zh-CN"),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: chunk)
        ]
        guard let url = components?.url else { throw ServiceError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        // 返回形如 [[["译文片段","原文片段",...],...],...]，拼接第一层每个片段的第 0 项。
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any],
              let segments = root.first as? [Any] else { throw ServiceError.invalidAIResponse }
        var result = ""
        for segment in segments {
            if let pair = segment as? [Any], let translated = pair.first as? String {
                result += translated
            }
        }
        guard !result.isEmpty else { throw ServiceError.invalidAIResponse }
        return result
    }

    static func isMostlyChinese(_ text: String) -> Bool {
        let sample = String(text.prefix(500))
        guard !sample.isEmpty else { return false }
        let chineseCount = sample.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
        return Double(chineseCount) / Double(sample.count) > 0.3
    }

    /// 优先按换行、其次按句号切分，避免在句子中间硬切。
    static func chunks(of text: String, maxLength: Int) -> [String] {
        guard text.count > maxLength else { return [text] }
        var result: [String] = []
        var current = ""
        for paragraph in text.components(separatedBy: "\n") {
            if current.count + paragraph.count + 1 <= maxLength {
                current += (current.isEmpty ? "" : "\n") + paragraph
                continue
            }
            if !current.isEmpty { result.append(current); current = "" }
            if paragraph.count <= maxLength {
                current = paragraph
            } else {
                var rest = paragraph
                while rest.count > maxLength {
                    let cut = rest.index(rest.startIndex, offsetBy: maxLength)
                    let head = String(rest[..<cut])
                    if let dot = head.lastIndex(of: ".") {
                        result.append(String(head[...dot]))
                        rest = String(rest[rest.index(after: dot)...])
                    } else {
                        result.append(head)
                        rest = String(rest[cut...])
                    }
                }
                current = rest
            }
        }
        if !current.isEmpty { result.append(current) }
        return result.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

// MARK: - 文献检索（多数据源）

/// 多数据源学术检索：Europe PMC + Semantic Scholar + OpenAlex 并行查询、合并去重。
/// 谷歌学术无官方 API、直接抓取会被封，故用这三个开放数据源等价替代。
/// 中国文献：OpenAlex 用 authorships.institutions.country_code:CN 过滤（机构所在国为中国，
/// 可覆盖华西口腔等国内机构在国际期刊发表的文献）；Europe PMC 用 AFF 机构字段；
/// Semantic Scholar 无机构国别过滤，退而在检索词后附加 China。
final class LiteratureService: @unchecked Sendable { // 无状态，并行检索可安全共享
    /// 兼容旧调用：仅 Europe PMC。
    func search(keyword: String, from: String, to: String, onlyOA: Bool) async throws -> [DentalPaper] {
        try await search(keyword: keyword, from: from, to: to, onlyOA: onlyOA,
                         sources: [.europePMC], chinaOnly: false)
    }

    func search(keyword: String, from: String, to: String, onlyOA: Bool,
                sources: Set<LiteratureSource>, chinaOnly: Bool) async throws -> [DentalPaper] {
        let terms = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !terms.isEmpty, !sources.isEmpty else { throw ServiceError.noResults }

        // 并行请求各数据源；任一失败只丢弃该源，不影响其他源。
        let batches: [[DentalPaper]] = await withTaskGroup(of: [DentalPaper].self) { group in
            for source in sources {
                group.addTask {
                    do {
                        switch source {
                        case .europePMC:
                            return try await self.searchEuropePMC(keyword: terms, from: from, to: to, onlyOA: onlyOA, chinaOnly: chinaOnly)
                        case .semanticScholar:
                            return try await self.searchSemanticScholar(keyword: terms, from: from, to: to, onlyOA: onlyOA, chinaOnly: chinaOnly)
                        case .openAlex:
                            return try await self.searchOpenAlex(keyword: terms, from: from, to: to, onlyOA: onlyOA, chinaOnly: chinaOnly)
                        }
                    } catch {
                        return []
                    }
                }
            }
            var collected: [[DentalPaper]] = []
            for await batch in group { collected.append(batch) }
            return collected
        }

        let merged = Self.merge(batches.flatMap { $0 })
        guard !merged.isEmpty else { throw ServiceError.noResults }
        return merged
    }

    /// 按 DOI（小写、去前缀）去重，无 DOI 按标题小写去重；
    /// 重复时保留信息更全的一条（优先有 PDF / 有摘要）。
    static func merge(_ papers: [DentalPaper]) -> [DentalPaper] {
        var order: [String] = []
        var byKey: [String: DentalPaper] = [:]
        for paper in papers {
            let key: String
            if let doi = paper.doi?.lowercased()
                .replacingOccurrences(of: "https://doi.org/", with: "")
                .trimmingCharacters(in: .whitespaces), !doi.isEmpty {
                key = "doi:" + doi
            } else {
                key = "title:" + paper.title.lowercased().trimmingCharacters(in: .whitespaces)
            }
            if let existing = byKey[key] {
                byKey[key] = richer(existing, paper)
            } else {
                byKey[key] = paper
                order.append(key)
            }
        }
        return order.compactMap { byKey[$0] }
    }

    private static func richer(_ a: DentalPaper, _ b: DentalPaper) -> DentalPaper {
        var base = a
        if base.pdfURL == nil { base = replacing(base, pdfURL: b.pdfURL) }
        if (base.abstractText ?? "").isEmpty, !(b.abstractText ?? "").isEmpty {
            base = replacing(base, abstractText: b.abstractText)
        }
        if base.doi == nil { base = replacing(base, doi: b.doi) }
        return base
    }

    private static func replacing(_ p: DentalPaper, pdfURL: URL?? = nil,
                                  abstractText: String?? = nil, doi: String?? = nil) -> DentalPaper {
        DentalPaper(title: p.title, authorString: p.authorString, journalTitle: p.journalTitle,
                    pubYear: p.pubYear, doi: doi ?? p.doi, pmcid: p.pmcid, pmid: p.pmid,
                    abstractText: abstractText ?? p.abstractText, isOpenAccess: p.isOpenAccess,
                    pdfURL: pdfURL ?? p.pdfURL, source: p.source,
                    chineseTitle: p.chineseTitle, chineseOverview: p.chineseOverview)
    }

    // MARK: Europe PMC

    private func searchEuropePMC(keyword: String, from: String, to: String,
                                 onlyOA: Bool, chinaOnly: Bool) async throws -> [DentalPaper] {
        var query = "(\(keyword)) AND FIRST_PDATE:[\(from) TO \(to)]"
        if onlyOA { query += " AND OPEN_ACCESS:Y" }
        if chinaOnly { query += " AND (AFF:\"China\" OR AFF:\"West China\")" }

        var components = URLComponents(string: "https://www.ebi.ac.uk/europepmc/webservices/rest/search")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "pageSize", value: "30"),
            URLQueryItem(name: "resultType", value: "core")
        ]
        let data = try await get(components?.url)
        let decoded = try JSONDecoder().decode(EuropePMCResponse.self, from: data)
        return (decoded.resultList?.result ?? []).map { record in
            var paper = record.toPaper()
            paper.source = LiteratureSource.europePMC.rawValue
            return paper
        }
    }

    // MARK: Semantic Scholar

    private func searchSemanticScholar(keyword: String, from: String, to: String,
                                       onlyOA: Bool, chinaOnly: Bool) async throws -> [DentalPaper] {
        // Semantic Scholar 无机构国别过滤；中国文献模式下在检索词后附加 China 近似限定。
        let query = chinaOnly ? keyword + " China" : keyword
        var components = URLComponents(string: "https://api.semanticscholar.org/graph/v1/paper/search")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "fields", value: "title,authors,year,venue,abstract,externalIds,openAccessPdf"),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "year", value: "\(from)-\(to)")
        ]
        let data = try await get(components?.url)
        let decoded = try JSONDecoder().decode(SemanticScholarResponse.self, from: data)
        return (decoded.data ?? []).compactMap { $0.toPaper() }
            .filter { !onlyOA || $0.pdfURL != nil || $0.isOpenAccess == true }
    }

    // MARK: OpenAlex

    private func searchOpenAlex(keyword: String, from: String, to: String,
                                onlyOA: Bool, chinaOnly: Bool) async throws -> [DentalPaper] {
        var filters = ["from_publication_date:\(from)-01-01", "to_publication_date:\(to)-12-31"]
        if onlyOA { filters.append("is_oa:true") }
        // 中国文献：作者机构所在国为中国（覆盖华西口腔等国内机构的国际发表）。
        if chinaOnly { filters.append("authorships.institutions.country_code:CN") }
        var components = URLComponents(string: "https://api.openalex.org/works")
        components?.queryItems = [
            URLQueryItem(name: "search", value: keyword),
            URLQueryItem(name: "per-page", value: "20"),
            URLQueryItem(name: "filter", value: filters.joined(separator: ",")),
            URLQueryItem(name: "select", value: "id,doi,title,publication_year,authorships,primary_location,best_oa_location,open_access,abstract_inverted_index")
        ]
        let data = try await get(components?.url)
        let decoded = try JSONDecoder().decode(OpenAlexResponse.self, from: data)
        return (decoded.results ?? []).compactMap { $0.toPaper() }
    }

    private func get(_ url: URL?) async throws -> Data {
        guard let url else { throw ServiceError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("StomatoPDFPro/1.1 (iOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        return data
    }

    func downloadPDF(for paper: DentalPaper) async throws -> URL {
        guard let remoteURL = paper.pdfURL else { throw ServiceError.noPDF }
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 60
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ServiceError.badResponse
        }
        guard data.starts(with: Data("%PDF".utf8)) else { throw ServiceError.noPDF }
        let safeName = (paper.pmid ?? paper.pmcid ?? paper.doi ?? UUID().uuidString)
            .replacingOccurrences(of: "/", with: "_")
        let destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(safeName).pdf")
        try data.write(to: destination, options: .atomic)
        return destination
    }
}

// MARK: Semantic Scholar / OpenAlex 解码

struct SemanticScholarResponse: Decodable {
    let data: [Record]?
    struct Record: Decodable {
        let title: String?
        let authors: [Author]?
        let year: Int?
        let venue: String?
        let abstract: String?
        let externalIds: ExternalIDs?
        let openAccessPdf: OpenAccessPDF?
        struct Author: Decodable { let name: String? }
        struct ExternalIDs: Decodable { let DOI: String?; let PubMed: String? }
        struct OpenAccessPDF: Decodable { let url: String? }

        func toPaper() -> DentalPaper? {
            guard let title, !title.isEmpty else { return nil }
            let pdf = openAccessPdf?.url.flatMap(URL.init(string:))
            return DentalPaper(
                title: title,
                authorString: (authors ?? []).compactMap(\.name).joined(separator: ", "),
                journalTitle: venue,
                pubYear: year.map(String.init),
                doi: externalIds?.DOI,
                pmcid: nil,
                pmid: externalIds?.PubMed,
                abstractText: abstract,
                isOpenAccess: pdf != nil,
                pdfURL: pdf,
                source: LiteratureSource.semanticScholar.rawValue
            )
        }
    }
}

struct OpenAlexResponse: Decodable {
    let results: [Work]?
    struct Work: Decodable {
        let doi: String?
        let title: String?
        let publicationYear: Int?
        let authorships: [Authorship]?
        let primaryLocation: Location?
        let bestOaLocation: Location?
        let openAccess: OpenAccess?
        let abstractInvertedIndex: [String: [Int]]?

        enum CodingKeys: String, CodingKey {
            case doi, title, authorships
            case publicationYear = "publication_year"
            case primaryLocation = "primary_location"
            case bestOaLocation = "best_oa_location"
            case openAccess = "open_access"
            case abstractInvertedIndex = "abstract_inverted_index"
        }
        struct Authorship: Decodable {
            let author: Author?
            struct Author: Decodable { let displayName: String?
                enum CodingKeys: String, CodingKey { case displayName = "display_name" } }
        }
        struct Location: Decodable {
            let pdfURL: String?
            let landingPageURL: String?
            let source: Source?
            enum CodingKeys: String, CodingKey {
                case pdfURL = "pdf_url"
                case landingPageURL = "landing_page_url"
                case source
            }
            struct Source: Decodable { let displayName: String?
                enum CodingKeys: String, CodingKey { case displayName = "display_name" } }
        }
        struct OpenAccess: Decodable {
            let isOA: Bool?
            let oaURL: String?
            enum CodingKeys: String, CodingKey { case isOA = "is_oa"; case oaURL = "oa_url" }
        }

        /// abstract_inverted_index 是「词 → 位置数组」的倒排索引，按位置排序还原摘要。
        var abstractText: String? {
            guard let index = abstractInvertedIndex, !index.isEmpty else { return nil }
            var words: [(Int, String)] = []
            for (word, positions) in index {
                for position in positions { words.append((position, word)) }
            }
            let text = words.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ")
            return text.isEmpty ? nil : text
        }

        func toPaper() -> DentalPaper? {
            guard let title, !title.isEmpty else { return nil }
            let cleanDOI = doi?.replacingOccurrences(of: "https://doi.org/", with: "")
            let pdfString = bestOaLocation?.pdfURL ?? openAccess?.oaURL
            return DentalPaper(
                title: title,
                authorString: (authorships ?? []).compactMap { $0.author?.displayName }.joined(separator: ", "),
                journalTitle: primaryLocation?.source?.displayName,
                pubYear: publicationYear.map(String.init),
                doi: cleanDOI,
                pmcid: nil,
                pmid: nil,
                abstractText: abstractText,
                isOpenAccess: openAccess?.isOA ?? false,
                pdfURL: pdfString.flatMap(URL.init(string:)),
                source: LiteratureSource.openAlex.rawValue
            )
        }
    }
}

// MARK: - 翻译服务（谷歌翻译 / AI 服务商）

@MainActor
final class TranslationService {
    func translate(_ text: String, settings: AppSettings, instruction: String = "请将以下口腔医学学术内容准确翻译为简体中文。严格使用规范医学术语，保留缩写、数值、单位、引文编号和段落结构，不要总结。") async throws -> String {
        // 谷歌翻译通道：免 Key；无法注入术语指令，直接翻译（术语统一靠内置词典页对照）。
        if settings.provider == .googleTranslate {
            return try await GoogleTranslateService().translateToChinese(text)
        }
        let key = settings.apiKey
        if settings.provider.requiresAPIKey && key.isEmpty { throw ServiceError.missingAPIKey }
        let base = settings.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/chat/completions") else { throw ServiceError.invalidURL }

        // 把内置词典命中的术语对照注入指令，统一专业译名。
        let fullInstruction = instruction + DentalDictionary.glossaryInstruction(for: text)
        let payload: [String: Any] = [
            "model": settings.model,
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": fullInstruction],
                ["role": "user", "content": text]
            ]
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        guard
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = object["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any],
            let content = message["content"] as? String,
            !content.isEmpty
        else { throw ServiceError.invalidAIResponse }
        return content
    }

    func translatePDF(at url: URL, settings: AppSettings) async throws -> URL {
        guard let document = PDFDocument(url: url) else { throw ServiceError.badResponse }
        var extracted = ""
        for index in 0..<document.pageCount {
            if let page = document.page(at: index), let text = page.string {
                extracted += "\n\n[原文第 \(index + 1) 页]\n" + text
            }
        }
        guard !extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ServiceError.badResponse
        }
        // 谷歌通道单块上限更小；AI 通道沿用 7000 字符分块。
        let chunkSize = settings.provider == .googleTranslate ? 1500 : 7000
        let chunks = extracted.chunked(maxLength: chunkSize)
        var translated: [String] = []
        for chunk in chunks {
            translated.append(try await translate(chunk, settings: settings))
        }
        let output = translated.joined(separator: "\n\n")
        let outURL = url.deletingPathExtension().appendingPathExtension("zh.txt")
        try output.data(using: .utf8)?.write(to: outURL, options: .atomic)
        return outURL
    }
}

private extension String {
    func chunked(maxLength: Int) -> [String] {
        var result: [String] = []
        var start = startIndex
        while start < endIndex {
            let end = index(start, offsetBy: maxLength, limitedBy: endIndex) ?? endIndex
            result.append(String(self[start..<end]))
            start = end
        }
        return result
    }
}
