import Testing
import Foundation
@testable import BreezeCore

@Suite(.serialized)
final class CoreTests {
    var directories: [URL] = []
    deinit { for url in directories { try? FileManager.default.removeItem(at: url) } }
    func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        directories.append(root)
        return root
    }
    @Test
    func testPersistenceAndDeletionPreservesSource() throws {
        let root = try temporary(), store = try LocalStore(root: root.appendingPathComponent("app"))
        let source = root.appendingPathComponent("original.wav")
        try Data([1,2,3]).write(to: source)
        var state = AppData(), preset = VoicePreset()
        preset.referenceFile = "managed.wav"
        try Data([1,2,3]).write(to: store.references.appendingPathComponent("managed.wav"))
        state.presets = [preset]
        var conversation = Conversation(); conversation.messages = [Message(role: "assistant", content: "你好")]
        state.conversations = [conversation]; state.settings.targetPause = 0.45
        try store.save(state)
        let restored = try store.load()
        expectEqual(restored.conversations.first?.messages.first?.content, "你好")
        expectEqual(restored.settings.targetPause, 0.45)
        try store.deletePreset(preset.id, from: &state)
        expectTrue(FileManager.default.fileExists(atPath: source.path))
        expectFalse(FileManager.default.fileExists(atPath: store.references.appendingPathComponent("managed.wav").path))
        expectTrue(try store.load().presets.isEmpty)
    }
    @Test
    func testCorruptAndFutureStateAreNotOverwritten() throws {
        let store = try LocalStore(root: temporary())
        let file = store.root.appendingPathComponent("state.json")
        try Data("broken".utf8).write(to: file)
        expectThrows(try store.load())
        expectEqual(try String(contentsOf: file, encoding: .utf8), "broken")
        var state = AppData(); state.version = 99; try store.save(state)
        expectThrows(try store.load())
    }
    @Test
    func testReferenceTraversalRejected() throws {
        let store = try LocalStore(root: temporary())
        expectThrows(try store.referenceURL("../original.wav"))
        expectThrows(try store.referenceURL("/private/recording.wav"))
    }
    @Test
    func testVoiceModesAndAuthorization() throws {
        let root = try temporary(); try Data([0]).write(to: root.appendingPathComponent("ref.wav"))
        var p = VoicePreset()
        let design = try InferenceService.body(model: "local", text: "你好", preset: p, references: root)
        expectNotNil(design["instruct"]); expectNil(design["ref_audio"])
        p.mode = .clone; p.referenceFile = "ref.wav"; p.transcript = "原录音"
        expectThrows(try p.validate())
        p.authorized = true
        let clone = try InferenceService.body(model: "local", text: "你好", preset: p, references: root)
        expectNil(clone["instruct"]); expectEqual(clone["ref_text"] as? String, "原录音")
        expectEqual(clone["ref_audio"] as? String, root.appendingPathComponent("ref.wav").path)
        p.mode = .directed; p.instruction = "温柔地说"
        expectEqual(try InferenceService.body(model: "local", text: "你好", preset: p, references: root)["instruct"] as? String, "温柔地说")
        p.transcript = "  "
        expectThrows(try p.validate())
    }
    @Test
    func testNoTextTruncation() {
        let text = String(repeating: "这是一个完整的句子。", count: 300)
        let parts = TextSegments.split(text)
        expectGreater(parts.count, 1)
        expectEqual(parts.joined(), text)
        expectTrue(parts.allSatisfy { $0.count <= 500 })
    }
    @Test
    func testProviderHTTPSAndConsent() throws {
        var p = Provider(); p.kind = .custom
        for address in ["http://example.com", "https://user:pass@example.com", "file:///tmp/api", "https://example.com?key=x"] {
            p.baseURL = address; expectThrows(try p.endpoint())
        }
        for safe in ["http://127.0.0.1:8765/v1", "http://localhost:8765/v1", "https://example.com/v1"] {
            p.baseURL = safe; expectNoThrow(try p.endpoint())
        }
        expectThrows(try p.validateConsent())
        p.approvedOrigin = try p.origin(); expectNoThrow(try p.validateConsent())
        p.baseURL = "https://other.example.com/v1"; expectThrows(try p.validateConsent())
        p.kind = .deepseek; expectThrows(try p.endpoint())
    }
    @Test
    func testModelInspectionRequiresAllResources() throws {
        let root = try temporary()
        let config = Data("{\"model_type\":\"future_breeze\"}".utf8)
        try config.write(to: root.appendingPathComponent("config.json"))
        expectFalse(ModelManager.inspect(root).compatible)
        try Data("{\"model_type\":\"breeze_tts\"}".utf8).write(to: root.appendingPathComponent("config.json"))
        expectFalse(ModelManager.inspect(root).compatible)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("audio_tokenizer"), withIntermediateDirectories: true)
        for name in ["tokenizer.json", "tokenizer_config.json", "model.safetensors", "audio_tokenizer/config.json", "audio_tokenizer/model.safetensors"] { try Data([1]).write(to: root.appendingPathComponent(name)) }
        expectTrue(ModelManager.inspect(root).compatible)
        try Data().write(to: root.appendingPathComponent(".breeze-downloading"))
        expectFalse(ModelManager.inspect(root).compatible)
        try FileManager.default.removeItem(at: root.appendingPathComponent(".breeze-downloading"))
        try Data("{\"weight_map\":{\"x\":\"missing.safetensors\"}}".utf8).write(to: root.appendingPathComponent("model.safetensors.index.json"))
        expectFalse(ModelManager.inspect(root).compatible)
    }
    @Test
    func testNoPlaintextCredentialInState() throws {
        let json = String(data: try JSONEncoder().encode(AppData()), encoding: .utf8)!
        expectFalse(json.contains("apiKey")); expectFalse(json.contains("secret"))
    }
}
