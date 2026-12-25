import Foundation

struct DentalPaper: Identifiable, Codable, Hashable {
    var id: String { doi ?? pmcid ?? pmid ?? title }
    let title: String
    let authorString: String?
    let journalTitle: String?
    let pubYear: String?
    let doi: String?
    let pmcid: String?
    let pmid: String?
    let abstractText: String?
    let isOpenAccess: Bool?
    let pdfURL: URL?
    /// 数据来源名称（Europe PMC / Semantic Scholar / OpenAlex / Crossref），旧收藏数据无此字段故为可选。
    var source: String? = nil
    /// 检索后自动翻译的中文标题与中文概述（缓存用，可选，兼容旧数据）。
    var chineseTitle: String? = nil
    var chineseOverview: String? = nil

    var authors: String { authorString ?? "作者信息未提供" }
    var journal: String { journalTitle ?? "期刊信息未提供" }
    var year: String { pubYear ?? "年份未知" }
    var hasPDF: Bool { pdfURL != nil }

    /// 清理 HTML 标签后的摘要（列表与详情统一使用，避免 <h4> 等标签裸露）。
    var cleanedAbstract: String? {
        guard let abstractText else { return nil }
        let cleaned = AbstractText.cleaned(abstractText)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// 按结构化小标题（目的/方法/结果/结论等）切分的摘要段落，用于中英文对照。
    var abstractSections: [AbstractSection] {
        guard let abstractText else { return [] }
        return AbstractText.sections(from: abstractText)
    }

    /// 原文链接：优先 PDF 直链，其次 DOI 落地页（下载失败时供浏览器打开）。
    var originalURL: URL? {
        if let pdfURL { return pdfURL }
        if let doi, !doi.isEmpty {
            let clean = doi.replacingOccurrences(of: "https://doi.org/", with: "")
            return URL(string: "https://doi.org/\(clean)")
        }
        return nil
    }

    /// 是否值得尝试下载：有直链、PMCID（Europe PMC 全文）或 DOI（Unpaywall 查 OA）任一即可。
    var canDownloadPDF: Bool {
        pdfURL != nil || !(pmcid ?? "").isEmpty || !(doi ?? "").isEmpty
    }
}

/// 摘要的一个结构化段落（如【目的】…、【结果】…），无小标题时 title 为 nil。
struct AbstractSection: Identifiable {
    let id = UUID()
    /// 展示用小标题，如「【目的 Objective】」；无标题段落为 nil。
    let title: String?
    /// 已清理 HTML 标签的英文正文。
    let english: String
}

/// 摘要文本清理与结构化切分工具。
enum AbstractText {
    /// 常见结构化摘要小标题的中文对照。
    private static let headingMap: [String: String] = [
        "objective": "目的", "objectives": "目的", "purpose": "目的", "aim": "目的", "aims": "目的",
        "background": "背景", "introduction": "引言",
        "methods": "方法", "method": "方法", "materials and methods": "材料与方法",
        "material and methods": "材料与方法", "methodology": "方法",
        "results": "结果", "result": "结果", "findings": "结果",
        "conclusion": "结论", "conclusions": "结论",
        "discussion": "讨论", "significance": "意义", "abstract": "摘要",
        "clinical significance": "临床意义", "keywords": "关键词"
    ]

    /// 清理 HTML 标签与实体，结构化小标题转为【中文 English】形式，段落以空行分隔。
    static func cleaned(_ raw: String) -> String {
        sections(from: raw).map { section in
            if let title = section.title { return "\(title)\n\(section.english)" }
            return section.english
        }.joined(separator: "\n\n")
    }

