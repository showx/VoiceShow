// Build as a separate test executable with the same resources as VoiceShow.
import AVFoundation
import Foundation
import Synchronization

@main
enum EngineSmoke {
    static func main() async {
        do {
            try textAndWaveform()
            try await readings()
            print("PASS segmentation, nine presets, WAV assembly, retake isolation and cancellation")
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw SpeechError(message) }
    }

    static func textAndWaveform() throws {
        for script in [
            "  现在出发！\r\n\r\n看见了吗？   “我看见了。”  \n",
            "The fare is 3.50.   The train is here!\n下一班车马上就到。",
            "……\n清晨，街头一片宁静。\n\n！\n",
            String(repeating: "天刚亮，面包就出炉了，", count: 60),
            String(repeating: "风", count: 2000)
        ] {
            let parts = try LinePlan.split(script)
            try check(parts.lines.allSatisfy { (1...46).contains($0.text.count) }, "片段长度")
            try check(parts.lines.map { $0.separator + $0.text }.joined() + parts.tail == script, "原稿复原")
        }
        let english = try LinePlan.split("The fare is 3.50.   The train is here!")
        try check(english.lines.map(\.text) == ["The fare is 3.50.", "The train is here!"], "英文和小数分句")
        for text in [" ", "🎧……。", String(repeating: "风", count: 2001), String(repeating: "雨\n", count: 129)] {
            if (try? LinePlan.split(text)) != nil { throw SpeechError("未拒绝无效文稿") }
        }
        for samples: [Float] in [[], [0, 0], [.infinity], [.nan], [-1.5]] {
            if (try? SpeechSamples(samples[...])) != nil { throw SpeechError("未拒绝无效波形") }
        }

        let zeros = [Float](repeating: 0, count: 12_000)
        let raw = zeros + [Float](repeating: 0.2, count: 8_009) + zeros
        let samples = try SpeechSamples(raw[...])
        let clips = try LinePlan.split("你好。明天见。\n晚安。").lines.map {
            try Clip(line: $0, samples: samples, target: samples.level, seed: 42)
        }
        let recording = try Recording(voice: .vivian, pieces: clips, tail: "", target: samples.level)
        try verifyWAV(recording)
        let starts = recording.clips.map(\.start)
        try check(starts[2] - starts[1] > starts[1], "换段间隔应长于句间间隔")
        try Data().write(to: clips[0].url)
        if (try? Recording(voice: .vivian, pieces: clips, tail: "", target: samples.level)) != nil {
            throw SpeechError("未拒绝损坏的片段文件")
        }
    }

    static func verifyWAV(_ recording: Recording) throws {
        let file = try AVAudioFile(forReading: recording.url)
        try check(file.fileFormat.sampleRate == 24_000 && file.fileFormat.channelCount == 1, "采样格式")
        let mix = try Data(contentsOf: recording.url)
        let frames = Int((recording.duration * 24_000).rounded())
        try check(file.length == frames && mix.count == 44 + 2 * frames, "文件长度")
        var cursor = 44
        for clip in recording.clips {
            let wav = try Data(contentsOf: clip.url)
            let offset = 44 + Int((clip.start * 24_000).rounded()) * 2
            let end = offset + wav.count - 44
            try check(offset >= cursor && end > offset && end <= mix.count, "片段起止位置")
            try check(mix[cursor..<offset].allSatisfy { $0 == 0 }, "片段交界应为静音")
            try check(wav.dropFirst(44) == mix[offset..<end] && wav.dropFirst(44).contains { $0 != 0 },
                      "拼接时不应丢失尾部数据或更改样本")
            cursor = end
        }
        try check(cursor == mix.count, "结尾样本")
    }

    static func readings() async throws {
        let engine = SpeechEngine.shared
        let script = "  天刚亮，街角的面包店就开门了。 空气里飘着黄油的香味。\n\n明天我们再来吧！\n"
        let progress = Mutex<[Int]>([])
        let original = try await engine.generate(text: script, voice: .vivian) { done, _ in
            progress.withLock { $0.append(done) }
        }
        try check(progress.withLock { $0 } == [0, 1, 2, 3] && original.text == script, "文稿或进度")
        try verifyWAV(original)
        let before = try Data(contentsOf: original.url)
        let replacement = "店里传来一阵笑声。"
        let revised = try await engine.retake(original, index: 1, text: replacement) { _, _ in }
        try verifyWAV(revised)
        let expected = script.replacingOccurrences(of: original.clips[1].text, with: replacement)
        try check(revised.text == expected && revised.voice == original.voice, "局部编辑未保留文稿或音色")
        for index in original.clips.indices {
            try check((revised.clips[index].url == original.clips[index].url) == (index != 1), "替换范围")
        }
        for (index, text) in [(-1, "你好"), (3, "你好"), (0, " "), (1, "甲\n乙"), (2, String(repeating: "雨", count: 47))] {
            let invalid = try? await engine.retake(original, index: index, text: text) { _, _ in }
            try check(invalid == nil, "未拒绝无效重做")
        }
        let cancelled = Task {
            try await engine.retake(original, index: 1, text: replacement) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await cancelled.value
            throw SpeechError("取消后不应生成新录音")
        } catch is CancellationError {}
        try check(try Data(contentsOf: original.url) == before, "取消、失败和重做后旧录音需要保持不变")
        for preset in Preset.allCases where preset != .vivian {
            let text: String
            switch preset {
            case .anna: text = "雨が止みましたね。"
            case .sohee: text = "비가 그쳤네요."
            case .ryan, .aiden: text = "The rain has stopped."
            default: text = "窗外的雨停了。"
            }
            let result = try await engine.generate(text: text, voice: preset) { _, _ in }
            try check(result.voice == preset && result.clips.count == 1, "切换音色")
            try verifyWAV(result)
        }
    }
}
