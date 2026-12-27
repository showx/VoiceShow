import Foundation
import Metal

struct SpeechError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Shared Segment.split also uses this error in the independent long-form app.
typealias ProbeError = SpeechError

struct LinePlan: Sendable {
    let text: String
    let paragraph: Int
    let separator: String

    static func validate(_ text: String) throws {
        guard text.utf8.count <= 16_384, text.count <= 2_000 else {
            throw SpeechError("文稿过长，请分成 2000 字以内的几篇生成。")
        }
        guard text.rangeOfCharacter(from: .alphanumerics) != nil else {
            throw SpeechError("请输入要朗读的文字。")
        }
    }

    static func split(_ script: String) throws -> (lines: [Self], tail: String) {
        try validate(script)
        let source = Array(script)
        // Segment already handles Chinese stops and closing quotes. Mark ASCII
        // end stops only when followed by space, preserving prices and URLs.
        var marked = source
        for i in source.indices where source[i] == "." &&
            (i + 1 == source.count || source[i + 1].isWhitespace) {
            marked[i] = "。"
        }
        let units = try Segment.split(String(marked), grouped: false)
        var lines = [Self]()
        var cursor = 0, previousEnd = 0
        for unit in units {
            let content = unit.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if content.isEmpty { continue }
            while cursor < source.count && source[cursor].isWhitespace { cursor += 1 }
            let end = cursor + content.count
            guard end <= source.count, String(marked[cursor..<end]) == content else {
                throw SpeechError("文稿含特殊空白字符，请删除后再试。")
            }
            if content.rangeOfCharacter(from: .alphanumerics) != nil {
                lines.append(Self(text: String(source[cursor..<end]), paragraph: unit.paragraph,
                                  separator: String(source[previousEnd..<cursor])))
                previousEnd = end
            }
            cursor = end
        }
        guard !lines.isEmpty else { throw SpeechError("请输入要朗读的文字。") }
        return (lines, String(source[previousEnd...]))
    }

    // Retry an utterance that exceeded the model's 24-second limit. Keep
    // whitespace separate so editing either half leaves its neighbours intact.
    func subdivided() -> [Self]? {
        guard text.count > 12 else { return nil }
        let parts = Segment(paragraph: paragraph, text: text).halves()
        let left = parts[0].text.trimmingCharacters(in: .whitespaces)
        let right = parts[1].text.trimmingCharacters(in: .whitespaces)
        guard [left, right].allSatisfy({ $0.rangeOfCharacter(from: .alphanumerics) != nil }) else { return nil }
        let gap = String(text.dropFirst(left.count).dropLast(right.count))
        return [Self(text: left, paragraph: paragraph, separator: separator),
                Self(text: right, paragraph: paragraph, separator: gap)]
    }
}

private struct VoiceModel {
    let resources: URL
    let tokenizer: QwenTokenizer
    let speakers: [String: Int]
    let languages: [String: Int]
    let dialects: [String: String]

    init() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw SpeechError("无法使用 Metal 图形处理器，请在支持 Metal 的 Mac 上重试。")
        }
        guard let root = Bundle.main.resourceURL else { throw SpeechError("找不到应用资源。") }
        let directory = root.appendingPathComponent("model")
        let data = try Data(contentsOf: directory.appendingPathComponent("config.json"))
        guard let info = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              info["tts_model_type"] as? String == "custom_voice",
              info["tts_model_size"] as? String == "0b6",
              let quant = info["quantization"] as? [String: Any],
              quant["bits"] as? Int == 4, quant["group_size"] as? Int == 64,
              let talker = info["talker_config"] as? [String: Any],
              let languages = talker["codec_language_id"] as? [String: Int],
              let speakers = talker["spk_id"] as? [String: Int],
              let dialects = talker["spk_is_dialect"] as? [String: Any] else {
            throw SpeechError("内置语音模型配置不完整，请重新安装应用。")
        }
        self.resources = root
        self.tokenizer = try QwenTokenizer(directory: directory)
        self.speakers = speakers
        self.languages = languages
        self.dialects = dialects.compactMapValues { $0 as? String }
    }

    enum Limit: Error { case reached }

    func render(_ text: String, voice: Preset, seed: UInt32) throws -> SpeechSamples {
        let key = voice.rawValue.lowercased()
        let language: String
        switch voice {
        case .ryan, .aiden: language = "english"
        case .anna: language = "japanese"
        case .sohee: language = "korean"
        default: language = dialects[key] ?? "chinese"
        }
        guard let speaker = speakers[key], (0..<3072).contains(speaker),
              let codec = languages[language], (2048..<2148).contains(codec) else {
            throw SpeechError("无法加载所选音色，请重新安装应用。")
        }
        guard text.utf8.count <= 512 else { throw Limit.reached }
        let tokens = try tokenizer.encode(text)
        guard (1...256).contains(tokens.count) else { throw Limit.reached }
        var samples = [Float](repeating: 0, count: 300 * 1920)
        let capacity = Int32(samples.count)
        var stats = InferenceStats()
        var error = [CChar](repeating: 0, count: 1024)
        try Task.checkCancellation()
        let status = qwen_render(resources.path, tokens, Int32(tokens.count), Int32(speaker),
                                 Int32(codec), seed, &samples, capacity, &stats, &error, 1024)
        try Task.checkCancellation()
        guard status == 0 else {
            let reason = String(decoding: error.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if reason.contains("No end token") { throw Limit.reached }
            if reason.contains("Empty utterance") { throw SpeechError("没有生成语音，请调整片段文字或标点后重试。") }
            throw SpeechError("语音生成失败，请关闭占用内存较多的应用后重试。")
        }
        guard stats.samples > 0 && stats.samples <= capacity else { throw SpeechError("语音采样长度异常。") }
        return try SpeechSamples(samples.prefix(Int(stats.samples)))
    }
}

