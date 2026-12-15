import Foundation

struct ClipboardItem: Codable {
    let text: String
    let date: Date
}

/// Clipboard history storage shared by the keyboard and the
/// host app through the App Group container
/// (clipboard/clipboard_history.json).
///
/// Division of labour, forced by iOS: capture can only happen
/// in the keyboard (UIPasteboard is readable there while the
/// keyboard is on screen with Full Access; the host app cannot
/// read it in the background and the user will not switch apps
/// to copy). Everything else -- storage, cleanup/compaction,
/// stats -- lives here so the host app can manage the history
/// and the keyboard only appends captures and reads the file
/// when its panel opens.
///
/// Captures made while the history is not decoded in the
/// keyboard go to a small append-only journal
/// (clipboard_journal.jsonl, one JSON item per line) instead
/// of decoding + re-encoding the whole history; the journal
/// is merged into the history on the next panel open (or by
/// the host app's compaction). History rewrites stream item
/// by item to a temp file, so the write peak is the largest
/// single item, not the whole file.
enum ClipboardHistory {
    struct Stats {
        var count: Int
        var textBytes: Int
        var fileBytes: Int
    }

    private static let revisionKey = "clipboard_revision"
    private static let clearedAtKey = "clipboard_cleared_at"

    /// Bumped by whichever side rewrites the history file
    /// (keyboard save, app compaction/clear) so the other side
    /// can tell its in-memory copy is stale.
    static var revision: Int {
        get { Settings.defaults.integer(forKey: revisionKey) }
        set { Settings.defaults.set(newValue, forKey: revisionKey) }
    }

    /// Journal entries captured at or before this moment were
    /// wiped by a host-app clear and must not resurrect on
    /// merge. Seconds since reference date; 0 = never cleared.
    static var clearedAt: TimeInterval {
        get { Settings.defaults.double(forKey: clearedAtKey) }
        set { Settings.defaults.set(newValue, forKey: clearedAtKey) }
    }

    // MARK: - Locations

    private static var legacyURL: URL {
        FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("clipboard_history.json")
    }

    private static var sharedDirectory: URL? {
        SharedContainer.rootURL?.appendingPathComponent(
            "clipboard", isDirectory: true)
    }

    static var isShared: Bool { sharedDirectory != nil }

    /// History file the caller should use. In the host app
    /// this is always the shared file (its own Documents are
    /// a different sandbox; the legacy file there is not the
    /// keyboard's). Without an App Group the keyboard falls
    /// back to its private container, as before.
    static var fileURL: URL {
        if let dir = sharedDirectory {
            return dir.appendingPathComponent(
                "clipboard_history.json")
        }
        return legacyURL
    }

    static var journalURL: URL {
        if let dir = sharedDirectory {
            return dir.appendingPathComponent(
                "clipboard_journal.jsonl")
        }
        return legacyURL.deletingLastPathComponent()
            .appendingPathComponent("clipboard_journal.jsonl")
    }

