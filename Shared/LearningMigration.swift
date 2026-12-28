import Foundation

/// One-time learning import into the libime user
/// dictionary + history (2026-12-28 engine swap).
/// Principles unchanged from the previous import:
/// import once, original tables never deleted,
/// pin judgement stays on the original tables
/// (the merge layer keeps reading codeCounts /
/// userPhrases, so pin behaviour is unchanged on
/// cutover day; the engine only takes over
/// frequency adjustment).
///
/// Mechanism: generate a TSV
/// ("syllable syllable<TAB>text<TAB>commits") in
/// the engine user dir; the bridge imports it
/// (user-dict addWord + history, commits capped
/// there). A marker file in the learning dir
/// makes it run once and records the counts for
/// the log. The marker name is new for this
/// engine, so devices that imported into the old
/// engine re-import from the same original
/// tables.
///
/// Codes: codeCounts/userPhrases keys are
/// shuangpin buffer codes. They decode to
/// toneless syllables, which is exactly the
/// libime user-dict key -- no tonal resolution
/// against the dictionary is needed, and a word
/// the dictionary lacks is precisely what the
/// user dictionary is for. Entries whose decoded
/// syllable count does not match the word length
/// (abbrev/initials codes) are skipped and
/// counted, never guessed. userCounts (word-only
/// legacy table) has no code to decode and is
/// skipped the same way; its words still rank
/// through the Swift tables. bigrams/
/// contextCounts stay where they are.
enum LearningMigration {
    struct Report: Codable, Equatable {
        var version: Int
        var imported: Int
        var fromCodeCounts: Int
        var fromPhrases: Int
        var fromUserCounts: Int
        var skippedNoReading: Int
        var skippedBadCode: Int
        var date: Double
    }

    struct Entry: Equatable {
        var syllables: [String]  // toneless
        var text: String
        var commits: Int
    }

    static let markerName =
        "libime_learning_import.json"

    /// Run the import unless the marker exists.
    /// Returns the report, or nil when already done
    /// (or when a write failed -- no marker is
    /// left, so the next launch retries; originals
    /// are untouched either way).
    static func runIfNeeded(
        learningDir: URL, importURL: URL,
        now: Double = Date().timeIntervalSince1970
    ) -> Report? {
        let marker = learningDir
            .appendingPathComponent(markerName)
        if FileManager.default.fileExists(
            atPath: marker.path) {
            return nil
        }
        let codeCounts = LearningStore.loadGuarded(
            [String: [String: Int]].self,
            url: learningDir.appendingPathComponent(
                "user_code_counts.json")) ?? [:]
        let phrases = LearningStore.loadGuarded(
            [String: [String: Int]].self,
            url: learningDir.appendingPathComponent(
                "user_phrases.json")) ?? [:]
        let userCounts = LearningStore.loadGuarded(
            [String: Int].self,
            url: learningDir.appendingPathComponent(
                "user_counts.json")) ?? [:]

        var report = Report(
            version: 1, imported: 0, fromCodeCounts: 0,
            fromPhrases: 0, fromUserCounts: 0,
            skippedNoReading: 0, skippedBadCode: 0,
            date: now)
        var merged: [String: Entry] = [:]
        func add(_ entry: Entry) {
            let key = entry.syllables
                .joined(separator: " ")
                + "\t" + entry.text
            if let old = merged[key] {
                merged[key] = Entry(
                    syllables: entry.syllables,
                    text: entry.text,
                    commits: max(old.commits,
                                 entry.commits))
            } else {
                merged[key] = entry
            }
        }
        func importCoded(
            _ table: [String: [String: Int]],
            counter: WritableKeyPath<Report, Int>
        ) {
            for (code, row) in table {
                guard let syllables =
                        tonelessSyllables(code: code)
                else {
                    report.skippedBadCode += row.count
                    continue
                }
                for (word, count) in row where count > 0 {
                    guard syllables.count == word.count
                    else {
                        report.skippedNoReading += 1
                        continue
                    }
                    add(Entry(
                        syllables: syllables, text: word,
                        commits: count))
                    report[keyPath: counter] += 1
                }
            }
        }
        importCoded(codeCounts,
                    counter: \.fromCodeCounts)
        importCoded(phrases, counter: \.fromPhrases)
        // Word-only table: no code, nothing to key
        // the user dictionary by. Counted as
        // skipped; pin/frequency in the Swift
        // tables is unaffected.
        report.skippedNoReading += userCounts.values
            .filter { $0 > 0 }.count
        let entries = Array(merged.values)
        report.imported = entries.count
        do {
            try FileManager.default.createDirectory(
                at: importURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try importText(entries: entries).write(
                to: importURL, atomically: true,
                encoding: .utf8)
            // Marker last: a crash before it retries
            // the whole import (history repetitions
            // are capped in the shell, so a retry
            // cannot flood it).
            guard LearningStore.write(report, url: marker)
            else { return nil }
        } catch {
            return nil
        }
        PerfLog.recordCounters([
            ("learnImport", report.imported),
            ("learnImportSkipReading",
             report.skippedNoReading),
            ("learnImportSkipCode",
             report.skippedBadCode)])
        return report
    }

    /// Shuangpin buffer code -> toneless syllables.
    /// Odd length = dangling initial (partial
    /// pick), not a complete reading: nil, counted
    /// as skip.
    static func tonelessSyllables(
        code: String
    ) -> [String]? {
        guard code.count >= 2, code.count % 2 == 0,
              code.allSatisfy({ $0.isLowercase
                  && $0.isASCII }) else { return nil }
        let decoded = PinyinDisplay.decode(code)
        let bounds = decoded.boundaries
        var syllables: [String] = []
        let pinyin = Array(decoded.pinyin)
        for i in 1..<bounds.count {
            let start = bounds[i - 1].0
            let end = bounds[i].0
            guard end > start, end <= pinyin.count
            else { return nil }
            syllables.append(
                String(pinyin[start..<end]))
        }
        return syllables.isEmpty ? nil : syllables
    }

    /// Import TSV for the bridge shell, sorted for
    /// a stable file across retries.
    static func importText(
        entries: [Entry]
    ) -> String {
        entries
            .sorted {
                ($0.syllables.joined(separator: " "),
                 $0.text)
                    < ($1.syllables
                        .joined(separator: " "),
                       $1.text)
            }
            .map {
                $0.syllables.joined(separator: " ")
                    + "\t" + $0.text
                    + "\t" + String($0.commits)
            }
            .joined(separator: "\n")
            + (entries.isEmpty ? "" : "\n")
    }
}
