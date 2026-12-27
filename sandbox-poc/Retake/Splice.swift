import AudioToolbox
import Foundation

let hz = 24_000

enum PCM {
    // Read the full byte count, including any partial final I/O block.
    static func read(_ url: URL, count: Int) throws -> [Int16] {
        let bad = ProbeError("WAV 格式或实际采样数与录音不符。")
        var handle: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, kAudioFileWAVEType, &handle) == noErr,
              let file = handle else { throw bad }
        defer { AudioFileClose(file) }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        guard AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &format) == noErr,
              format.mSampleRate == Double(hz), format.mChannelsPerFrame == 1, format.mBitsPerChannel == 16,
              format.mFormatID == kAudioFormatLinearPCM, format.mBytesPerFrame == 2,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 else { throw bad }
        var byteCount: UInt64 = 0
        size = UInt32(MemoryLayout.size(ofValue: byteCount))
        guard AudioFileGetProperty(file, kAudioFilePropertyAudioDataByteCount, &size, &byteCount) == noErr,
              count > 0, count < 600 * hz, byteCount == UInt64(count*2) else { throw bad }
        var pcm = [Int16](repeating: 0, count: count)
        var bytes = UInt32(byteCount)
        let status = pcm.withUnsafeMutableBytes { AudioFileReadBytes(file, false, 0, &bytes, $0.baseAddress!) }
        guard status == noErr, bytes == UInt32(byteCount) else { throw bad }
        return pcm
    }

    // Atomically publish one new PCM file. The original recording is read-only.
    static func write(_ samples: [Int16], to url: URL) throws {
        var wav = Data()
        let bytes = UInt32(samples.count * 2)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8); append(bytes + 36)
        wav.append(contentsOf: "WAVEfmt ".utf8); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1))
        append(UInt32(hz)); append(UInt32(hz * 2)); append(UInt16(2)); append(UInt16(16))
        wav.append(contentsOf: "data".utf8); append(bytes)
        samples.withUnsafeBytes { wav.append(contentsOf: $0) }
        try wav.write(to: url, options: .atomic)
    }
}

struct VoiceSpan {
    let from, to: Int
    let db, peak: Double

    init(_ pcm: [Int16]) throws {
        let width = hz / 100
        var energies = [Double]()
        var high = 0.0
        for i in stride(from: 0, to: pcm.count, by: width) {
            let stop = min(i+width, pcm.count)
            var total = 0.0
            for j in i..<stop {
                let value = Double(pcm[j]) / 32768
                high = max(high, abs(value))
                total += value*value
            }
            energies.append(total / Double(stop-i))
        }
        guard !energies.isEmpty else { throw ProbeError("没有找到音频。") }
        let threshold = max(1e-7, energies.sorted()[energies.count * 9 / 10] * 0.001)
        let active = energies.indices.filter { energies[$0] > threshold }
        guard let a = active.first, let b = active.last else { throw ProbeError("当前句接近静音。") }
        from = a * width
        to = min(pcm.count, (b+1) * width)
        db = 10 * log10(active.reduce(0.0) { $0 + energies[$1] } / Double(active.count))
        peak = high
    }
}

struct Edit {
    let pcm: [Int16]
    let gainDB: Double

    init(original: [Int16], lines: [Line], index: Int, fresh: [Int16]) throws {
        let line = lines[index]
        func part(_ i: Int) throws -> VoiceSpan {
            try VoiceSpan(Array(original[lines[i].lower..<lines[i].upper]))
        }
        let old = try part(index)
        let new = try VoiceSpan(fresh)
        var levels = [old.db, old.db]
        if index > 0 { levels.append(try part(index-1).db) }
        if index+1 < lines.count { levels.append(try part(index+1).db) }
        let target = levels.reduce(0, +) / Double(levels.count)
        let gain = min(0.97 / new.peak, pow(10, min(3, max(-3, target - new.db)) / 20))
        let length = line.upper - line.lower
        var head = old.from
        var tail = length - old.to
        // Absorb small duration differences in existing pauses. Never time-stretch
        // the new voice, trim a voiced frame or move either edit boundary in the source.
        let spare = (old.to - old.from) - (new.to - new.from)
        if abs(spare) <= hz * 18/100 && min(head, tail) + spare/2 >= hz/10 {
            head += spare/2
            tail += spare - spare/2
        }
        let before = min(head, new.from, hz * 12/100)
        let after = min(tail, fresh.count-new.to, hz * 12/100)
        let a = new.from - before, b = new.to + after
        let fade = min(hz * 12/1000, before, after)
        var output = [Int16](repeating: 0, count: head + (new.to-new.from) + tail)
        for i in a..<b {
            let distance = min(i-a, b-1-i)
            let envelope = distance < fade ? 0.5 * (1 - cos(.pi * Double(distance) / Double(fade))) : 1
            output[head+i-new.from] = Int16((Double(fresh[i]) * gain * envelope).rounded())
        }
        pcm = output
        gainDB = 20 * log10(gain)
    }
}
