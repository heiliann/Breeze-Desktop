import Foundation
public enum LegacyConfiguration {
    public static func read(_ file: URL) throws -> (provider: Provider, key: String) {
        let content = try String(contentsOf: file, encoding: .utf8)
        var values: [String: String] = [:]
        for line in content.components(separatedBy: .newlines) {
            let clean = line.trimmingCharacters(in: .whitespaces)
            guard !clean.hasPrefix("#"), let equal = clean.firstIndex(of: "=") else { continue }
            let name = clean[..<equal].trimmingCharacters(in: .whitespaces)
            guard ["LLM_API_KEY", "LLM_BASE_URL", "LLM_MODEL"].contains(name) else { continue }
            var value = clean[clean.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, (value.first == "\"" && value.last == "\"" || value.first == "'" && value.last == "'") { value = String(value.dropFirst().dropLast()) }
            values[name] = value
        }
        var provider = Provider(); provider.name = "导入的配置"
        provider.baseURL = values["LLM_BASE_URL"] ?? provider.baseURL
        provider.model = values["LLM_MODEL"] ?? provider.model
        provider.kind = URL(string: provider.baseURL)?.host == "api.deepseek.com" ? .deepseek : (URL(string: provider.baseURL)?.host == "api.openai.com" ? .openai : .custom)
        _ = try provider.endpoint()
        return (provider, values["LLM_API_KEY"] ?? "")
    }
}
