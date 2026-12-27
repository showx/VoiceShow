import Foundation

/// Qwen2 byte-level BPE for spoken text. The caller supplies the chat template IDs.
struct QwenTokenizer {
    private struct Pair: Hashable {
        let left, right: Int32
        init(_ left: Int32, _ right: Int32) {
            self.left = left
            self.right = right
        }
    }

    private let byteIDs: [Int32]
    private let merges: [Pair: (rank: Int, token: Int32)]
    private let pieces: NSRegularExpression

    init(directory: URL) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("vocab.json"))
        let vocab = try JSONDecoder().decode([String: Int32].self, from: data)
        func id(_ word: String) throws -> Int32 {
            guard let token = vocab[word] else { throw CocoaError(.fileReadCorruptFile) }
            return token
        }

        // The GPT byte alphabet maps whitespace and control bytes above Latin-1.
        var next = 256
        byteIDs = try (0...255).map { byte in
            let scalar: Int
            switch byte {
            case 33...126, 161...172, 174...255: scalar = byte
            default: scalar = next; next += 1
            }
            return try id(String(UnicodeScalar(scalar)!))
        }

        let rules = try String(contentsOf: directory.appendingPathComponent("merges.txt"), encoding: .utf8)
        var table = [Pair: (Int, Int32)]()
        table.reserveCapacity(vocab.count)
        for (rank, line) in rules.split(whereSeparator: \.isNewline).enumerated() {
            if rank == 0 && line.hasPrefix("#version:") { continue }
            let parts = line.split(separator: " ")
            guard parts.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
            let a = String(parts[0]), b = String(parts[1])
            table[try Pair(id(a), id(b))] = (rank, try id(a + b))
        }
        merges = table
        pieces = try NSRegularExpression(
            pattern: #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#
        )
    }

    func encode(_ text: String) throws -> [Int32] {
        let normalized = text.precomposedStringWithCanonicalMapping
        let source = normalized as NSString
        var ids = [Int32]()
        for match in pieces.matches(in: normalized, range: NSRange(location: 0, length: source.length)) {
            var tokens = source.substring(with: match.range).utf8.map { byteIDs[Int($0)] }
            // Short utterances only. Merge the best-ranked pair, breaking ties left to right.
            while tokens.count > 1 {
                var best = Int.max, position = 0, replacement: Int32 = 0
                for index in 1..<tokens.count {
                    let pair = Pair(tokens[index - 1], tokens[index])
                    if let rule = merges[pair], rule.rank < best {
                        (best, position, replacement) = (rule.rank, index, rule.token)
                    }
                }
                if best == Int.max { break }
                tokens[position - 1] = replacement
                tokens.remove(at: position)
            }
            ids.append(contentsOf: tokens)
        }
        return ids
    }
}
