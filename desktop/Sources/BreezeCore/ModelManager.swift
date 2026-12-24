import Foundation
import Combine
import Darwin
public struct LocalModel: Identifiable, Equatable {
    public var id: String { path }
    public let path: String
    public let bytes: Int64
    public let status: String
    public let compatible: Bool
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
}
public enum ModelManager {
    public static let presets = [("4-bit", "mlx-community/Breeze-TTS-2-mlx-4bit"), ("8-bit", "mlx-community/Breeze-TTS-2-mlx-8bit"), ("BF16", "mlx-community/Breeze-TTS-2-mlx")]
    public static func inspect(_ url: URL) -> LocalModel {
        let fm = FileManager.default
        var bytes: Int64 = 0
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let file as URL in enumerator {
                if let v = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true { bytes += Int64(v.fileSize ?? 0) }
            }
        }
        func model(_ status: String, _ ok: Bool = false) -> LocalModel { LocalModel(path: url.standardizedFileURL.path, bytes: bytes, status: status, compatible: ok) }
        if fm.fileExists(atPath: url.appendingPathComponent(".breeze-downloading").path) { return model("下载未完成") }
        guard let data = try? Data(contentsOf: url.appendingPathComponent("config.json")), let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return model("缺少有效 config.json") }
        guard config["model_type"] as? String == "breeze_tts" else { return model("当前 MLX-Audio 0.6.3 未验证此架构") }
        for name in ["tokenizer.json", "tokenizer_config.json", "audio_tokenizer/config.json"] {
            if !fm.fileExists(atPath: url.appendingPathComponent(name).path) { return model("缺少 \(name)") }
        }
        let indexURL = url.appendingPathComponent("model.safetensors.index.json")
        if fm.fileExists(atPath: indexURL.path) {
            guard let idxData = try? Data(contentsOf: indexURL), let idx = try? JSONSerialization.jsonObject(with: idxData) as? [String: Any], let map = idx["weight_map"] as? [String: String], !map.isEmpty else { return model("权重索引无效") }
            for file in Set(map.values) where !fm.fileExists(atPath: url.appendingPathComponent(file).path) { return model("缺少权重分片 \(file)") }
        } else if !fm.fileExists(atPath: url.appendingPathComponent("model.safetensors").path) { return model("缺少权重") }
        let codec = (try? fm.contentsOfDirectory(atPath: url.appendingPathComponent("audio_tokenizer").path)) ?? []
        guard codec.contains(where: { $0.hasSuffix(".safetensors") }) else { return model("缺少 audio_tokenizer 权重") }
        return model("结构检查通过 · 切换时真实验证", true)
    }
    public static func scan(workspace: URL, extra: [String]) -> [LocalModel] {
        let base = workspace.appendingPathComponent("models")
        let children = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        var paths = Set<String>()
        return (children + extra.map { URL(fileURLWithPath: $0) }).filter { paths.insert($0.standardizedFileURL.path).inserted }.map(inspect).sorted { $0.name < $1.name }
    }
}
public struct DownloadEvent: Decodable { public let status: String; public let progress: Double?; public let message: String? }
@MainActor
public final class DownloadManager: ObservableObject {
    @Published public private(set) var running = false
    @Published public private(set) var progress: Double = 0
    @Published public private(set) var status = "未下载"
    private var process: Process?
    private var buffer = Data()
    private var pipe: Pipe?
    private var generation = UUID()
    public init() {}
    public func start(python: URL, script: URL, repo: String, destination: URL, completion: @escaping () -> Void) throws {
        guard !running else { throw BreezeError.message("已有下载任务，请先完成或取消") }
        guard !ModelManager.inspect(destination).compatible else { status = "已有完整模型，无需下载"; completion(); return }
        let epoch = UUID(); generation = epoch
        let child = Process(), pipe = Pipe()
        child.executableURL = python; child.arguments = [script.path, "--repo", repo, "--destination", destination.path]
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        self.pipe = pipe; self.process = child; buffer = Data(); progress = 0; status = "连接下载源"; running = true
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if !data.isEmpty { Task { @MainActor in if self?.generation == epoch { self?.consume(data) } } }
        }
        child.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                guard let self, self.process === proc else { return }
                pipe.fileHandleForReading.readabilityHandler = nil
                self.consume(pipe.fileHandleForReading.readDataToEndOfFile())
                self.running = false
                if proc.terminationStatus == 0 { self.status = "下载完成"; self.progress = 1 }
                else if self.status != "已取消，可重试" { self.status = "下载失败，可重试；检查网络和磁盘空间" }
                self.process = nil; self.pipe = nil; completion()
            }
        }
        do { try child.run() } catch { running = false; process = nil; pipe.fileHandleForReading.readabilityHandler = nil; throw error }
    }
    private func consume(_ bytes: Data) {
        buffer.append(bytes)
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer[..<end]; buffer.removeSubrange(...end)
            if let event = try? JSONDecoder().decode(DownloadEvent.self, from: line) {
                status = event.message ?? event.status
                if let p = event.progress { progress = min(1, max(0, p)) }
            }
        }
    }
    public func cancel() {
        guard let child = process else { return }
        generation = UUID()
        status = "已取消，可重试"
        child.terminate()
        let deadline = Date().addingTimeInterval(2)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if child.isRunning { Darwin.kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
        pipe?.fileHandleForReading.readabilityHandler = nil
        process = nil; pipe = nil; running = false
    }
}
