// swiftc Longform/{Segment,Assembly}.swift Longform/checks/segments.swift -o .build/segments && .build/segments
import Foundation
import AVFoundation
struct ProbeError: Error { let message: String; init(_ message: String) { self.message = message } }
enum Probe { static let sampleRate = 24000 }

@main enum Verification {
    static func main() throws {
        let essay = try String(contentsOfFile: "Longform/essay.txt", encoding: .utf8)
        for (script, grouped, count) in [(essay, true, 24), (essay, false, 48),
            ("你好！\n\n这是下一段。", true, 2), ("他问：“真的吗？”然后挥了挥手。", false, 2),
            ("今天很冷。明天呢？\n去河边吧。", true, 2)] {
            let chunks = try Segment.split(script, grouped: grouped)
            precondition(chunks.count == count)
            precondition(chunks.map(\.text).joined() == script.filter { !$0.isNewline })
        }
        for script in [String(repeating: "风", count: 2000), String(repeating: "天亮了，太阳出来了，", count: 40)] {
            let chunks = try Segment.split(script, grouped: true)
            precondition(chunks.allSatisfy { (1...46).contains($0.text.count) })
            precondition(chunks.map(\.text).joined() == script)
        }
        for invalid in ["\n  ", String(repeating: "雨", count: 2001), String(repeating: "风\n", count: 129)] {
            do { _ = try Segment.split(invalid, grouped: true); fatalError("Should reject") }
            catch is ProbeError {}
        }

        // A partial block used to lose tail samples when read with AVAudioFile.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 192000)!
        buffer.frameLength = 192000
        let data = buffer.int16ChannelData![0]
        for i in 0..<192000 { data[i] = i % 2 == 1 ? 1300 : -1500 }
        let file = try AVAudioFile(forWriting: source, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
        file.close()
        let clip = Piece(segment: Segment(paragraph: 1, text: "风"), index: 0, sampleCount: 192000, url: source)
        let result = try assemble([clip], output: folder.appendingPathComponent("mix.wav"))
        precondition(result.rawSamples == 192000 && result.samples == 192000)
        let bytes = try Data(contentsOf: URL(fileURLWithPath: result.rawPath))
        let input = try Data(contentsOf: source)
        precondition(bytes == input)
        try input.dropLast(2).write(to: source)
        do { _ = try assemble([clip], output: folder.appendingPathComponent("mix.wav")); fatalError("Should reject truncated input") }
        catch is ProbeError {}
        print("PASS segment boundaries, text preservation, input bounds, 192000 PCM frames and truncated WAV rejection")
    }
}
