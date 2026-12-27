// xcrun swift Retake/checks/speech.swift dist/retake-results
// Optional host-only comparison. Uses installed zh_CN speech assets and prerecorded files.
import Foundation
import AVFoundation
import Speech

struct Manifest: Decodable {
    struct Take: Decodable { let seed: Int, file: String, newEnd: Int }
    let before, originalText, text, previousText, nextText: String
    let number, contextStart, contextEnd, start, end: Int
    let takes: [Take]
}
struct Word: Encodable {
    let text: String
    let start, end: Double
}
struct Edit: Encodable {
    let offset: Int
    let expected, heard: String
}
struct Join: Encodable {
    let sample, offset: Int
    let left, right: String
    let exact, hasDeletion: Bool
    let edits: [Edit]
    let leftWord, rightWord: Word?
}
struct Check: Encodable {
    let file: String
    let seed: Int?
    let contextStart, contextEnd: Int
    let text, transcript: String
    let exact: Bool
    let editDistance: Int
    let edits: [Edit]
    let joins: [Join]
}
struct Report: Encodable {
    let method = "On-device zh_CN recognition of three sentences. Sample indices use 24 kHz; word times are estimated absolute seconds within each full WAV. Text offsets are zero-based after dropping punctuation and whitespace. Each join checks three characters on each side. Empty heard denotes deletion, empty expected insertion. ASR differences require listening."
    let number: Int
    let before: Check
    let takes: [Check]
}

func normalized(_ text: String) -> [Character] {
    Array(text.filter { !$0.isPunctuation && !$0.isWhitespace })
}

// Preserve reference-to-recognition indices even when a character is missed.
func align(_ a: [Character], _ b: [Character]) -> (edits: [Edit], mapping: [Int?]) {
    let width = b.count + 1
    var costs = [Int](repeating: 0, count: width * (a.count + 1))
    for j in 0...b.count { costs[j] = j }
    for i in a.indices {
        costs[(i+1)*width] = i + 1
        for j in b.indices {
            let k = (i+1)*width + j + 1
            costs[k] = min(costs[k-width-1] + (a[i] == b[j] ? 0 : 1),
                           costs[k-width] + 1, costs[k-1] + 1)
        }
    }
    var i = a.count, j = b.count
    var edits = [Edit](), mapping = [Int?](repeating: nil, count: i)
    while i > 0 || j > 0 {
        let k = i*width+j
        if i > 0 && j > 0 && costs[k] == costs[k-width-1] + (a[i-1] == b[j-1] ? 0 : 1) {
            i -= 1
            j -= 1
            mapping[i] = j
            if a[i] != b[j] {
                edits.append(Edit(offset: i, expected: String(a[i]), heard: String(b[j])))
            }
        } else if i > 0 && costs[k] == costs[k-width]+1 {
            i -= 1
            edits.append(Edit(offset: i, expected: String(a[i]), heard: ""))
        } else {
            j -= 1
            edits.append(Edit(offset: i, expected: "", heard: String(b[j])))
        }
    }
    return (edits.reversed(), mapping)
}

// Avoid writing intermediate clips beside the full WAVs. Keep frame indices exact.
func extract(_ source: URL, _ range: Range<Int>, to output: URL) throws {
    let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatInt16, interleaved: true)
    let format = input.processingFormat
    guard format.sampleRate == 24000, format.channelCount == 1, range.lowerBound >= 0,
          range.upperBound <= input.length,
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24000)
    else { throw CocoaError(.fileReadCorruptFile) }
    input.framePosition = AVAudioFramePosition(range.lowerBound)
    let file = try AVAudioFile(forWriting: output, settings: format.settings,
                               commonFormat: .pcmFormatInt16, interleaved: true)
    var remaining = range.count
    while remaining > 0 {
        try input.read(into: buffer, frameCount: AVAudioFrameCount(min(24000, remaining)))
        guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        try file.write(from: buffer)
        remaining -= Int(buffer.frameLength)
    }
    file.close()
}

