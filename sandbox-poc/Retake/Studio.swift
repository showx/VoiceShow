import SwiftUI
import AVFoundation

struct RetakeApp: App {
    var body: some Scene {
        Window("VoiceShow · Vivian 单句重录", id: "retake") {
            RetakeWindow()
        }
        .windowResizability(.contentSize)
    }
}

private let accent = Color(red: 0.92, green: 0.38, blue: 0.16)

private struct RetakeWindow: View {
    @State private var book: ClipBook?
    @State private var failure = ""

    var body: some View {
        Group {
            if let book, !book.sentences.isEmpty {
                RetakeStudio(book: book)
            } else if failure.isEmpty {
                ProgressView("载入原片…")
            } else {
                ContentUnavailableView("无法载入原片", systemImage: "waveform.badge.exclamationmark",
                                       description: Text(failure))
            }
        }
        .frame(width: 724, height: 618)
        .task {
            guard book == nil else { return }
            do {
                let source = try Retake.load()
                if source.sentences.isEmpty { failure = "原片缺少句子信息。" }
                else { book = source }
            } catch { failure = error.localizedDescription }
        }
    }
}

private struct Take {
    let number: Int
    let text: String
    let seed: UInt32
    let replacement: Replacement
}

private struct RetakeStudio: View {
    let book: ClipBook
    @State private var index: Int
    @State private var drafts = [Int: String]()
    @State private var seed: UInt32 = 42
    @State private var take: Take?
    @State private var generating = false
    @State private var confirmReset = false
    @State private var failure = ""
    @StateObject private var player = PreviewPlayer()

    init(book: ClipBook) {
        self.book = book
        _index = State(initialValue: book.sentences.firstIndex { $0.number == 24 } ?? 0)
    }

