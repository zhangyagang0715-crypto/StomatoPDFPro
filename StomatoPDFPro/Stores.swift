import Foundation
import SwiftUI
import Security

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var savedPapers: [DentalPaper] = []
    @Published private(set) var localPDFs: [String: URL] = [:]
    private let key = "stomatopdf.savedPapers"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([DentalPaper].self, from: data) {
            savedPapers = decoded
        }
        refreshLocalPDFs()
    }

    func contains(_ paper: DentalPaper) -> Bool { savedPapers.contains(where: { $0.id == paper.id }) }

    func toggle(_ paper: DentalPaper) {
        if contains(paper) {
            savedPapers.removeAll { $0.id == paper.id }
        } else {
            savedPapers.insert(paper, at: 0)
        }
        persist()
    }

    func addDownloaded(_ url: URL, for paper: DentalPaper) {
        localPDFs[paper.id] = url
        if !contains(paper) { savedPapers.insert(paper, at: 0); persist() }
    }

    func localURL(for paper: DentalPaper) -> URL? {
        if let url = localPDFs[paper.id], FileManager.default.fileExists(atPath: url.path) { return url }
        // 下载文件名取 pmid/pmcid/doi 之一（见 LiteratureService.downloadPDF），逐一尝试。
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for identifier in [paper.pmid, paper.pmcid, paper.doi] {
            guard let identifier, !identifier.isEmpty else { continue }
            let name = identifier.replacingOccurrences(of: "/", with: "_")
            let candidate = folder.appendingPathComponent("\(name).pdf")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            if let url = localPDFs[name], FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    func refreshLocalPDFs() {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in urls where url.pathExtension.lowercased() == "pdf" {
            localPDFs[url.deletingPathExtension().lastPathComponent] = url
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(savedPapers) { UserDefaults.standard.set(data, forKey: key) }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    @Published var provider: AIProvider = .googleTranslate {
        didSet { UserDefaults.standard.set(provider.rawValue, forKey: "ai.provider") }
    }
    @Published var baseURL: String = AIProvider.googleTranslate.suggestedBaseURL {
        didSet { UserDefaults.standard.set(baseURL, forKey: "ai.baseURL") }
    }
    @Published var model: String = AIProvider.googleTranslate.suggestedModel {
        didSet { UserDefaults.standard.set(model, forKey: "ai.model") }
    }
    @Published var apiKey: String = "" {
        didSet { KeychainStore.save(apiKey, account: "ai.apiKey") }
    }
    /// MyMemory 联系邮箱（选填）：有效时随 MyMemory 请求以 de 参数发送，提升免费额度。
    @Published var myMemoryEmail: String = "" {
        didSet { UserDefaults.standard.set(myMemoryEmail, forKey: "translation.myMemoryEmail") }
    }
    /// 邮箱非空且格式无效时为 true，设置页据此红字提示；无效邮箱不会发送 de 参数。
    var myMemoryEmailInvalid: Bool {
        let value = myMemoryEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && !MyMemoryTranslateService.isValidEmail(value)
    }

    init() {
        if let raw = UserDefaults.standard.string(forKey: "ai.provider"), let value = AIProvider(rawValue: raw) { provider = value }
        baseURL = UserDefaults.standard.string(forKey: "ai.baseURL") ?? provider.suggestedBaseURL
        model = UserDefaults.standard.string(forKey: "ai.model") ?? provider.suggestedModel
        apiKey = KeychainStore.read(account: "ai.apiKey") ?? ""
        myMemoryEmail = UserDefaults.standard.string(forKey: "translation.myMemoryEmail") ?? ""
    }

    func select(_ newProvider: AIProvider) {
        provider = newProvider
        baseURL = newProvider.suggestedBaseURL
        model = newProvider.suggestedModel
        if newProvider == .ollama { apiKey = "" }
    }
}

enum KeychainStore {
    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "StomatoPDFPro",
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(insert as CFDictionary, nil)
    }

    static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "StomatoPDFPro",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

struct GlossaryTerm: Identifiable, Codable {
    var id = UUID()
    var english: String
    var chinese: String
}

@MainActor
final class GlossaryStore: ObservableObject {
    @Published var terms: [GlossaryTerm] = [] {
        didSet { if let data = try? JSONEncoder().encode(terms) { UserDefaults.standard.set(data, forKey: "stomatopdf.glossary") } }
    }
    init() {
        if let data = UserDefaults.standard.data(forKey: "stomatopdf.glossary"),
           let saved = try? JSONDecoder().decode([GlossaryTerm].self, from: data) {
            terms = saved
        } else {
            terms = [
                .init(english: "osseointegration", chinese: "骨结合"),
                .init(english: "peri-implantitis", chinese: "种植体周炎"),
                .init(english: "immediate implant placement", chinese: "即刻种植"),
                .init(english: "guided bone regeneration", chinese: "引导骨再生术"),
                .init(english: "emergence profile", chinese: "穿龈轮廓"),
                .init(english: "primary stability", chinese: "初期稳定性"),
                .init(english: "marginal bone loss", chinese: "边缘骨吸收"),
                .init(english: "extraction socket", chinese: "拔牙窝")
            ]
        }
    }
    func add(english: String, chinese: String) {
        guard !english.isEmpty, !chinese.isEmpty else { return }
        terms.insert(.init(english: english, chinese: chinese), at: 0)
    }
}
