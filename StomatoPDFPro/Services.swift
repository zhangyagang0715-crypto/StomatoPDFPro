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

final class LiteratureService {
    func search(keyword: String, from: String, to: String, onlyOA: Bool) async throws -> [DentalPaper] {
        var terms = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if terms.isEmpty { throw ServiceError.noResults }
        var query = "(\(terms)) AND FIRST_PDATE:[\(from) TO \(to)]"
        if onlyOA { query += " AND OPEN_ACCESS:Y" }

        var components = URLComponents(string: "https://www.ebi.ac.uk/europepmc/webservices/rest/search")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "pageSize", value: "50"),
            URLQueryItem(name: "resultType", value: "core")
        ]
        guard let url = components?.url else { throw ServiceError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        let decoded = try JSONDecoder().decode(EuropePMCResponse.self, from: data)
        let papers = (decoded.resultList?.result ?? []).map { $0.toPaper() }
        guard !papers.isEmpty else { throw ServiceError.noResults }
        return papers
    }

    func downloadPDF(for paper: DentalPaper) async throws -> URL {
        guard let remoteURL = paper.pdfURL else { throw ServiceError.noPDF }
        let (data, response) = try await URLSession.shared.data(from: remoteURL)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ServiceError.badResponse
        }
        guard data.starts(with: Data("%PDF".utf8)) else { throw ServiceError.noPDF }
        let safeName = (paper.pmid ?? paper.pmcid ?? UUID().uuidString).replacingOccurrences(of: "/", with: "_")
        let destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(safeName).pdf")
        try data.write(to: destination, options: .atomic)
        return destination
    }
}

@MainActor
final class TranslationService {
    func translate(_ text: String, settings: AppSettings, instruction: String = "请将以下口腔医学学术内容准确翻译为简体中文。严格使用规范医学术语，保留缩写、数值、单位、引文编号和段落结构，不要总结。") async throws -> String {
        let key = settings.apiKey
        if settings.provider != .ollama && key.isEmpty { throw ServiceError.missingAPIKey }
        let base = settings.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/chat/completions") else { throw ServiceError.invalidURL }

        let payload: [String: Any] = [
            "model": settings.model,
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": instruction],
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
        // Split into conservative chunks to stay within model context limits.
        let chunks = extracted.chunked(maxLength: 7000)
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
