import Foundation

public enum BreezeError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case let .message(s) = self { return s }; return nil }
}
public enum VoiceMode: String, Codable, CaseIterable, Identifiable {
    case design = "声音设计", clone = "声音克隆", directed = "克隆声音的语气控制"
    public var id: String { rawValue }
}
public struct VoicePreset: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var name = "新声音"
    public var mode: VoiceMode = .design
    public var instruction = "日常聊天中的年轻女性，说话自然随意，音色柔和但不过分甜美。像和熟悉的朋友面对面交流，语气真实克制，不使用播音腔。"
    public var referenceFile: String?
    public var transcript = ""
    public var authorized = false
    public init() {}
    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BreezeError.message("请填写声音名称") }
        if mode != .design {
            guard authorized else { throw BreezeError.message("请确认参考声音属于本人或已获授权") }
            guard referenceFile != nil, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BreezeError.message("声音克隆需要参考录音和准确文字稿")
            }
        }
    }
}
public enum ProviderKind: String, Codable, CaseIterable { case deepseek = "DeepSeek", openai = "OpenAI", custom = "自定义" }
public struct Provider: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var name = "DeepSeek"
    public var kind: ProviderKind = .deepseek
    public var baseURL = "https://api.deepseek.com"
    public var model = "deepseek-chat"
    public var approvedOrigin: String?
    public init() {}
    public func endpoint() throws -> URL {
        guard var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else { throw BreezeError.message("API 地址无效，不可含账号、查询参数或片段") }
        let loopback = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        guard parts.scheme == "https" || (parts.scheme == "http" && loopback) else { throw BreezeError.message("非本机 API 必须使用 HTTPS") }
        if kind == .deepseek && host != "api.deepseek.com" { throw BreezeError.message("DeepSeek 预设仅允许 api.deepseek.com；其他地址请选择自定义") }
        if kind == .openai && host != "api.openai.com" { throw BreezeError.message("OpenAI 预设仅允许 api.openai.com；其他地址请选择自定义") }
        parts.path = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        parts.path = "/" + (parts.path.isEmpty ? "" : parts.path + "/") + "chat/completions"
        guard let url = parts.url else { throw BreezeError.message("API 地址无效") }
        return url
    }
    public func origin() throws -> String {
        let url = try endpoint()
        return "\(url.scheme!)://\(url.host!.lowercased()):\(url.port ?? (url.scheme == "https" ? 443 : 80))"
    }
    public func validateConsent() throws {
        let target = try origin()
        if kind == .custom && approvedOrigin != target { throw BreezeError.message("请先确认允许向此自定义 API 目标发送密钥") }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BreezeError.message("请填写在线模型名称") }
    }
}
public struct Message: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var role: String
    public var content: String
    public init(role: String, content: String) { self.role = role; self.content = content }
}
public struct Conversation: Codable, Identifiable {
    public var id = UUID()
    public var title = "新对话"
    public var messages: [Message] = []
    public init() {}
}
public struct Settings: Codable {
    public var workspace = ""
    public var modelPath = ""
    public var customModelDirectories: [String] = []
    public var providers: [Provider] = [Provider()]
    public var selectedProvider: UUID?
    public var routedOutputUID: String?
    public var routedOutputDelay: Int?
    public var autoSpeech = true
    public var autoPlay = true
    public var shortenPauses = false
    public var targetPause = 0.30
    public var systemPrompt = "你是一位自然、亲切的中文助手。用日常口语回答，平时约80字，复杂问题可以详细回答。"
    public init() {}
}
public struct AppData: Codable {
    public var version = 1
    public var settings = Settings()
    public var presets: [VoicePreset] = []
    public var conversations: [Conversation] = []
    public init() {}
}
public final class LocalStore {
    public let root: URL
    public var references: URL { root.appendingPathComponent("References", isDirectory: true) }
    public var audio: URL { root.appendingPathComponent("Audio", isDirectory: true) }
    public init(root: URL? = nil) throws {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Breeze Desktop")
        for url in [self.root, references, audio] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    }
    public func load() throws -> AppData {
        let file = root.appendingPathComponent("state.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return AppData() }
        let data = try JSONDecoder().decode(AppData.self, from: Data(contentsOf: file))
        guard data.version == 1 else { throw BreezeError.message("本地数据版本不兼容；原文件已保留") }
        return data
    }
    public func save(_ data: AppData) throws {
        let bytes = try JSONEncoder().encode(data)
        try bytes.write(to: root.appendingPathComponent("state.json"), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: root.appendingPathComponent("state.json").path)
    }
    public func referenceURL(_ file: String) throws -> URL {
        guard file == URL(fileURLWithPath: file).lastPathComponent, !file.contains("..") else { throw BreezeError.message("参考音频路径无效") }
        return references.appendingPathComponent(file)
    }
    public func deletePreset(_ id: UUID, from data: inout AppData) throws {
        guard let preset = data.presets.first(where: { $0.id == id }) else { return }
        let previous = data
        data.presets.removeAll { $0.id == id }
        do { try save(data) } catch { data = previous; throw error }
        if let file = preset.referenceFile, !data.presets.contains(where: { $0.referenceFile == file }) {
            try FileManager.default.removeItem(at: referenceURL(file))
        }
    }
}
public enum TextSegments {
    public static func split(_ text: String, limit: Int = 500) -> [String] {
        var result: [String] = [], current = ""
        for ch in text {
            current.append(ch)
            if current.count >= limit || (current.count >= 60 && "。！？!?；;\n".contains(ch)) {
                if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(current) }
                current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(current) }
        return result
    }
}
// Future audio input stages remain separate from text generation and synthesis.
public protocol AudioInputSource { func stop() }
public protocol SpeechRecognizer { func transcribe(_ file: URL) async throws -> String }
public protocol VoiceActivityDetector { func containsSpeech(_ samples: [Float], sampleRate: Double) -> Bool }
public enum PlaybackInterruption { case user, newTurn, shutdown }
