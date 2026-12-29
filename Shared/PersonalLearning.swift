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

    /// Words worth counting from one event's text.
    /// Chinese runs of 2-8 chars count whole; longer
    /// runs contribute their 2-4 char n-grams (a
    /// repeated long phrase teaches its parts; the
    /// 3-event threshold keeps one-off pastes out).
    /// Each word counts once per event.
    static func extract(from text: String) -> [String] {
        var found: [String] = []
        var seen = Set<String>()
        func add(_ word: String) {
            if seen.insert(word).inserted {
                found.append(word)
            }
        }
        for line in text.prefix(2000)
            .split(whereSeparator: { $0.isNewline }) {
            let lower = line.lowercased()
            if sensitiveMarkers.contains(
                where: { lower.contains($0) }) {
                continue
            }
            // Digit run of 4+ (phone / id / code /
            // card): the whole line is suspect.
            var digitRun = 0
            var suspect = false
            for ch in line {
                digitRun = ch.isNumber ? digitRun + 1 : 0
                if digitRun >= 4 { suspect = true; break }
            }
            if suspect { continue }
            var run: [Character] = []
            func flush() {
                defer { run = [] }
                guard run.count >= 2 else { return }
                if run.count <= 8 {
                    add(String(run))
                } else {
                    for size in 2...4 {
                        for i in 0...(run.count - size) {
                            add(String(
                                run[i..<(i + size)]))
                        }
                    }
                }
            }
            for ch in line {
                if isHan(ch) {
                    run.append(ch)
                } else {
                    flush()
                }
            }
            flush()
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
        now: Double = Date().timeIntervalSince1970
    ) -> [String] {
        guard Settings.personalLearning else {
            return []
        }
        let words = extract(from: text)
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
