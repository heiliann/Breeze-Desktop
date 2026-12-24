import Combine
import CoreAudio
import Foundation

struct OutputDevice: Equatable, Identifiable {
    let id: String
    let name: String

    static func available() -> [OutputDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return [] }
        return ids.compactMap { id in
            var output = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                     mScope: kAudioDevicePropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &output, 0, nil, &bytes) == noErr,
                  bytes >= MemoryLayout<AudioBufferList>.size else { return nil }
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { buffer.deallocate() }
            var alive: UInt32 = 0
            var aliveSize = UInt32(MemoryLayout<UInt32>.size)
            var aliveAddress = address
            aliveAddress.mSelector = kAudioDevicePropertyDeviceIsAlive
            guard AudioObjectGetPropertyData(id, &aliveAddress, 0, nil, &aliveSize, &alive) == noErr,
                  alive != 0,
                  AudioObjectGetPropertyData(id, &output, 0, nil, &bytes, buffer) == noErr,
                  UnsafeMutableAudioBufferListPointer(buffer.assumingMemoryBound(to: AudioBufferList.self))
                    .contains(where: { $0.mNumberChannels > 0 }),
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return OutputDevice(id: uid, name: name)
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}

@MainActor
final class AudioRouting: ObservableObject {
    enum Phase: Equatable {
        case idle, countdown(Int), playing
    }

    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var activeDevice: OutputDevice?
    @Published private(set) var error: String?

    private let player = Playback()
    private let discover: () -> [OutputDevice]
    private var monitor: Task<Void, Never>?
    private var countdown: Task<Void, Never>?
    private var job: UUID?
    var isPlaying: Bool { phase == .playing }

    init(discover: @escaping () -> [OutputDevice] = OutputDevice.available) {
        self.discover = discover
    }

    deinit {
        monitor?.cancel()
        countdown?.cancel()
    }

    func observeDevices() {
        refresh()
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                self?.refresh()
            }
        }
    }

    func refresh() {
        let current = discover()
        if devices != current { devices = current }
        if let activeDevice, !current.contains(where: { $0.id == activeDevice.id }) {
            stop(error: "输出设备已断开，请重新连接后再试")
        }
    }

    func selectedUID(saved: String?) -> String? {
        saved ?? devices.first { $0.name.caseInsensitiveCompare("BlackHole 2ch") == .orderedSame }?.id
    }

    func start(url: URL, uid: String, delay: Int, beforePlayback: @escaping () -> Void) {
        stop()
        observeDevices()
        guard let device = devices.first(where: { $0.id == uid }) else {
            stop(error: "输出设备不可用")
            return
        }
        let delay = [0, 3, 5].contains(delay) ? delay : 3
        let token = UUID()
        job = token
        activeDevice = device
        if delay == 0 {
            play(url, uid: uid, token: token, beforePlayback: beforePlayback)
            return
        }
        phase = .countdown(delay)
        let clock = ContinuousClock()
        let start = clock.now
        countdown = Task { [weak self] in
            for elapsed in 1...delay {
                do { try await clock.sleep(until: start.advanced(by: .seconds(elapsed))) } catch { return }
                guard !Task.isCancelled, self?.job == token else { return }
                if elapsed < delay { self?.phase = .countdown(delay - elapsed) }
            }
            self?.play(url, uid: uid, token: token, beforePlayback: beforePlayback)
        }
    }

    private func play(_ url: URL, uid: String, token: UUID, beforePlayback: () -> Void) {
        refresh()
        guard job == token else { return }
        beforePlayback()
        player.onFinish = { [weak self] failure in
            guard self?.job == token else { return }
            self?.stop(error: failure)
        }
        do {
            try player.play(url, deviceUID: uid)
            phase = .playing
        } catch {
            stop(error: error.localizedDescription)
        }
    }

    func stop(error: String? = nil) {
        job = nil
        countdown?.cancel()
        countdown = nil
        player.onFinish = nil
        player.stop()
        phase = .idle
        activeDevice = nil
        self.error = error
    }
}
