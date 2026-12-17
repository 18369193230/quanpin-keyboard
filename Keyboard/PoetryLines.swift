import Foundation

/// Poetry next-line association （白日依山尽 -> 黄河入海流）.
/// poetry_lines.txt (built by tools/build_poetry_lines.py from
/// chinese-poetry/chinese-poetry, MIT License: 唐诗三百首 + 千家诗 +
/// 宋词 top600 by popularity + 诗经 + 纳兰性德） holds one
/// "anchor<TAB>next" pair per line sorted by anchor. Anchors are
/// every >=3-char suffix of a poem segment, so the whole line or
/// its tail both match, plus strictly admitted 2-char prefix
/// completions （春眠 -> 不觉晓，). Next lines carry punctuation:
/// ， mid-poem, 。 on the final segment. The file is memory-mapped on first use and
/// binary-searched in place: nothing loaded at keyboard start, no
/// heap index (same pattern as EnglishWordList).
enum PoetryLines {
    private struct Loaded {
        let data: Data?
        /// Byte offset of each line start.
        let lineStarts: [Int32]
    }
    private static let loaded: Loaded = {
        guard let url = Bundle(for: Engine.self)
                .url(forResource: "poetry_lines", withExtension: "txt"),
              let mapped = try? Data(contentsOf: url, options: .alwaysMapped)
        else { return Loaded(data: nil, lineStarts: []) }
        var starts: [Int32] = []
        starts.reserveCapacity(60_000)
        mapped.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var lineStart = 0
            for index in 0..<raw.count where raw[index] == 10 {
                if index > lineStart { starts.append(Int32(lineStart)) }
                lineStart = index + 1
            }
            if lineStart < raw.count { starts.append(Int32(lineStart)) }
        }
        return Loaded(data: mapped, lineStarts: starts)
    }()

    private static func isHan(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value
        else { return false }
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0xF900...0xFAFF).contains(value)
    }

    /// Next lines for the poem segment the committed text ends
    /// with, longest anchor first （白日依山尽 beats 日依山尽）.
    /// Trailing punctuation is ignored, so 白日依山尽， still
    /// matches; text after the line （白日依山尽，黄河） does not.
    /// Empty when no segment matches -- no guessing.
    static func nextLines(afterContext context: String) -> [String] {
        // Han run at the tail, ignoring trailing punctuation.
        var run: [Character] = []
        for character in context.reversed() {
            if isHan(character) {
                run.append(character)
                if run.count == 14 { break }
            } else if !run.isEmpty {
                break
            }
        }
        guard run.count >= 2 else { return [] }
        let tail = Array(run.reversed())
        for length in stride(from: tail.count, through: 2, by: -1) {
            let anchor = String(tail.suffix(length))
            let hits = lookup(anchor)
            if !hits.isEmpty { return hits }
        }
        return []
    }

    /// All next lines stored for one exact anchor, in file
    /// (whole-segment first, then source priority) order, at
    /// most 4 by construction (2 for 3-char anchors, 1 for
    /// 2-char prefix completions).
    private static func lookup(_ anchor: String) -> [String] {
        guard let data = loaded.data, !loaded.lineStarts.isEmpty
        else { return [] }
        let key = Array(anchor.utf8)
        let starts = loaded.lineStarts
        return data.withUnsafeBytes {
            (raw: UnsafeRawBufferPointer) -> [String] in
            func lineEnd(_ start: Int) -> Int {
                var end = start
                while end < raw.count, raw[end] != 10 { end += 1 }
                return end
            }
            // Compare a line's anchor field (before the tab) with
            // the key. UTF-8 byte order matches the file's sort.
            func compare(_ start: Int, _ end: Int) -> Int {
                var tab = start
                while tab < end, raw[tab] != 9 { tab += 1 }
                let anchorLength = tab - start
                let shared = min(anchorLength, key.count)
                for i in 0..<shared where raw[start + i] != key[i] {
                    return raw[start + i] < key[i] ? -1 : 1
                }
                if anchorLength == key.count { return 0 }
                return anchorLength < key.count ? -1 : 1
            }
            // First line whose anchor is >= key.
            var low = 0
            var high = starts.count
            while low < high {
                let mid = (low + high) / 2
                let start = Int(starts[mid])
                if compare(start, lineEnd(start)) < 0 {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            var result: [String] = []
            var index = low
            while index < starts.count,
                  result.count < (anchor.count == 2 ? 1
                                  : anchor.count == 3 ? 2 : 4) {
                let start = Int(starts[index])
                let end = lineEnd(start)
                guard compare(start, end) == 0 else { break }
                var tab = start
                while tab < end, raw[tab] != 9 { tab += 1 }
                if tab + 1 < end {
                    result.append(String(
                        decoding: raw[(tab + 1)..<end], as: UTF8.self))
                }
                index += 1
            }
            return result
        }
    }
}
