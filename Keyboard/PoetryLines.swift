import Foundation

/// Poetry next-line association （白日依山尽 -> 黄河入海流）.
/// poetry_lines.txt (built by tools/build_poetry_lines.py from
/// chinese-poetry/chinese-poetry, MIT License: 唐诗三百首 + 千家诗 +
/// 宋词 top600 by popularity + 诗经 + 纳兰性德, plus 乐府/北朝民歌
/// from zh.wikisource.org, public domain) holds one
/// "anchor<TAB>next" pair per line sorted by anchor. Anchors are
/// every >=3-char suffix of a poem segment, so the whole line or
/// its tail both match, plus strictly admitted 2-char prefix
/// completions （春眠 -> 不觉晓，). Next lines carry punctuation:
/// ， mid-poem, 。 on the final segment. The file is memory-mapped on first use and
/// binary-searched in place: nothing loaded at keyboard start, no
/// heap index (same pattern as EnglishWordList).
///
/// Delivery rides the dictionary-pack channel only (catalog
/// kind "poetry", Engine.importPoetry): the app downloads the
/// full-collection pack (famous-source suffix/2-char anchors
/// included) into the shared container dicts/poetry_lines.txt
/// on 检查更新, exactly like base/addon packs. No poetry data
/// is bundled in the app or the keyboard extension; before
/// the first pack download (or if the shared file is missing /
/// corrupt) poetry simply offers nothing.
enum PoetryLines {
    private struct Loaded {
        let data: Data?
    }
    /// Shared-container pack file (dictionary channel).
    static var sharedURL: URL {
        SharedContainer.dictsDirectory()
            .appendingPathComponent("poetry_lines.txt")
    }

    /// Test-only pack location (small fixture under Tests/);
    /// nil in production, where only the downloaded pack in
    /// the shared container is read.
    static var overrideURL: URL? {
        get { lock.lock(); defer { lock.unlock() }
              return overrideURLStorage }
        set { lock.lock(); overrideURLStorage = newValue
              loadedCache = nil; loadedStamp = nil
              lock.unlock() }
    }
    private static var overrideURLStorage: URL?

    private static let lock = NSLock()
    private static var loadedCache: Loaded?
    /// (path, size, mtime) of the file `loadedCache` mapped,
    /// so reloadIfChanged() is two stat calls on appear.
    private static var loadedStamp: String?

    private static func stamp(of url: URL) -> String? {
        guard let attrs = try? FileManager.default
                .attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let mtime = attrs[.modificationDate] as? Date
        else { return nil }
        return url.path + "|" + size.stringValue + "|"
            + String(mtime.timeIntervalSince1970)
    }

    /// The one pack file read: test fixture when injected,
    /// otherwise the downloaded pack. Never a bundled copy.
    private static func packURL() -> URL {
        lock.lock(); defer { lock.unlock() }
        return overrideURLStorage ?? sharedURL
    }

    /// Drop the mapped copy when the pack file changed under
    /// us (app installed an update while this process lived).
    /// Called on keyboard appear next to the dictionary
    /// reload check; never on the per-key path. A missing /
    /// unreadable pack means no poetry offers, never a crash.
    static func reloadIfChanged() {
        let stamp = stamp(of: packURL())
        lock.lock()
        if stamp != loadedStamp {
            loadedCache = nil
            loadedStamp = stamp
        }
        lock.unlock()
    }

    private static var loaded: Loaded {
        // Resolve the URL before taking the lock: packURL()
        // locks too and NSLock is not recursive.
        let url = packURL()
        lock.lock()
        defer { lock.unlock() }
        if let loadedCache { return loadedCache }
        let built = load(from: url)
        loadedCache = built
        return built
    }

    private static func load(from url: URL) -> Loaded {
        if let mapped = try? Data(
                contentsOf: url, options: .alwaysMapped),
           !mapped.isEmpty {
            return Loaded(data: mapped)
        }
        return Loaded(data: nil)
    }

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
        guard let data = loaded.data, !data.isEmpty
        else { return [] }
        let key = Array(anchor.utf8)
        return data.withUnsafeBytes {
            (raw: UnsafeRawBufferPointer) -> [String] in
            func lineEnd(_ start: Int) -> Int {
                var end = start
                while end < raw.count, raw[end] != 10 { end += 1 }
                return end
            }
            // Start of the line containing byte offset `pos`
            // (pos itself when it is a line start).
            func lineStart(_ pos: Int) -> Int {
                var start = pos
                while start > 0, raw[start - 1] != 10 {
                    start -= 1
                }
                return start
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
            // Byte-offset binary search for the first line whose
            // anchor is >= key. No line-start index: at full-
            // collection scale (~1M+ lines) an Int32 index is
            // megabytes of heap for data already sorted on disk;
            // probing the mmap directly is ~log2(bytes) line
            // compares, all clean purgeable pages.
            var low = 0
            var high = raw.count
            while low < high {
                let mid = low + (high - low) / 2
                let start = lineStart(mid)
                let end = lineEnd(start)
                if compare(start, end) < 0 {
                    low = end + 1
                } else {
                    high = start
                }
            }
            var result: [String] = []
            var start = low
            while start < raw.count,
                  result.count < (anchor.count == 2 ? 1
                                  : anchor.count == 3 ? 2 : 4) {
                let end = lineEnd(start)
                guard end > start, compare(start, end) == 0
                else { break }
                var tab = start
                while tab < end, raw[tab] != 9 { tab += 1 }
                if tab + 1 < end {
                    result.append(String(
                        decoding: raw[(tab + 1)..<end], as: UTF8.self))
                }
                start = end + 1
            }
            return result
        }
    }
}
