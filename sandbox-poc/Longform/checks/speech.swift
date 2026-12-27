// Optional host-side check. Uses only installed zh_CN Speech assets and generated WAVs.
// From sandbox-poc: xcrun swift Longform/checks/speech.swift dist/long-results
import Foundation
import AVFoundation
import Speech

struct Row: Decodable {
    let file, text, variant: String
    let paragraph: Int
}
struct Manifest: Decodable { let runs: [Row] }
struct Stamp: Encodable {
    let text: String
    let start, end: Double
}
struct Recognition {
    var text = ""
    var first, last: Stamp?
}
struct Edit: Encodable, Hashable {
    // 0-based position in the reference after removing punctuation and spaces.
    // Empty expected = insertion before offset. Empty heard = deletion.
    let offset: Int
    let expected, heard: String
}
struct Result: Encodable {
    let file, text, transcript: String
    let first, last: Stamp?
    let paragraph: Int?
    let variant: String
    let characters, editDistance: Int
    let edits: [Edit]

    init(row: Row, heard: Recognition) {
        file = row.file
        variant = row.variant
        paragraph = row.paragraph > 0 ? row.paragraph : nil
        text = row.text
        transcript = heard.text
        first = heard.first
        last = heard.last
        let reference = normalize(text)
        characters = reference.count
        edits = differences(reference, normalize(transcript))
        editDistance = edits.count
    }
}
struct Summary: Encodable {
    var clips = 0, exact = 0, characters = 0, editDistance = 0
}
struct Join: Encodable {
    let leftFile, rightFile: String
    let paragraphBreak: Bool
    let offset: Int
    let left, right: String
    let sourceEdits, fullEdits, newEdits: [Edit]
}
struct Report: Encodable {
    let method = "zh_CN local SpeechTranscriber. Punctuation and whitespace removed. Offsets are zero-based in the normalized reference. Empty heard denotes an ASR deletion, empty expected an insertion. Each join covers three characters either side. Times are recognizer estimates in seconds, not acoustic boundaries. Differences require listening."
    let runs: [Result]
    let summary: [String: Summary]
    let full: Result
    let joins: [Join]
    let newDeletions: [Edit]
}

func normalize(_ text: String) -> [Character] {
    Array(text.filter { !$0.isWhitespace && !$0.isPunctuation })
}

// Levenshtein alignment. Keep two cost rows and one byte of traceback per cell.
func differences(_ a: [Character], _ b: [Character]) -> [Edit] {
    if a == b { return [] }
    let width = b.count + 1
    var path = [UInt8](repeating: 0, count: (a.count+1) * width)
    var prev = Array(0...b.count), curr = prev
    for i in a.indices {
        curr[0] = i + 1
        for j in b.indices {
            let sub = prev[j] + (a[i] == b[j] ? 0 : 1)
            let del = prev[j+1] + 1, ins = curr[j] + 1
            let best = min(sub, del, ins)
            curr[j+1] = best
            path[(i+1)*width + j+1] = sub == best ? 0 : (del == best ? 1 : 2)
        }
        swap(&prev, &curr)
    }
    var i = a.count, j = b.count
    var edits = [Edit]()
    while i > 0 || j > 0 {
        let step = path[i*width+j]
        if i == 0 || step == 2 {
            j -= 1
            edits.append(Edit(offset: i, expected: "", heard: String(b[j])))
        } else if j == 0 || step == 1 {
            i -= 1
            edits.append(Edit(offset: i, expected: String(a[i]), heard: ""))
        } else {
            i -= 1
            j -= 1
            if a[i] != b[j] {
                edits.append(Edit(offset: i, expected: String(a[i]), heard: String(b[j])))
            }
        }
    }
    return edits.reversed()
}

