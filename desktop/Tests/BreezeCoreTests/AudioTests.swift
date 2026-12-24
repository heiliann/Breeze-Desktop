import Testing
import Foundation
@testable import BreezeCore

@Suite(.serialized)
final class AudioTests {
    let rate = 24000.0
    func silence(_ duration: Double) -> [Float] { Array(repeating: 0, count: Int(duration * rate)) }
    func tone(_ duration: Double, amplitude: Float = 0.2) -> [Float] {
        (0..<Int(duration * rate)).map { amplitude * sin(Float($0) * 2 * .pi * 220 / Float(rate)) }
    }
    @Test
    func testOnlyLongInternalPauseIsCompressed() throws {
        let leading = silence(1), a = tone(0.3), short = silence(0.4), b = tone(0.3), long = silence(1.5), c = tone(0.3), trailing = silence(1)
        let samples = leading + a + short + b + long + c + trailing
        let pcm = PCM(channels: [samples], sampleRate: rate)
        let result = try AudioProcessor.shorten(pcm, target: 0.3)
        expectEqual(result.compressedCount, 1)
        expectEqual(result.removedSeconds, 1.2, accuracy: 0.025)
        expectEqual(Array(result.audio.channels[0].prefix(leading.count + a.count + short.count + b.count)), leading + a + short + b)
        expectEqual(Array(result.audio.channels[0].suffix(c.count + trailing.count)), c + trailing)
        expectEqual(pcm.channels[0], samples)
    }
    @Test
    func testTargetRangeAndNoGlobalAcceleration() throws {
        let speech = tone(1), samples = speech + silence(1.2) + speech
        for target in [0.2, 0.3, 0.6] {
            let result = try AudioProcessor.shorten(PCM(channels: [samples], sampleRate: rate), target: target)
            expectEqual(result.audio.duration, 2 + target, accuracy: 0.025)
            expectEqual(Array(result.audio.channels[0].prefix(speech.count)), speech)
            expectEqual(Array(result.audio.channels[0].suffix(speech.count)), speech)
        }
        expectThrows(try AudioProcessor.shorten(PCM(channels: [samples], sampleRate: rate), target: 0.1))
    }
    @Test
    func testBreathAndOtherChannelPreserved() throws {
        let a = tone(0.3), breath = tone(1.2, amplitude: 0.008)
        let pcm = PCM(channels: [a + breath + a], sampleRate: rate)
        expectEqual(try AudioProcessor.shorten(pcm, target: 0.3).compressedCount, 0)
        let stereo = PCM(channels: [a + silence(1.2) + a, a + breath + a], sampleRate: rate)
        expectEqual(try AudioProcessor.shorten(stereo, target: 0.3).compressedCount, 0)
    }
    @Test
    func testSilenceOnlyUnchanged() throws {
        let samples = silence(2)
        let result = try AudioProcessor.shorten(PCM(channels: [samples], sampleRate: rate), target: 0.3)
        expectEqual(result.compressedCount, 0); expectEqual(result.audio.channels[0], samples)
    }
    @Test
    func testManagedImportAndOriginalNotChanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original.wav"), managed = root.appendingPathComponent("managed")
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        try AudioProcessor.write(PCM(channels: [tone(1.5)], sampleRate: rate), to: original)
        let before = try Data(contentsOf: original)
        let filename = try AudioProcessor.importReference(original, directory: managed)
        expectEqual(try Data(contentsOf: original), before)
        expectEqual(try AudioProcessor.read(managed.appendingPathComponent(filename), reference: true).duration, 1.5, accuracy: 0.001)
        let short = root.appendingPathComponent("short.wav")
        try AudioProcessor.write(PCM(channels: [tone(0.5)], sampleRate: rate), to: short)
        expectThrows(try AudioProcessor.importReference(short, directory: managed))
        let corrupt = root.appendingPathComponent("corrupt.wav"); try Data("invalid".utf8).write(to: corrupt)
        expectThrows(try AudioProcessor.importReference(corrupt, directory: managed))
    }
    @Test
    func testJoinDoesNotLoseFrames() throws {
        let a = PCM(channels: [tone(0.2)], sampleRate: rate), b = PCM(channels: [tone(0.3)], sampleRate: rate)
        expectEqual(try AudioProcessor.concatenate([a,b]).frames, a.frames + b.frames)
    }
}
