import Foundation

struct Utterance: Codable, Sendable {
    let voice: Preset
    let language: Language
    let text: String
    let seed: UInt32

    func render(index: Int, test: Bool) throws -> Report {
        try Probe.render(text: text, seed: seed, test: test, voice: voice.rawValue,
                         language: language.rawValue, index: index)
    }
}

// A single process reads the whole comparison. It never accepts a model or output path.
if CommandLine.arguments.dropFirst().first == "--batch" {
    do {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard input.count <= 128 * 1024 else { throw ProbeError("批量文案过大。") }
        let jobs = try JSONDecoder().decode([Utterance].self, from: input)
        guard (1...128).contains(jobs.count) else { throw ProbeError("请提交 1–128 条文案。") }
        for (index, job) in jobs.enumerated() {
            try autoreleasepool { _ = try job.render(index: index, test: true) }
        }
    } catch {
        FileHandle.standardError.write(Data((String(describing: error) + "\n").utf8))
        exit(1)
    }
} else {
    CustomVoiceApp.main()
}
