import AVFoundation
import Foundation

// All offsets are sample indices into 24 kHz mono PCM. End indices are exclusive.
private let rate = Probe.sampleRate
private let frame = rate / 100

struct Region: Codable {
    let paragraph, index: Int
    let sourceSamples, activeStart, activeEnd: Int
    let keepStart, keepEnd, rawOffset, offset, insertBefore, fadeSamples: Int
    let activeDB, gainDB, thresholdDB: Double
}

struct Assembly: Codable {
    let regions: [Region]
    let rawSamples, samples: Int
    let rawPath, path: String

    var starts: [Double] {
        regions.indices.compactMap { i in
            if i == 0 { return 0 }
            guard regions[i].paragraph != regions[i - 1].paragraph else { return nil }
            return Double(regions[i].offset) / Double(rate)
        }
    }
}

private struct Source {
    let data: [Int16]
    let start, end: Int
    let activeDB, thresholdDB, peak: Double

    // AVAudioFile may stop at a whole block boundary for the last short read.
    // Parse only the PCM16 RIFF files created by Probe, including padded JUNK chunks.
    private static func samples(_ piece: Piece) throws -> [Int16] {
        let file = try Data(contentsOf: piece.url)
        let invalid = ProbeError("分段 WAV 格式或实际采样数异常。")
        func tag(_ pos: Int) -> String { String(decoding: file[pos..<pos+4], as: UTF8.self) }
        func word(_ pos: Int) -> Int {
            Int(file[pos]) | (Int(file[pos+1]) << 8)
        }
        func size(_ pos: Int) -> Int { word(pos) | (word(pos+2) << 16) }
        guard file.count >= 12, tag(0) == "RIFF", tag(8) == "WAVE", size(4) == file.count - 8 else { throw invalid }
        var i = 12, formatOK = false
        while i + 8 <= file.count {
            let start = i + 8, length = size(i+4)
            guard start + length <= file.count else { throw invalid }
            if tag(i) == "fmt " {
                formatOK = length >= 16 && word(start) == 1 && word(start+2) == 1 &&
                           size(start+4) == rate && word(start+14) == 16
            } else if tag(i) == "data" {
                guard formatOK, length == piece.sampleCount * 2, length > 0 else { throw invalid }
                return file.withUnsafeBytes { raw in
                    (0..<piece.sampleCount).map {
                        Int16(littleEndian: raw.loadUnaligned(fromByteOffset: start + 2 * $0, as: Int16.self))
                    }
                }
            }
            i = start + length + length % 2
        }
        throw invalid
    }

    init(_ piece: Piece) throws {
        let pcm = try Source.samples(piece)
        var levels: [Double] = []
        var high = 0.0
        for i in stride(from: 0, to: pcm.count, by: frame) {
            let stop = min(i + frame, pcm.count)
            var energy = 0.0
            for j in i..<stop {
                let sample = Double(pcm[j]) / 32768
                high = max(high, abs(sample))
                energy += sample * sample
            }
            levels.append(energy / Double(stop - i))
        }
        // A relative floor handles the low-level room tone some generations contain.
        let loud = levels.sorted()[levels.count * 9 / 10]
        let threshold = max(1e-7, loud * 0.001)
        let active = levels.indices.filter { levels[$0] > threshold }
        guard let first = active.first, let last = active.last else { throw ProbeError("没有检测到有效语音。") }
        data = pcm
        peak = high
        start = first * frame
        end = min((last + 1) * frame, pcm.count)
        thresholdDB = 10 * log10(threshold)
        activeDB = 10 * log10(active.reduce(0.0) { $0 + levels[$1] } / Double(active.count))
    }
}

private final class Wave {
    private let file: AVAudioFile
    private(set) var count = 0
    init(_ url: URL) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate),
                                         channels: 1, interleaved: true) else { throw ProbeError("无法创建 WAV。") }
        file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
    }
    func append(_ pcm: [Int16]) throws {
        guard !pcm.isEmpty else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(pcm.count)),
              let channel = buffer.int16ChannelData?[0] else { throw ProbeError("无法创建音频缓冲区。") }
        buffer.frameLength = buffer.frameCapacity
        pcm.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: pcm.count) }
        try file.write(from: buffer)
        count += pcm.count
    }
    func finish() { file.close() }
}

struct Piece {
    let segment: Segment
    let index: Int
    let sampleCount: Int
    let url: URL
}

func assemble(_ pieces: [Piece], output: URL) throws -> Assembly {
    var levels = [Double]()
    for part in pieces {
        try Task.checkCancellation()
        levels.append(try autoreleasepool { try Source(part).activeDB })
    }
    let reference = levels.sorted()[levels.count / 2]
    let rawURL = output.deletingPathExtension().appendingPathExtension("raw.wav")
    let raw = try Wave(rawURL)
    let adjusted = try Wave(output)
    defer { raw.finish(); adjusted.finish() }
    var regions: [Region] = []
    for piece in pieces {
        try Task.checkCancellation()
        try autoreleasepool {
            let source = try Source(piece)
            let from = max(0, source.start - 16 * frame)
            let to = min(source.data.count, source.end + 19 * frame)
            let fade = min(12 * rate / 1000, source.start - from, to - source.end)
            let db = max(-3, min(3, reference - source.activeDB))
            let gain = min(pow(10, db / 20), 0.97 / source.peak)
            var silence = 0
            if let prior = regions.last {
                let boundary = prior.paragraph != piece.segment.paragraph
                let original = Double(prior.sourceSamples - prior.activeEnd + source.start) / Double(rate)
                // Keep some variation in delivery. Never overlap two voices, or cut inside an active frame.
                let target = boundary ? min(0.95, max(0.80, 0.42 + original * 0.42))
                                      : min(0.65, max(0.48, 0.18 + original * 0.40))
                let retained = prior.keepEnd - prior.activeEnd + source.start - from
                silence = max(0, Int((target * Double(rate)).rounded()) - retained)
            }
            try adjusted.append(Array(repeating: 0, count: silence))
            regions.append(Region(paragraph: piece.segment.paragraph, index: piece.index,
                sourceSamples: source.data.count, activeStart: source.start, activeEnd: source.end,
                keepStart: from, keepEnd: to, rawOffset: raw.count, offset: adjusted.count,
                insertBefore: silence, fadeSamples: fade, activeDB: source.activeDB,
                gainDB: 20 * log10(gain), thresholdDB: source.thresholdDB))
            try raw.append(source.data)
            var out = Array(source.data[from..<to])
            for i in out.indices {
                let distance = min(i, out.count - 1 - i)
                let envelope = distance < fade ? (1 - cos(.pi * Double(distance) / Double(fade))) / 2 : 1
                out[i] = Int16((Double(out[i]) * gain * envelope).rounded())
            }
            try adjusted.append(out)
        }
    }
    return Assembly(regions: regions, rawSamples: raw.count, samples: adjusted.count,
                    rawPath: rawURL.path, path: output.path)
}
