import Foundation

/// English word list for mixed Chinese-English input (hfnice -> 很nice).
/// One word per line in its original casing, sorted by lowercase.
/// Delivery rides the dictionary-pack channel (catalog kind
/// "enwords", Engine.importEnWords): the downloaded pack in the
/// shared container dicts/en_words.txt wins; the bundled
/// en_words.txt (tools/build_en_words.py, rime-ice GPL-3.0) is
/// the fallback before the first download and whenever the
/// downloaded file fails validation, so English admission can
/// never be worse than the shipped list. The file is
/// memory-mapped on first use and binary-searched in place:
/// no Set of strings on the heap, nothing loaded at keyboard
/// start. reloadIfChanged() (keyboard appear, after import)
/// drops the mapped copy when the pack file changed.
final class EnglishWordList {
    static let shared = EnglishWordList()

    /// Common English words too short / too colloquial
    /// for the word list (ok, hi, iphone): the
    /// whole-buffer judgment below admits them on top
    /// of the list itself.
    static let commonEnglish: Set<String> = [
        "ok", "hi", "ai", "id", "ip", "tv", "pc", "app", "web",
        "wifi", "hello", "world", "iphone", "android", "google",
        "apple", "yes", "no", "thanks", "thank", "please", "sorry",
        "good", "great", "love", "happy", "time", "today",
        "tomorrow", "name", "user", "data", "code", "test",
        "work", "home", "life", "day", "night", "morning",
        "email", "phone", "video", "music", "photo", "file",
        "link", "text", "word", "book", "food", "coffee",
        "money", "price", "free", "new", "hot", "cool", "fun",
        "play", "game", "team", "city", "china", "english",
        "chinese", "online", "update", "download", "upload",
        "login", "password", "account", "message", "chat",
        "group", "friend", "family", "school", "company",
        "project", "system", "design", "market", "health",
    ]

    /// Shared-container pack file (dictionary channel).
    static var sharedURL: URL {
        SharedContainer.dictsDirectory()
            .appendingPathComponent("en_words.txt")
    }

    /// Test-only pack location; nil in production, where the
    /// downloaded pack is preferred and the bundle is fallback.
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
    /// (path, size, mtime) of the pack `loadedCache` mapped
    /// (or "bundled"/"none"), so reloadIfChanged() is a stat
    /// call on appear.
    private static var loadedStamp: String?

    private struct Loaded {
        let data: Data?
        /// Byte offset of each line start.
        let lineStarts: [Int32]
    }

    private static func stamp(of url: URL) -> String? {
        PackageInstall.fileStamp(of: url)
    }

    /// Drop the mapped copy when the downloaded pack changed
    /// under us. Called on keyboard appear next to the poetry
    /// reload check and after an enwords import; never on the
    /// per-key path.
    static func reloadIfChanged() {
        lock.lock()
        let stamp = overrideURLStorage.map { Self.stamp(of: $0) }
            ?? Self.stamp(of: sharedURL)
        if stamp != loadedStamp {
            loadedCache = nil
            loadedStamp = stamp
        }
        lock.unlock()
    }

    private static var loaded: Loaded {
        lock.lock()
        if let loadedCache {
            lock.unlock()
            return loadedCache
        }
        let override = overrideURLStorage
        lock.unlock()
        let built = load(override: override)
        lock.lock()
        if let loadedCache {
            lock.unlock()
            return loadedCache
        }
        loadedCache = built
        lock.unlock()
        return built
    }

    private static func load(override: URL?) -> Loaded {
        // Downloaded pack first (validated while indexing: a
        // corrupt or unsorted file falls back, never breaks
        // lookup), then the bundled list.
        if let override {
            if let loaded = loadFile(override) { return loaded }
        } else if let loaded = loadFile(sharedURL) {
            return loaded
        }
        guard let url = Bundle(for: EnglishWordList.self)
                .url(forResource: "en_words", withExtension: "txt"),
              let loaded = loadFile(url)
        else { return Loaded(data: nil, lineStarts: []) }
        return loaded
    }

    /// Map + index one list file, verifying the invariant
    /// binary search relies on: ASCII-letter lines, strictly
    /// increasing by lowercase. nil when unreadable/invalid.
    private static func loadFile(_ url: URL) -> Loaded? {
        guard let mapped = try? Data(contentsOf: url,
                                     options: .alwaysMapped),
              !mapped.isEmpty else { return nil }
        var starts: [Int32] = []
        starts.reserveCapacity(30_000)
        let valid = mapped.withUnsafeBytes {
            (raw: UnsafeRawBufferPointer) -> Bool in
            var lineStart = 0
            var previousStart = -1
            var previousEnd = -1
            func checkLine(_ start: Int, _ end: Int) -> Bool {
                guard end > start, end - start <= 64 else {
                    return false
                }
                for i in start..<end {
                    let byte = raw[i]
                    let isLetter = (byte >= 65 && byte <= 90)
                        || (byte >= 97 && byte <= 122)
                    if !isLetter { return false }
                }
                if previousStart >= 0 {
                    // previous lowercase must sort before this.
                    // (No early return on the deciding byte:
                    // it would skip the index append below and
                    // leave only the first line searchable.)
                    var i = 0
                    let prevLength = previousEnd - previousStart
                    let length = end - start
                    var ordered: Bool?
                    while i < prevLength, i < length {
                        var a = raw[previousStart + i]
                        var b = raw[start + i]
                        if a >= 65, a <= 90 { a += 32 }
                        if b >= 65, b <= 90 { b += 32 }
                        if a != b { ordered = a < b; break }
                        i += 1
                    }
                    if let ordered {
                        if !ordered { return false }
                    } else if prevLength >= length {
                        return false
                    }
                }
                previousStart = start
                previousEnd = end
                starts.append(Int32(start))
                return true
            }
            for index in 0..<raw.count where raw[index] == 10 {
                if index == lineStart {
                    // Blank line (incl. a doubled trailing
                    // newline) is not a word list.
                    return false
                }
                if !checkLine(lineStart, index) { return false }
                lineStart = index + 1
            }
            if lineStart < raw.count {
                if !checkLine(lineStart, raw.count) {
                    return false
                }
            }
            return !starts.isEmpty
        }
        guard valid else { return nil }
        return Loaded(data: mapped, lineStarts: starts)
    }

