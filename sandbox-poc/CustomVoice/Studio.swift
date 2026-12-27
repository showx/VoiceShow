import SwiftUI
import AVFoundation

struct CustomVoiceApp: App {
    var body: some Scene {
        Window("VoiceShow · CustomVoice 音色对比", id: "customVoice") {
            Studio()
        }
        .windowResizability(.contentSize)
    }
}

private let accent = Color(red: 0.92, green: 0.38, blue: 0.16)

private struct Clip: Identifiable {
    let report: Report
    let slot: Int
    let peaks: [CGFloat]
    var id: String { report.id }
    var url: URL { URL(fileURLWithPath: report.output) }

    init(_ report: Report, slot: Int) throws {
        self.report = report
        self.slot = slot
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: report.output))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
            else { throw ProbeError("无法创建音频缓冲区。") }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData?[0] else { throw ProbeError("无法读取波形。") }
        let count = Int(buffer.frameLength)
        let bins = 58
        let amplitudes = (0..<bins).map { bin -> CGFloat in
            var peak: Float = 0
            for i in (bin * count / bins)..<((bin + 1) * count / bins) {
                peak = max(peak, abs(data[i]))
            }
            return CGFloat(peak)
        }
        let peak = max(amplitudes.max() ?? 0, 0.001)
        peaks = amplitudes.map { $0 / peak }
    }
}

