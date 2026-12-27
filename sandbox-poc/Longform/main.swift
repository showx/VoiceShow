import Foundation

struct NarrationResult: Sendable {
    let audio, raw: URL
    let duration: Double
    let segments, paragraphs: Int
    let paragraphStarts: [Double]
}

enum LongNarration {
    static func generate(text: String, progress: @escaping @Sendable (Int, Int) -> Void) throws -> NarrationResult {
        let book = try render(text: text, grouped: true, test: false, start: 0, name: "preview", progress: progress)
        return NarrationResult(audio: URL(fileURLWithPath: book.path), raw: URL(fileURLWithPath: book.rawPath),
                               duration: Double(book.samples) / Double(Probe.sampleRate),
                               segments: book.regions.count, paragraphs: book.starts.count, paragraphStarts: book.starts)
    }

    static func render(text: String, grouped: Bool, test: Bool, start: Int, name: String,
                       progress: @Sendable (Int, Int) -> Void) throws -> Assembly {
        var plan = try Segment.split(text, grouped: grouped)
        var pieces: [Piece] = []
        while pieces.count < plan.count {
            try Task.checkCancellation()
            let next = plan[pieces.count]
            let index = pieces.count + start
            progress(pieces.count, plan.count)
            do {
                let report = try autoreleasepool {
                    try Probe.render(text: next.text, seed: 42, test: test, voice: "Vivian", index: index)
                }
                pieces.append(Piece(segment: next, index: index, sampleCount: report.sampleCount, url: URL(fileURLWithPath: report.output)))
            } catch let error as ProbeError where error.message.contains("No end token") && next.text.count > 12 && plan.count < 128 {
                // The model stops at 24 s. Retry the same content in two smaller pieces.
                plan.replaceSubrange(pieces.count...pieces.count, with: next.halves())
            }
        }
        progress(pieces.count, plan.count)
        try Task.checkCancellation()
        let folder = pieces[0].url.deletingLastPathComponent()
        let url = folder.appendingPathComponent(name + ".wav")
        return try assemble(pieces, output: url)
    }
}

if CommandLine.arguments.dropFirst().first == "--experiment" {
    do {
        guard let url = Bundle.main.url(forResource: "essay", withExtension: "txt") else {
            throw ProbeError("找不到测试文稿。")
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        let grouped = try LongNarration.render(text: text, grouped: true, test: true, start: 0, name: "vivian") { _, _ in }
        let single = try LongNarration.render(text: text, grouped: false, test: true, start: grouped.regions.count, name: "single") { _, _ in }
        let data = try JSONEncoder().encode(["grouped": grouped, "single": single])
        print(String(decoding: data, as: UTF8.self))
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
    }
} else {
    LongformApp.main()
}
