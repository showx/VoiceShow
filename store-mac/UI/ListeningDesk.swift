import SwiftUI

private func clock(_ value: Double) -> String {
    let seconds = Int(max(0, value))
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

struct ListeningDesk: View {
    let recording: Recording
    @ObservedObject var player: StudioPlayback
    let canRetake: Bool
    let edit: (Int) -> Void

    private var active: Int {
        recording.clips.lastIndex { $0.start <= player.position } ?? 0
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 16) {
                let inFull = player.playing && player.solo == nil
                Button { player.toggle(recording) } label: {
                    Image(systemName: inFull ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 42)).foregroundStyle(studioAccent)
                }
                .buttonStyle(.plain).help(inFull ? "暂停" : "播放整篇")
                .accessibilityLabel(inFull ? "暂停" : "播放整篇")
                AudioTimeline(peaks: player.peaks, position: player.position,
                              duration: recording.duration, seek: player.seek)
                VStack(spacing: 3) {
                    Text(clock(player.position)).font(.system(size: 15, weight: .semibold))
                    Text(clock(recording.duration)).font(.callout).foregroundStyle(.secondary)
                }.monospacedDigit().frame(width: 54)
            }.padding(.horizontal, 15).frame(height: 70)
                .background(studioAccent.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
            if !player.message.isEmpty { Text(player.message).foregroundStyle(.red) }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(recording.clips.indices, id: \.self) { index in
                            row(index).id(index)
                        }
                    }
                }
                .frame(minHeight: 70)
                .onChange(of: active) { _, next in
                    if player.solo == nil { reader.scrollTo(next) }
                }
                .onChange(of: recording.url) { _, _ in reader.scrollTo(active) }
            }
        }
    }

    private func row(_ index: Int) -> some View {
        let clip = recording.clips[index]
        let highlighted = active == index
        let solo = player.solo == index && player.playing
        return HStack(spacing: 12) {
            Text(String(format: "%02d", index + 1)).monospacedDigit()
                .foregroundStyle(highlighted ? studioAccent : .secondary)
                .frame(width: 26)
            Button {
                player.toggle(recording, clip: index)
            } label: {
                Image(systemName: solo ? "pause.fill" : "play.fill")
                    .font(.system(size: 12)).frame(width: 25, height: 25)
                    .foregroundStyle(highlighted ? studioAccent : .secondary)
                    .background(Color.primary.opacity(0.055), in: Circle())
            }.buttonStyle(.plain).help(solo ? "暂停" : "仅试听此片段")
                .accessibilityLabel(solo ? "暂停" : "试听第 \(index + 1) 个片段")
            Button { player.seek(clip.start) } label: {
                Text(clip.text).font(.system(size: 14)).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help("定位到 \(clock(clip.start))  ·  " + clip.text)
            Text(String(format: "%.1f 秒", clip.duration)).monospacedDigit()
                .foregroundStyle(.secondary).frame(width: 54, alignment: .trailing)
            Button { edit(index) } label: {
                Label("重做", systemImage: "pencil")
            }.disabled(!canRetake)
                .help(canRetake ? "修改或重新朗读这个片段" : "请先恢复原稿和音色")
                .accessibilityLabel("重做第 \(index + 1) 个片段")
        }
        .padding(.horizontal, 12).frame(minHeight: 50)
        .background(highlighted ? studioAccent.opacity(0.075) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct AudioTimeline: View {
    let peaks: [CGFloat]
    let position, duration: Double
    let seek: (Double) -> Void

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                let cursor = size.width * min(1, position / duration)
                let count = max(1, Int(size.width / 3.5))
                let width = size.width / CGFloat(count)
                for i in 0..<count {
                    let start = i * peaks.count / count
                    let end = (i + 1) * peaks.count / count
                    let peak = peaks[start..<end].max() ?? 0
                    let height = max(2, peak * (size.height - 4))
                    let bar = CGRect(x: CGFloat(i) * width, y: (size.height - height) / 2,
                                     width: width * 0.66, height: height)
                    context.fill(Path(roundedRect: bar, cornerRadius: 1.5),
                                 with: .color(bar.midX < cursor ? studioAccent : .primary.opacity(0.38)))
                }
                let marker = CGRect(x: cursor, y: 0, width: 2, height: size.height)
                context.fill(Path(roundedRect: marker, cornerRadius: 1), with: .color(studioAccent))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                seek(duration * event.location.x / max(1, proxy.size.width))
            })
        }
        .frame(height: 44).help("点按或拖动波形定位")
        .accessibilityElement().accessibilityLabel("播放位置")
        .accessibilityValue("\(clock(position))，共 \(clock(duration))")
        .accessibilityAdjustableAction { direction in seek(position + (direction == .increment ? 5 : -5)) }
    }
}

