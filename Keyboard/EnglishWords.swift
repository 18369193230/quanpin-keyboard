import Foundation

/// English word list for mixed Chinese-English input (hfnice -> 很nice).
/// en_words.txt (built by tools/build_en_words.py from rime-ice, GPL-3.0)
/// holds one word per line in its original casing, sorted by lowercase.
/// The file is memory-mapped on first use and binary-searched in place:
/// no Set of 21k strings on the heap, nothing loaded at keyboard start.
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

    /// Loaded once via static let (thread-safe lazy
    /// initialisation): lookup runs on candidate and
    /// main queues, and the old unsynchronised lazy
    /// vars raced on first use from both.
    private struct Loaded {
        let data: Data?
        /// Byte offset of each line start.
        let lineStarts: [Int32]
    }
    private static let loaded: Loaded = {
        guard let url = Bundle(for: EnglishWordList.self)
                .url(forResource: "en_words", withExtension: "txt"),
              let mapped = try? Data(contentsOf: url, options: .alwaysMapped)
        else { return Loaded(data: nil, lineStarts: []) }
        var starts: [Int32] = []
        starts.reserveCapacity(22_000)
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
        lookup(buffer.lowercased())
            ?? (Self.commonEnglish.contains(buffer)
                ? buffer : nil)
    }

    /// The list's spelling of a word, if the lowercase ASCII string is
    /// exactly one of its words (nice -> nice, wifi -> WiFi).
    func lookup(_ lowercased: String) -> String? {
        guard let data = Self.loaded.data,
              !Self.loaded.lineStarts.isEmpty else { return nil }
        let key = Array(lowercased.utf8)
        let starts = Self.loaded.lineStarts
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
