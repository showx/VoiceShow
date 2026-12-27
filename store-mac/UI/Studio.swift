import SwiftUI

let studioAccent = Color(red: 0.90, green: 0.33, blue: 0.12)

@main
struct VoiceShowApp: App {
    @StateObject private var session = StudioSession()

    var body: some Scene {
        Window("VoiceShow", id: "studio") {
            Studio(session: session)
                .tint(studioAccent)
        }
        .defaultSize(width: 1080, height: 736)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .saveItem) {
                Button("导出整篇配音…") { session.export() }
                    .keyboardShortcut("s")
                    .disabled(session.recording == nil || session.locked)
            }
        }
    }
}

private enum StudioSheet: Identifiable {
    case privacy, retake(Int)
    var id: Int {
        switch self { case .privacy: -1; case .retake(let index): index }
    }
}

private enum ChangeDraft: String, Identifiable {
    case sample = "载入示例文稿"
    case clear = "清空文稿"
    case restore = "恢复配音原稿和音色"
    var id: String { rawValue }
}

private struct Studio: View {
    @ObservedObject var session: StudioSession
    @State private var sheet: StudioSheet?
    @State private var change: ChangeDraft?

    var body: some View {
        HStack(spacing: 0) {
            voices.frame(width: 218)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("配音文稿").font(.system(size: 23, weight: .bold))
                    Spacer()
                    Menu {
                        Button("载入示例文稿") {
                            if session.draft.isEmpty { session.draft = session.voice.sample }
                            else { change = .sample }
                        }.disabled(session.draft == session.voice.sample)
                        Button("清空文稿", role: .destructive) { change = .clear }
                            .disabled(session.draft.isEmpty)
                    } label: {
                        Label("文稿选项", systemImage: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .labelsHidden().font(.title2).fixedSize()
                    .disabled(session.locked).help("载入示例或清空文稿")
                }
                editor
                if let recording = session.recording {
                    HStack(spacing: 10) {
                        Text("试听与调整").font(.system(size: 18, weight: .semibold))
                        Text("\(recording.voice.name)  ·  \(recording.clips.count) 个片段")
                            .foregroundStyle(.secondary)
                        Spacer()
                        if session.previous != nil {
                            Button("撤销重做", systemImage: "arrow.uturn.backward") { session.undoRetake() }
                                .disabled(session.edited)
                        }
                        Button {
                            session.export()
                        } label: {
                            Label(session.exporting ? "导出中…" : "导出 WAV", systemImage: "square.and.arrow.up")
                        }.controlSize(.large).help("导出整篇配音  ⌘S")
                    }.disabled(session.locked)
                    if session.edited {
                        HStack {
                            Label("文稿或音色已修改，试听和导出仍为上次的配音。", systemImage: "info.circle")
                            Spacer()
                            Button("恢复原稿和音色") { change = .restore }
                        }.disabled(session.locked).foregroundStyle(.secondary)
                    } else if let name = session.exported {
                        Label("已导出 \(name)", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    ListeningDesk(recording: recording, player: session.playback,
                                  canRetake: !session.edited) { index in
                        session.playback.pause()
                        sheet = .retake(index)
                    }.disabled(session.locked)
                } else {
                    idle
                }
            }
            .padding(.horizontal, 28).padding(.top, 8).padding(.bottom, 22)
            .background(Color(nsColor: .controlBackgroundColor).ignoresSafeArea())
        }
        .frame(minWidth: 868, minHeight: 588)
        .sheet(item: $sheet) { item in
            switch item {
            case .privacy: PrivacySheet()
            case .retake(let index):
                if let recording = session.recording, recording.clips.indices.contains(index) {
                    RetakeSheet(recording: recording, index: index) { text in
                        session.generate(replacement: (index, text))
                    }
                }
            }
        }
        .alert(change?.rawValue ?? "", isPresented: Binding(
            get: { change != nil }, set: { if !$0 { change = nil } }), presenting: change) { action in
            Button("取消", role: .cancel) {}
            Button(action.rawValue, role: .destructive) {
                switch action {
                case .clear: session.draft = ""
                case .sample: session.draft = session.voice.sample
                case .restore: session.restore()
                }
            }
        } message: { _ in Text("当前编辑区的文稿将被替换，已生成的配音会保留。") }
        .alert("操作未完成", isPresented: Binding(
            get: { session.error != nil }, set: { if !$0 { session.error = nil } })) {
            Button("好") {}
        } message: { Text(session.error ?? "") }
        .onDisappear { session.playback.pause(); session.cancel() }
    }

    private var voices: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                Text("VoiceShow").font(.system(size: 21, weight: .bold, design: .rounded))
            }.padding(.leading, 16).padding(.top, 7)
            Text("朗读音色").font(.headline).foregroundStyle(.secondary).padding(.leading, 20)
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Preset.allCases) { option in
                        VoiceRow(option: option, selected: session.voice == option) {
                            session.choose(option)
                        }
                    }
                }.padding(.horizontal, 10)
            }.disabled(session.locked)
            Divider()
            Button {
                sheet = .privacy
            } label: {
                HStack {
                    Label("本机离线", systemImage: "lock.shield.fill")
                    Spacer()
                    Image(systemName: "info.circle")
                }
                .padding(.horizontal, 20).padding(.vertical, 5).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary)
                .help("隐私与开源许可").accessibilityLabel("本机离线，查看隐私与开源许可")
                .padding(.bottom, 12)
        }
    }

    private var editor: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                if session.draft.isEmpty {
                    Text("输入或粘贴文稿，按回车键另起一段。")
                        .padding(.leading, 5).foregroundStyle(.tertiary).allowsHitTesting(false)
                }
                TextEditor(text: $session.draft)
                    .lineSpacing(7).scrollContentBackground(.hidden)
                    .accessibilityLabel("配音文稿").disabled(session.locked)
            }
            .font(.system(size: 17))
            .frame(minHeight: 106, idealHeight: 144, maxHeight: session.recording == nil ? 290 : 160)
            Divider()
            HStack(spacing: 12) {
                if session.busy {
                    let total = session.progress.total
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(jobLabel).monospacedDigit()
                        if total > 0 {
                            ProgressView(value: Double(session.progress.done), total: Double(total))
                                .progressViewStyle(.linear)
                        }
                    }
                    Spacer()
                    Button("停止生成", role: .cancel) { session.cancel() }.disabled(session.stopping)
                } else {
                    Text("\(session.draft.count) / 2000 字")
                        .monospacedDigit().foregroundStyle(session.draft.count > 2000 ? Color.red : .secondary)
                    Spacer()
                    if !session.draft.isEmpty && !session.draft.contains(where: { $0.isLetter || $0.isNumber }) {
                        Text("请输入文字或数字").foregroundStyle(.secondary)
                    } else {
                        Text(session.voice.name).fontWeight(.medium).foregroundStyle(.secondary)
                    }
                    Button { session.generate() } label: {
                        Label("生成配音", systemImage: "waveform").fontWeight(.semibold)
                            .padding(.horizontal, 8)
                    }
                    .controlSize(.large).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!session.canGenerate)
                    .help("生成整篇配音  ⌘↩")
                }
            }.frame(height: 34)
        }
        .padding(16)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary))
    }

    private var jobLabel: String {
        if session.stopping { return "当前片段完成后停止…" }
        if let i = session.replacing { return "正在重做第 \(i + 1) 个片段…" }
        let p = session.progress
        if p.total == 0 { return "准备配音…" }
        if p.done == p.total { return "正在拼接配音…" }
        return "正在生成第 \(p.done + 1) 个片段，共 \(p.total) 个"
    }

    private var idle: some View {
        VStack(spacing: 12) {
            Image(systemName: session.busy ? "waveform" : "headphones")
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(studioAccent)
                .frame(width: 66, height: 66)
                .background(studioAccent.opacity(0.09), in: Circle())
            Text(session.busy ? "正在用 \(session.voice.name) 朗读" : "选好音色，听听你的文稿")
                .font(.system(size: 17, weight: .semibold))
            Text("按标点和换行自动分段。生成后可逐段试听、重做，或导出整篇 WAV。")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct VoiceRow: View {
    let option: Preset
    let selected: Bool
    let select: () -> Void

    private var color: Color {
        switch option {
        case .vivian: studioAccent
        case .serena: .pink
        case .uncle: .brown
        case .dylan: .indigo
        case .eric: .teal
        case .ryan: .blue
        case .aiden: .mint
        case .anna: .purple
        case .sohee: .red
        }
    }

    var body: some View {
        Button(action: select) {
            HStack(spacing: 11) {
                Text(String(option.name.prefix(1)))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(color).frame(width: 31, height: 31)
                    .background(color.opacity(0.16), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(option.name).font(.system(size: 14, weight: .semibold))
                    Text(option.description).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(studioAccent) }
            }
            .padding(.horizontal, 10).frame(height: 49)
            .background(selected ? studioAccent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
