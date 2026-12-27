import Foundation
import AVFoundation
import Metal
import Security

struct ProbeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Report: Codable {
    let id: String
    let text: String
    let seed: UInt32
    let model: String
    let speaker: String
    let speakerID: Int32
    let codecLanguage: String
    let languageID: Int32
    let reusedWeights: Bool
    let processID: Int32
    let device: String
    let os: String
    let sandbox: Bool
    let networkClient: Bool
    let outsideReadErrno: Int32?
    let tokens: Int
    let loadSeconds: Double
    let talkSeconds: Double
    let decodeSeconds: Double
    let elapsedSeconds: Double
    let sampleRate: Int
    let sampleCount: Int
    let audioSeconds: Double
    let realTimeFactor: Double
    let rms: Double
    let peakMLXBytes: UInt64
    let output: String
}

enum Probe {
    static let example = "你好，欢迎使用语音工作室。今天的天气真不错！"
    static let resources = Bundle.main.resourceURL!
    static let directory = resources.appendingPathComponent("model")
    static let sampleRate = 24000
    private static let tokenizer = Result { try QwenTokenizer(directory: directory) }

    // The shell creates this harmless control next to the app. Test only
    // this exact path, never a user document. ENOENT does not count as denial.
    static func verifyIsolation() throws -> Int32 {
        let outside = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("outside-control.txt")
        let fd = open(outside.path, O_RDONLY)
        let code = errno
        if fd >= 0 {
            close(fd)
            throw ProbeError("沙盒外的对照文件可读，验证失败。")
        }
        guard code == EPERM || code == EACCES else {
            throw ProbeError("无法验证沙盒外的对照文件，errno = \(code)")
        }
        return code
    }

    static func render(text: String, seed: UInt32, test: Bool, voice: String? = nil,
                       language: String = "chinese", index: Int? = nil) throws -> Report {
        let start = ProcessInfo.processInfo.systemUptime
        guard let task = SecTaskCreateFromSelf(nil) else { throw ProbeError("无法检查应用签名。") }
        func entitled(_ key: String) -> Bool {
            SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? Bool == true
        }
        let sandbox = entitled("com.apple.security.app-sandbox")
        let network = entitled("com.apple.security.network.client")
        guard sandbox && !network else { throw ProbeError("沙盒或网络权限不符合离线验证要求。") }
        let denied = test ? try verifyIsolation() : nil
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw ProbeError("Metal 设备不可用。") }
        guard !text.isEmpty && text.utf8.count <= 512 else { throw ProbeError("请输入简短的测试文案。") }
        let config = try Data(contentsOf: directory.appendingPathComponent("config.json"))
        guard let info = try JSONSerialization.jsonObject(with: config) as? [String: Any],
              let kind = info["tts_model_type"] as? String,
              info["tts_model_size"] as? String == "0b6",
              let quant = info["quantization"] as? [String: Any], quant["bits"] as? Int == 4,
              quant["group_size"] as? Int == 64 else { throw ProbeError("仅支持 Qwen3-TTS 0.6B 4bit。") }
        guard let talker = info["talker_config"] as? [String: Any],
              let languages = talker["codec_language_id"] as? [String: Int] else {
            throw ProbeError("模型缺少语言配置。")
        }
        var speaker: Int32 = -1
        var codecLanguage = language
        if let voice {
            let key = voice.lowercased()
            guard kind == "custom_voice", let voices = talker["spk_id"] as? [String: Int],
                  let id = voices[key], (0..<3072).contains(id) else {
                throw ProbeError("模型缺少所选音色。")
            }
            speaker = Int32(id)
            if language == "chinese", let dialects = talker["spk_is_dialect"] as? [String: Any],
               let dialect = dialects[key] as? String { codecLanguage = dialect }
        } else if kind != "base" { throw ProbeError("请选择预置音色。") }
        guard let languageID = languages[codecLanguage], (2048..<2148).contains(languageID) else {
            throw ProbeError("模型不支持所选语言。")
        }
        let ids = try tokenizer.get().encode(text)
        guard (1...256).contains(ids.count) else { throw ProbeError("请缩短测试文案。") }
        var pcm = [Float](repeating: 0, count: 300 * 1920)
        let capacity = Int32(pcm.count)
        var stats = InferenceStats()
        var error = [CChar](repeating: 0, count: 1024)
        let status = qwen_render(resources.path, ids, Int32(ids.count), speaker, Int32(languageID), seed,
                                 &pcm, capacity, &stats, &error, 1024)
        guard status == 0 else { throw ProbeError(String(cString: error)) }
        let samples = pcm.prefix(Int(stats.samples))
        guard !samples.isEmpty, samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else {
            throw ProbeError("输出波形包含无效采样。")
        }
        let rms = sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count))
        guard rms > 0.001 else { throw ProbeError("生成结果接近静音。") }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("VoiceShowProbe")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var name = test ? "probe" : "preview"
        if let index { name += "-\(index)" }
        let wav = folder.appendingPathComponent(name + ".wav")
        try writeWAV(samples, to: wav)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let seconds = Double(samples.count) / Double(sampleRate)
        let report = Report(id: UUID().uuidString, text: text, seed: seed,
                            model: "Qwen3-TTS-12Hz-0.6B-\(kind == "base" ? "Base" : "CustomVoice")-4bit",
                            speaker: voice ?? "none", speakerID: speaker, codecLanguage: codecLanguage,
                            languageID: Int32(languageID), reusedWeights: stats.reusedWeights != 0,
                            processID: ProcessInfo.processInfo.processIdentifier, device: gpu.name,
                            os: ProcessInfo.processInfo.operatingSystemVersionString,
                            sandbox: sandbox, networkClient: network, outsideReadErrno: denied,
                            tokens: ids.count, loadSeconds: stats.loadSeconds, talkSeconds: stats.talkSeconds,
                            decodeSeconds: stats.decodeSeconds, elapsedSeconds: elapsed,
                            sampleRate: sampleRate, sampleCount: samples.count, audioSeconds: seconds,
                            realTimeFactor: elapsed / seconds, rms: rms, peakMLXBytes: stats.peakBytes,
                            output: wav.path)
        guard test else { return report }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(report)
        try data.write(to: folder.appendingPathComponent(name + ".json"), options: .atomic)
        print(String(decoding: data, as: UTF8.self))
        fflush(stdout)
        return report
    }

    static func writeWAV(_ samples: ArraySlice<Float>, to url: URL) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate),
                                         channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.int16ChannelData?[0] else { throw ProbeError("无法创建音频缓冲区。") }
        buffer.frameLength = buffer.frameCapacity
        for (i, sample) in samples.enumerated() { channel[i] = Int16((sample * 32767).rounded()) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
        file.close()
    }
}
