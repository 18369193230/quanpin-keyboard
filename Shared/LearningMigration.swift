import Foundation

/// One-time learning import into the Rime userdb
/// (ENGINE-DESIGN §5). Principles: import once,
/// original tables never deleted, pin judgement
/// stays on the original tables (not migrated --
/// the merge layer keeps reading codeCounts /
/// userPhrases, so pin behaviour is unchanged on
/// cutover day; the userdb only takes over
/// frequency adjustment).
///
/// Mechanism: generate the plain userdb snapshot
/// (`wanxiang_qp.userdb.txt` / `wanxiang_sp.userdb.txt`,
/// identical content, one per dictionary) in the
/// rime/ dir. librime's snapshot restore/import is
/// a max-merge (commits/dee take the max), so the
/// import is idempotent by construction even if it
/// runs twice; a marker file in the learning dir
/// additionally makes it run once and records the
/// counts for the log. The bridge triggers the
/// actual restore (rime_sync_userdb / deploy) after
/// this writes the snapshots.
///
/// Codes: codeCounts/userPhrases keys are shuangpin
/// buffer codes. They decode to toneless syllables,
/// but userdb keys are the dictionary's tonal
/// syllable spellings ("nǐ hǎo "), so each word's
/// tonal reading must be resolved against the
/// dictionary (reverse lookup, supplied by the
/// bridge as `resolve`). Unresolvable entries are
/// skipped and counted, never guessed. userCounts
/// (word-only legacy table) resolves by word alone,
/// highest-frequency reading wins inside `resolve`.
/// bigrams/contextCounts have no Rime structure and
/// stay where they are.
enum LearningMigration {
    /// word + toneless syllables (nil for userCounts)
    /// -> tonal syllable spellings, or nil to skip.
    typealias ReadingResolver =
        (_ word: String, _ toneless: [String]?) -> [String]?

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
        var syllables: [String]  // tonal spellings
        var text: String
        var commits: Int
        var dee: Double
        var lastPicked: Double
    }

    static let markerName = "rime_learning_import.json"
    static let snapshotNames = [
        "wanxiang_qp.userdb.txt",
        "wanxiang_sp.userdb.txt",
    ]

    /// Run the import unless the marker exists.
    /// Returns the report, or nil when already done
    /// (or when a write failed -- no marker is left,
    /// so the next launch retries; originals are
    /// untouched either way).
    static func runIfNeeded(
        learningDir: URL, rimeDir: URL,
        now: Double = Date().timeIntervalSince1970,
        resolve: ReadingResolver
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
        let codeTimes = LearningStore.loadGuarded(
            [String: [String: Double]].self,
            url: learningDir.appendingPathComponent(
                "user_code_count_times.json")) ?? [:]
        let phrases = LearningStore.loadGuarded(
            [String: [String: Int]].self,
            url: learningDir.appendingPathComponent(
                "user_phrases.json")) ?? [:]
        let phraseTimes = LearningStore.loadGuarded(
            [String: [String: Double]].self,
            url: learningDir.appendingPathComponent(
                "user_phrase_times.json")) ?? [:]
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
            let key = entry.syllables.joined(separator: " ")
                + "\t" + entry.text
            if let old = merged[key] {
                merged[key] = Entry(
                    syllables: entry.syllables,
                    text: entry.text,
                    commits: max(old.commits,
                                 entry.commits),
                    dee: max(old.dee, entry.dee),
                    lastPicked: max(old.lastPicked,
                                    entry.lastPicked))
            } else {
                merged[key] = entry
            }
        }
        func importCoded(
            _ table: [String: [String: Int]],
            times: [String: [String: Double]],
            counter: WritableKeyPath<Report, Int>
        ) {
            for (code, row) in table {
                guard let toneless =
                        tonelessSyllables(code: code)
                else {
                    report.skippedBadCode += row.count
                    continue
                }
                for (word, count) in row where count > 0 {
                    guard let tonal = resolve(word, toneless),
                          !tonal.isEmpty else {
                        report.skippedNoReading += 1
                        continue
                    }
                    let last = times[code]?[word] ?? 0
                    add(Entry(
                        syllables: tonal, text: word,
                        commits: count,
                        dee: dee(count: count, last: last,
                                 now: now),
                        lastPicked: last))
                    report[keyPath: counter] += 1
                }
            }
        }
        importCoded(codeCounts, times: codeTimes,
                    counter: \.fromCodeCounts)
        importCoded(phrases, times: phraseTimes,
                    counter: \.fromPhrases)
        for (word, count) in userCounts where count > 0 {
            guard let tonal = resolve(word, nil),
                  !tonal.isEmpty else {
                report.skippedNoReading += 1
                continue
            }
            add(Entry(
                syllables: tonal, text: word,
                commits: count,
                dee: dee(count: count, last: 0, now: now),
                lastPicked: 0))
            report.fromUserCounts += 1
        }
        let entries = Array(merged.values)
        report.imported = entries.count
        let text = snapshotText(entries: entries)
        do {
            try FileManager.default.createDirectory(
                at: rimeDir,
                withIntermediateDirectories: true)
            for name in snapshotNames {
                try text.write(
                    to: rimeDir.appendingPathComponent(name),
                    atomically: true, encoding: .utf8)
            }
            // Marker last: a crash before it retries
            // the whole import, which max-merges.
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
    /// Odd length = dangling initial (partial pick),
    /// not a complete reading: nil, counted as skip.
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

    /// Initial dynamic weight: same 7d/30d age
    /// brackets as the legacy decay (unknown age =
    /// middle factor), dee ~= decayed commit count,
    /// capped at librime's 10000.
    static func dee(
        count: Int, last: Double, now: Double
    ) -> Double {
        let factor: Double
        if last == 0 {
            factor = 0.6
        } else {
            let ageDays = (now - last) / 86400
            factor = ageDays < 7 ? 1.0
                : (ageDays < 30 ? 0.6 : 0.3)
        }
        return min(10000, Double(count) * factor)
    }

    /// Plain userdb snapshot text. Tick is relative
    /// order by last-picked time (oldest = 1); the
    /// merger decays dee against /tick on restore.
    static func snapshotText(
        entries: [Entry]
    ) -> String {
        let sorted = entries.sorted {
            ($0.lastPicked, $0.text)
                < ($1.lastPicked, $1.text)
        }
        var lines = [
            "# Rime user dictionary",
            "#@/db_type\tuserdb",
            "#@/tick\t\(max(1, sorted.count))",
        ]
        for (index, entry) in sorted.enumerated() {
            let code = entry.syllables
                .joined(separator: " ") + " "
            let deeText = String(
                format: "%.4f", entry.dee)
            lines.append(
                "\(code)\t\(entry.text)"
                + "\tc=\(entry.commits) d=\(deeText)"
                + " t=\(index + 1)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
