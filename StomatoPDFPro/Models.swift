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
    /// 数据来源名称（Europe PMC / Semantic Scholar / OpenAlex），旧收藏数据无此字段故为可选。
    var source: String? = nil
    /// 检索后自动翻译的中文标题与中文概述（缓存用，可选，兼容旧数据）。
    var chineseTitle: String? = nil
    var chineseOverview: String? = nil

    var authors: String { authorString ?? "作者信息未提供" }
    var journal: String { journalTitle ?? "期刊信息未提供" }
    var year: String { pubYear ?? "年份未知" }
    var hasPDF: Bool { pdfURL != nil }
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
    var id: String { rawValue }
}
