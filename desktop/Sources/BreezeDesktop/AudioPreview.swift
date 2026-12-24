import Accelerate
import AVFoundation
import BreezeCore
import SwiftUI

struct EmptyAudioPreview: View {
    var body: some View {
        VStack(spacing: 10) {
            Canvas { context, size in
                let ink = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [Studio.accent.opacity(0), Studio.accent, .teal, .blue, .indigo, .indigo.opacity(0)]),
                    startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
                for index in 0...26 {
                    let phase = CGFloat(index) / 26 * .pi
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height / 2))
                    for step in 1...160 {
                        let x = CGFloat(step) / 160
                        let angle = x * .pi
                        let wave = 0.32 * sin(angle * 4.5 - phase) + 0.13 * sin(angle * 7 + phase)
                        let y = 0.5 + sin(angle) * wave
                        path.addLine(to: CGPoint(x: x * size.width, y: y * size.height))
                    }
                    context.stroke(path, with: ink, lineWidth: 0.9)
                }
            }
            .opacity(0.65).accessibilityHidden(true)
            Text("生成后可在这里试听、对比和导出 WAV")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct AudioPreview: Sendable {
    let peaks: [Float]
    let duration: TimeInterval

    static func load(_ url: URL, bars: Int = 96) async throws -> AudioPreview {
        let file = try AVAudioFile(forReading: url)
        let frames = Int(file.length)
        let count = min(frames, bars)
        let format = file.processingFormat
        guard count > 0, format.sampleRate > 0,
              let capacity = AVAudioFrameCount(exactly: (frames + count - 1) / count),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
        else { throw BreezeError.message("无法读取音频波形") }

        // Reuse one buffer per bar, including any partial interval at the end.
        var peaks = [Float]()
        for index in 0..<count {
            try Task.checkCancellation()
            let length = (index + 1) * frames / count - index * frames / count
            try file.read(into: buffer, frameCount: AVAudioFrameCount(length))
            guard let channels = buffer.floatChannelData, buffer.frameLength == length else {
                throw BreezeError.message("音频波形不完整")
            }
            var peak: Float = 0
            for channel in 0..<Int(format.channelCount) {
                var magnitude: Float = 0
                vDSP_maxmgv(channels[channel], 1, &magnitude, vDSP_Length(length))
                peak = max(peak, magnitude)
            }
            peaks.append(peak)
        }
        return AudioPreview(peaks: peaks, duration: Double(frames) / format.sampleRate)
    }
}

@MainActor
private final class PreviewLoader: ObservableObject {
    @Published var result: Result<AudioPreview, Error>?

    func load(_ url: URL) async {
        result = nil
        do {
            let preview = try await AudioPreview.load(url)
            try Task.checkCancellation()
            result = .success(preview)
        } catch {
            if !Task.isCancelled { result = .failure(error) }
        }
    }
}

struct AudioPreviewRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var playback: Playback
    let title: String
    let url: URL
    @StateObject private var loader = PreviewLoader()
    private var playing: Bool { playback.currentURL == url }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                if playing { playback.stop() } else { model.play(url) }
            } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill")
                    .frame(width: 34, height: 34)
                    .foregroundStyle(Studio.accent)
                    .background(Studio.accent.opacity(0.14), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((playing ? "停止播放" : "试听") + title)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                if case let .success(preview) = loader.result {
                    Text(String(format: "%.1f 秒", preview.duration))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.fixedSize()
            if case let .success(preview) = loader.result {
                TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !playing)) { _ in
                    waveform(preview.peaks, progress: playing ? playback.progress : 0)
                }
                .frame(height: 38).accessibilityHidden(true)
            } else {
                Text(loader.result == nil ? "读取波形…" : "波形不可用")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            Button("导出 WAV", systemImage: "square.and.arrow.up") { model.export(url) }
                .accessibilityLabel("导出\(title) WAV").fixedSize()
        }
        .task(id: url) { await loader.load(url) }
    }

    private func waveform(_ peaks: [Float], progress: Double) -> some View {
        Canvas { context, size in
            let stride = size.width / CGFloat(peaks.count)
            let scale = size.height / CGFloat(max(0.001, peaks.max() ?? 0))
            for (index, peak) in peaks.enumerated() {
                let height = max(2, CGFloat(peak) * scale)
                let x = (CGFloat(index) + 0.5) * stride
                let rect = CGRect(x: x - stride * 0.33, y: (size.height - height) / 2,
                                  width: stride * 0.66, height: height)
                let played = x <= size.width * progress
                context.fill(Path(roundedRect: rect, cornerRadius: stride / 2),
                             with: .color(Studio.accent.opacity(played ? 1 : 0.42)))
            }
        }
    }
}