    private var line: Line { book.sentences[index] }
    private var draft: String { drafts[line.number] ?? line.text }
    private var script: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var activeTake: Take? { take?.number == line.number ? take : nil }
    private var valid: Bool { !script.isEmpty && draft.count <= 46 && !script.contains(where: \.isNewline) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 23, weight: .bold)).foregroundStyle(accent)
                Text("VoiceShow").font(.system(size: 21, weight: .bold, design: .rounded))
                Text("Vivian · 单句重录").foregroundStyle(.secondary)
                Spacer()
                Label("本机离线", systemImage: "lock.shield").foregroundStyle(.secondary)
            }
            Text("每次只替换原片中的一句。新生成的版本会覆盖上一次的替换版，原片始终保留。")
                .font(.callout).foregroundStyle(.secondary)
            Group {
                navigation
                contextRow("前一句", at: index - 1)
                editor
                contextRow("后一句", at: index + 1)
            }.disabled(generating)
            generationControls
            Divider()
            comparison
            if !failure.isEmpty || !player.failure.isEmpty {
                Text(failure.isEmpty ? player.failure : failure).foregroundStyle(.red).lineLimit(2)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
        .alert("恢复第 \(line.number) 句原文？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("恢复原文", role: .destructive) { reset() }
        } message: {
            Text("当前句的修改会被清除，其他句子的草稿会保留。")
        }
        .onDisappear { player.stop() }
    }

    private var navigation: some View {
        HStack(spacing: 10) {
            Menu("第 \(line.number) 句 / \(book.sentences.count)") {
                ForEach(book.sentences.indices, id: \.self) { i in
                    let item = book.sentences[i]
                    Button("第 \(item.number) 句　\(item.text)") { select(i) }
                }
            }.frame(width: 136)
            Button("上一句") { select(index - 1) }.disabled(index == 0)
            Button("下一句") { select(index + 1) }.disabled(index == book.sentences.count - 1)
            Text("第 \(line.paragraph) 段 · \(clock(line.start))").monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button("重置本句", systemImage: "arrow.counterclockwise") {
                if draft != line.text { confirmReset = true } else { reset() }
            }.disabled(draft == line.text && seed == 42 && activeTake == nil)
        }
    }

    private func contextRow(_ title: String, at i: Int) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(book.sentences.indices.contains(i) ? book.sentences[i].text : (i < 0 ? "文章开头" : "文章结尾"))
                .lineLimit(1)
        }
    }

    private var editor: some View {
        let selected = line
        // Bind to the original line number so a pending editor update cannot affect another sentence.
        let value = Binding<String>(get: { drafts[selected.number] ?? selected.text },
                                    set: { drafts[selected.number] = $0 })
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本句原文").font(.headline)
                Text(selected.text).lineLimit(1)
                Spacer()
                Text("\(draft.count) / 46 字").monospacedDigit()
                    .foregroundStyle(valid ? Color.secondary : .red)
            }
            TextEditor(text: value)
                .id(selected.number)
                .scrollContentBackground(.hidden).font(.system(size: 17)).lineSpacing(4)
                .padding(9).frame(height: 76)
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(accent.opacity(0.55)))
                .accessibilityLabel("第 \(selected.number) 句替换文稿")
        }
    }

    private var generationControls: some View {
        HStack {
            Picker("随机种子", selection: $seed) {
                ForEach([UInt32(42), 137, 2026], id: \.self) { Text(String($0)).tag($0) }
            }.frame(width: 151).disabled(generating)
            Spacer()
            if generating {
                ProgressView().controlSize(.small)
                Text("正在重录第 \(line.number) 句…")
            } else {
                Text(valid ? "切换句子会保留本次草稿" : "请输入 1 至 46 字的单行文稿")
                    .font(.callout).foregroundStyle(valid ? Color.secondary : .red)
                Button { generate() } label: {
                    Label("重新生成本句", systemImage: "waveform").padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent).tint(accent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!valid)
            }
        }.controlSize(.large).frame(height: 36)
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("试听对比").font(.headline)
                if let activeTake {
                    Text(String(format: "种子 %u · 生成 %.2f 秒", activeTake.seed, activeTake.replacement.elapsed))
                        .foregroundStyle(.secondary)
                    if script != activeTake.text || seed != activeTake.seed {
                        Text("输入已变更，试听为上次结果").foregroundStyle(accent).help(activeTake.text)
                    }
                }
                Spacer()
                Text("上下文各取 5 秒").font(.caption).foregroundStyle(.secondary)
            }
            versionRow("原声", url: book.audio, start: line.start, end: line.end)
            let output = activeTake?.replacement
            versionRow("替换版", url: output?.audio, start: output?.start ?? 0, end: output?.end ?? 0)
            HStack(spacing: 10) {
                Text(player.source ?? "等待试听").foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                ProgressView(value: player.progress).tint(accent)
                Button("停止", systemImage: "stop.fill") { player.stop() }.disabled(player.source == nil)
            }.frame(height: 28)
        }.disabled(generating)
    }

    private func versionRow(_ title: String, url: URL?, start: Double, end: Double) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.headline).frame(width: 48, alignment: .leading)
            Text(url == nil ? "待生成" : String(format: "%.2f 秒", end - start))
                .monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            ForEach(PreviewMode.allCases, id: \.self) { mode in
                let name = title + " · " + mode.rawValue
                let active = player.source == name
                let action = active ? (player.paused ? "继续" : "暂停") : mode.rawValue
                Button {
                    if let url { player.toggle(url: url, name: name, mode: mode, start: start, end: end) }
                } label: {
                    Label(action, systemImage: active && !player.paused ? "pause.fill" : "play.fill")
                        .frame(width: 86)
                }
                .accessibilityLabel(active ? action + name : name)
            }
            Button {
                if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } label: { Image(systemName: "folder") }
            .accessibilityLabel("在访达中显示" + title).help("在访达中显示" + title + "整篇 WAV")
        }
        .padding(.horizontal, 12).frame(height: 46)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        .disabled(url == nil)
    }

    private func select(_ i: Int) {
        guard !generating, book.sentences.indices.contains(i), index != i else { return }
        player.stop()
        failure = ""
        index = i
    }

    private func reset() {
        player.stop()
        drafts[line.number] = nil
        if activeTake != nil { take = nil }
        seed = 42
        failure = ""
    }

    private func generate() {
        guard valid, !generating else { return }
        player.stop()
        generating = true
        failure = ""
        let number = line.number, text = script, chosen = seed, source = book
        Task {
            defer { generating = false }
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try Retake.generate(book: source, number: number, text: text, seed: chosen)
                }.value
                take = Take(number: number, text: text, seed: chosen, replacement: output)
            } catch { failure = error.localizedDescription }
        }
    }

    private func clock(_ time: Double) -> String {
        String(format: "%02d:%02d", Int(time) / 60, Int(time) % 60)
    }
}

private enum PreviewMode: String, CaseIterable {
    case line = "仅本句", context = "带上下文", whole = "从头整篇"
}

@MainActor
private final class PreviewPlayer: ObservableObject {
    @Published var source: String?
    @Published var progress = 0.0
    @Published var failure = ""
    @Published var paused = false
    private var player: AVAudioPlayer?
    private var watch: Task<Void, Never>?

    func toggle(url: URL, name: String, mode: PreviewMode, start: Double, end: Double) {
        if source == name, let player {
            if paused {
                guard player.play() else { stop(); failure = "无法继续播放。"; return }
            } else {
                player.pause()
            }
            paused.toggle()
            return
        }
        stop()
        do {
            let audio = try AVAudioPlayer(contentsOf: url)
            let lower = mode == .whole ? 0 : max(0, start - (mode == .context ? 5 : 0))
            let upper = mode == .whole ? audio.duration : min(audio.duration, end + (mode == .context ? 5 : 0))
            audio.currentTime = lower
            guard upper > lower, audio.play() else { failure = "无法播放此范围。"; return }
            player = audio
            source = name
            watch = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(30))
                    guard !Task.isCancelled, let self else { return }
                    if self.paused { continue }
                    if !audio.isPlaying || audio.currentTime >= upper { self.stop(); return }
                    self.progress = min(1, max(0, (audio.currentTime - lower) / (upper - lower)))
                }
            }
        } catch { failure = error.localizedDescription }
    }

    func stop() {
        watch?.cancel()
        watch = nil
        player?.stop()
        player = nil
        source = nil
        paused = false
        progress = 0
        failure = ""
    }
}
