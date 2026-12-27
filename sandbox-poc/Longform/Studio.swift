import SwiftUI
import AVFoundation

struct LongformApp: App {
    var body: some Scene {
        Window("VoiceShow · Vivian 长文试读", id: "longform") {
            LongformStudio()
        }
        .defaultSize(width: 730, height: 640)
        .windowResizability(.contentMinSize)
    }
}

private let accent = Color(red: 0.92, green: 0.38, blue: 0.16)
private let essay = Bundle.main.url(forResource: "essay", withExtension: "txt")
    .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

@MainActor
private final class Generation: ObservableObject {
    @Published var result: NarrationResult?
    @Published var completed = 0
    @Published var total = 0
    @Published var error = ""
    @Published var stopping = false
    @Published private(set) var job: Task<NarrationResult, Error>?
    private(set) var source = ""
    private var request = UUID()

    func start(_ script: String) {
        guard job == nil else { return }
        source = script
        error = ""
        result = nil
        completed = 0
        total = 0
        stopping = false
        let id = UUID()
        request = id
        let update: @Sendable (Int, Int) -> Void = { [weak self] done, count in
            Task { @MainActor in
                guard let self, self.request == id, self.job != nil else { return }
                self.completed = done
                self.total = count
            }
        }
        let worker = Task.detached(priority: .userInitiated) {
            try LongNarration.generate(text: script, progress: update)
        }
        job = worker
        Task {
            defer { job = nil }
            do {
                let output = try await worker.value
                if !worker.isCancelled { result = output }
            } catch {
                if !worker.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() {
        stopping = true
        job?.cancel()
    }
}

private struct LongformStudio: View {
    @StateObject private var generation = Generation()
    @State private var draft = essay
    private var script: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var busy: Bool { generation.job != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 23, weight: .bold)).foregroundStyle(accent)
                Text("VoiceShow").font(.system(size: 21, weight: .bold, design: .rounded))
                Text("Vivian · 长文试读").foregroundStyle(.secondary)
                Spacer()
                Label("本机离线", systemImage: "lock.shield").foregroundStyle(.secondary)
            }
            HStack {
                Text("配音文稿").font(.headline)
                Text("普通话 · 种子 42").foregroundStyle(.secondary)
                Spacer()
                Text("\(draft.count) / 2000 字").monospacedDigit()
                    .foregroundStyle(draft.count > 2000 ? Color.red : .secondary)
                Button("恢复示例", systemImage: "arrow.counterclockwise") { draft = essay }
                    .disabled(busy || draft == essay || essay.isEmpty)
            }
            TextEditor(text: $draft)
                .scrollContentBackground(.hidden)
                .font(.system(size: 16)).lineSpacing(6)
                .padding(12).frame(minHeight: 160)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
                .accessibilityLabel("配音文稿").disabled(busy)
            HStack(spacing: 14) {
                if busy {
                    if generation.total > 0 {
                        Text("已生成 \(generation.completed) / \(generation.total) 组").monospacedDigit()
                        ProgressView(value: Double(generation.completed), total: Double(generation.total)).tint(accent)
                    } else {
                        ProgressView().controlSize(.small)
                        Text("正在准备文稿")
                        Spacer()
                    }
                    Button(generation.stopping ? "正在停止" : "停止生成") { generation.cancel() }
                        .disabled(generation.stopping)
                } else {
                    Text("按标点分组，每组约 45 字。换行另起一段。").foregroundStyle(.secondary)
                    Spacer()
                    Button { generation.start(script) } label: {
                        Label("生成长文配音", systemImage: "waveform").padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent).tint(accent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(script.isEmpty || draft.count > 2000)
                }
            }.controlSize(.large).frame(height: 36)
            Divider()
            if let result = generation.result {
                Comparison(output: result, edited: script != generation.source)
            } else {
                VStack(spacing: 10) {
                    if generation.error.isEmpty {
                        Image(systemName: "waveform.and.magnifyingglass").font(.system(size: 26))
                        Text("生成后可对比两种拼接方式，逐段试听衔接。")
                    } else {
                        Text(generation.error).foregroundStyle(.red).textSelection(.enabled)
                    }
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 134)
            }
        }
        .padding(.vertical, 20).padding(.horizontal, 24)
        .frame(minWidth: 670, minHeight: 520)
        .onDisappear { generation.cancel() }
    }
}