private struct Studio: View {
    @State private var language = Language.chinese
    @State private var voice = Preset.vivian
    @State private var draft = Language.chinese.examples[0]
    @State private var seed: UInt32 = 42
    @State private var clips: [Clip] = []
    @State private var cursor = 0
    @State private var job: Task<Void, Never>?
    @State private var status = ""
    @State private var message = ""
    @State private var activeID: String?
    @State private var player: AVAudioPlayer?
    @State private var fraction = 0.0
    private let timer = Timer.publish(every: 0.06, on: .main, in: .common).autoconnect()
    private var script: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var limit: Int { language == .english ? 150 : 50 }
    private var disabled: Bool { script.isEmpty || draft.count > limit || job != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "waveform").font(.system(size: 22, weight: .bold)).foregroundStyle(accent)
                Text("VoiceShow").font(.system(size: 21, weight: .bold, design: .rounded))
                Text("CustomVoice · 0.6B").foregroundStyle(.secondary)
                Spacer()
                Label("本机离线", systemImage: "lock.shield").foregroundStyle(.secondary)
            }
            HStack {
                Text("配音文案").font(.headline)
                Picker("朗读语言", selection: $language) {
                    ForEach(Language.allCases) { Text($0.label).tag($0) }
                }.labelsHidden().frame(width: 92)
                Spacer()
                Text("\(draft.count) / \(limit) 字").monospacedDigit()
                    .foregroundStyle(draft.count > limit ? Color.red : Color.secondary)
                Button("换个示例", systemImage: "arrow.triangle.2.circlepath") {
                    let list = language.examples
                    draft = list[((list.firstIndex(of: draft) ?? -1) + 1) % list.count]
                }
            }
            .disabled(job != nil)
            .onChange(of: language) { old, new in
                if old.examples.contains(draft) { draft = new.examples[0] }
            }
            TextEditor(text: $draft)
                .scrollContentBackground(.hidden).font(.system(size: 16))
                .lineSpacing(5).padding(9).frame(height: 78)
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                .accessibilityLabel("配音文案").disabled(job != nil)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 3), spacing: 9) {
                ForEach(Preset.allCases) { option in
                    Button {
                        voice = option
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.name).font(.headline)
                                Text(option.description).foregroundStyle(.secondary).font(.caption)
                            }
                            Spacer()
                            if voice == option {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
                            }
                        }
                        .padding(.horizontal, 11).frame(height: 52)
                        .background(voice == option ? accent.opacity(0.11) : Color.primary.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(voice == option ? accent : .clear))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(voice == option ? .isSelected : [])
                }
            }.disabled(job != nil)

            HStack {
                Picker("随机种子", selection: $seed) {
                    Text("42").tag(UInt32(42))
                    Text("137").tag(UInt32(137))
                }.frame(width: 126).disabled(job != nil)
                Spacer()
                if let job {
                    ProgressView().controlSize(.small)
                    Text(status).monospacedDigit()
                    Button("本条后停止") { job.cancel() }
                } else {
                    Button("试读 \(language.examples.count) 段示例") {
                        generate(language.examples.map { Utterance(voice: voice, language: language, text: $0, seed: seed) })
                    }.help("保持当前音色和种子，依次朗读示例，不修改编辑区")
                    Button("对比全部音色") {
                        generate(Preset.allCases.map { Utterance(voice: $0, language: language, text: script, seed: seed) })
                    }.disabled(disabled)
                    Button { generate([Utterance(voice: voice, language: language, text: script, seed: seed)]) } label: {
                        Label("生成配音", systemImage: "waveform").padding(.horizontal, 7)
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent).tint(accent).disabled(disabled)
                }
            }.controlSize(.large).frame(height: 36)
            Divider()
            HStack {
                Text("试听对比").font(.headline)
                if !clips.isEmpty { Text("\(clips.count)").monospacedDigit().foregroundStyle(.secondary) }
                Spacer()
                Text("最多保留 12 条 · 单条上限 24 秒").foregroundStyle(.secondary).font(.caption)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.red).lineLimit(2) }
            if clips.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "waveform.and.magnifyingglass").font(.system(size: 26))
                    Text("选择一个音色生成，或用同一段文案对比全部音色。")
                }
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 157)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(clips) { clip in
                                row(clip).id(clip.id)
                                Divider()
                            }
                        }
                    }
                    .frame(height: 157)
                    .onChange(of: clips.first?.id) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .top) }
                    }
                }
            }
        }
        .padding(.vertical, 18).padding(.horizontal, 24).frame(width: 660)
        .onReceive(timer) { _ in
            guard let player else { return }
            if player.isPlaying { fraction = player.currentTime / player.duration }
            else if activeID != nil { activeID = nil; fraction = 0 }
        }
        .onDisappear { player?.stop(); job?.cancel() }
    }

    private func row(_ clip: Clip) -> some View {
        let active = activeID == clip.id
        let report = clip.report
        return HStack(spacing: 10) {
            Button { play(clip) } label: {
                Image(systemName: active ? "stop.circle.fill" : "play.circle.fill")
                    .font(.system(size: 27)).foregroundStyle(accent)
            }
            .buttonStyle(.plain).accessibilityLabel((active ? "停止 " : "试听 ") + report.speaker)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(report.speaker.replacingOccurrences(of: "_", with: " ")).font(.headline)
                    Text(String(format: "种子 %d · 生成 %.2f 秒", report.seed, report.elapsedSeconds))
                        .foregroundStyle(.secondary).font(.caption)
                }
                Text(report.text).font(.caption).lineLimit(1).truncationMode(.tail)
            }.frame(maxWidth: .infinity, alignment: .leading).help(report.text)
            Canvas { context, size in
                let step = size.width / CGFloat(clip.peaks.count)
                for (index, magnitude) in clip.peaks.enumerated() {
                    let height = max(2, size.height * magnitude)
                    let rect = CGRect(x: CGFloat(index) * step, y: (size.height - height)/2,
                                      width: step * 0.65, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1),
                                 with: .color(active && rect.midX <= size.width * fraction ? accent : .secondary))
                }
            }.frame(width: 145, height: 31)
            Text(String(format: "%.2f 秒", report.audioSeconds)).monospacedDigit().frame(width: 62)
            Button { NSWorkspace.shared.activateFileViewerSelecting([clip.url]) } label: {
                Image(systemName: "folder")
            }.help("在访达中显示 WAV")
        }.frame(height: 51)
    }

    private func play(_ clip: Clip) {
        player?.stop()
        let previous = activeID
        activeID = nil
        fraction = 0
        if previous == clip.id { return }
        do {
            let audio = try AVAudioPlayer(contentsOf: clip.url)
            guard audio.play() else { throw ProbeError("无法播放音频。") }
            player = audio
            activeID = clip.id
        } catch { message = error.localizedDescription }
    }

    private func generate(_ jobs: [Utterance]) {
        guard job == nil else { return }
        message = ""
        job = Task {
            defer { job = nil }
            for (i, item) in jobs.enumerated() {
                if Task.isCancelled { break }
                status = "\(i + 1) / \(jobs.count)   \(item.voice.name)"
                let slot = cursor % 12
                cursor += 1
                if let old = clips.first(where: { $0.slot == slot }), old.id == activeID {
                    player?.stop()
                    activeID = nil
                }
                clips.removeAll { $0.slot == slot }
                do {
                    let report = try await Task.detached(priority: .userInitiated) {
                        try item.render(index: slot, test: false)
                    }.value
                    clips.insert(try Clip(report, slot: slot), at: 0)
                } catch {
                    message = item.voice.name + " · " + error.localizedDescription
                    break
                }
            }
        }
    }
}
