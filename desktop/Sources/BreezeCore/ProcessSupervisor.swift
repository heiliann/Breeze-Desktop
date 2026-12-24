import Foundation
import Combine
import Darwin

@MainActor
public final class ProcessSupervisor: ObservableObject {
    @Published public private(set) var state = "未启动"
    @Published public private(set) var baseURL: URL?
    public private(set) var processID: Int32?
    private var process: Process?
    private var logHandle: FileHandle?
    private var runDirectory: URL?
    private var generation = UUID()
    private let logDirectory: URL?
    public init(logDirectory: URL? = nil) { self.logDirectory = logDirectory }
    public func start(python: URL, script: URL, workspace: URL, fake: Bool = false, timeout: Double = 60) async throws {
        stop()
        let epoch = UUID(); generation = epoch
        state = "启动服务中"
        let run = FileManager.default.temporaryDirectory.appendingPathComponent("breeze-\(epoch.uuidString)")
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        runDirectory = run
        let ready = run.appendingPathComponent("ready.json"), token = UUID().uuidString
        let logs = logDirectory ?? FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Breeze Desktop")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let log = logs.appendingPathComponent("service.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        logHandle = try FileHandle(forWritingTo: log)
        let child = Process(); child.executableURL = python; child.currentDirectoryURL = workspace
        child.arguments = [script.path, "--ready", ready.path, "--token", token] + (fake ? ["--fake"] : [])
        var environment = ProcessInfo.processInfo.environment
        // Desktop inference never needs cloud credentials or automatic remote fallback.
        for key in environment.keys where key.contains("API_KEY") || key.contains("TOKEN") { environment.removeValue(forKey: key) }
        environment["HF_HUB_OFFLINE"] = "1"; environment["TRANSFORMERS_OFFLINE"] = "1"
        environment["PYTHONUNBUFFERED"] = "1"
        child.environment = environment
        child.standardOutput = logHandle; child.standardError = logHandle
        process = child
        child.terminationHandler = { [weak self] terminated in
            Task { @MainActor in
                guard let self, self.process === terminated, self.baseURL != nil else { return }
                self.baseURL = nil; self.processID = nil; self.state = "服务意外退出，请重试"
            }
        }
        do {
            try child.run(); processID = child.processIdentifier
            let session = HTTP.session(); defer { session.invalidateAndCancel() }
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                try Task.checkCancellation()
                guard generation == epoch else { throw CancellationError() }
                guard child.isRunning else {
                    let detail = (try? Data(contentsOf: ready)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["error"] as? String
                    throw BreezeError.message(detail ?? "语音服务启动失败；请检查 Python、Metal 支持及服务日志后重试")
                }
                if let data = try? Data(contentsOf: ready),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Int], let port = json["port"],
                   let base = URL(string: "http://127.0.0.1:\(port)") {
                    var request = URLRequest(url: base.appendingPathComponent("desktop/health")); request.timeoutInterval = 1
                    if let (bytes, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
                       let health = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any], health["instance"] as? String == token {
                        guard generation == epoch else { throw CancellationError() }
                        baseURL = base; state = "服务就绪 · 模型按需加载"; return
                    }
                }
                try await Task.sleep(for: .milliseconds(150))
            }
            throw BreezeError.message("服务在 \(Int(timeout)) 秒内未就绪，请查看日志并重试")
        } catch {
            if generation == epoch { stop(); state = "启动失败" }
            throw error
        }
    }
    public func stop() {
        generation = UUID(); baseURL = nil
        if let child = process, child.isRunning {
            child.terminate()
            let deadline = Date().addingTimeInterval(2)
            while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            child.waitUntilExit()
        }
        process = nil; processID = nil
        try? logHandle?.close(); logHandle = nil
        if let runDirectory { try? FileManager.default.removeItem(at: runDirectory) }
        runDirectory = nil; state = "已停止"
    }
}
