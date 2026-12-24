import Foundation
import Testing
@testable import BreezeCore
@testable import BreezeDesktop

@MainActor
struct AudioRoutingTests {
    private let blackHole = OutputDevice(id: "blackhole", name: "BlackHole 2ch")
    private let url = URL(fileURLWithPath: "/dev/null")

    @Test func oldSettingsAndDeviceSelection() throws {
        let encoded = try JSONEncoder().encode(Settings())
        let old = try JSONDecoder().decode(Settings.self, from: encoded)
        #expect(old.routedOutputDelay == nil)
        #expect(old.routedOutputUID == nil)
        let routing = AudioRouting { [blackHole] }
        routing.refresh()
        #expect(routing.selectedUID(saved: nil) == blackHole.id)
        #expect(routing.selectedUID(saved: "unplugged") == "unplugged")
    }

    @Test func replacementCancellationAndDeviceLoss() async throws {
        var devices = [blackHole]
        let routing = AudioRouting { devices }
        routing.start(url: url, uid: blackHole.id, delay: 3) {
            Issue.record("替换后的倒计时不得启动播放")
        }
        #expect(routing.phase == .countdown(3))
        routing.start(url: url, uid: blackHole.id, delay: 5) {
            Issue.record("取消后的倒计时不得启动播放")
        }
        #expect(routing.phase == .countdown(5))
        routing.stop()
        #expect(routing.phase == .idle)
        routing.start(url: url, uid: blackHole.id, delay: 3) {
            Issue.record("断开后的设备不得启动播放")
        }
        devices = []
        routing.refresh()
        #expect(routing.phase == .idle)
        #expect(routing.error != nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(routing.activeDevice == nil)
    }

    @Test func immediateFailureRestoresIdle() {
        let routing = AudioRouting { [blackHole] }
        var stoppedPreview = false
        routing.start(url: url, uid: blackHole.id, delay: 0) { stoppedPreview = true }
        #expect(stoppedPreview)
        #expect(routing.phase == .idle)
        #expect(routing.error != nil)
        #expect(routing.activeDevice == nil)
    }
}
