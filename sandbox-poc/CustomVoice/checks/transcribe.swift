// Optional host-side check. Reads only generated files. No microphone or model download.
import Foundation
import AVFoundation
import Speech

struct Record: Decodable {
    let file: String
    let speaker: String
    let text: String
    let seed: UInt32
}
struct Manifest: Decodable { let runs: [Record] }

func transcribe(_ file: URL, locale: Locale) async throws -> String {
    let module = SpeechTranscriber(locale: locale, preset: .transcription)
    let analyzer = SpeechAnalyzer(modules: [module])
    let audio = try AVAudioFile(forReading: file)
    let task = Task {
        var transcript = ""
        for try await result in module.results {
            transcript += String(result.text.characters)
        }
        return transcript
    }
    do {
        _ = try await analyzer.analyzeSequence(from: audio)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await task.value
    } catch {
        task.cancel()
        await analyzer.cancelAndFinishNow()
        throw error
    }
}

guard let locale = await SpeechTranscriber.installedLocales.first(where: { $0.identifier == "zh_CN" }) else {
    FileHandle.standardError.write(Data("本机没有安装简体中文听写模型，跳过此项。\n".utf8))
    exit(2)
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let data = try Data(contentsOf: directory.appendingPathComponent("report.json"))
let report = try JSONDecoder().decode(Manifest.self, from: data)
var transcripts = [String: String]()
var seen = Set<String>()
for row in report.runs {
    guard row.file == (row.file as NSString).lastPathComponent, row.file.hasSuffix(".wav"),
          seen.insert("\(row.speaker)/\(row.seed)/\(row.text)").inserted else { continue }
    let result = try await transcribe(directory.appendingPathComponent(row.file), locale: locale)
    transcripts[row.file] = result
    print(row.file, result)
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
try encoder.encode(transcripts).write(to: directory.appendingPathComponent("transcripts.json"), options: .atomic)