    static func sections(from raw: String) -> [AbstractSection] {
        var text = raw
        // 1) <h4>Objective</h4> 与 Crossref/JATS 的 <jats:title> 等标题标签 -> 占位标记。
        text = replace(pattern: "<h[1-6][^>]*>(.*?)</h[1-6]>", in: text) { "\n\u{1}\($0)\u{2}\n" }
        text = replace(pattern: "<(?:jats:)?title[^>]*>(.*?)</(?:jats:)?title>", in: text) { "\n\u{1}\($0)\u{2}\n" }
        // 2) 段落/换行标签（含 JATS 命名空间）-> 换行；其余标签直接去除。
        text = replace(pattern: "<br\\s*/?>|</(?:jats:)?p>|</div>|</li>|</(?:jats:)?sec>", in: text) { _ in "\n" }
        text = replace(pattern: "<[^>]+>", in: text) { _ in "" }
        text = decodeEntities(text)
        // 3) 纯文本形式的小标题（如 "Objective:" / "RESULTS."）也转成标记。
        for heading in headingMap.keys.sorted(by: { $0.count > $1.count }) {
            let pattern = "(?i)(?:^|(?<=[.\\n]))\\s*(\(NSRegularExpression.escapedPattern(for: heading)))\\s*[:：.]\\s*"
            text = replace(pattern: pattern, in: text) { "\n\u{1}\($0)\u{2}\n" }
        }
        // 4) 按标记切分。
        var sections: [AbstractSection] = []
        var currentTitle: String?
        var buffer: [String] = []
        func flush() {
            let body = normalize(buffer.joined(separator: "\n"))
            if !body.isEmpty {
                sections.append(AbstractSection(title: currentTitle, english: body))
            }
            buffer = []
        }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("\u{1}"), trimmed.hasSuffix("\u{2}") {
                flush()
                let heading = String(trimmed.dropFirst().dropLast())
                    .trimmingCharacters(in: CharacterSet(charactersIn: " :：."))
                currentTitle = displayTitle(for: heading)
            } else {
                buffer.append(line)
            }
        }
        flush()
        return sections
    }

    /// 把英文句子分组为约 maxLength 字符的对照块，避免逐句请求触发翻译限流。
    static func sentenceChunks(of text: String, maxLength: Int = 420) -> [String] {
        let sentences = splitSentences(text)
        guard !sentences.isEmpty else { return text.isEmpty ? [] : [text] }
        var chunks: [String] = []
        var current = ""
        for sentence in sentences {
            if current.isEmpty {
                current = sentence
            } else if current.count + 1 + sentence.count <= maxLength {
                current += " " + sentence
            } else {
                chunks.append(current)
                current = sentence
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    static func splitSentences(_ text: String) -> [String] {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return [] }
        // 在句末标点后、下一句大写字母/数字前切分；小数（如 0.062）不会被误切。
        guard let regex = try? NSRegularExpression(pattern: "(?<=[.!?])\\s+(?=[A-Z0-9(])") else {
            return [normalized]
        }
        var sentences: [String] = []
        var start = normalized.startIndex
        for match in regex.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) {
            guard let range = Range(match.range, in: normalized) else { continue }
            let piece = String(normalized[start..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { sentences.append(piece) }
            start = range.upperBound
        }
        let tail = String(normalized[start...]).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { sentences.append(tail) }
        return sentences
    }

    private static func displayTitle(for heading: String) -> String? {
        let clean = heading.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return nil }
        if let chinese = headingMap[clean.lowercased()] {
            return "【\(chinese) \(clean)】"
        }
        return "【\(clean)】"
    }

    private static func normalize(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func decodeEntities(_ text: String) -> String {
        var result = text
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
                        "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&ndash;": "–", "&mdash;": "—"]
        for (entity, value) in entities {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        // 数字实体 &#123; / &#x1F600;
        result = replace(pattern: "&#(x[0-9a-fA-F]+|\\d+);", in: result) { digits in
            let value: UInt32?
            if digits.hasPrefix("x") { value = UInt32(digits.dropFirst(), radix: 16) }
            else { value = UInt32(digits) }
            if let value, let scalar = UnicodeScalar(value) { return String(scalar) }
            return "&#\(digits);"
        }
        return result
    }

    /// 用正则替换；transform 接收第一个捕获组（无捕获组时为整段匹配）。
    private static func replace(pattern: String, in text: String,
                                transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                   options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return text
        }
        var result = ""
        var lastEnd = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let fullRange = Range(match.range, in: text) else { continue }
            result += text[lastEnd..<fullRange.lowerBound]
            var captured = String(text[fullRange])
            if match.numberOfRanges > 1, let groupRange = Range(match.range(at: 1), in: text) {
                captured = String(text[groupRange])
            }
            result += transform(captured)
            lastEnd = fullRange.upperBound
        }
        result += text[lastEnd...]
        return result
    }
}

struct EuropePMCResponse: Decodable {
    let resultList: ResultList?
    struct ResultList: Decodable { let result: [EuropePMCRecord]? }
}

struct EuropePMCRecord: Decodable {
    let title: String?
    let authorString: String?
    let journalTitle: String?
    let pubYear: String?
    let doi: String?
    let pmcid: String?
    let pmid: String?
    let abstractText: String?
    let isOpenAccess: String?
    let fullTextUrlList: FullTextURLList?

