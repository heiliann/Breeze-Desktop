import Foundation
import Security

public protocol CredentialStore {
    func read(_ id: UUID) throws -> String?
    func write(_ secret: String, id: UUID) throws
    func delete(_ id: UUID) throws
}
public struct KeychainStore: CredentialStore {
    public init() {}
    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.breeze.desktop.api", kSecAttrAccount as String: id.uuidString]
    }
    public func read(_ id: UUID) throws -> String? {
        var q = query(id); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data else { throw BreezeError.message("无法读取钥匙串（\(status)）") }
        return String(data: bytes, encoding: .utf8)
    }
    public func write(_ secret: String, id: UUID) throws {
        var q = query(id)
        let attrs = [kSecValueData as String: Data(secret.utf8)]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            q[kSecValueData as String] = Data(secret.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw BreezeError.message("无法保存钥匙串（\(status)）") }
    }
    public func delete(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw BreezeError.message("无法删除钥匙串（\(status)）") }
    }
}
public final class NoRedirect: NSObject, URLSessionTaskDelegate {
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
public enum HTTP {
    public static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 900
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }
    public static func checked(_ data: Data, _ response: URLResponse, service: String) throws -> Data {
        guard let r = response as? HTTPURLResponse, r.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let hint: String
            switch code {
            case 401,403: hint = "密钥或访问权限无效"
            case 429: hint = "请求额度不足或请求过于频繁"
            case 300..<400: hint = "接口重定向已拒绝，请检查 API 地址"
            default: hint = "请检查服务配置或脱敏日志后重试"
            }
            throw BreezeError.message("\(service) HTTP \(code)：\(hint)")
        }
        return data
    }
}
public protocol TextGenerationService {
    func reply(provider: Provider, key: String, messages: [Message], system: String) async throws -> String
}
public final class LLMClient: TextGenerationService {
    private let session: URLSession
    public init(session: URLSession = HTTP.session()) { self.session = session }
    public func request(provider: Provider, key: String, messages: [Message], system: String) throws -> URLRequest {
        try provider.validateConsent()
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BreezeError.message("请在设置中填写 API Key") }
        var request = URLRequest(url: try provider.endpoint())
        request.httpMethod = "POST"; request.timeoutInterval = 120
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": provider.model, "stream": false,
            "messages": [["role": "system", "content": system]] + messages.suffix(24).map { ["role": $0.role, "content": $0.content] }]
        if provider.kind == .deepseek { body["thinking"] = ["type": "disabled"] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    public func reply(provider: Provider, key: String, messages: [Message], system: String) async throws -> String {
        let (bytes, response) = try await session.data(for: request(provider: provider, key: key, messages: messages, system: system))
        let data = try HTTP.checked(bytes, response, service: "在线 LLM")
        struct Reply: Decodable { struct Choice: Decodable { struct Content: Decodable { let content: String? }; let message: Content }; let choices: [Choice] }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), let text = reply.choices.first?.message.content,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BreezeError.message("在线 LLM 未返回有效文字") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
public protocol SpeechSynthesisService {
    func synthesize(base: URL, model: String, text: String, preset: VoicePreset, references: URL) async throws -> Data
}
public struct InferenceService: SpeechSynthesisService {
    let session: URLSession
    public init(session: URLSession = HTTP.session()) { self.session = session }
    public static func body(model: String, text: String, preset: VoicePreset, references: URL) throws -> [String: Any] {
        try preset.validate()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 1000 else { throw BreezeError.message("每段合成文字应为 1～1000 字") }
        var body: [String: Any] = ["model": model, "input": text, "voice": "S0", "response_format": "wav", "stream": false]
        if preset.mode != .clone { body["instruct"] = preset.instruction }
        if preset.mode != .design {
            guard let file = preset.referenceFile, file == URL(fileURLWithPath: file).lastPathComponent, !file.contains("..") else { throw BreezeError.message("无效参考音频路径") }
            let url = references.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else { throw BreezeError.message("应用管理的参考音频已丢失，请重新导入") }
            body["ref_audio"] = url.path; body["ref_text"] = preset.transcript
        }
        return body
    }
    public func synthesize(base: URL, model: String, text: String, preset: VoicePreset, references: URL) async throws -> Data {
        var request = URLRequest(url: base.appendingPathComponent("v1/audio/speech"))
        request.httpMethod = "POST"; request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.body(model: model, text: text, preset: preset, references: references))
        let (bytes, response) = try await session.data(for: request)
        let data = try HTTP.checked(bytes, response, service: "本地 TTS")
        guard data.count > 44, String(data: data.prefix(4), encoding: .ascii) == "RIFF", String(data: data[8..<12], encoding: .ascii) == "WAVE" else {
            throw BreezeError.message("本地 TTS 返回无效 WAV，请重试并检查服务日志")
        }
        return data
    }
}
