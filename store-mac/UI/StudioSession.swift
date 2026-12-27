import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

extension Preset {
    var sample: String {
        switch self {
        case .ryan, .aiden:
            "The first ferry left the pier at dawn.\nA light breeze stirred the water, and the sky turned pink.\nOn the far shore, a little bakery had just opened."
        case .anna:
            "朝一番の船が港を出ました。\n海の向こうから、焼きたてのパンの香りがします。\n今日は少し遠くまで歩いてみましょう。"
        case .sohee:
            "첫 배가 부두를 떠났어요.\n바람이 불고 하늘이 분홍빛으로 물들었어요.\n강 건너 작은 빵집이 막 문을 열었어요."
        default:
            "清晨六点，第一班渡船离开了码头。\n风从江面吹来，远处的屋顶一点点亮了起来。\n船靠岸时，街角的面包店刚好开门。\n我买了一只热腾腾的面包，沿着石板路慢慢往前走。"
        }
    }
}

@MainActor
final class StudioSession: ObservableObject {
    @Published var voice = Preset.vivian
    @Published var draft = Preset.vivian.sample
    @Published private(set) var recording: Recording?
    @Published private(set) var previous: Recording?
    @Published private(set) var busy = false
    @Published private(set) var stopping = false
    @Published private(set) var progress = (done: 0, total: 0)
    @Published private(set) var replacing: Int?
    @Published private(set) var exported: String?
    @Published private(set) var exporting = false
    @Published var error: String?
    let playback = StudioPlayback()

    private var job: Task<Void, Never>?
    private var request = UUID()

    var locked: Bool { busy || exporting }
    var edited: Bool {
        guard let recording else { return false }
        return recording.text != draft || recording.voice != voice
    }
    var canGenerate: Bool {
        !locked && draft.count <= 2000 && draft.contains { $0.isLetter || $0.isNumber }
    }

    func choose(_ preset: Preset) {
        if draft == voice.sample { draft = preset.sample }
        voice = preset
    }

    func restore() {
        guard let recording else { return }
        draft = recording.text
        voice = recording.voice
    }

    // A failed or cancelled job leaves the last playable recording in place.
    func generate(replacement: (index: Int, text: String)? = nil) {
        guard canGenerate else { return }
        let source = recording, script = draft, speaker = voice
        if replacement != nil && (source == nil || edited) { return }
        playback.pause()
        busy = true
        stopping = false
        progress = (0, 0)
        replacing = replacement?.index
        let id = UUID()
        request = id
        let report: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            Task { @MainActor in
                guard let self, self.request == id, self.busy, done >= self.progress.done else { return }
                self.progress = (done, total)
            }
        }
        job = Task {
            defer { busy = false; stopping = false; replacing = nil; job = nil }
            do {
                let result: Recording
                if let source, let replacement {
                    result = try await SpeechEngine.shared.retake(source, index: replacement.index,
                                                                  text: replacement.text, progress: report)
                } else {
                    result = try await SpeechEngine.shared.generate(text: script, voice: speaker, progress: report)
                }
                try Task.checkCancellation()
                try playback.load(result)
                previous = replacement == nil ? nil : source
                recording = result
                exported = nil
                restore()
                // Let the listener hear the join as well as the new line.
                if let i = replacement?.index, result.clips.indices.contains(i) {
                    playback.seek(max(0, result.clips[i].start - 2))
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() {
        guard busy else { return }
        stopping = true
        job?.cancel()
    }

    func undoRetake() {
        guard let previous, !edited, !locked else { return }
        do {
            try playback.load(previous)
            recording = previous
            self.previous = nil
            exported = nil
            restore()
        } catch { self.error = error.localizedDescription }
    }

    func export() {
        guard let recording, !locked else { return }
        playback.pause()
        let panel = NSSavePanel()
        panel.title = "导出整篇配音"
        panel.nameFieldStringValue = "VoiceShow-" + recording.voice.name + ".wav"
        panel.allowedContentTypes = [.wav]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporting = true
        Task {
            defer { exporting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try withExtendedLifetime(recording) {
                        let data = try Data(contentsOf: recording.url, options: .mappedIfSafe)
                        try data.write(to: url, options: .atomic)
                    }
                }.value
                exported = url.lastPathComponent
            } catch { self.error = "无法导出配音。\n" + error.localizedDescription }
        }
    }
}

@MainActor
final class StudioPlayback: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var position = 0.0
    @Published private(set) var solo: Int?
    @Published private(set) var peaks: [CGFloat] = []
    @Published private(set) var message = ""
    private var player: AVAudioPlayer?
    private var clock: Task<Void, Never>?
    private var wave: Task<[CGFloat], Never>?
    private var upper = 0.0

    func load(_ recording: Recording) throws {
        let audio = try AVAudioPlayer(contentsOf: recording.url)
        pause()
        player = audio
        position = 0
        upper = audio.duration
        solo = nil
        message = ""
        peaks = []
        wave?.cancel()
        let worker = Task.detached(priority: .utility) {
            withExtendedLifetime(recording) { Self.waveform(recording.url) }
        }
        wave = worker
        Task {
            let values = await worker.value
            if !worker.isCancelled { peaks = values }
        }
    }

    func seek(_ time: Double) {
        guard let player else { return }
        solo = nil
        upper = player.duration
        position = min(max(0, time), upper)
        player.currentTime = position
    }

    func pause() {
        clock?.cancel()
        clock = nil
        player?.pause()
        playing = false
    }

    func toggle(_ recording: Recording, clip: Int? = nil) {
        guard let player else { return }
        if playing && solo == clip { pause(); return }
        pause()
        if let clip {
            if solo != clip {
                seek(recording.clips[clip].start)
                solo = clip
                if clip + 1 < recording.clips.count { upper = recording.clips[clip + 1].start }
            }
        } else if solo != nil || position >= player.duration {
            seek(0)
        }
        guard player.play() else { message = "无法播放配音，请检查音频输出设备。"; return }
        playing = true
        message = ""
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(32))
                guard let self, !Task.isCancelled else { return }
                if !player.isPlaying || player.currentTime >= self.upper {
                    let next = self.solo.map { recording.clips[$0].start } ?? 0
                    self.pause()
                    self.seek(next)
                    return
                }
                self.position = player.currentTime
            }
        }
    }

    // Read in small blocks so a long recording never needs a second in-memory copy.
    nonisolated private static func waveform(_ url: URL) -> [CGFloat] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384),
              let samples = buffer.floatChannelData?[0] else { return [] }
        let count = 720, length = Int(file.length)
        var result = [Float](repeating: 0, count: count)
        while !Task.isCancelled && file.framePosition < file.length {
            let start = Int(file.framePosition)
            do { try file.read(into: buffer) } catch { break }
            guard buffer.frameLength > 0 else { break }
            for i in 0..<Int(buffer.frameLength) {
                let bin = min(count - 1, (start + i) * count / length)
                result[bin] = max(result[bin], abs(samples[i]))
            }
        }
        let peak = max(0.001, result.max() ?? 0)
        return result.map { CGFloat(sqrt($0 / peak)) }
    }
}
