import AVFoundation
import Combine
import Foundation

@MainActor
final class Playback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playing = false
    @Published var failure: String?
    private var player: AVAudioPlayer?
    var currentURL: URL? { playing ? player?.url : nil }
    var progress: Double {
        guard let player, player.duration > 0 else { return 0 }
        return min(1, max(0, player.currentTime / player.duration))
    }
    private var queue: [URL] = []
    var isBlocked: () -> Bool = { false }
    var onFinish: ((String?) -> Void)?
    private var deviceUID: String?
    func play(_ url: URL, deviceUID: String? = nil) throws {
        guard !isBlocked() else { return }
        stop()
        failure = nil
        self.deviceUID = deviceUID
        queue = [url]
        do { try next() } catch { stop(); throw error }
    }
    func enqueue(_ url: URL) throws { guard !isBlocked() else { return }; queue.append(url); if !playing { try next() } }
    private func next() throws {
        guard !queue.isEmpty else { stop(); onFinish?(nil); return }
        let url = queue.removeFirst()
        player = try AVAudioPlayer(contentsOf: url); player?.delegate = self
        if let deviceUID {
            player?.currentDevice = deviceUID
            guard player?.currentDevice == deviceUID else {
                throw NSError(domain: "Playback", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法连接所选音频设备"])
            }
        }
        guard player?.play() == true else { throw NSError(domain: "Playback", code: 1, userInfo: [NSLocalizedDescriptionKey: "音频播放失败"] ) }
        playing = true
    }
    func stop() { player?.stop(); player = nil; queue = []; deviceUID = nil; playing = false }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.player === player else { return }
            guard flag else { self.stop(); self.failure = "音频播放未完成，请检查输出设备后重试"; self.onFinish?(self.failure); return }
            do { try self.next() } catch { self.stop(); self.failure = error.localizedDescription; self.onFinish?(self.failure) }
        }
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in guard self.player === player else { return }; self.stop(); self.failure = "音频解码失败，请重新生成或重试播放"; self.onFinish?(self.failure) }
    }
}
