import Foundation
import AVFoundation
import Testing
@testable import BreezeCore
@testable import BreezeDesktop

private struct FakeText: TextGenerationService {
    func reply(provider: Provider, key: String, messages: [Message], system: String) async throws -> String { "文字回复成功，语音失败时仍应保存。" }
}
private struct FakeSpeech: SpeechSynthesisService {
    let reject: String?
    let wav: Data
    func synthesize(base: URL, model: String, text: String, preset: VoicePreset, references: URL) async throws -> Data {
        if reject == "all" || reject == model { throw BreezeError.message("模拟推理失败") }
        return wav
    }
}
@Suite(.serialized)
@MainActor
final class ApplicationTests {
    func settle(_ model: AppModel) async throws {
        let deadline = Date().addingTimeInterval(40)
        while model.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(30)) }
        expectFalse(model.busy)
    }
    func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Breeze 应用测试 \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    @Test
    func testWorkbenchTextLimitsBeforeSynthesis() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(storageRoot: folder)
        defer { model.shutdown() }
        model.text = " \n　"
        model.synthesize()
        expectEqual(model.error, "请输入要朗读的文字")
        expectFalse(model.busy)
        model.text = String(repeating: "好", count: 1000)
        expectNil(model.textIssue)
        model.text.append("！")
        model.synthesize(useDraft: true)
        expectEqual(model.error, "工作台单次支持最多 1000 字")
        expectFalse(model.busy)
    }
    @Test
    func testAudioPreviewUsesBothChannelsAndIncludesLastSample() async throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("preview.wav")
        let samples: [[Float]] = [[0, -0.5, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0.75]]
        try AudioProcessor.write(PCM(channels: samples, sampleRate: 24000), to: file)
        let preview = try await AudioPreview.load(file, bars: 3)
        expectEqual(preview.duration, 7.0 / 24000, accuracy: 0.000001)
        expectEqual(preview.peaks.count, 3)
        for (value, expected) in zip(preview.peaks, [0.5, 0.0, 0.75]) {
            expectEqual(Double(value), expected, accuracy: 0.001)
        }
        let short = try await AudioPreview.load(file)
        expectEqual(short.peaks.count, 7)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_APP_TESTS"] == "1"))
    func testReplySurvivesSpeechFailureAndCanRegenerate() async throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(storageRoot: folder, inference: FakeSpeech(reject: "all", wav: Data()), llm: FakeText())
        defer { model.shutdown() }
        let provider = Provider(), credentials = KeychainStore()
        defer { try? credentials.delete(provider.id) }
        model.data.settings.providers = [provider]
        try credentials.write("local-test-only", id: provider.id)
        model.data.settings.autoPlay = false
        model.chatInput = "测试文字保留"
        model.sendChat(); try await settle(model)
        expectEqual(model.conversation?.messages.count, 2)
        expectEqual(model.conversation?.messages.last?.role, "assistant")
        expectTrue(model.error?.contains("文字回复已保存") == true)
        let restored = try LocalStore(root: folder).load()
        expectEqual(restored.conversations.first?.messages.count, 2)
        model.speak(try unwrap(model.conversation?.messages.last)); try await settle(model)
        expectEqual(model.conversation?.messages.count, 2)
    }
    private func writeModelFixture(at candidate: URL) throws {
        try FileManager.default.createDirectory(at: candidate.appendingPathComponent("audio_tokenizer"), withIntermediateDirectories: true)
        try Data("{\"model_type\":\"breeze_tts\"}".utf8).write(to: candidate.appendingPathComponent("config.json"))
        for name in ["tokenizer.json", "tokenizer_config.json", "model.safetensors", "audio_tokenizer/config.json", "audio_tokenizer/model.safetensors"] { try Data([1]).write(to: candidate.appendingPathComponent(name)) }
    }
    @Test
    func testLocalModelBadgeRequiresCompleteDownloadAtTarget() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(storageRoot: folder)
        defer { model.shutdown() }
        model.data.settings.workspace = folder.path
        let repo = try unwrap(ModelManager.presets.first?.1)
        let name = (repo as NSString).lastPathComponent
        let other = folder.appendingPathComponent(name)
        try writeModelFixture(at: other)
        model.data.settings.customModelDirectories = [other.path]
        model.refreshModels()
        expectFalse(model.hasLocalModel(repo))
        let target = folder.appendingPathComponent("models").appendingPathComponent(name)
        try writeModelFixture(at: target)
        model.refreshModels()
        expectTrue(model.hasLocalModel(repo))
        try Data().write(to: target.appendingPathComponent(".breeze-downloading"))
        model.refreshModels()
        expectFalse(model.hasLocalModel(repo))
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_APP_TESTS"] == "1"))
    func testModelFailureRestoresPreviousThenSuccessfulSwitch() async throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let candidate = folder.appendingPathComponent("自定义 模型")
        try writeModelFixture(at: candidate)
        let audio = folder.appendingPathComponent("fixture.wav")
        try AudioProcessor.write(PCM(channels: [Array(repeating: Float(0.1), count: 24000)], sampleRate: 24000), to: audio)
        let bytes = try Data(contentsOf: audio)
        let model = AppModel(storageRoot: folder.appendingPathComponent("failure"), inference: FakeSpeech(reject: candidate.path, wav: bytes), llm: FakeText())
        let previous = model.data.settings.modelPath
        model.switchModel(candidate.path); try await settle(model)
        expectEqual(model.data.settings.modelPath, previous)
        expectTrue(model.error?.contains("已恢复并验证原模型") == true)
        expectNotNil(model.result)
        model.shutdown()
        let success = AppModel(storageRoot: folder.appendingPathComponent("success"), inference: FakeSpeech(reject: nil, wav: bytes), llm: FakeText())
        defer { success.shutdown() }
        success.switchModel(candidate.path); try await settle(success)
        expectEqual(success.data.settings.modelPath, candidate.path)
        expectNotNil(success.result)
    }
}