// qwen_render shares the loaded model and random state. Keep every render on
// this actor, with no suspension between starting a job and finishing its WAV.
actor SpeechEngine {
    static let shared = SpeechEngine()
    private var model: VoiceModel?
    private init() {}

    private func synthesize(_ line: LinePlan, voice: Preset, seed: UInt32) throws -> SpeechSamples {
        try Task.checkCancellation()
        if model == nil { model = try VoiceModel() }
        guard let model else { throw SpeechError("无法载入语音模型。") }
        return try autoreleasepool { try model.render(line.text, voice: voice, seed: seed) }
    }

    func generate(text: String, voice: Preset, progress: @Sendable (Int, Int) -> Void) async throws -> Recording {
        try Task.checkCancellation()
        var (plan, tail) = try LinePlan.split(text)
        var takes = [SpeechSamples]()
        while takes.count < plan.count {
            let i = takes.count
            progress(i, plan.count)
            do {
                takes.append(try synthesize(plan[i], voice: voice, seed: 42))
            } catch VoiceModel.Limit.reached {
                guard plan.count < 128, let halves = plan[i].subdivided() else {
                    throw SpeechError("第 \(i + 1) 个片段过长，请缩短文字或增加标点。")
                }
                plan.replaceSubrange(i...i, with: halves)
            }
        }
        let reference = takes.map(\.level).sorted()[takes.count / 2]
        let pieces = try zip(plan, takes).map { line, take in
            try Task.checkCancellation()
            return try Clip(line: line, samples: take, target: reference, seed: 42)
        }
        let result = try Recording(voice: voice, pieces: pieces, tail: tail, target: reference)
        progress(pieces.count, pieces.count)
        try Task.checkCancellation()
        return result
    }

    func retake(_ original: Recording, index: Int, text: String,
                progress: @Sendable (Int, Int) -> Void) async throws -> Recording {
        try Task.checkCancellation()
        guard original.clips.indices.contains(index) else { throw SpeechError("请选择要重做的片段。") }
        guard text.utf8.count <= 512, text.count <= 46, !text.contains(where: \.isNewline) else {
            throw SpeechError("请将片段控制在一行、46 字以内。")
        }
        let cleaned = text.trimmingCharacters(in: .whitespaces)
        try LinePlan.validate(cleaned)
        var clips = original.clips
        let old = clips[index]
        let line = LinePlan(text: cleaned, paragraph: old.paragraph, separator: old.line.separator)
        var script = clips.map(\.line)
        script[index] = line
        try LinePlan.validate(script.map { $0.separator + $0.text }.joined() + original.tail)
        progress(0, 1)
        // A second read should offer an alternative even when the words are unchanged.
        let seed = old.seed &+ 1
        do {
            let take = try synthesize(line, voice: original.voice, seed: seed)
            clips[index] = try Clip(line: line, samples: take, target: original.target, seed: seed)
        } catch VoiceModel.Limit.reached {
            throw SpeechError("这个片段朗读超过上限，请缩短文字再试。")
        }
        let result = try Recording(voice: original.voice, pieces: clips, tail: original.tail, target: original.target)
        progress(1, 1)
        try Task.checkCancellation()
        return result
    }
}
