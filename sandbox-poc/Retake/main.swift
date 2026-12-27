import Foundation

struct Line: Codable, Sendable {
    let number, paragraph: Int
    let text: String
    let lower, upper: Int
    var start: Double { Double(lower) / Double(hz) }
    var end: Double { Double(upper) / Double(hz) }
}

struct ClipBook: Sendable {
    let audio: URL
    let sentences: [Line]
    let source: [Int16]
}

struct Replacement: Sendable, Encodable {
    let audio: URL
    let start, end, elapsed, gainDB: Double
    let newEnd: Int
}

enum Retake {
    static func load() throws -> ClipBook {
        let folder = Probe.resources
        let url = folder.appendingPathComponent("original.wav")
        let lines = try JSONDecoder().decode([Line].self, from: Data(contentsOf: folder.appendingPathComponent("lines.json")))
        var cursor = 0
        for (i, line) in lines.enumerated() {
            guard line.number == i+1, line.lower == cursor, line.upper > cursor else { throw ProbeError("句界信息无效。") }
            cursor = line.upper
        }
        guard lines.count == 48 else { throw ProbeError("示例句子不完整。") }
        return ClipBook(audio: url, sentences: lines, source: try PCM.read(url, count: cursor))
    }

    static func generate(book: ClipBook, number: Int, text: String, seed: UInt32,
                         testIndex: Int? = nil) throws -> Replacement {
        let began = ProcessInfo.processInfo.systemUptime
        guard (1...book.sentences.count).contains(number), text.contains(where: { $0.isLetter || $0.isNumber }),
              !text.contains(where: { $0.isNewline }), text.count <= 46 else { throw ProbeError("请输入不超过 46 字的一句文案。") }
        let line = book.sentences[number - 1]
        // Only this text is passed to Qwen. All other samples are copied from the master.
        let run = try Probe.render(text: text, seed: seed, test: testIndex != nil, voice: "Vivian", index: testIndex)
        let source = URL(fileURLWithPath: run.output)
        let fresh = try PCM.read(source, count: run.sampleCount)
        let edit = try Edit(original: book.source, lines: book.sentences, index: number-1, fresh: fresh)
        let url = source.deletingLastPathComponent().appendingPathComponent(testIndex == nil ? "replacement.wav" : "take-\(seed).wav")
        var full = book.source
        full.replaceSubrange(line.lower..<line.upper, with: edit.pcm)
        try PCM.write(full, to: url)
        let end = line.lower + edit.pcm.count
        return Replacement(audio: url, start: line.start, end: Double(end)/Double(hz),
                           elapsed: ProcessInfo.processInfo.systemUptime - began, gainDB: edit.gainDB, newEnd: end)
    }
}

if CommandLine.arguments.dropFirst().first == "--experiment" {
    do {
        let book = try Retake.load()
        let line = book.sentences[23]
        for (i, seed) in [UInt32(42), 137, 2026].enumerated() {
            let take = try autoreleasepool {
                try Retake.generate(book: book, number: line.number, text: line.text, seed: seed, testIndex: i)
            }
            print(String(decoding: try JSONEncoder().encode(take), as: UTF8.self))
        }
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8))
        exit(1)
    }
} else {
    RetakeApp.main()
}
