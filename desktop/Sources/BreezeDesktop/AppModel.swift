import AppKit
import AVFoundation
import BreezeCore
import Combine
import Foundation
import UniformTypeIdentifiers

struct GeneratedAudio: Identifiable {
    let id = UUID()
    let original: URL
    var optimized: URL?
    var summary = "原始 WAV 已保留"
}
@MainActor
final class AppModel: ObservableObject {
    @Published var data = AppData() { didSet { if loaded { persist() } } }
    @Published var page = "语音工作台"
    @Published var error: String?
    @Published var notice = ""
    @Published var busy = false
    @Published var activity = ""
    @Published var text = "你好呀，今天过得怎么样？很高兴和你聊天。"
    @Published var draft = VoicePreset()
    @Published var selectedPreset: UUID?
    @Published var result: GeneratedAudio?
    @Published var results: [UUID: GeneratedAudio] = [:]
    @Published var selectedConversation: UUID?
    @Published var chatInput = ""
    @Published var models: [LocalModel] = []
    @Published var pendingModel: String?
    let supervisor = ProcessSupervisor()
    let downloads = DownloadManager()
    let playback = Playback()
    let routing = AudioRouting()
    private(set) var store: LocalStore?
    private var loaded = false
    private var task: Task<Void, Never>?
    private var taskID = UUID()
    private var sessionDirectory: URL?
    private let inference: any SpeechSynthesisService
    private let llm: any TextGenerationService
    private let credentials = KeychainStore()
    var workspace: URL { URL(fileURLWithPath: data.settings.workspace) }
    var python: URL { workspace.appendingPathComponent(".venv/bin/python") }
    var conversation: Conversation? { data.conversations.first { $0.id == selectedConversation } }
    var provider: Provider? { data.settings.providers.first { $0.id == data.settings.selectedProvider } ?? data.settings.providers.first }
    var voice: VoicePreset { data.presets.first { $0.id == selectedPreset } ?? draft }
    var canOperate: Bool { loaded && store != nil && sessionDirectory != nil }
    static let textLimit = 1000
    var textIssue: String? {
        if text.count > Self.textLimit { return "工作台单次支持最多 \(Self.textLimit) 字" }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请输入要朗读的文字" }
        return nil
    }
    var scriptDirectory: URL {
        if let resources = Bundle.main.resourceURL, FileManager.default.fileExists(atPath: resources.appendingPathComponent("scripts/desktop_service.py").path) { return resources.appendingPathComponent("scripts") }
        return workspace.appendingPathComponent("scripts")
    }
    init(storageRoot: URL? = nil, inference: any SpeechSynthesisService = InferenceService(), llm: any TextGenerationService = LLMClient()) {
        playback.isBlocked = { [weak routing] in routing?.isPlaying == true }
        self.inference = inference; self.llm = llm
        do {
            let store = try LocalStore(root: storageRoot); self.store = store
            data = try store.load()
            if data.settings.workspace.isEmpty {
                if let path = Bundle.main.object(forInfoDictionaryKey: "BreezeWorkspace") as? String { data.settings.workspace = path }
                else { data.settings.workspace = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path }
            }
            if data.settings.modelPath.isEmpty { data.settings.modelPath = workspace.appendingPathComponent("models/Breeze-TTS-2-mlx-8bit").path }
            let session = store.audio.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
            sessionDirectory = session
            // Remove only old application audio directories left by interrupted sessions.
            for url in (try? FileManager.default.contentsOfDirectory(at: store.audio, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
                if let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate, Date().timeIntervalSince(date) > 7 * 86400 { try? FileManager.default.removeItem(at: url) }
            }
            selectedConversation = data.conversations.first?.id
            loaded = true; persist()
        } catch { self.error = "无法读取应用数据：\(error.localizedDescription)。原数据已保留，请先修复存储问题。" }
    }
    func persist() {
        guard loaded, let store else { return }
        do { try store.save(data) } catch { self.error = "保存失败：\(error.localizedDescription)" }
    }
    func begin(_ label: String, operation: @escaping () async throws -> Void) {
        guard canOperate, !busy else { return }
        busy = true; activity = label; error = nil
        let id = UUID(); taskID = id
        task = Task {
            do { try await operation() }
            catch is CancellationError { }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            guard self.taskID == id else { return }
            self.busy = false; self.activity = ""; self.task = nil
            if let next = self.pendingModel { self.pendingModel = nil; self.switchModel(next) }
        }
    }
    func checkEnvironment() throws {
        guard FileManager.default.isExecutableFile(atPath: python.path) else { throw BreezeError.message("未找到可用的 .venv/bin/python，请在设置中选择已有工作区") }
        guard FileManager.default.fileExists(atPath: scriptDirectory.appendingPathComponent("desktop_service.py").path) else { throw BreezeError.message("找不到应用服务启动脚本，请重新构建应用") }
    }
    func ensureService() async throws -> URL {
        if let url = supervisor.baseURL { return url }
        try checkEnvironment()
        try await supervisor.start(python: python, script: scriptDirectory.appendingPathComponent("desktop_service.py"), workspace: workspace)
        guard let url = supervisor.baseURL else { throw BreezeError.message("本地服务未就绪") }
        return url
    }
    func startService() {
        begin("检查并启动本地服务") { _ = try await self.ensureService() }
    }
    func retryService() {
        guard !busy else { return }
        supervisor.stop(); startService()
    }
    func cancel() {
        pendingModel = nil; taskID = UUID(); task?.cancel(); task = nil
        routing.stop(); playback.stop(); supervisor.stop(); busy = false; activity = ""
        notice = "任务已取消，自有推理进程已结束；下次生成会重新启动"
    }
    func chooseWorkspace() {
        guard !busy, !downloads.running else { error = "请先完成或取消当前任务和下载"; return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "选择包含 .venv 和 models 的现有 Breeze 工作区"
        if panel.runModal() == .OK, let url = panel.url {
            supervisor.stop(); data.settings.workspace = url.path
            let known = url.appendingPathComponent("models/Breeze-TTS-2-mlx-8bit")
            if ModelManager.inspect(known).compatible { data.settings.modelPath = known.path }
            refreshModels(); startService()
        }
    }
    func chooseReference() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.wav, .aiff, .mpeg4Audio, .mp3]
        panel.message = "选择本人或已获授权的参考录音（1～30 秒）"
        guard panel.runModal() == .OK, let url = panel.url, let store else { return }
        let alert = NSAlert(); alert.messageText = "确认声音使用授权"
        alert.informativeText = "我确认该声音属于本人，或已获得声音本人的明确授权。文字稿应与录音准确对应。"
        alert.addButton(withTitle: "已获授权，导入"); alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { draft.referenceFile = try AudioProcessor.importReference(url, directory: store.references); draft.authorized = true; notice = "已验证音频并保存管理副本；请核对文字稿" }
        catch { self.error = error.localizedDescription }
    }
    func previewReference() {
        do { if let file = draft.referenceFile, let store { try playback.play(store.referenceURL(file)) } }
        catch { self.error = error.localizedDescription }
    }
    func savePreset() {
        do {
            try draft.validate()
            if let i = data.presets.firstIndex(where: { $0.id == draft.id }) { data.presets[i] = draft }
            else { data.presets.append(draft) }
            selectedPreset = draft.id; notice = "声音预设已保存"
            cleanReferences()
        } catch { self.error = error.localizedDescription }
    }
    func editPreset(_ preset: VoicePreset) { draft = preset; selectedPreset = preset.id; page = "声音预设" }
    func deletePreset(_ preset: VoicePreset) {
        do {
            guard let store else { return }
            var next = data; try store.deletePreset(preset.id, from: &next); data = next
            if selectedPreset == preset.id { selectedPreset = nil }
            if draft.id == preset.id { draft = VoicePreset() }
        } catch { self.error = error.localizedDescription }
    }
    func cleanReferences(includeDraft: Bool = true) {
        guard let store, loaded else { return }
        var keep = Set(data.presets.compactMap(\.referenceFile)); if includeDraft, let file = draft.referenceFile { keep.insert(file) }
        for file in (try? FileManager.default.contentsOfDirectory(at: store.references, includingPropertiesForKeys: nil)) ?? [] where !keep.contains(file.lastPathComponent) {
            if file.pathExtension == "wav", UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil { try? FileManager.default.removeItem(at: file) }
        }
    }
    private func generate(_ text: String, preset: VoicePreset) async throws -> URL {
        try Task.checkCancellation()
        guard let store, let directory = sessionDirectory else { throw BreezeError.message("音频存储不可用") }
        let base = try await ensureService()
        let bytes = try await inference.synthesize(base: base, model: data.settings.modelPath, text: text, preset: preset, references: store.references)
        try Task.checkCancellation()
        let file = directory.appendingPathComponent(UUID().uuidString + ".wav")
        try bytes.write(to: file, options: .atomic)
        _ = try AudioProcessor.read(file)
        return file
    }
    private func optimized(_ original: URL) async throws -> GeneratedAudio {
        var result = GeneratedAudio(original: original)
        guard data.settings.shortenPauses else { return result }
        let target = data.settings.targetPause
        let output = original.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "-optimized.wav")
        let summary = try await Task.detached(priority: .userInitiated) {
            let processed = try AudioProcessor.shorten(AudioProcessor.read(original), target: target)
            try AudioProcessor.write(processed.audio, to: output)
            return processed.compressedCount == 0 ? "无需优化：没有超过 0.80 秒的内部长静音" : String(format: "已缩短 %d 处长停顿，减少 %.2f 秒", processed.compressedCount, processed.removedSeconds)
        }.value
        try Task.checkCancellation()
        result.optimized = output; result.summary = summary
        return result
    }
    func synthesize(useDraft: Bool = false) {
        if let textIssue { error = textIssue; return }
        let input = text, preset = useDraft ? draft : voice
        begin("加载模型并生成语音") {
            let original = try await self.generate(input, preset: preset)
            self.result = GeneratedAudio(original: original)
            do { self.result = try await self.optimized(original) }
            catch is CancellationError { throw CancellationError() }
            catch { self.error = "原始语音已生成，停顿优化失败，可重试：\(error.localizedDescription)" }
            if self.data.settings.autoPlay, let result = self.result { try self.playback.play(result.optimized ?? result.original) }
        }
    }
    func reprocess(_ audio: GeneratedAudio, messageID: UUID? = nil) {
        begin("重新处理长停顿") {
            let updated = try await self.optimized(audio.original)
            if let id = messageID { self.results[id] = updated } else { self.result = updated }
        }
    }
    func play(_ url: URL) { do { try playback.play(url) } catch { self.error = error.localizedDescription } }
    func export(_ url: URL) {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.wav]; panel.nameFieldStringValue = url.lastPathComponent.contains("optimized") ? "breeze-优化.wav" : "breeze-原始.wav"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do { try Data(contentsOf: url).write(to: destination, options: .atomic); notice = "音频已保存" }
        catch { self.error = error.localizedDescription }
    }
    func newConversation() { let conversation = Conversation(); data.conversations.insert(conversation, at: 0); selectedConversation = conversation.id }
    func clearConversation() { if let i = data.conversations.firstIndex(where: { $0.id == selectedConversation }) { data.conversations[i].messages = [] } }
    func deleteConversation(_ id: UUID) { data.conversations.removeAll { $0.id == id }; if selectedConversation == id { selectedConversation = data.conversations.first?.id } }
    func sendChat() {
        let input = chatInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !busy else { return }
        if selectedConversation == nil { newConversation() }
        guard let id = selectedConversation, let provider else { error = "请先配置在线服务商"; return }
        let preset = voice
        begin("在线 LLM 正在回答") {
            let key = try self.credentials.read(provider.id) ?? ""
            try provider.validateConsent()
            guard !key.isEmpty else { throw BreezeError.message("请先在设置中填写 API Key") }
            guard let index = self.data.conversations.firstIndex(where: { $0.id == id }) else { return }
            if self.data.conversations[index].messages.isEmpty { self.data.conversations[index].title = String(input.prefix(24)) }
            // A retry of a failed last user turn replaces that turn instead of duplicating it.
            if self.data.conversations[index].messages.last?.role == "user" { self.data.conversations[index].messages.removeLast() }
            self.data.conversations[index].messages.append(Message(role: "user", content: input)); self.chatInput = ""
            let answer: String
            do { answer = try await self.llm.reply(provider: provider, key: key, messages: self.data.conversations[index].messages, system: self.data.settings.systemPrompt) }
            catch { self.chatInput = input; throw error }
            try Task.checkCancellation()
            let message = Message(role: "assistant", content: answer)
            guard let updated = self.data.conversations.firstIndex(where: { $0.id == id }) else { return }
            self.data.conversations[updated].messages.append(message)
            if self.data.settings.autoSpeech {
                do { try await self.readMessage(message, preset: preset) }
                catch is CancellationError { throw CancellationError() }
                catch { self.error = "文字回复已保存，语音失败；可点“重新生成语音”：\(error.localizedDescription)" }
            }
        }
    }
    func speak(_ message: Message) { let preset = voice; begin("生成回答语音") { try await self.readMessage(message, preset: preset) } }
    private func readMessage(_ message: Message, preset: VoicePreset) async throws {
        playback.stop(); activity = "分段生成回答语音"
        var originals: [PCM] = [], optimizedParts: [PCM] = [], summary: [String] = []
        var optimizationSucceeded = true
        for part in TextSegments.split(message.content) {
            let original = try await generate(part, preset: preset)
            let raw = try AudioProcessor.read(original); originals.append(raw)
            var generated = GeneratedAudio(original: original)
            do { generated = try await optimized(original) }
            catch is CancellationError { throw CancellationError() }
            catch { optimizationSucceeded = false; self.error = "停顿优化失败，本段使用原始音频；可重试处理" }
            optimizedParts.append(try AudioProcessor.read(generated.optimized ?? original)); summary.append(generated.summary)
            if data.settings.autoPlay { try playback.enqueue(generated.optimized ?? original) }
        }
        try Task.checkCancellation()
        guard let dir = sessionDirectory else { return }
        let combined = dir.appendingPathComponent(UUID().uuidString + ".wav")
        try AudioProcessor.write(AudioProcessor.concatenate(originals), to: combined)
        var audio = GeneratedAudio(original: combined)
        results[message.id] = audio
        if data.settings.shortenPauses && optimizationSucceeded {
            let processed = dir.appendingPathComponent(UUID().uuidString + "-optimized.wav")
            try AudioProcessor.write(AudioProcessor.concatenate(optimizedParts), to: processed)
            audio.optimized = processed; audio.summary = summary.joined(separator: "；")
        }
        results[message.id] = audio
    }
    func saveProvider(_ provider: Provider, key: String) {
        do {
            _ = try provider.endpoint()
            if !key.isEmpty { try credentials.write(key, id: provider.id) }
            if let index = data.settings.providers.firstIndex(where: { $0.id == provider.id }) { data.settings.providers[index] = provider }
            else { data.settings.providers.append(provider) }
            data.settings.selectedProvider = provider.id; notice = "服务配置已保存；密钥保存在钥匙串"
        } catch { self.error = error.localizedDescription }
    }
    func deleteProvider(_ provider: Provider) {
        do {
            try credentials.delete(provider.id)
            data.settings.providers.removeAll { $0.id == provider.id }
            if data.settings.selectedProvider == provider.id { data.settings.selectedProvider = data.settings.providers.first?.id }
        } catch { self.error = error.localizedDescription }
    }
    func testProvider(_ provider: Provider, key: String) {
        begin("测试在线服务连接") {
            let secret = try key.isEmpty ? (self.credentials.read(provider.id) ?? "") : key
            _ = try await self.llm.reply(provider: provider, key: secret, messages: [Message(role: "user", content: "请回复：连接成功")], system: "简短回答。")
            self.notice = "在线服务连接测试成功"
        }
    }
    func importLegacy() {
        do {
            let imported = try LegacyConfiguration.read(workspace.appendingPathComponent("voice-webui/.env"))
            saveProvider(imported.provider, key: imported.key)
            notice = "已导入旧配置；自定义 API 仍须确认目标后才能发送"
        } catch { self.error = "导入失败：\(error.localizedDescription)" }
    }
    func refreshModels() { models = ModelManager.scan(workspace: workspace, extra: data.settings.customModelDirectories) }
    func addModelDirectory() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.message = "选择包含 config.json 的模型文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            if !data.settings.customModelDirectories.contains(url.path) { data.settings.customModelDirectories.append(url.path) }
            refreshModels()
        }
    }
    func switchModel(_ path: String) {
        if busy { pendingModel = path; notice = "当前任务完成后将切换模型"; return }
        let previous = data.settings.modelPath
        begin("切换模型并真实生成短句验证") {
            let info = ModelManager.inspect(URL(fileURLWithPath: path))
            guard info.compatible else { throw BreezeError.message(info.status) }
            self.routing.stop(); self.playback.stop(); self.supervisor.stop()
            let preset = VoicePreset()
            guard let store = self.store else { return }
            do {
                let base = try await self.ensureService()
                let bytes = try await self.inference.synthesize(base: base, model: path, text: "你好，模型切换测试成功。", preset: preset, references: store.references)
                try Task.checkCancellation()
                guard let dir = self.sessionDirectory else { return }
                let file = dir.appendingPathComponent(UUID().uuidString + ".wav"); try bytes.write(to: file)
                _ = try AudioProcessor.read(file)
                self.data.settings.modelPath = path; self.result = GeneratedAudio(original: file)
                self.notice = "模型切换成功，已通过真实短句生成；工作台可试听验收音频"
            } catch is CancellationError { throw CancellationError() }
            catch {
                let initial = error.localizedDescription
                self.supervisor.stop()
                do {
                    let base = try await self.ensureService()
                    let bytes = try await self.inference.synthesize(base: base, model: previous, text: "你好，已恢复之前的模型。", preset: preset, references: store.references)
                    try Task.checkCancellation()
                    guard let dir = self.sessionDirectory else { return }
                    let file = dir.appendingPathComponent(UUID().uuidString + ".wav"); try bytes.write(to: file)
                    _ = try AudioProcessor.read(file)
                    self.result = GeneratedAudio(original: file)
                    self.error = "新模型失败：\(initial)。已恢复并验证原模型。"
                } catch is CancellationError { throw CancellationError() }
                catch { self.error = "新模型失败：\(initial)。原模型恢复也失败：\(error.localizedDescription)，请重试服务。" }
            }
            self.refreshModels()
        }
    }
    func cancelAndSwitch(_ path: String) { cancel(); switchModel(path) }
    private func downloadTarget(_ repo: String) -> URL {
        workspace.appendingPathComponent("models")
            .appendingPathComponent((repo as NSString).lastPathComponent).standardizedFileURL
    }
    func hasLocalModel(_ repo: String) -> Bool {
        let path = downloadTarget(repo).path
        return models.contains { $0.path == path && $0.compatible }
    }
    func download(_ repo: String) {
        do {
            try checkEnvironment()
            let target = downloadTarget(repo)
            try downloads.start(python: python, script: scriptDirectory.appendingPathComponent("download_model.py"), repo: repo, destination: target) { [weak self] in self?.refreshModels() }
        } catch { self.error = error.localizedDescription }
    }
    func shutdown() {
        task?.cancel(); downloads.cancel(); routing.stop(); playback.stop(); supervisor.stop(); cleanReferences(includeDraft: false); persist()
        if let sessionDirectory { try? FileManager.default.removeItem(at: sessionDirectory) }
    }
}
