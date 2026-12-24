import AVFoundation
import Foundation

public struct PCM {
    public var channels: [[Float]]
    public let sampleRate: Double
    public var frames: Int { channels.first?.count ?? 0 }
    public var duration: Double { Double(frames) / sampleRate }
    public init(channels: [[Float]], sampleRate: Double) { self.channels = channels; self.sampleRate = sampleRate }
}
public struct PauseResult {
    public let audio: PCM
    public let compressedCount: Int
    public let removedSeconds: Double
}
public enum AudioProcessor {
    public static func read(_ url: URL, reference: Bool = false) throws -> PCM {
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        guard file.length > 0, duration.isFinite, duration <= (reference ? 30 : 3600), !reference || duration >= 1 else {
            throw BreezeError.message(reference ? "参考录音必须为 1～30 秒" : "音频时长无效或超过一小时")
        }
        guard file.length <= 30_000_000, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw BreezeError.message("音频过大，无法解码") }
        try file.read(into: buffer)
        guard let samples = buffer.floatChannelData, buffer.frameLength > 0 else { throw BreezeError.message("无法解码为 PCM 音频") }
        let channels = (0..<Int(buffer.format.channelCount)).map { Array(UnsafeBufferPointer(start: samples[$0], count: Int(buffer.frameLength))) }
        guard channels.allSatisfy({ $0.allSatisfy(\.isFinite) }) else { throw BreezeError.message("音频包含无效采样") }
        return PCM(channels: channels, sampleRate: buffer.format.sampleRate)
    }
    public static func write(_ pcm: PCM, to url: URL) throws {
        guard pcm.frames > 0, pcm.channels.allSatisfy({ $0.count == pcm.frames }),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: pcm.sampleRate, channels: AVAudioChannelCount(pcm.channels.count), interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.frames)), let channels = buffer.floatChannelData else { throw BreezeError.message("无法创建音频缓冲区") }
        buffer.frameLength = AVAudioFrameCount(pcm.frames)
        for i in pcm.channels.indices { pcm.channels[i].withUnsafeBufferPointer { channels[i].update(from: $0.baseAddress!, count: pcm.frames) } }
        let temporary = url.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).wav")
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: pcm.sampleRate, AVNumberOfChannelsKey: pcm.channels.count, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
            let file = try AVAudioFile(forWriting: temporary, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
            if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary) }
            else { try FileManager.default.moveItem(at: temporary, to: url) }
        } catch { try? FileManager.default.removeItem(at: temporary); throw error }
    }
    public static func importReference(_ source: URL, directory: URL) throws -> String {
        guard ["wav", "aif", "aiff", "m4a", "mp3"].contains(source.pathExtension.lowercased()) else { throw BreezeError.message("支持 WAV、AIFF、M4A、MP3 参考音频") }
        let pcm = try read(source, reference: true)
        // Normalize container and downmix only the managed copy; leave the original untouched.
        let mono = (0..<pcm.frames).map { frame in pcm.channels.reduce(Float(0)) { $0 + $1[frame] } / Float(pcm.channels.count) }
        let filename = UUID().uuidString + ".wav"
        try write(PCM(channels: [mono], sampleRate: pcm.sampleRate), to: directory.appendingPathComponent(filename))
        return filename
    }
    public static func shorten(_ pcm: PCM, target: Double) throws -> PauseResult {
        guard (0.20...0.60).contains(target), pcm.sampleRate > 0, pcm.frames > 0,
              pcm.channels.allSatisfy({ $0.count == pcm.frames && $0.allSatisfy(\.isFinite) }) else { throw BreezeError.message("无效停顿参数或音频") }
        let step = max(1, Int(pcm.sampleRate * 0.01))
        var energies: [Float] = []
        for offset in stride(from: 0, to: pcm.frames, by: step) {
            let end = min(pcm.frames, offset + step)
            var maximum: Float = 0
            for channel in pcm.channels {
                let sum = channel[offset..<end].reduce(Float(0)) { $0 + $1 * $1 }
                maximum = max(maximum, sqrt(sum / Float(end - offset)))
            }
            energies.append(maximum)
        }
        // Conservative -56 dB ceiling and hysteresis avoid classifying ordinary breaths as silence.
        let enter = max(Float(0.00001), min(Float(0.0015), (energies.max() ?? 0) * 0.003))
        let leave = enter * 1.6
        var runs: [Range<Int>] = [], start: Int?
        for (i, value) in energies.enumerated() {
            if start == nil && value <= enter { start = i }
            if let s = start, value > leave { runs.append((s * step)..<min(i * step, pcm.frames)); start = nil }
        }
        if let start { runs.append((start * step)..<pcm.frames) }
        let guardFrames = Int(pcm.sampleRate * 0.04)
        let fade = max(1, Int(pcm.sampleRate * 0.005))
        var output = Array(repeating: [Float](), count: pcm.channels.count)
        var cursor = 0, count = 0, removed = 0
        for run in runs {
            guard run.lowerBound > 0, run.upperBound < pcm.frames,
                  Double(run.count) / pcm.sampleRate > 0.80 else { continue }
            let desired = Int(target * pcm.sampleRate)
            let cutCount = run.count - desired
            let cutStart = run.lowerBound + desired / 2
            let cutEnd = cutStart + cutCount
            guard cutStart - run.lowerBound >= guardFrames, run.upperBound - cutEnd >= guardFrames,
                  cutEnd > cutStart, cutStart + fade < run.upperBound else { continue }
            for channel in pcm.channels.indices {
                output[channel].append(contentsOf: pcm.channels[channel][cursor..<cutStart])
                for i in 0..<fade {
                    let mix = Float(i + 1) / Float(fade + 1)
                    output[channel].append(pcm.channels[channel][cutStart + i] * (1 - mix) + pcm.channels[channel][cutEnd + i] * mix)
                }
            }
            cursor = cutEnd + fade; count += 1; removed += cutCount
        }
        for channel in pcm.channels.indices { output[channel].append(contentsOf: pcm.channels[channel][cursor..<pcm.frames]) }
        return PauseResult(audio: PCM(channels: output, sampleRate: pcm.sampleRate), compressedCount: count, removedSeconds: Double(removed) / pcm.sampleRate)
    }
    public static func concatenate(_ parts: [PCM]) throws -> PCM {
        guard let first = parts.first else { throw BreezeError.message("没有可合并的音频") }
        guard parts.allSatisfy({ $0.sampleRate == first.sampleRate && $0.channels.count == first.channels.count }) else { throw BreezeError.message("分段音频格式不一致") }
        var result = Array(repeating: [Float](), count: first.channels.count)
        for part in parts { for i in result.indices { result[i].append(contentsOf: part.channels[i]) } }
        return PCM(channels: result, sampleRate: first.sampleRate)
    }
}
