import Testing
import Foundation
import Darwin
@testable import BreezeCore

@Suite(.serialized)
final class ProcessTests {
    var root: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_PROCESS_TESTS"] == "1"))
    func testReadinessDynamicPortsAndOnlyOwnProcessStops() async throws {
        let first = ProcessSupervisor(logDirectory: root.appendingPathComponent("desktop/test-results/process-a"))
        let second = ProcessSupervisor(logDirectory: root.appendingPathComponent("desktop/test-results/process-b"))
        defer { first.stop(); second.stop() }
        try await first.start(python: root.appendingPathComponent(".venv/bin/python"), script: root.appendingPathComponent("scripts/desktop_service.py"), workspace: root, fake: true)
        let existingPID = try unwrap(first.processID)
        try await second.start(python: root.appendingPathComponent(".venv/bin/python"), script: root.appendingPathComponent("scripts/desktop_service.py"), workspace: root, fake: true)
        expectNotEqual(first.baseURL?.port, second.baseURL?.port)
        let ownPID = try unwrap(second.processID)
        second.stop()
        expectEqual(kill(existingPID, 0), 0)
        expectNotEqual(kill(ownPID, 0), 0)
        expectNil(second.baseURL)
    }
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_PROCESS_TESTS"] == "1"))
    func testStartupFailureAndTimeoutCleanUp() async throws {
        let service = ProcessSupervisor(logDirectory: root.appendingPathComponent("desktop/test-results/process-failure"))
        defer { service.stop() }
        do {
            try await service.start(python: URL(fileURLWithPath: "/usr/bin/false"), script: root.appendingPathComponent("scripts/desktop_service.py"), workspace: root, timeout: 1)
            failTest("Must fail")
        } catch { expectNil(service.processID); expectNil(service.baseURL) }
        do {
            try await service.start(python: root.appendingPathComponent(".venv/bin/python"), script: root.appendingPathComponent("scripts/desktop_service.py"), workspace: root, fake: true, timeout: 0.001)
            failTest("Must time out")
        } catch { expectNil(service.processID); expectNil(service.baseURL) }
        try await service.start(python: root.appendingPathComponent(".venv/bin/python"), script: root.appendingPathComponent("scripts/desktop_service.py"), workspace: root, fake: true)
        expectNotNil(service.baseURL)
    }
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_REAL_INFERENCE"] == "1"))
    func testReal8BitSynthesisAndPauseProcessing() async throws {
        let service = ProcessSupervisor(logDirectory: root.appendingPathComponent("desktop/test-results/real-swift"))
        defer { service.stop() }
        try await service.start(python: root.appendingPathComponent(".venv/bin/python"), script: root.appendingPathComponent("scripts/desktop_service.py"), workspace: root)
        let bytes = try await InferenceService().synthesize(base: unwrap(service.baseURL), model: root.appendingPathComponent("models/Breeze-TTS-2-mlx-8bit").path,
            text: "你好。这是一段自然的语音。今天过得怎么样？", preset: VoicePreset(), references: root)
        let original = root.appendingPathComponent("desktop/test-results/swift-real-original.wav")
        try bytes.write(to: original)
        let before = try AudioProcessor.read(original)
        expectGreater(before.duration, 0)
        let result = try AudioProcessor.shorten(before, target: 0.3)
        try AudioProcessor.write(result.audio, to: root.appendingPathComponent("desktop/test-results/swift-real-optimized.wav"))
        expectLessEqual(result.audio.frames, before.frames)
        expectEqual(try Data(contentsOf: original), bytes)
        print("REAL_INFERENCE duration=\(before.duration) optimized=\(result.audio.duration) compressed=\(result.compressedCount)")
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_KEYCHAIN_TESTS"] == "1"))
    func testKeychainRoundTrip() throws {
        let store = KeychainStore(), id = UUID()
        defer { try? store.delete(id) }
        try store.write("temporary-test-value", id: id)
        expectEqual(try store.read(id), "temporary-test-value")
        try store.write("updated-test-value", id: id)
        expectEqual(try store.read(id), "updated-test-value")
        try store.delete(id); expectNil(try store.read(id))
    }
}

extension ProcessTests {
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_PROCESS_TESTS"] == "1"))
    func testRealHTTPRedirectDoesNotForwardCredentials() async throws {
        let service = ProcessSupervisor(logDirectory: root.appendingPathComponent("desktop/test-results/http-fixture"))
        defer { service.stop() }
        try await service.start(python: root.appendingPathComponent(".venv/bin/python"), script: root.appendingPathComponent("scripts/test_http_server.py"), workspace: root)
        let base = try unwrap(service.baseURL)
        var provider = Provider(); provider.kind = .custom; provider.baseURL = base.appendingPathComponent("v1").absoluteString
        provider.approvedOrigin = try provider.origin()
        do {
            _ = try await LLMClient().reply(provider: provider, key: "local-test-only", messages: [Message(role: "user", content: "test")], system: "test")
            failTest("Redirect must fail")
        } catch { expectTrue(error.localizedDescription.contains("307")) }
        let (bytes, _) = try await HTTP.session().data(from: base.appendingPathComponent("stats"))
        let stats = try JSONSerialization.jsonObject(with: bytes) as? [String: Int]
        expectEqual(stats?["sink_requests"], 0)
    }
}

extension ProcessTests {
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BREEZE_PROCESS_TESTS"] == "1"))
    func testDownloadProgressCancelAndRetry() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("fixture.py"), target = folder.appendingPathComponent("download")
        try """
        import argparse, json, time
        from pathlib import Path
        p=argparse.ArgumentParser(); p.add_argument('--repo'); p.add_argument('--destination'); a=p.parse_args()
        d=Path(a.destination); d.mkdir(exist_ok=True); marker=d/'.breeze-downloading'
        if marker.exists():
            marker.unlink(); print(json.dumps({'status':'complete','progress':1}), flush=True)
        else:
            marker.write_text('partial'); print(json.dumps({'status':'downloading','progress':0.4}), flush=True); time.sleep(30)
        """.write(to: script, atomically: true, encoding: .utf8)
        let manager = DownloadManager()
        defer { manager.cancel() }
        try manager.start(python: root.appendingPathComponent(".venv/bin/python"), script: script, repo: "test", destination: target) {}
        let deadline = Date().addingTimeInterval(5)
        while manager.progress < 0.4 && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        expectEqual(manager.progress, 0.4)
        manager.cancel(); expectFalse(manager.running)
        expectTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent(".breeze-downloading").path))
        try manager.start(python: root.appendingPathComponent(".venv/bin/python"), script: script, repo: "test", destination: target) {}
        while manager.running && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        expectFalse(manager.running); expectEqual(manager.progress, 1)
    }
}