struct RetakeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let recording: Recording
    let index: Int
    let submit: (String) -> Void
    @State private var text: String

    init(recording: Recording, index: Int, submit: @escaping (String) -> Void) {
        self.recording = recording
        self.index = index
        self.submit = submit
        _text = State(initialValue: recording.clips[index].text)
    }

    private var maximum: Int {
        min(46, 2000 - recording.text.count + recording.clips[index].text.count)
    }

    private var valid: Bool {
        text.contains { $0.isNumber || $0.isLetter } && text.count <= maximum &&
        !text.contains(where: \.isNewline)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("重做第 \(index + 1) 个片段").font(.title2.bold())
                Spacer()
                Text(recording.voice.name).foregroundStyle(.secondary)
            }
            Text("可以改写这段文稿，也可以保留原文再读一次。其他片段的声音不变。")
            if index > 0 { context(index - 1, label: "上文") }
            TextEditor(text: $text).font(.system(size: 17)).lineSpacing(5)
                .scrollContentBackground(.hidden).padding(10).frame(height: 100)
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                .accessibilityLabel("重做文稿")
            if index + 1 < recording.clips.count { context(index + 1, label: "下文") }
            HStack {
                Text(valid ? "\(text.count) / \(maximum) 字" : "请输入最多 \(maximum) 字的单行文稿")
                    .foregroundStyle(valid ? Color.secondary : .red)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("重做此片段") {
                    dismiss()
                    submit(text)
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent).disabled(!valid)
            }.controlSize(.large)
        }.padding(24).frame(width: 540)
    }

    private func context(_ i: Int, label: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(label).fontWeight(.medium)
            Text(recording.clips[i].text).lineLimit(2)
        }.foregroundStyle(.secondary)
    }
}

struct PrivacySheet: View {
    @Environment(\.dismiss) private var dismiss
    private let notices = Bundle.main.url(forResource: "NOTICES", withExtension: "md")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private func site(_ key: String) -> URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("隐私与开源许可", systemImage: "lock.shield").font(.title2.bold())
            Text("VoiceShow 在这台 Mac 上完成分段、合成与拼接，无需联网。应用不收集或上传文稿、音频和设备信息。")
            Text("文稿只在本次会话中使用，试听音频保存在应用沙盒内的临时文件中。退出前请自行保存原稿，并将需要保留的配音导出到指定位置。")
            Text("请使用你有权使用的文稿。合成语音可能出现错读，发布前请试听确认。")
            Text("第三方许可").font(.headline)
            ScrollView {
                Text(notices ?? "无法读取随附的许可文件。").textSelection(.enabled)
                    .font(.system(size: 11, design: .monospaced)).padding(12)
            }
            .frame(height: 210).background(.background, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                if let privacy = site("VoiceShowPrivacyURL") {
                    Link("隐私政策", destination: privacy)
                }
                if let support = site("VoiceShowSupportURL") {
                    Link("技术支持", destination: support)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.lineSpacing(3).padding(24).frame(width: 570)
    }
}