func recognize(_ clip: URL, locale: Locale, base: Double) async throws -> (String, [Word?]) {
    let module = SpeechTranscriber(locale: locale, preset: .timeIndexedTranscriptionWithAlternatives)
    let analyzer = SpeechAnalyzer(modules: [module])
    let file = try AVAudioFile(forReading: clip)
    let reader = Task {
        var text = "", stamps = [Word?]()
        for try await result in module.results {
            for run in result.text.runs {
                let phrase = String(result.text[run.range].characters)
                text += phrase
                let tokens = normalized(phrase)
                var stamp: Word?
                if let time = run.audioTimeRange, time.start.seconds.isFinite, time.end.seconds.isFinite {
                    stamp = Word(text: String(tokens), start: base + time.start.seconds, end: base + time.end.seconds)
                }
                stamps.append(contentsOf: repeatElement(stamp, count: tokens.count))
            }
        }
        return (text, stamps)
    }
    do {
        _ = try await analyzer.analyzeSequence(from: file)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await reader.value
    } catch {
        reader.cancel()
        await analyzer.cancelAndFinishNow()
        throw error
    }
}

func compare(_ root: URL, locale: Locale) async throws {
    let data = try Data(contentsOf: root.appendingPathComponent("report.json"))
    let m = try JSONDecoder().decode(Manifest.self, from: data)
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    guard m.contextStart >= 0, m.contextStart < m.start, m.start < m.end, m.end < m.contextEnd
    else { throw CocoaError(.fileReadCorruptFile) }

    func check(_ name: String, text: String, end: Int, seed: Int?) async throws -> Check {
        let source = root.appendingPathComponent(name).standardizedFileURL.resolvingSymlinksInPath()
        guard source.path.hasPrefix(root.path + "/"), source.pathExtension.lowercased() == "wav",
              end > m.start, end <= Int.max - (m.contextEnd-m.end)
        else { throw CocoaError(.fileReadInvalidFileName) }
        let contextEnd = end + (m.contextEnd - m.end)
        let url = temp.appendingPathComponent(UUID().uuidString + ".wav")
        try extract(source, m.contextStart..<contextEnd, to: url)
        let (transcript, stamps) = try await recognize(url, locale: locale, base: Double(m.contextStart)/24000)
        let script = m.previousText + text + m.nextText
        let a = normalized(script), b = normalized(transcript)
        let first = normalized(m.previousText).count
        let second = first + normalized(text).count
        guard first > 0, second > first, second < a.count, b.count == stamps.count
        else { throw CocoaError(.fileReadCorruptFile) }
        let (edits, mapping) = align(a, b)
        func join(_ offset: Int, _ sample: Int) -> Join {
            let region = max(0, offset-3)..<min(a.count, offset+3)
            let near = edits.filter { region.contains($0.offset) }
            func word(_ i: Int) -> Word? { mapping[i].flatMap { stamps[$0] } }
            return Join(sample: sample, offset: offset, left: String(a[region.lowerBound..<offset]),
                        right: String(a[offset..<region.upperBound]), exact: near.isEmpty,
                        hasDeletion: near.contains { $0.heard.isEmpty }, edits: near,
                        leftWord: (region.lowerBound..<offset).compactMap(word).last,
                        rightWord: (offset..<region.upperBound).compactMap(word).first)
        }
        print(name, "edits", edits.count, transcript)
        return Check(file: name, seed: seed, contextStart: m.contextStart, contextEnd: contextEnd,
                     text: script, transcript: transcript, exact: edits.isEmpty, editDistance: edits.count,
                     edits: edits, joins: [join(first, m.start), join(second, end)])
    }
    let before = try await check(m.before, text: m.originalText, end: m.end, seed: nil)
    var takes = [Check]()
    for take in m.takes {
        takes.append(try await check(take.file, text: m.text, end: take.newEnd, seed: take.seed))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let report = Report(number: m.number, before: before, takes: takes)
    try encoder.encode(report).write(to: root.appendingPathComponent("speech.json"), options: .atomic)
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: xcrun swift Retake/checks/speech.swift dist/retake-results\n".utf8))
    exit(2)
}
guard let locale = await SpeechTranscriber.installedLocales.first(where: { $0.identifier == "zh_CN" }) else {
    FileHandle.standardError.write(Data("本机未安装简体中文离线听写模型，已跳过。\n".utf8))
    exit(2)
}
do {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try await compare(root.standardizedFileURL.resolvingSymlinksInPath(), locale: locale)
} catch {
    FileHandle.standardError.write(Data("Speech check failed: \(error)\n".utf8))
    exit(1)
}
