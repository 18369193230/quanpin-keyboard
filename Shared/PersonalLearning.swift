import Foundation

/// Personal learning (2026-12-28, user-approved):
/// committed text + clipboard text are recorded
/// locally, words extracted, and a word seen in
/// 3 separate events enters the libime user
/// dictionary. Nothing leaves the device; the
/// raw text is never stored, only word counts.
/// Sensitive lines (password / verification code /
/// URL / email / phone / id-like digit runs) are
/// dropped whole before extraction.
enum PersonalLearning {
    struct Entry: Codable, Equatable {
        var count: Int
        var lastSeen: Double
        var promoted: Bool
    }

    static let threshold = 3
    private static let cap = 5000
    private static let lock = NSLock()
    private static var cache: [String: Entry]?

    private static var fileURL: URL {
        SharedContainer.learningDirectory()
            .appendingPathComponent(
                "personal_learning.json")
    }

    // MARK: - Extraction (pure, unit-tested)

    private static let sensitiveMarkers = [
        "密码", "验证码", "校验码", "动态码",
        "password", "passwd", "otp",
        "http://", "https://", "www.", "@",
    ]

    /// Common function words: already top of the
    /// main dictionary, learning them only floods
    /// the personal list.
    private static let stopwords: Set<String> = [
        "那个", "这个", "一个", "因为", "所以",
        "可以", "不会", "没有", "什么", "怎么",
        "我们", "你们", "他们", "自己", "就是",
        "不是", "也是", "还有", "已经", "现在",
        "时候", "知道", "觉得", "这样", "那样",
        "如果", "但是", "然后", "还是", "或者",
        "不要", "需要", "应该", "可能", "真的",
    ]

    static func isLearnable(_ word: String) -> Bool {
        (2...8).contains(word.count)
            && word.allSatisfy(isHan)
            && !stopwords.contains(word)
    }

    /// System word segmentation (ICU dictionary
    /// break, same tokenizer the clipboard picker
    /// uses). The old extractor emitted every
    /// 2-4 char n-gram of a long run, so fragments
    /// like 上角进活 / 主界 reached the threshold
    /// and entered the dictionary; segmented
    /// tokens are real words only.
    static func segment(_ line: Substring)
        -> [String]
    {
        let text = String(line)
        let ns = text as NSString
        let locale = Locale(
            identifier: "zh_CN") as CFLocale
        guard let tokenizer =
            CFStringTokenizerCreate(
                nil, text as CFString,
                CFRange(location: 0,
                        length: ns.length),
                kCFStringTokenizerUnitWordBoundary,
                locale) else { return [] }
        var tokens: [String] = []
        while CFStringTokenizerAdvanceToNextToken(
            tokenizer) != [] {
            let range =
                CFStringTokenizerGetCurrentTokenRange(
                    tokenizer)
            let token = ns.substring(with: NSRange(
                location: range.location,
                length: range.length))
            if isLearnable(token) {
                tokens.append(token)
            }
        }
        return tokens
    }

    /// Words worth counting from one event.
    /// Committed text is a word the user picked,
    /// so a short all-Han commit counts whole;
    /// clipboard / long text is segmented.
    /// Each word counts once per event.
    static func extract(
        from text: String,
        committed: Bool = false
    ) -> [String] {
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if committed, isLearnable(trimmed) {
            return [trimmed]
        }
        var found: [String] = []
        var seen = Set<String>()
        for line in text.prefix(2000)
            .split(whereSeparator: { $0.isNewline }) {
            let lower = line.lowercased()
            if sensitiveMarkers.contains(
                where: { lower.contains($0) }) {
                continue
            }
            var digitRun = 0
            var suspect = false
            for ch in line {
                digitRun = ch.isNumber
                    ? digitRun + 1 : 0
                if digitRun >= 4 {
                    suspect = true; break
                }
            }
            if suspect { continue }
            for token in segment(line)
            where seen.insert(token).inserted {
                found.append(token)
            }
        }
        return found
    }

    private static func isHan(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy {
            (0x4E00...0x9FFF).contains($0.value)
                || (0x3400...0x4DBF).contains($0.value)
        }
    }

    /// Toneless syllables per character via the
    /// system Mandarin transform; nil when any
    /// character has no reading (never guessed).
    static func syllables(for word: String)
        -> [String]?
    {
        var out: [String] = []
        for ch in word {
            let mutable = NSMutableString(
                string: String(ch))
            guard CFStringTransform(
                mutable, nil,
                kCFStringTransformMandarinLatin,
                false) else { return nil }
            let stripped = (mutable as String)
                .applyingTransform(
                    .stripDiacritics, reverse: false)
                ?? ""
            let syllable = stripped
                .replacingOccurrences(
                    of: "ü", with: "v")
                .trimmingCharacters(
                    in: .whitespaces)
                .lowercased()
            guard !syllable.isEmpty,
                  syllable.allSatisfy({
                      $0.isASCII && $0.isLetter
                  }) else { return nil }
            out.append(syllable)
        }
        return out.count == word.count ? out : nil
    }

