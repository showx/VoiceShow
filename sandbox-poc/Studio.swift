import SwiftUI
import AVFoundation

struct ProbeApp: App {
    var body: some Scene {
        Window("VoiceShow · 本机配音验证", id: "voice") {
            Studio()
        }
        .windowResizability(.contentSize)
    }
}

private struct Studio: View {
    @State private var draft = Probe.example
    @State private var running = false
    @State private var result: Report?
    @State private var message = ""
    @State private var player: AVAudioPlayer?
    @State private var progress = 0.0
    @State private var playing = false
    @State private var peaks = [CGFloat]()
    private let accent = Color(red: 0.88, green: 0.35, blue: 0.13)
    private let timer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    private var script: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 9) {
                Image(systemName: "waveform").font(.system(size: 23, weight: .bold)).foregroundStyle(accent)
                Text("VoiceShow").font(.system(size: 22, weight: .bold, design: .rounded))
                Spacer()
                Label("离线运行", systemImage: "lock.shield")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("测试文案").font(.headline)
                Spacer()
                Text("Qwen3-TTS · 0.6B · 4bit").foregroundStyle(.secondary)
            }
            TextEditor(text: $draft)
                .scrollContentBackground(.hidden).font(.system(size: 17))
                .lineSpacing(6).padding(12).frame(height: 116)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
                .accessibilityLabel("测试文案").disabled(running)
            HStack {
                Button("换个示例") {
                    draft = draft == Probe.example ? "天刚亮，街角的面包店就开门了。" : Probe.example
                }.disabled(running)
                Text("\(draft.count) / 50 字").monospacedDigit()
                    .foregroundStyle(draft.count > 50 ? Color.red : Color.secondary)
                Spacer()
                if running { ProgressView().controlSize(.small) }
                Button {
                    generate()
                } label: {
                    Label(running ? "正在生成…" : "生成配音", systemImage: "waveform")
                        .frame(minWidth: 104)
                }
                .buttonStyle(.borderedProminent).tint(accent).controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(running || script.isEmpty || draft.count > 50)
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let report = result, let player {
                    HStack(spacing: 14) {
                        Button {
                            if player.isPlaying {
                                player.pause()
                            } else {
                                if progress >= 1 { player.currentTime = 0; progress = 0 }
                                if !player.play() { message = "无法开始播放。" }
                            }
                            playing = player.isPlaying
                        } label: {
                            Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 34)).foregroundStyle(accent)
                        }
                        .buttonStyle(.plain).accessibilityLabel(playing ? "暂停" : "试听")
                        Canvas { context, size in
                            let step = size.width / CGFloat(max(peaks.count, 1))
                            for (index, magnitude) in peaks.enumerated() {
                                let height = max(2, size.height * magnitude)
                                let rect = CGRect(x: CGFloat(index) * step, y: (size.height - height)/2,
                                                  width: step * 0.65, height: height)
                                context.fill(Path(roundedRect: rect, cornerRadius: 2),
                                             with: .color(rect.midX <= size.width * progress ? accent : .secondary))
                            }
                        }.frame(height: 38)
                        Text(String(format: "%.2f 秒", report.audioSeconds)).monospacedDigit()
                    }
                    HStack {
                        Text(String(format: "生成 %.2f 秒    实时率 %.2f    MLX 峰值 %.2f GiB",
                                    report.elapsedSeconds, report.realTimeFactor, Double(report.peakMLXBytes) / 1073741824))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: report.output)])
                        }
                    }
                } else if running {
                    Text("正在本机合成语音，请稍候…").foregroundStyle(.secondary)
                } else if message.isEmpty {
                    Text("输入一两句中文，按 ⌘ Enter 生成并试听。").foregroundStyle(.secondary)
                    Text("仅保留最近一次试听，音频上限为 24 秒。").font(.caption).foregroundStyle(.secondary)
                }
                if !message.isEmpty { Text(message).foregroundStyle(.red).lineLimit(2) }
            }
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        }
        .padding(26).frame(width: 570)
        .onReceive(timer) { _ in
            guard let player, playing else { return }
            playing = player.isPlaying
            progress = playing ? player.currentTime / player.duration : 1
        }
        .onDisappear { player?.stop() }
    }

    private func generate() {
        guard !running else { return }
        player?.stop()
        player = nil
        playing = false
        progress = 0
        result = nil
        running = true
        message = ""
        let text = script
        Task {
            defer { running = false }
            do {
                let report = try await Task.detached(priority: .userInitiated) {
                    try Probe.render(text: text, seed: 42, test: false)
                }.value
                let url = URL(fileURLWithPath: report.output)
                let newPlayer = try AVAudioPlayer(contentsOf: url)
                let file = try AVAudioFile(forReading: url)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
                    throw ProbeError("音频读取失败。")
                }
                try file.read(into: buffer)
                guard let samples = buffer.floatChannelData?[0] else { throw ProbeError("波形读取失败。") }
                let count = Int(buffer.frameLength)
                let bins = 100
                let values = (0..<bins).map { bin -> CGFloat in
                    var value: Float = 0
                    for i in (bin * count / bins)..<((bin + 1) * count / bins) {
                        value = max(value, abs(samples[i]))
                    }
                    return CGFloat(value)
                }
                let maximum = max(values.max() ?? 0, 0.001)
                peaks = values.map { $0 / maximum }
                player = newPlayer
                result = report
            } catch { message = error.localizedDescription }
        }
    }
}