func recognize(_ url: URL, locale: Locale) async throws -> Recognition {
    let module = SpeechTranscriber(locale: locale, preset: .timeIndexedTranscriptionWithAlternatives)
    let analyzer = SpeechAnalyzer(modules: [module])
    let audio = try AVAudioFile(forReading: url)
    let task = Task {
        var out = Recognition()
        for try await result in module.results {
            out.text += String(result.text.characters)
            for run in result.text.runs {
                guard let time = run.audioTimeRange, time.start.seconds.isFinite, time.end.seconds.isFinite else { continue }
                let token = String(normalize(String(result.text[run.range].characters)))
                guard !token.isEmpty else { continue }
                let stamp = Stamp(text: token, start: time.start.seconds, end: time.end.seconds)
                if out.first == nil { out.first = stamp }
                out.last = stamp
            }
        }
        return out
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

func check(_ directory: URL, locale: Locale) async throws {
    let data = try Data(contentsOf: directory.appendingPathComponent("report.json"))
    let input = try JSONDecoder().decode(Manifest.self, from: data).runs
    let selected = input.filter { ["grouped", "single"].contains($0.variant) }
    let grouped = selected.filter { $0.variant == "grouped" }
    guard !grouped.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    let target = Row(file: "vivian.wav", text: grouped.map(\.text).joined(), variant: "full", paragraph: 0)
    var cache = [URL: Recognition]()
    var runs = [Result]()
    var summary = [String: Summary]()
    for row in selected + [target] {
        let url = directory.appendingPathComponent(row.file).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(directory.path + "/"), url.pathExtension.lowercased() == "wav" else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        if cache[url] == nil { cache[url] = try await recognize(url, locale: locale) }
        let sample = Result(row: row, heard: cache[url]!)
        runs.append(sample)
        var stats = summary[row.variant] ?? Summary()
        stats.clips += 1
        stats.exact += sample.edits.isEmpty ? 1 : 0
        stats.characters += sample.characters
        stats.editDistance += sample.editDistance
        summary[row.variant] = stats
    }
    let full = runs.removeLast()
    let sources = runs.filter { $0.variant == "grouped" }
    let reference = normalize(target.text)
    // Align the combined source transcripts to the same script so offsets are comparable.
    let sourceEdits = differences(reference, normalize(sources.map(\.transcript).joined()))
    let existing = Set(sourceEdits)
    var joins = [Join]()
    var offset = 0
    for (lhs, rhs) in zip(sources, sources.dropFirst()) {
        offset += lhs.characters
        let window = max(0, offset-3)..<min(reference.count, offset+3)
        let before = sourceEdits.filter { window.contains($0.offset) }
        let after = full.edits.filter { window.contains($0.offset) }
        joins.append(Join(leftFile: lhs.file, rightFile: rhs.file, paragraphBreak: lhs.paragraph != rhs.paragraph,
                          offset: offset, left: String(reference[window.lowerBound..<offset]),
                          right: String(reference[offset..<window.upperBound]), sourceEdits: before,
                          fullEdits: after, newEdits: after.filter { !existing.contains($0) }))
    }
    let report = Report(runs: runs, summary: summary, full: full, joins: joins,
                        newDeletions: full.edits.filter { $0.heard.isEmpty && !existing.contains($0) })
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(report).write(to: directory.appendingPathComponent("speech.json"), options: .atomic)
    for name in summary.keys.sorted() {
        let s = summary[name]!
        print(name, "exact clips", s.exact, "/", s.clips, "edits", s.editDistance, "/", s.characters)
    }
    print("Joins with new ASR differences", joins.filter { !$0.newEdits.isEmpty }.count, "/", joins.count)
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: xcrun swift Longform/checks/speech.swift dist/long-results\n".utf8))
    exit(2)
}
guard let locale = await SpeechTranscriber.installedLocales.first(where: { $0.identifier == "zh_CN" }) else {
    FileHandle.standardError.write(Data("本机未安装简体中文听写模型，已跳过。\n".utf8))
    exit(2)
}
do {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try await check(root.standardizedFileURL.resolvingSymlinksInPath(), locale: locale)
} catch {
    FileHandle.standardError.write(Data("Speech check failed: \(error)\n".utf8))
    exit(1)
}