    // MARK: - Store

    private static func loadLocked()
        -> [String: Entry]
    {
        if let cache { return cache }
        let loaded = LearningStore.loadGuarded(
            [String: Entry].self, url: fileURL) ?? [:]
        cache = loaded
        return loaded
    }

    private static func saveLocked(
        _ table: [String: Entry]
    ) {
        cache = table
        LearningStore.write(table, url: fileURL)
    }

    /// Record one event (a commit or a clipboard
    /// capture). Returns words that just reached
    /// the threshold and still need promotion into
    /// the user dictionary. No-op when the user
    /// switched personal learning off -- the
    /// keyboard reads the same cached setting.
    @discardableResult
    static func record(
        _ text: String,
        committed: Bool = false,
        now: Double = Date().timeIntervalSince1970
    ) -> [String] {
        guard Settings.personalLearning else {
            return []
        }
        let words = extract(from: text,
                            committed: committed)
        guard !words.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }
        var table = loadLocked()
        var ready: [String] = []
        for word in words {
            var entry = table[word]
                ?? Entry(count: 0, lastSeen: now,
                         promoted: false)
            entry.count += 1
            entry.lastSeen = now
            table[word] = entry
            if entry.count >= threshold,
               !entry.promoted {
                ready.append(word)
            }
        }
        if table.count > cap {
            // Drop weakest first: unpromoted, low
            // count, oldest. Promoted words stay --
            // they are the personal dictionary.
            let sorted = table.sorted {
                if $0.value.promoted
                    != $1.value.promoted {
                    return $0.value.promoted
                }
                if $0.value.count != $1.value.count {
                    return $0.value.count
                        > $1.value.count
                }
                return $0.value.lastSeen
                    > $1.value.lastSeen
            }
            table = Dictionary(
                uniqueKeysWithValues:
                    sorted.prefix(cap).map {
                        ($0.key, $0.value)
                    })
        }
        saveLocked(table)
        PerfLog.recordGauge(
            "personalWords", table.count)
        PerfLog.recordCounter(
            "personalReady", by: ready.count)
        return ready
    }

    /// Words at/over threshold not yet promoted
    /// (e.g. reached while no dictionary was
    /// installed); retried on keyboard appear.
    static func pendingPromotions() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
            .filter {
                $0.value.count >= threshold
                    && !$0.value.promoted
            }
            .map { $0.key }
    }

    static func markPromoted(_ words: [String]) {
        guard !words.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var table = loadLocked()
        for word in words {
            table[word]?.promoted = true
        }
        saveLocked(table)
    }

    /// Settings page: promoted words first, then
    /// by count. (word, count, promoted)
    static func entries()
        -> [(String, Int, Bool)]
    {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
            .map { ($0.key, $0.value.count,
                    $0.value.promoted) }
            .sorted {
                if $0.2 != $1.2 { return $0.2 }
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                return $0.0 < $1.0
            }
    }

    /// Cleanup of n-gram fragments the old
    /// extractor promoted (see signature below).
    /// Returns dropped
    /// promoted words so the caller can forget
    /// them in the user dictionary too.
    @discardableResult
    static func pruneFragments() -> [String] {
        // One-time cleanup of the n-gram era:
        // without the marker this scanned (and
        // could mis-drop legitimate prefix-chain
        // words) on every keyboard appear.
        guard !Settings.defaults.bool(
            forKey: "personal_fragments_pruned_v1")
        else { return [] }
        Settings.defaults.set(
            true, forKey: "personal_fragments_pruned_v1")
        lock.lock()
        defer { lock.unlock() }
        var table = loadLocked()
        // Fragment signature of the n-gram era: a
        // prefix chain (上角 / 上角进 / 上角进活).
        // A picked name (廖永忠) has no such chain,
        // so it survives; stopwords go too.
        let entries = Set(table.keys)
        var properPrefixes = Set<String>()
        for word in entries where word.count > 2 {
            for len in 2..<word.count {
                properPrefixes.insert(
                    String(word.prefix(len)))
            }
        }
        let bad = table.filter { word, _ in
            if !isLearnable(word) { return true }
            let hasPrefixEntry = (2..<word.count)
                .contains {
                    entries.contains(
                        String(word.prefix($0)))
                }
            return hasPrefixEntry
                && (properPrefixes.contains(word)
                    || word.count >= 4)
        }
        guard !bad.isEmpty else { return [] }
        for word in bad.keys { table[word] = nil }
        saveLocked(table)
        return bad.filter { $0.value.promoted }
            .map { $0.key }
    }

    static func remove(_ word: String) {
        lock.lock()
        defer { lock.unlock() }
        var table = loadLocked()
        table[word] = nil
        saveLocked(table)
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        saveLocked([:])
    }
}
