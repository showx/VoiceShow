import Foundation

struct Segment {
    let paragraph: Int
    let text: String

    // Preserve punctuation and closing quotes. A newline is always a paragraph boundary.
    static func split(_ script: String, grouped: Bool) throws -> [Segment] {
        guard script.count <= 2000 else { throw ProbeError("请将文稿控制在 2000 字以内。") }
        let lines = script.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { throw ProbeError("请输入文稿。") }
        var result: [Segment] = []
        for (index, line) in lines.enumerated() {
            var units: [String] = []
            var part = ""
            var stopped = false
            for c in line {
                let stop = "。！？!?；;".contains(c)
                if stopped && !stop && !"”’」』）】》".contains(c) && !c.isWhitespace {
                    units.append(part)
                    part = ""
                    stopped = false
                }
                part.append(c)
                if stop { stopped = true }
            }
            if !part.isEmpty { units.append(part) }
            var i = 0
            while i < units.count {
                var text = units[i]
                i += 1
                if grouped && i < units.count && (text + units[i]).count <= 46 {
                    text += units[i]
                    i += 1
                }
                let fragment = Segment(paragraph: index + 1, text: text)
                result.append(contentsOf: fragment.shortened())
            }
        }
        guard result.count <= 128 else { throw ProbeError("分组过多，请减少换行或分批生成。") }
        return result
    }

    // Prefer a pause near the midpoint to chopping a clause or leaving a very short tail.
    func halves() -> [Segment] {
        let chars = Array(text)
        let center = chars.count / 2
        let marks = chars.indices.filter { i in
            i >= chars.count / 4 && i + 1 <= chars.count * 3 / 4 &&
            ("。！？!?；;，,、：:".contains(chars[i]) || chars[i].isWhitespace)
        }
        let pivot = marks.min { abs($0 + 1 - center) < abs($1 + 1 - center) }.map { $0 + 1 } ?? center
        return [String(chars[..<pivot]), String(chars[pivot...])].map { Segment(paragraph: paragraph, text: $0) }
    }

    private func shortened() -> [Segment] {
        if text.count <= 46 { return [self] }
        return halves().flatMap { $0.shortened() }
    }
}