    /// One-time copy of the keyboard's legacy history into
    /// the shared container (copy only, legacy kept). Only
    /// the keyboard can see the legacy file. Call from a
    /// background queue before the first read/write; cheap
    /// no-op once the shared file exists.
    static func ensureMigrated() {
        guard SharedContainer.isKeyboardProcess,
              let dir = sharedDirectory else { return }
        let fm = FileManager.default
        let target = fileURL
        guard !fm.fileExists(atPath: target.path),
              fm.fileExists(atPath: legacyURL.path)
        else { return }
        try? fm.createDirectory(
            at: dir, withIntermediateDirectories: true)
        let staging = dir.appendingPathComponent(
            ".migrating-clipboard_history.json")
        try? fm.removeItem(at: staging)
        do {
            try fm.copyItem(at: legacyURL, to: staging)
            if fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: staging)
            } else {
                try fm.moveItem(at: staging, to: target)
            }
        } catch {
            try? fm.removeItem(at: staging)
        }
    }

    // MARK: - Reading

    /// Decode the whole history. The file is memory-mapped
    /// so the raw bytes are file-backed pages, not heap; the
    /// decoded strings are the resident cost, which is why
    /// the keyboard only calls this when its panel opens and
    /// drops the result when the panel closes.
    static func load() -> [ClipboardItem] {
        ensureMigrated()
        guard let data = try? Data(
            contentsOf: fileURL, options: .mappedIfSafe),
              let items = try? JSONDecoder().decode(
                [ClipboardItem].self, from: data)
        else { return [] }
        return items
    }

    static func loadJournal() -> [ClipboardItem] {
        guard let data = try? Data(
            contentsOf: journalURL, options: .mappedIfSafe),
              !data.isEmpty
        else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap {
            try? decoder.decode(
                ClipboardItem.self, from: Data($0))
        }
    }

    /// Merge journal captures into a decoded history with the
    /// same semantics as sequential add() calls (newest
    /// first, re-capturing a text moves it to the front),
    /// dropping anything captured before a host-app clear.
    /// Returns the merged history and whether it changed.
    static func merging(
        journal: [ClipboardItem],
        into history: [ClipboardItem],
        maxItems: Int
    ) -> (items: [ClipboardItem], changed: Bool) {
        let cutoff = clearedAt
        let fresh = journal.filter {
            $0.date.timeIntervalSinceReferenceDate > cutoff
                && !LLMConfig.isExportedConfig($0.text)
        }
        guard !fresh.isEmpty else { return (history, false) }
        var seen = Set<String>()
        var added: [ClipboardItem] = []
        for item in fresh.reversed()
        where seen.insert(item.text).inserted {
            added.append(item)
        }
        var merged = added + history.filter {
            !seen.contains($0.text)
        }
        if merged.count > maxItems {
            merged = Array(merged.prefix(maxItems))
        }
        return (merged, true)
    }

    // MARK: - Writing

    /// Append captures to the journal without touching the
    /// history file. Call on a serial queue.
    static func appendJournal(_ items: [ClipboardItem]) {
        guard !items.isEmpty else { return }
        ensureMigrated()
        let url = journalURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        // Stream line by line: accumulating the batch in
        // one Data first copied every item's encoded bytes
        // a second time, so a multi-MB capture peaked at
        // roughly twice its size on top of the string
        // itself. Peak here is one encoded item.
        let encoder = JSONEncoder()
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(
                atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url)
        else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        for item in items {
            guard let line = try? encoder.encode(item)
            else { continue }
            try? handle.write(contentsOf: line)
            try? handle.write(contentsOf: Data([0x0A]))
        }
    }

    static func clearJournal() {
        try? FileManager.default.removeItem(at: journalURL)
    }

    /// Rewrite the history file, streaming one item at a
    /// time to a temp file in the same directory and swapping
    /// it into place. The old whole-array JSONEncoder encode
    /// peaked at roughly the file size on every capture;
    /// this peaks at the largest single item. Call on a
    /// serial queue.
    @discardableResult
    static func write(_ items: [ClipboardItem]) -> Bool {
        ensureMigrated()
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        let temp = dir.appendingPathComponent(
            ".clipboard_history.tmp")
        try? FileManager.default.removeItem(at: temp)
        guard FileManager.default.createFile(
            atPath: temp.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: temp)
        else { return false }
        let encoder = JSONEncoder()
        var ok = true
        do {
            try handle.write(contentsOf: Data("[".utf8))
            for (index, item) in items.enumerated() {
                if index > 0 {
                    try handle.write(contentsOf: Data(",".utf8))
                }
                try handle.write(
                    contentsOf: encoder.encode(item))
            }
            try handle.write(contentsOf: Data("]".utf8))
            try handle.close()
        } catch {
            ok = false
            try? handle.close()
        }
        guard ok else {
            try? FileManager.default.removeItem(at: temp)
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(
                    url, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(
                    at: temp, to: url)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return false
        }
    }

    // MARK: - Host-app management

    static func stats() -> Stats {
        let items = load()
        let merged = merging(
            journal: loadJournal(), into: items,
            maxItems: Int.max).items
        return Stats(
            count: merged.count,
            textBytes: merged.reduce(0) {
                $0 + $1.text.utf8.count
            },
            fileBytes: fileSize)
    }

    static var fileSize: Int {
        let attrs = try? FileManager.default.attributesOfItem(
            atPath: fileURL.path)
        return (attrs?[.size] as? Int) ?? 0
    }

    /// Host-app cleanup: merge the journal, drop duplicate
    /// texts (newest wins) and any exported LLM config an old
    /// version captured, rewrite the file compactly. Item
    /// cap and contents are otherwise untouched.
    @discardableResult
    static func compact(maxItems: Int) -> Stats {
        let merged = merging(
            journal: loadJournal(), into: load(),
            maxItems: maxItems).items
        var seen = Set<String>()
        var cleaned: [ClipboardItem] = []
        for item in merged
        where !LLMConfig.isExportedConfig(item.text)
            && seen.insert(item.text).inserted {
            cleaned.append(item)
        }
        if cleaned.count > maxItems {
            cleaned = Array(cleaned.prefix(maxItems))
        }
        if write(cleaned) {
            clearJournal()
            revision += 1
        }
        return Stats(
            count: cleaned.count,
            textBytes: cleaned.reduce(0) {
                $0 + $1.text.utf8.count
            },
            fileBytes: fileSize)
    }

    /// Host-app clear: empty history + journal, stamp the
    /// clear so in-flight journal captures from before it do
    /// not resurrect, bump the revision so a keyboard holding
    /// the old history in memory drops it.
    @discardableResult
    static func clearAll() -> Stats {
        clearedAt = Date().timeIntervalSinceReferenceDate
        clearJournal()
        if write([]) {
            revision += 1
        }
        return Stats(count: 0, textBytes: 0, fileBytes: fileSize)
    }
}