private struct Comparison: View {
    let output: NarrationResult
    let edited: Bool
    @State private var raw = false
    @State private var player: AVAudioPlayer?
    @State private var position = 0.0
    @State private var playing = false
    @State private var failure = ""
    private let timer = Timer.publish(every: 0.12, on: .main, in: .common).autoconnect()
    private var url: URL { raw ? output.raw : output.audio }
    private var starts: [Double] { output.paragraphStarts }
    private var current: Int { starts.lastIndex { $0 <= position } ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("试听对比").font(.headline)
                Text(edited ? "文稿已变更，当前为上次生成结果" : "\(output.paragraphs) 段 · \(output.segments) 组")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Picker("拼接方式", selection: $raw) {
                    Text("自然衔接").tag(false)
                    Text("直接拼接").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 192)
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                    Image(systemName: "folder")
                }.help("在访达中显示当前 WAV").accessibilityLabel("在访达中显示当前 WAV")
            }
            if let player {
                HStack(spacing: 12) {
                    Button {
                        if playing { player.pause(); playing = false }
                        else { play() }
                    } label: {
                        Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 33)).foregroundStyle(accent)
                    }.buttonStyle(.plain).accessibilityLabel(playing ? "暂停" : "播放")
                    Slider(value: Binding(get: { position }, set: { seek($0) }),
                           in: 0...player.duration).tint(accent).accessibilityLabel("播放位置")
                    Text("\(clock(position)) / \(clock(player.duration))").monospacedDigit()
                }
                if raw {
                    Text("直接拼接保留每组录音原有的停顿。切换到自然衔接可按段落定位。")
                        .foregroundStyle(.secondary)
                } else if !starts.isEmpty {
                    HStack {
                        Menu("第 \(current + 1) 段", systemImage: "list.number") {
                            ForEach(starts.indices, id: \.self) { i in
                                Button("第 \(i + 1) 段　\(clock(starts[i]))") { seek(starts[i]) }
                            }
                        }.frame(width: 118)
                        Button("上一段") { step(-1) }.disabled(current == 0)
                        Button("下一段") { step(1) }.disabled(current + 1 >= starts.count)
                        Spacer()
                        Menu("试听段落衔接") {
                            ForEach(starts.indices.dropFirst(), id: \.self) { i in
                                Button("第 \(i) 段 → 第 \(i + 1) 段") {
                                    seek(max(0, starts[i] - 3))
                                    play()
                                }
                            }
                        }.frame(width: 145).disabled(starts.count < 2)
                        .help("从下一段开始前 3 秒播放")
                    }
                }
            }
            if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
        }
        .frame(minHeight: 134, alignment: .top)
        .onChange(of: raw, initial: true) { _, _ in load() }
        .onDisappear { player?.stop() }
        .onReceive(timer) { _ in
            guard let player, playing else { return }
            if player.isPlaying { position = player.currentTime }
            else { playing = false; seek(0) }
        }
    }

    private func clock(_ time: Double) -> String {
        String(format: "%02d:%02d", Int(time) / 60, Int(time) % 60)
    }

    private func load() {
        player?.stop()
        player = nil
        playing = false
        position = 0
        failure = ""
        do { player = try AVAudioPlayer(contentsOf: url) }
        catch { failure = error.localizedDescription }
    }

    private func seek(_ time: Double) {
        guard let player else { return }
        position = min(max(0, time), player.duration)
        player.currentTime = position
    }

    private func step(_ distance: Int) {
        let index = current + distance
        if starts.indices.contains(index) { seek(starts[index]) }
    }

    private func play() {
        guard let player else { return }
        if position >= player.duration { seek(0) }
        playing = player.play()
        failure = playing ? "" : "无法播放当前音频。"
    }
}
