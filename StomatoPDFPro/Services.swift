import Foundation
import PDFKit
import UIKit

enum ServiceError: LocalizedError {
    case invalidURL, badResponse, http(Int), noResults, noPDF, missingAPIKey, invalidAIResponse
    /// 免费翻译通道被限流（HTTP 429），与一般网络问题区分提示。
    case translationRateLimited
    /// 网络层失败（断网/超时等），与限流区分提示。
    case network(String)
    /// 已尝试全部开放获取源仍下载不到 PDF（多为出版社限制直接下载）。
    case pdfDownloadFailed
    var errorDescription: String? {
        switch self {
        case .invalidURL: return "服务地址无效。"
        case .badResponse: return "服务器返回内容无法识别。"
        case .http(let code):
            return code == 429
                ? "服务请求过于频繁（HTTP 429），请稍后再试。"
                : "网络请求失败（HTTP \(code)）。"
        case .noResults: return "没有找到符合条件的文献。"
        case .noPDF: return "该文献暂未找到可用的开放获取 PDF 链接。"
        case .missingAPIKey: return "请先在设置中填写 AI API Key。"
        case .invalidAIResponse: return "AI 返回内容为空或格式不正确。"
        case .translationRateLimited:
            return "免费翻译额度已用完或请求过于频繁。可稍等再试，或到设置页填写 MyMemory 联系邮箱提升免费额度，也可切换 AI 翻译引擎并填写 API Key。"
        case .network(let detail):
            return "网络连接失败（\(detail)），请检查网络后重试。"
        case .pdfDownloadFailed:
            return "出版社限制直接下载，已尝试 Europe PMC / Unpaywall 等开放获取源仍失败。可在浏览器打开原文查看。"
        }
    }
}

// MARK: - 免费翻译（谷歌翻译 + MyMemory 兜底）

/// 翻译请求优先级：详情页对照与检索词转换插队优先，列表自动概述排最后。
enum TranslationPriority: Int, Sendable {
    case high = 0
    case normal = 1
    case low = 2
}

