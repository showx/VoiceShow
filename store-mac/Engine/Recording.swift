import Foundation

private let rate = 24_000
private let frame = rate / 100 // 10 ms

struct SpeechSamples {
    private let data: [Int16]
    private let peak: Double
    let level: Double
    let leading, trailing: Int

    init(_ samples: ArraySlice<Float>) throws {
        guard !samples.isEmpty, samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else {
            throw SpeechError("语音含无效采样，请重新生成。")
        }
        let pcm = samples.map { Int16(($0 * 32767).rounded()) }
        var levels = [Double]()
        var high = 0.0
        for i in stride(from: 0, to: pcm.count, by: frame) {
            let end = min(i + frame, pcm.count)
            var energy = 0.0
            for j in i..<end {
                let value = Double(pcm[j]) / 32768
                high = max(high, abs(value))
                energy += value * value
            }
            levels.append(energy / Double(end - i))
        }
        let threshold = max(1e-7, levels.sorted()[levels.count * 9 / 10] * 0.001)
        let active = levels.indices.filter { levels[$0] > threshold }
        guard let first = active.first, let last = active.last, high > 0.001 else {
            throw SpeechError("生成结果接近静音，请调整文字后重试。")
        }
        data = pcm
        peak = high
        leading = first * frame
        trailing = max(0, pcm.count - (last + 1) * frame)
        level = 10 * log10(active.reduce(0.0) { $0 + levels[$1] } / Double(active.count))
    }

    // Attenuate only at quiet edges. Keep all voiced frames at normal speed.
    var head: Int { min(leading, 16 * frame) }
    var tail: Int { min(trailing, 19 * frame) }

    func normalized(target: Double) -> [Int16] {
        let gain = min(pow(10, min(3, max(-3, target - level)) / 20), 0.97 / peak)
        let from = leading - head, end = data.count - trailing + tail
        let fade = min(12 * rate / 1000, head, tail)
        var output = Array(data[from..<end])
        for i in output.indices {
            let distance = min(i, output.count - 1 - i)
            let envelope = distance < fade ? (1 - cos(.pi * Double(distance) / Double(fade))) / 2 : 1
            output[i] = Int16((Double(output[i]) * gain * envelope).rounded())
        }
        return output
    }
}

// One owner per file, shared between recording revisions. Retaking a clip never
// modifies any previous file, even on cancellation or a failed disk write.
private final class TemporaryWave: Sendable {
    let url: URL
    let frames: Int

    private static func header(_ frames: Int) -> Data {
        var bytes = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        let size = UInt32(frames * 2)
        bytes.append(contentsOf: "RIFF".utf8)
        append(size + 36)
        bytes.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        bytes.append(contentsOf: "data".utf8)
        append(size)
        return bytes
    }

    init(frames: Int, write: (FileHandle) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceShow-\(UUID()).wav")
        try Self.header(frames).write(to: path, options: .withoutOverwriting)
        do {
            let handle = try FileHandle(forWritingTo: path)
            try handle.seekToEnd()
            try write(handle)
            guard try handle.offset() == 44 + frames * 2 else { throw SpeechError("音频写入不完整。") }
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: path)
            throw error
        }
        self.url = path
        self.frames = frames
    }

    func copyAudio(to handle: FileHandle) throws {
        let data = try Data(contentsOf: url)
        guard data.count == frames * 2 + 44, data.prefix(44) == Self.header(frames) else {
            throw SpeechError("片段文件已损坏，请重新生成。")
        }
        try handle.write(contentsOf: data.dropFirst(44))
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

struct Clip: Sendable {
    let line: LinePlan
    let seed: UInt32
    fileprivate let audio: TemporaryWave
    private let leading, trailing, head, tail: Int
    fileprivate var offset = 0

    var text: String { line.text }
    var paragraph: Int { line.paragraph }
    var start: Double { Double(offset) / Double(rate) }
    var url: URL { audio.url }
    var duration: Double { Double(audio.frames) / Double(rate) }

    init(line: LinePlan, samples: SpeechSamples, target: Double, seed: UInt32) throws {
        let pcm = samples.normalized(target: target)
        self.line = line
        self.seed = seed
        self.leading = samples.leading
        self.trailing = samples.trailing
        self.head = samples.head
        self.tail = samples.tail
        audio = try TemporaryWave(frames: pcm.count) { file in
            try pcm.withUnsafeBytes { try file.write(contentsOf: $0) }
        }
    }

    fileprivate func pause(after prior: Self) -> Int {
        let original = Double(prior.trailing + leading) / Double(rate)
        let target = paragraph != prior.paragraph ? min(0.95, max(0.80, 0.42 + original * 0.42))
                                                  : min(0.65, max(0.48, 0.18 + original * 0.40))
        return max(0, Int((target * Double(rate)).rounded()) - prior.tail - head)
    }
}

struct Recording: Sendable {
    let voice: Preset
    let clips: [Clip]
    let tail: String
    let target: Double
    private let audio: TemporaryWave

    var text: String { clips.map { $0.line.separator + $0.text }.joined() + tail }
    var url: URL { audio.url }
    var duration: Double { Double(audio.frames) / Double(rate) }

    init(voice: Preset, pieces: [Clip], tail: String, target: Double) throws {
        guard let first = pieces.first else { throw SpeechError("没有可用的音频。") }
        self.voice = voice
        self.tail = tail
        self.target = target
        var timeline = pieces
        var count = 0
        for i in timeline.indices {
            if i > 0 { count += timeline[i].pause(after: timeline[i - 1]) }
            timeline[i].offset = count
            count += timeline[i].audio.frames
        }
        self.clips = timeline
        if timeline.count == 1 {
            audio = first.audio
        } else {
            audio = try TemporaryWave(frames: count) { handle in
                var written = 0
                for clip in timeline {
                    try Task.checkCancellation()
                    try handle.write(contentsOf: Data(count: (clip.offset - written) * 2))
                    try clip.audio.copyAudio(to: handle)
                    written = clip.offset + clip.audio.frames
                }
            }
        }
    }
}