    /// Streaming validation for an enwords download: same
    /// invariant loadFile checks, without mapping the file
    /// into the importing process. 256KB chunks with a
    /// per-chunk autoreleasepool (the poetry-scan lesson:
    /// FileHandle chunks are autoreleased and a background
    /// block's single pool would retain the whole file).
    static func validatePack(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url)
        else { return false }
        defer { try? handle.close() }
        var previous: [UInt8] = []  // previous line, lowercased
        var line: [UInt8] = []
        var sawLine = false
        func finishLine() -> Bool {
            guard !line.isEmpty, line.count <= 64 else {
                return false
            }
            let lowered = line.map { byte -> UInt8 in
                (byte >= 65 && byte <= 90) ? byte + 32 : byte
            }
            if sawLine, !previous.lexicographicallyPrecedes(
                lowered) { return false }
            previous = lowered
            line.removeAll(keepingCapacity: true)
            sawLine = true
            return true
        }
        while true {
            var chunk = Data()
            autoreleasepool {
                chunk = handle.readData(ofLength: 256 * 1024)
            }
            if chunk.isEmpty { break }
            for byte in chunk {
                if byte == 10 {
                    if !finishLine() { return false }
                } else {
                    let isLetter = (byte >= 65 && byte <= 90)
                        || (byte >= 97 && byte <= 122)
                    if !isLetter { return false }
                    line.append(byte)
                    if line.count > 64 { return false }
                }
            }
        }
        if !line.isEmpty, !finishLine() { return false }
        return sawLine
    }

    /// The one whole-buffer English judgment, shared by
    /// both modes' raw-English lanes and the composing
    /// preview: the buffer is an English word when the
    /// word list holds it (returned in the list's
    /// casing: ios -> iOS, wifi -> WiFi) or it is a
    /// common word the list lacks (ok, iphone, returned
    /// as typed). Admission used to consult only the
    /// hand-written common set, so list words outside
    /// it never surfaced as raw candidates. Callers
    /// rank the result second; space still commits the
    /// Chinese first candidate, so a buffer that is
    /// also a valid code keeps its Chinese behaviour.
    func wholeBufferEnglish(_ buffer: String) -> String? {
        if let hit = lookup(buffer.lowercased())
            ?? (Self.commonEnglish.contains(buffer)
                ? buffer : nil) { return hit }
        // Repeated admitted word (okok, nono): the
        // whole string is in no list, but the unit is.
        for unit in 2...4 where buffer.count > unit
            && buffer.count % unit == 0 {
            let head = String(buffer.prefix(unit))
            if String(repeating: head,
                      count: buffer.count / unit) == buffer,
               wholeBufferEnglish(head) != nil {
                return buffer
            }
        }
        return nil
    }

    /// The list's spelling of a word, if the lowercase ASCII string is
    /// exactly one of its words (nice -> nice, wifi -> WiFi).
    func lookup(_ lowercased: String) -> String? {
        let loaded = Self.loaded
        guard let data = loaded.data,
              !loaded.lineStarts.isEmpty else { return nil }
        let key = Array(lowercased.utf8)
        let starts = loaded.lineStarts
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> String? in
            func lineEnd(_ start: Int) -> Int {
                var end = start
                while end < raw.count, raw[end] != 10 { end += 1 }
                return end
            }
            // Compare a line (lowercased, ASCII) with the key.
            func compare(_ start: Int, _ end: Int) -> Int {
                var i = 0
                while start + i < end, i < key.count {
                    var byte = raw[start + i]
                    if byte >= 65, byte <= 90 { byte += 32 }
                    if byte != key[i] { return byte < key[i] ? -1 : 1 }
                    i += 1
                }
                let lineLength = end - start
                if lineLength == key.count { return 0 }
                return lineLength < key.count ? -1 : 1
            }
            var low = 0
            var high = starts.count - 1
            while low <= high {
                let mid = (low + high) / 2
                let start = Int(starts[mid])
                let end = lineEnd(start)
                let order = compare(start, end)
                if order == 0 {
                    return String(decoding: raw[start..<end], as: UTF8.self)
                }
                if order < 0 { low = mid + 1 } else { high = mid - 1 }
            }
            return nil
        }
    }
}