extension ApplicationTests {
    var projectRoot: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_REAL_INFERENCE"] == "1" && ProcessInfo.processInfo.environment["BREEZE_APP_TESTS"] == "1"))
    func testRealWorkbenchSyntheticCloneAndModelRevalidation() async throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(storageRoot: folder)
        defer { model.shutdown() }
        model.data.settings.autoPlay = false; model.data.settings.shortenPauses = true
        model.text = "你好，这是桌面版的语音测试。"
        model.synthesize(); try await settle(model)
        expectNil(model.error)
        let designed = try unwrap(model.result)
        expectNotNil(designed.optimized)
        let before = try Data(contentsOf: designed.original)
        let store = try unwrap(model.store)
        model.draft.mode = .clone; model.draft.transcript = model.text; model.draft.authorized = true
        model.draft.referenceFile = try AudioProcessor.importReference(designed.original, directory: store.references)
        model.draft.name = "合成参考测试"
        model.savePreset()
        expectEqual(model.data.presets.count, 1)
        model.text = "你好，很高兴再次见到你。"
        model.synthesize(useDraft: true); try await settle(model)
        expectNil(model.error); expectNotNil(model.result)
        expectEqual(try Data(contentsOf: designed.original), before)
        let artifact = projectRoot.appendingPathComponent("desktop/test-results/app-clone.wav")
        try Data(contentsOf: unwrap(model.result).original).write(to: artifact)
        let previousPID = model.supervisor.processID
        model.switchModel(model.data.settings.modelPath); try await settle(model)
        expectNil(model.error); expectNotEqual(model.supervisor.processID, previousPID)
        expectTrue(model.notice.contains("真实短句"))
        print("REAL_APP workbench+synthetic-clone+8bit-reload passed")
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_MODEL_VARIANTS"] == "1"))
    func testReal4BitSwitchAndReturnTo8Bit() async throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(storageRoot: folder)
        defer { model.shutdown() }
        let eight = model.data.settings.modelPath
        let four = projectRoot.appendingPathComponent("models/Breeze-TTS-2-mlx-4bit").path
        expectTrue(ModelManager.inspect(URL(fileURLWithPath: four)).compatible)
        model.switchModel(four); try await settle(model)
        expectNil(model.error); expectEqual(model.data.settings.modelPath, four)
        let audio = try unwrap(model.result)
        try Data(contentsOf: audio.original).write(to: projectRoot.appendingPathComponent("desktop/test-results/4bit-switch.wav"))
        model.switchModel(eight); try await settle(model)
        expectNil(model.error); expectEqual(model.data.settings.modelPath, eight)
        print("REAL_MODELS 4bit->8bit passed")
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_ONLINE_TESTS"] == "1"))
    func testAuthorizedDeepSeekMultiTurn() async throws {
        let configuration = try LegacyConfiguration.read(projectRoot.appendingPathComponent("voice-webui/.env"))
        guard configuration.provider.kind == .deepseek, try configuration.provider.endpoint().host == "api.deepseek.com" else { throw BreezeError.message("测试授权仅限 api.deepseek.com") }
        let client = LLMClient(), provider = configuration.provider
        let first = try await client.reply(provider: provider, key: configuration.key, messages: [Message(role: "user", content: "记住测试数字是37，只需简短确认。")], system: "简短回答。")
        let second = try await client.reply(provider: provider, key: configuration.key, messages: [Message(role: "user", content: "记住测试数字是37，只需简短确认。"), Message(role: "assistant", content: first), Message(role: "user", content: "刚才的测试数字是什么？只回复数字。")], system: "简短回答。")
        expectTrue(second.contains("37"))
        print("REAL_ONLINE_MULTITURN passed provider=DeepSeek")
    }
}

extension ApplicationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_PLAYBACK_TESTS"] == "1"))
    func testNativePlaybackStartsWithRealGeneratedWAV() async throws {
        let file = projectRoot.appendingPathComponent("desktop/test-results/app-clone.wav")
        let player = Playback()
        defer { player.stop() }
        try player.play(file)
        expectTrue(player.playing)
        let stale = try AVAudioPlayer(contentsOf: file)
        player.audioPlayerDidFinishPlaying(stale, successfully: true)
        try await Task.sleep(for: .milliseconds(300))
        expectTrue(player.playing)
        print("REAL_PLAYBACK AVAudioPlayer accepted generated WAV")
    }
}