    struct FullTextURLList: Decodable {
        let fullTextUrl: [FullTextURL]?
    }
    struct FullTextURL: Decodable {
        let availability: String?
        let documentStyle: String?
        let site: String?
        let url: String?
    }

    func toPaper() -> DentalPaper {
        let urls = fullTextUrlList?.fullTextUrl ?? []
        let pdf = urls.first(where: { ($0.documentStyle?.lowercased() == "pdf") && URL(string: $0.url ?? "") != nil })?.url
        return DentalPaper(
            title: title ?? "无标题",
            authorString: authorString,
            journalTitle: journalTitle,
            pubYear: pubYear,
            doi: doi,
            pmcid: pmcid,
            pmid: pmid,
            abstractText: abstractText,
            isOpenAccess: isOpenAccess?.lowercased() == "y" ? true : false,
            pdfURL: pdf.flatMap(URL.init(string:))
        )
    }
}

enum AIProvider: String, CaseIterable, Identifiable {
    /// 免 Key 的谷歌翻译通道（translate.googleapis.com 非官方端点），默认提供商。
    case googleTranslate = "谷歌翻译（免Key）"
    case deepSeek = "DeepSeek"
    case qwen = "通义千问"
    case kimi = "Kimi"
    case glm = "智谱 GLM"
    case gemini = "Gemini"
    case openAI = "OpenAI"
    case ollama = "Ollama 本地模型"
    var id: String { rawValue }

    /// 是否需要用户填写 API Key（谷歌翻译与本地 Ollama 不需要）。
    var requiresAPIKey: Bool { self != .googleTranslate && self != .ollama }

    var suggestedBaseURL: String {
        switch self {
        case .googleTranslate: return ""
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .kimi: return "https://api.moonshot.cn/v1"
        case .glm: return "https://open.bigmodel.cn/api/paas/v4"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .openAI: return "https://api.openai.com/v1"
        case .ollama: return "http://localhost:11434/v1"
        }
    }

    var suggestedModel: String {
        switch self {
        case .googleTranslate: return ""
        case .deepSeek: return "deepseek-chat"
        case .qwen: return "qwen-plus"
        case .kimi: return "moonshot-v1-8k"
        case .glm: return "glm-4-flash"
        case .gemini: return "gemini-2.0-flash"
        case .openAI: return "gpt-4.1-mini"
        case .ollama: return "qwen2.5:7b"
        }
    }
}

/// 学术检索数据源。谷歌学术无官方 API 且抓取易被封，改用等价的开放学术数据源。
enum LiteratureSource: String, CaseIterable, Identifiable {
    case europePMC = "Europe PMC"
    case semanticScholar = "Semantic Scholar"
    case openAlex = "OpenAlex"
    case crossref = "Crossref"
    var id: String { rawValue }
}