/// 免费翻译请求节流器：最多 3 个请求并发、请求启动间隔约 250ms，
/// 等待队列按优先级排序（高优先级插队到低优先级之前）。
/// 这样详情页对照翻译不会被列表里 30 篇自动概述堵住，又不至于瞬间打爆免费端点。
actor TranslationThrottle {
    static let shared = TranslationThrottle()
    private let maxConcurrent = 3
    private let minStartInterval: TimeInterval = 0.25
    private var activeCount = 0
    /// 下一个请求最早可启动的时间（启动间隔控制）。
    private var nextStartAt = Date.distantPast
    private struct Waiter {
        let id: UUID
        let priority: TranslationPriority
        let continuation: CheckedContinuation<Date, Error>
    }
    private var waiters: [Waiter] = []
    /// 在入队前就已取消的等待者 id（取消回调可能早于入队执行）。
    private var cancelledIDs: Set<UUID> = []

    nonisolated func run<T: Sendable>(priority: TranslationPriority = .normal,
                                      _ operation: @Sendable () async throws -> T) async throws -> T {
        let id = UUID()
        do {
            let startAt = try await acquire(id: id, priority: priority)
            let delay = startAt.timeIntervalSinceNow
            if delay > 0 {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            try Task.checkCancellation()
            let value = try await operation()
            await releaseIfNeeded(id: id)
            await forgetCancelled(id: id)
            return value
        } catch {
            // 排队中被取消时尚未占用槽位，releaseIfNeeded 会自动跳过；其余失败释放槽位。
            await releaseIfNeeded(id: id)
            await forgetCancelled(id: id)
            throw error
        }
    }

    /// 占用一个并发槽位，返回该请求最早可启动的时间。
    /// 有空位且无人排队时立即占用；否则按优先级入队等待 release 唤醒。
    private func acquire(id: UUID, priority: TranslationPriority) async throws -> Date {
        if cancelledIDs.remove(id) != nil { throw CancellationError() }
        if activeCount < maxConcurrent && waiters.isEmpty {
            activeCount += 1
            grantedIDs.insert(id)
            return reserveStartSlot()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Date, Error>) in
                // 入队前取消回调可能已经跑过：靠 cancelledIDs 兜底，避免永远挂起。
                if cancelledIDs.remove(id) != nil {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(Waiter(id: id, priority: priority, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func reserveStartSlot() -> Date {
        let startAt = max(Date(), nextStartAt)
        nextStartAt = startAt.addingTimeInterval(minStartInterval)
        return startAt
    }

    private func cancelWaiter(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
        } else if !grantedIDs.contains(id) {
            // 尚未入队时先记下，入队时立即抛取消；已获槽位的靠 run 里的取消检查释放。
            cancelledIDs.insert(id)
        }
    }

    private func forgetCancelled(id: UUID) {
        cancelledIDs.remove(id)
    }

    /// 槽位是否已占用由 activeCount 与等待队列共同决定；
    /// 排队中被取消的请求从未占用槽位，不能误减 activeCount。
    private var grantedIDs: Set<UUID> = []

    private func releaseIfNeeded(id: UUID) {
        if grantedIDs.remove(id) != nil {
            release()
        }
    }

    private func release() {
        activeCount = max(0, activeCount - 1)
        // 按优先级（高→低、同级先来先服务）唤醒等待者填满空位。
        while activeCount < maxConcurrent && !waiters.isEmpty {
            let bestIndex = waiters.indices.min { a, b in
                waiters[a].priority.rawValue < waiters[b].priority.rawValue
            } ?? waiters.startIndex
            let waiter = waiters.remove(at: bestIndex)
            activeCount += 1
            grantedIDs.insert(waiter.id)
            waiter.continuation.resume(returning: reserveStartSlot())
        }
    }
}

/// 免费翻译入口：先谷歌翻译，失败（限流/超时/格式）自动切 MyMemory；
/// 两者都失败时按原因抛出限流或网络错误，便于 UI 区分提示。
/// 支持英→中（摘要翻译）与中→英（中文检索词转换）两个方向。
struct FreeTranslationService: Sendable {
    func translateToChinese(_ text: String,
                            priority: TranslationPriority = .normal) async throws -> String {
        try await translate(text, targetLanguage: "zh-CN", priority: priority)
    }

    func translateToEnglish(_ text: String,
                            priority: TranslationPriority = .high) async throws -> String {
        try await translate(text, targetLanguage: "en", priority: priority)
    }

    private func translate(_ text: String, targetLanguage: String,
                           priority: TranslationPriority) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if targetLanguage == "zh-CN" && GoogleTranslateService.isMostlyChinese(trimmed) {
            return trimmed
        }
        do {
            return try await GoogleTranslateService().translate(
                trimmed, targetLanguage: targetLanguage, priority: priority)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let googleError = error
            do {
                return try await MyMemoryTranslateService().translate(
                    trimmed, targetLanguage: targetLanguage, priority: priority)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Self.preferredError(google: googleError, fallback: error)
            }
        }
    }

    private static func preferredError(google: Error, fallback: Error) -> Error {
        let errors = [google, fallback]
        if errors.contains(where: { ($0 as? ServiceError) == .translationRateLimited }) {
            return ServiceError.translationRateLimited
        }
        if let network = errors.compactMap({ $0 as? ServiceError }).first(where: {
            if case .network = $0 { return true }
            return false
        }) {
            return network
        }
        return fallback
    }
}

extension ServiceError: Equatable {
    static func == (lhs: ServiceError, rhs: ServiceError) -> Bool {
        switch (lhs, rhs) {
        case (.invalidURL, .invalidURL), (.badResponse, .badResponse),
             (.noResults, .noResults), (.noPDF, .noPDF),
             (.missingAPIKey, .missingAPIKey), (.invalidAIResponse, .invalidAIResponse),
             (.translationRateLimited, .translationRateLimited),
             (.pdfDownloadFailed, .pdfDownloadFailed):
            return true
        case (.http(let a), .http(let b)):
            return a == b
        case (.network(let a), .network(let b)):
            return a == b
        default:
            return false
        }
    }
}

/// 免 Key 的 Google Translate 通道。
/// 使用 translate.googleapis.com 的 gtx 非官方端点：无配额保证、可能被限流，
/// 因此经全局节流（并发 3、启动间隔约 250ms、按优先级排队）请求；
/// 单请求超时 8 秒，超时/限流快速切 MyMemory 兜底，不再长时间干等。
struct GoogleTranslateService: Sendable {
    /// 翻译到指定目标语言（zh-CN / en）。长文本按段落/句号切成约 1200 字符的块并发请求后拼接。
    func translate(_ text: String, targetLanguage: String,
                   priority: TranslationPriority = .normal) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // 已是中文为主的文本译中时直接返回，避免无谓请求与误译术语。
        if targetLanguage == "zh-CN" && Self.isMostlyChinese(trimmed) { return trimmed }
        let chunks = Self.chunks(of: trimmed, maxLength: 1200)
        let parts = try await Self.translateChunksConcurrently(chunks) { chunk in
            try await self.translateChunkWithRetry(chunk, targetLanguage: targetLanguage, priority: priority)
        }
        return parts.joined(separator: "\n")
    }

    func translateToChinese(_ text: String,
                            priority: TranslationPriority = .normal) async throws -> String {
        try await translate(text, targetLanguage: "zh-CN", priority: priority)
    }

    /// 多块并发翻译并保持原顺序；任一块失败即取消其余块、整体抛错走兜底通道。
    static func translateChunksConcurrently(
        _ chunks: [String],
        translateOne: @escaping @Sendable (String) async throws -> String
    ) async throws -> [String] {
        if chunks.count == 1 { return [try await translateOne(chunks[0])] }
        var results = [String?](repeating: nil, count: chunks.count)
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for (index, chunk) in chunks.enumerated() {
                group.addTask { (index, try await translateOne(chunk)) }
            }
            for try await (index, translated) in group {
                results[index] = translated
            }
        }
        return results.map { $0 ?? "" }
    }

    /// 高优先级（详情页/检索词）限流时不重试、立即抛错切 MyMemory，避免干等；
    /// 普通/低优先级退避约 1 秒重试 1 次。每次尝试单独排队，不长期占槽。
    private func translateChunkWithRetry(_ chunk: String, targetLanguage: String,
                                         priority: TranslationPriority) async throws -> String {
        let maxAttempts = priority == .high ? 1 : 2
        var lastError: Error = ServiceError.badResponse
        for attempt in 0..<maxAttempts {
            do {
                return try await TranslationThrottle.shared.run(priority: priority) {
                    try await Self.requestChunk(chunk, targetLanguage: targetLanguage)
                }
            } catch let error as ServiceError where error == .translationRateLimited {
                lastError = error
                if attempt + 1 < maxAttempts {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
        throw lastError
    }

    private static func requestChunk(_ chunk: String, targetLanguage: String) async throws -> String {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: targetLanguage),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: chunk)
        ]
        guard let url = components?.url else { throw ServiceError.invalidURL }
        var request = URLRequest(url: url)
        // 8 秒超时：免费端点卡住时快速切 MyMemory，而不是等 20 秒。
        request.timeoutInterval = 8
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw ServiceError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw ServiceError.badResponse }
        if http.statusCode == 429 { throw ServiceError.translationRateLimited }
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

/// MyMemory 免费翻译兜底：无 Key 有日配额，q 长度上限约 500 字符，故按约 400 字符分块并发请求。
/// 同样经全局节流排队；429/配额耗尽统一按限流错误抛出。
struct MyMemoryTranslateService: Sendable {
    /// 简单邮箱格式校验：单个 @、本地部分与域名非空、域名含点且点不在首尾、无空格。
    static func isValidEmail(_ value: String) -> Bool {
        let email = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.contains(where: { $0.isWhitespace }) else { return false }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
            && domain.split(separator: ".").allSatisfy { !$0.isEmpty }
    }

    /// 读取设置中的联系邮箱；为空或格式无效时返回 nil（不发送 de 参数，走匿名额度）。
    static var contactEmail: String? {
        let value = UserDefaults.standard.string(forKey: "translation.myMemoryEmail")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return isValidEmail(value) ? value : nil
    }
    func translate(_ text: String, targetLanguage: String,
                   priority: TranslationPriority = .normal) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if targetLanguage == "zh-CN" && GoogleTranslateService.isMostlyChinese(trimmed) {
            return trimmed
        }
        let langPair = targetLanguage == "en" ? "zh-CN|en" : "en|zh-CN"
        let chunks = GoogleTranslateService.chunks(of: trimmed, maxLength: 400)
        // de 是 MyMemory 官方联系邮箱参数：有效邮箱可提升每日免费额度（见设置页说明）。
        let email = Self.contactEmail
        let parts = try await GoogleTranslateService.translateChunksConcurrently(chunks) { chunk in
            try await TranslationThrottle.shared.run(priority: priority) {
                try await Self.requestChunk(chunk, langPair: langPair, email: email)
            }
        }
        return parts.joined(separator: "\n")
    }

    func translateToChinese(_ text: String,
                            priority: TranslationPriority = .normal) async throws -> String {
        try await translate(text, targetLanguage: "zh-CN", priority: priority)
    }

    private static func requestChunk(_ chunk: String, langPair: String, email: String?) async throws -> String {
        var components = URLComponents(string: "https://api.mymemory.translated.net/get")
        var queryItems = [
            URLQueryItem(name: "q", value: chunk),
            URLQueryItem(name: "langpair", value: langPair)
        ]
        if let email { queryItems.append(URLQueryItem(name: "de", value: email)) }
        components?.queryItems = queryItems
        guard let url = components?.url else { throw ServiceError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("StomatoPDFPro/1.6 (iOS)", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw ServiceError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw ServiceError.badResponse }
        if http.statusCode == 429 { throw ServiceError.translationRateLimited }
        guard (200..<300).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responseData = root["responseData"] as? [String: Any],
              let translated = responseData["translatedText"] as? String,
              !translated.isEmpty else { throw ServiceError.invalidAIResponse }
        // 配额耗尽/超长时 MyMemory 会把警告写进 translatedText，需识别为限流而非译文。
        let upper = translated.uppercased()
        if upper.contains("MYMEMORY WARNING") || upper.contains("QUERY LENGTH LIMIT")
            || upper.contains("USED ALL AVAILABLE FREE TRANSLATIONS") {
            throw ServiceError.translationRateLimited
        }
        // responseStatus 可能是数字或字符串，非 200 视为失败。
        if let status = root["responseStatus"] {
            let code = (status as? Int) ?? Int("\(status)") ?? 200
            if code == 429 { throw ServiceError.translationRateLimited }
            if code != 200 { throw ServiceError.http(code) }
        }
        return translated
    }
}

// MARK: - 文献检索（多数据源）

/// 多数据源学术检索：Europe PMC + Semantic Scholar + OpenAlex + Crossref 并行查询、合并去重。
/// 谷歌学术无官方 API、直接抓取会被封，故用这些开放数据源等价替代。
/// 中国文献：OpenAlex 用 authorships.institutions.country_code:CN 过滤（机构所在国为中国，
/// 可覆盖华西口腔等国内机构在国际期刊发表的文献）；Europe PMC 用 AFF 机构字段；
/// Semantic Scholar 无机构国别过滤，退而在检索词后附加 China。
/// Crossref 收录中华口腔医学杂志等中文期刊的 DOI 元数据，用原始中文词与英文词各查一次，
/// 补齐前三个数据源搜不到的中文类文献。
final class LiteratureService: @unchecked Sendable { // 无状态，并行检索可安全共享
    /// 兼容旧调用：仅 Europe PMC。
    func search(keyword: String, from: String, to: String, onlyOA: Bool) async throws -> [DentalPaper] {
        try await search(keyword: keyword, from: from, to: to, onlyOA: onlyOA,
                         sources: [.europePMC], chinaOnly: false)
    }

    func search(keyword: String, from: String, to: String, onlyOA: Bool,
                sources: Set<LiteratureSource>, chinaOnly: Bool) async throws -> [DentalPaper] {
        try await search(originalKeyword: keyword, englishKeyword: keyword,
                         from: from, to: to, onlyOA: onlyOA, sources: sources, chinaOnly: chinaOnly)
    }

    /// originalKeyword 为用户输入的原始词（可能含中文），englishKeyword 为转换后的英文检索词。
    /// Europe PMC / Semantic Scholar / OpenAlex 用英文词；Crossref 用原始词+英文词各查一次，
    /// 这样中文期刊文献（如中华口腔医学杂志）也能被搜到。
    func search(originalKeyword: String, englishKeyword: String,
                from: String, to: String, onlyOA: Bool,
                sources: Set<LiteratureSource>, chinaOnly: Bool) async throws -> [DentalPaper] {
        let original = originalKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let english = englishKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = english.isEmpty ? original : english
        guard !terms.isEmpty || !original.isEmpty, !sources.isEmpty else {
            throw ServiceError.noResults
        }

        // 并行请求各数据源；任一失败只丢弃该源，不影响其他源。
        let batches: [[DentalPaper]] = await withTaskGroup(of: [DentalPaper].self) { group in
            for source in sources {
                switch source {
                case .europePMC:
                    // 中文原词和英文术语分别检索，避免中文机构/期刊线索在术语转换后丢失。
                    for term in Self.uniqueTerms([original, english]) where !term.isEmpty {
                        group.addTask {
                            (try? await self.searchEuropePMC(keyword: term, from: from, to: to, onlyOA: onlyOA, chinaOnly: chinaOnly)) ?? []
                        }
                    }
                case .semanticScholar:
                    group.addTask {
                        (try? await self.searchSemanticScholar(keyword: terms, from: from, to: to, onlyOA: onlyOA, chinaOnly: chinaOnly)) ?? []
                    }
                case .openAlex:
                    // OpenAlex 支持机构国别过滤；中文与英文关键词分开查询并合并，提升中国高校/医院命中率。
                    for term in Self.uniqueTerms([original, english]) where !term.isEmpty {
                        group.addTask {
                            (try? await self.searchOpenAlex(keyword: term, from: from, to: to, onlyOA: onlyOA, chinaOnly: chinaOnly)) ?? []
                        }
                    }
                case .crossref:
                    // 原始中文词与英文词各查一次（相同则只查一次），覆盖中文期刊元数据。
                    var crossrefTerms = [original]
                    if !english.isEmpty && english != original { crossrefTerms.append(english) }
                    if chinaOnly {
                        let aliases = ["四川大学华西口腔医学院", "四川大学华西口腔医院", "华西口腔医院", "中华口腔医学杂志"]
                        if original.localizedCaseInsensitiveContains("华西") || original.localizedCaseInsensitiveContains("中国") || original.localizedCaseInsensitiveContains("中华") {
                            crossrefTerms.append(contentsOf: aliases)
                        }
                    }
                    crossrefTerms = Self.uniqueTerms(crossrefTerms)
                    for term in crossrefTerms where !term.isEmpty {
                        group.addTask {
                            (try? await self.searchCrossref(keyword: term, from: from, to: to)) ?? []
                        }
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

    private static func uniqueTerms(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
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
        // 合并两条记录的字段：任一缺失就用另一条补齐。
        // 尤其 PMCID/PMID 不能丢——下载兜底要靠 PMCID 走 Europe PMC 全文。
        DentalPaper(
            title: a.title,
            authorString: (a.authorString ?? "").isEmpty ? b.authorString : a.authorString,
            journalTitle: (a.journalTitle ?? "").isEmpty ? b.journalTitle : a.journalTitle,
            pubYear: a.pubYear ?? b.pubYear,
            doi: a.doi ?? b.doi,
            pmcid: a.pmcid ?? b.pmcid,
            pmid: a.pmid ?? b.pmid,
            abstractText: (a.abstractText ?? "").isEmpty ? b.abstractText : a.abstractText,
            isOpenAccess: (a.isOpenAccess == true || b.isOpenAccess == true) ? true : a.isOpenAccess,
            pdfURL: a.pdfURL ?? b.pdfURL,
            source: a.source ?? b.source,
            chineseTitle: a.chineseTitle ?? b.chineseTitle,
            chineseOverview: a.chineseOverview ?? b.chineseOverview
        )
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

    // MARK: Crossref

    /// Crossref 书目检索：中文期刊（如中华口腔医学杂志）在 Crossref 注册了 DOI 元数据，
    /// 用中文原词也能命中。Crossref 的 OA 元数据不完整（中文期刊多无 license 字段），
    /// 若按 onlyOA 过滤会把中文文献全滤掉，故此处保留书目记录、只标注 OA 状态，
    /// PDF 下载仍走 DOI 的 Unpaywall 兜底；年份范围用 filter 限定。
    private func searchCrossref(keyword: String, from: String, to: String) async throws -> [DentalPaper] {
        var components = URLComponents(string: "https://api.crossref.org/works")
        components?.queryItems = [
            URLQueryItem(name: "query.bibliographic", value: keyword),
            URLQueryItem(name: "rows", value: "20"),
            URLQueryItem(name: "select", value: "title,author,container-title,published,issued,DOI,abstract,URL,link,license"),
            URLQueryItem(name: "filter", value: "from-pub-date:\(from)-01-01,until-pub-date:\(to)-12-31")
        ]
        let data = try await get(components?.url)
        let decoded = try JSONDecoder().decode(CrossrefResponse.self, from: data)
        return (decoded.message?.items ?? []).compactMap { $0.toPaper() }
    }

    private func get(_ url: URL?) async throws -> Data {
        guard let url else { throw ServiceError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        // Crossref 建议在 UA 中标识应用（polite pool）；其余数据源同样适用。
        request.setValue("StomatoPDFPro/1.4 (iOS; mailto:app@example.com)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        return data
    }

    /// 多级兜底下载 PDF：
    /// 1) 有 PMCID 时优先 Europe PMC 全文 PDF（开放获取源最可靠）；
    /// 2) 检索结果给出的 PDF 直链（带浏览器 UA/Accept，减少出版社拦截）；
    /// 3) 有 DOI 时查 Unpaywall 的开放获取 PDF 链接再下载。
    /// 每级都校验 %PDF 头，拿到 HTML 拦截页视为失败并继续下一级。
    func downloadPDF(for paper: DentalPaper) async throws -> URL {
        var candidates: [URL] = []
        if let pmcid = paper.pmcid?.trimmingCharacters(in: .whitespaces), !pmcid.isEmpty {
            let normalized = pmcid.uppercased().hasPrefix("PMC") ? pmcid : "PMC" + pmcid
            if let url = URL(string: "https://www.ebi.ac.uk/europepmc/webservices/rest/\(normalized)/fullTextPDF") {
                candidates.append(url)
            }
        }
        if let pdfURL = paper.pdfURL { candidates.append(pdfURL) }
        if let doi = paper.doi?.trimmingCharacters(in: .whitespaces), !doi.isEmpty {
            candidates.append(contentsOf: await unpaywallPDFURLs(doi: doi))
        }
        // 去重并保持优先级顺序。
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0.absoluteString).inserted }
        guard !candidates.isEmpty else { throw ServiceError.noPDF }

        for candidate in candidates {
            if let data = try? await fetchPDFData(from: candidate) {
                let safeName = (paper.pmid ?? paper.pmcid ?? paper.doi ?? UUID().uuidString)
                    .replacingOccurrences(of: "/", with: "_")
                let destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("\(safeName).pdf")
                try data.write(to: destination, options: .atomic)
                return destination
            }
        }
        throw ServiceError.pdfDownloadFailed
    }

    /// 下载并校验确为 PDF（%PDF 头允许出现在文件前 1KB 内，兼容个别源的前导字节）。
    private func fetchPDFData(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("application/pdf,application/octet-stream,*/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ServiceError.badResponse
        }
        guard data.prefix(1024).range(of: Data("%PDF".utf8)) != nil else {
            // 多为出版社 HTML 落地页/拦截页，不是 PDF 本体。
            throw ServiceError.pdfDownloadFailed
        }
        return data
    }

    /// Unpaywall 查询 DOI 的开放获取位置，返回可直下 PDF 的链接（best 优先）。
    /// email 为 Unpaywall 要求的联系邮箱占位符，如需长期使用请换成自己的邮箱。
    private func unpaywallPDFURLs(doi: String) async -> [URL] {
        let cleanDOI = doi.replacingOccurrences(of: "https://doi.org/", with: "")
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.unpaywall.org"
        components.path = "/v2/\(cleanDOI)"
        components.queryItems = [URLQueryItem(name: "email", value: "app@example.com")]
        guard let url = components.url,
              let data = try? await get(url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        var urls: [URL] = []
        if let best = root["best_oa_location"] as? [String: Any],
           let pdf = best["url_for_pdf"] as? String, let parsed = URL(string: pdf) {
            urls.append(parsed)
        }
        if let locations = root["oa_locations"] as? [[String: Any]] {
            for location in locations {
                if let pdf = location["url_for_pdf"] as? String, let parsed = URL(string: pdf) {
                    urls.append(parsed)
                }
            }
        }
        return urls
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

// MARK: Crossref 解码

struct CrossrefResponse: Decodable {
    let message: Message?
    struct Message: Decodable { let items: [Item]? }
    struct Item: Decodable {
        let title: [String]?
        let author: [Author]?
        let containerTitle: [String]?
        let published: DateParts?
        let issued: DateParts?
        let doi: String?
        let abstract: String?
        let url: String?
        let link: [Link]?
        let license: [License]?

        enum CodingKeys: String, CodingKey {
            case title, author, published, issued, abstract, link, license
            case containerTitle = "container-title"
            case doi = "DOI"
            case url = "URL"
        }
        struct Author: Decodable {
            let family: String?
            let given: String?
            let name: String?
            var displayName: String? {
                if let name, !name.isEmpty { return name }
                let family = family ?? ""
                let given = given ?? ""
                if family.isEmpty && given.isEmpty { return nil }
                // 中文姓名姓+名连写，英文名按「名 姓」展示。
                let hasChinese = (family + given).unicodeScalars.contains {
                    $0.value >= 0x4E00 && $0.value <= 0x9FFF
                }
                return hasChinese ? family + given : "\(given) \(family)".trimmingCharacters(in: .whitespaces)
            }
        }
        struct DateParts: Decodable {
            let dateParts: [[Int]]?
            enum CodingKeys: String, CodingKey { case dateParts = "date-parts" }
            var year: Int? { dateParts?.first?.first }
        }
        struct Link: Decodable {
            let url: String?
            let contentType: String?
            enum CodingKeys: String, CodingKey {
                case url = "URL"
                case contentType = "content-type"
            }
        }
        struct License: Decodable {
            let url: String?
            enum CodingKeys: String, CodingKey { case url = "URL" }
        }

        func toPaper() -> DentalPaper? {
            guard let title = title?.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            let pdfString = link?.first(where: {
                ($0.contentType ?? "").lowercased().contains("pdf")
            })?.url
            let authors = (author ?? []).compactMap(\.displayName).joined(separator: ", ")
            return DentalPaper(
                title: title,
                authorString: authors.isEmpty ? nil : authors,
                journalTitle: containerTitle?.first,
                pubYear: (published?.year ?? issued?.year).map(String.init),
                doi: doi,
                pmcid: nil,
                pmid: nil,
                // Crossref 摘要是 JATS XML，清理标签后存纯文本（详情页再做结构化切分）。
                abstractText: abstract.map { AbstractText.cleaned($0) },
                isOpenAccess: !(license ?? []).isEmpty || pdfString != nil,
                pdfURL: pdfString.flatMap(URL.init(string:)),
                source: LiteratureSource.crossref.rawValue
            )
        }
    }
}

// MARK: - 翻译服务（谷歌翻译 / AI 服务商）

@MainActor
final class TranslationService {
    func translate(_ text: String, settings: AppSettings, instruction: String = "请将以下口腔医学学术内容准确翻译为简体中文。严格使用规范医学术语，保留缩写、数值、单位、引文编号和段落结构，不要总结。") async throws -> String {
        // 谷歌翻译通道：免 Key，限流/失败自动切 MyMemory 兜底；无法注入术语指令（术语统一靠内置词典页对照）。
        if settings.provider == .googleTranslate {
            return try await FreeTranslationService().translateToChinese(text)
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
