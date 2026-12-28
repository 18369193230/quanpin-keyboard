import Darwin
import Foundation
import UIKit

/// Clipboard history in the keyboard.
///
/// Capture must stay here: iOS only lets the keyboard read
/// the pasteboard while it is on screen (and only with Full
/// Access); the host app cannot capture in the background.
/// Storage moved to the App Group shared container
/// (ClipboardHistory); the keyboard reads it when the
/// panel opens.
///
/// Memory discipline (the panel-open footprint jump from
/// ~50MB to ~77MB): the decoded history is NOT resident.
/// It used to decode on every keyboard appear and stay for
/// the process lifetime, and every capture re-encoded the
/// whole history as one JSON blob. Now:
/// - captures while unloaded append to a small journal file
///   (no decode, no re-encode);
/// - the history decodes (memory-mapped) only when the
///   panel opens, merging the journal then;
/// - closing the panel / disappearing / memory warning
///   drops the decoded items and returns malloc arenas;
/// - rewrites stream item by item (ClipboardHistory.write).
///
/// Main-thread only, except file IO on ioQueue. Changes that
/// need the decoded history (remove, clear, panel reload)
/// queue until the load lands, as before.
final class ClipboardStore {
    static let shared = ClipboardStore()

    private(set) var items: [ClipboardItem] = []
    /// Bumped on every change to items, so views can tell whether the
    /// history changed without comparing its contents.
    private(set) var revision = 0
    /// Sum of item text UTF-8 bytes while loaded; kept after
    /// unload as the last known size for the perf log.
    private(set) var totalTextBytes = 0
    private var lastChangeCount: Int
    /// Pasteboard generation the user removed from the history (deleted
    /// the item that is the current pasteboard content, or cleared the
    /// history). Automatic capture, force included, skips it until the
    /// pasteboard changes, so the removed text does not come back when
    /// the panel reopens. Persisted so it survives extension restarts.
    private var suppressedChangeCount: Int?
    private static let suppressedKey = "clipboard_suppressed_change_count"
    /// Deleted-item tombstones: FNV hash of the text -> pasteboard
    /// changeCount at deletion. The pasteboard may still hold the
    /// deleted text; without a comparison object left behind,
    /// force capture on panel open re-ingests it as new. Same
    /// changeCount = still that old copy, skip; changed count =
    /// the user copied again, capture and drop the tombstone.
    private var tombstones: [String] = []
    private static let tombstonesKey = "clipboard_deleted_tombstones"
    private let defaults = UserDefaults.standard
    private let maxItems = 5000
    /// ClipboardHistory.revision as of our last load/save;
    /// a different value means the host app rewrote the file.
    private var lastSeenRevision = ClipboardHistory.revision

    private init() {
        lastChangeCount = defaults.integer(forKey: "clipboard_last_change_count")
        suppressedChangeCount = defaults.object(
            forKey: Self.suppressedKey) as? Int
        tombstones = defaults.stringArray(
            forKey: Self.tombstonesKey) ?? []
    }

    private static func tombstoneHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    private enum LoadState { case notLoaded, loading, loaded }
    private var loadState = LoadState.notLoaded
    var isLoaded: Bool { loadState == .loaded }
    /// Changes requested before the history finished loading.
    private var pendingOps: [() -> Void] = []
    private var loadCompletions: [() -> Void] = []
    /// Serial queue for all clipboard file IO: journal
    /// appends, history decode, streaming rewrites. Serial
    /// so a journal append can never interleave with the
    /// load that merges and clears the journal.
    private static let ioQueue =
        DispatchQueue(label: "shuangpin.clipboard-io", qos: .utility,
                      autoreleaseFrequency: .workItem)

    /// Start decoding the history in the background (once,
    /// until unload). Call when the panel opens, not on
    /// keyboard appear. The completion runs on the main
    /// thread once the history is in memory, right away if
    /// it already is.
    func loadIfNeeded(completion: (() -> Void)? = nil) {
        checkExternalRevision()
        switch loadState {
        case .loaded:
            completion?()
        case .loading:
            if let completion { loadCompletions.append(completion) }
        case .notLoaded:
            loadState = .loading
            if let completion { loadCompletions.append(completion) }
            let maxItems = self.maxItems
            Self.ioQueue.async {
                let history = ClipboardHistory.load()
                let journal = ClipboardHistory.loadJournal()
                let merged = ClipboardHistory.merging(
                    journal: journal, into: history,
                    maxItems: maxItems)
                var items = merged.items.filter {
                    !LLMConfig.isExportedConfig($0.text)
                }
                if items.count > maxItems {
                    items = Array(items.prefix(maxItems))
                }
                let changed = merged.changed
                    || items.count != history.count
                if changed {
                    // Persist the merge so the journal can go;
                    // streaming write, peak = largest item.
                    if ClipboardHistory.write(items) {
                        ClipboardHistory.clearJournal()
                    }
                } else if !journal.isEmpty {
                    // Journal held only pre-clear / config
                    // entries; they are dead weight now.
                    ClipboardHistory.clearJournal()
                }
                let bytes = items.reduce(0) {
                    $0 + $1.text.utf8.count
                }
                DispatchQueue.main.async {
                    ClipboardStore.shared.finishLoad(
                        items, textBytes: bytes)
                }
            }
        }
    }

    private func finishLoad(_ history: [ClipboardItem],
                            textBytes: Int) {
        // A panel closed (unload) while decoding: the load
        // was abandoned, drop the result instead of keeping
        // the history resident behind a closed panel.
        guard loadState == .loading else {
            loadCompletions = []
            pendingOps = []
            ArenaRelief.boundary()
            return
        }
        items = history
        totalTextBytes = textBytes
        lastSeenRevision = ClipboardHistory.revision
        loadState = .loaded
        revision &+= 1
        publishStats()
        let ops = pendingOps
        pendingOps = []
        for op in ops { op() }
        let completions = loadCompletions
        loadCompletions = []
        for completion in completions { completion() }
        // Decode/merge/write transients (journal merge,
        // streaming rewrite buffers) are dead once the
        // panel has its rows; return their arena pages
        // now instead of carrying them as fragmentation
        // until panel close (frag 73.8 on device, 1.1.30
        // log). Panel open is not the typing hot path.
        ArenaRelief.boundary()
    }

    /// Drop the decoded history. The file (plus journal) is
    /// the source of truth; the next panel open decodes
    /// again. phys_footprint counts malloc arenas that are
    /// not returned to the OS, so ask for them back --
    /// otherwise the footprint stays at the decode peak and
    /// looks like a leak.
    func unload() {
        // Queued remove/clear must not be dropped; the next
        // unload opportunity (disappear / memory warning)
        // will release once they have run.
        guard loadState != .notLoaded, pendingOps.isEmpty
        else { return }
        items = []
        // Panel rows keyed by the old revision must not
        // keep stale indices into the emptied list.
        revision &+= 1
        loadState = .notLoaded
        pendingOps = []
        loadCompletions = []
        publishStats()
        ArenaRelief.boundary()
    }

    /// The shared history was rewritten externally:
    /// any in-memory copy is stale. Drop it; the panel
    /// reloads on next open (or right away if open, via the
    /// caller's loadIfNeeded).
    func checkExternalRevision() {
        let current = ClipboardHistory.revision
        guard current != lastSeenRevision else { return }
        lastSeenRevision = current
        if loadState == .loaded {
            unload()
        }
    }

    /// Run a change now if the history is loaded, otherwise queue it
    /// (starting the load if nothing did yet).
    private func whenLoaded(_ op: @escaping () -> Void) {
        if loadState == .loaded {
            op()
        } else {
            pendingOps.append(op)
            loadIfNeeded()
        }
    }

    private func publishStats() {
        PerfLog.clipboardCount = items.count
        PerfLog.clipboardTextBytes = totalTextBytes
        PerfLog.clipboardLoaded = isLoaded
        PerfLog.clipboardTombstones = tombstones.count
    }

    /// Persist the in-memory history (streaming write on
    /// ioQueue) and record our revision first so our own
    /// save does not look like an external rewrite.
    private func save() {
        let snapshot = items
        defaults.set(lastChangeCount,
                     forKey: "clipboard_last_change_count")
        guard loadState == .loaded else { return }
        lastSeenRevision = ClipboardHistory.revision + 1
        ClipboardHistory.revision = lastSeenRevision
        Self.ioQueue.async {
            // A silently failed write resurrects deletions
            // on cold start; one retry, same as load merge.
            if !ClipboardHistory.write(snapshot) {
                ClipboardHistory.write(snapshot)
            }
        }
    }

    /// Capture the current pasteboard if it changed since last seen.
    /// With `force`, capture even if the change count looks unchanged
    /// (first run, or the user explicitly opened the clipboard panel).
    func captureIfChanged(hasFullAccess: Bool, force: Bool = false) {
        guard hasFullAccess else { return }
        let pasteboard = UIPasteboard.general
        let count = pasteboard.changeCount
        if let suppressed = suppressedChangeCount {
            if count == suppressed { return }
            // The pasteboard changed since the removal: capture normally.
            suppressedChangeCount = nil
            defaults.removeObject(forKey: Self.suppressedKey)
        }
        guard force || count != lastChangeCount else { return }
        lastChangeCount = count
        // Respect the concealed/transient markers password managers set.
        let types = pasteboard.types
        if types.contains("org.nspasteboard.ConcealedType")
            || types.contains("org.nspasteboard.TransientType") {
            defaults.set(count,
                         forKey: "clipboard_last_change_count")
            return
        }
        guard let text = pasteboard.string, !text.isEmpty,
              !LLMConfig.isExportedConfig(text) else {
            defaults.set(count,
                         forKey: "clipboard_last_change_count")
            return
        }
        let tombstone = Self.tombstoneHash(text)
        if let at = tombstones.firstIndex(where: {
            $0.hasPrefix(tombstone + ":")
        }) {
            if tombstones[at] == "\(tombstone):\(count)" {
                PerfLog.recordCounter(
                    "clipboardTombstoneBlocked")
                defaults.set(count,
                             forKey: "clipboard_last_change_count")
                return
            }
            // Pasteboard generation moved on: a fresh copy.
            tombstones.remove(at: at)
            defaults.set(tombstones, forKey: Self.tombstonesKey)
        }
        add(text)
    }

    func add(_ text: String) {
        guard !LLMConfig.isExportedConfig(text) else { return }
        // Clipboard capture is a personal-learning
        // event (concealed/transient already filtered
        // in captureIfChanged; sensitive lines are
        // dropped inside extraction).
        LibimeBridge.shared.recordPersonal(text)
        // The pasteboard count belongs to this moment, not to when the
        // queued change eventually runs.
        let changeCount = UIPasteboard.general.changeCount
        lastChangeCount = changeCount
        defaults.set(changeCount,
                     forKey: "clipboard_last_change_count")
        // The shared history may have been rewritten
        // while this copy sat in memory; never save
        // stale items over it.
        checkExternalRevision()
        if loadState == .loaded {
            revision &+= 1
            let byteCount = text.utf8.count
            if let old = items.first(where: { $0.text == text }) {
                totalTextBytes -= old.text.utf8.count
            }
            items.removeAll { $0.text == text }
            items.insert(ClipboardItem(text: text, date: Date()), at: 0)
            totalTextBytes += byteCount
            trimToCap()
            publishStats()
            save()
        } else {
            // Not decoded: append to the journal instead of
            // decoding the whole history just to prepend one
            // capture. Merged on next panel open.
            let item = ClipboardItem(text: text, date: Date())
            Self.ioQueue.async {
                ClipboardHistory.appendJournal([item])
            }
        }
    }

    /// Add several texts at once, equivalent to calling add() for each
    /// text in order (later duplicates win, newest first, same cap).
    func addMany(_ texts: [String]) {
        let texts = texts.filter { !LLMConfig.isExportedConfig($0) }
        guard !texts.isEmpty else { return }
        let changeCount = UIPasteboard.general.changeCount
        lastChangeCount = changeCount
        defaults.set(changeCount,
                     forKey: "clipboard_last_change_count")
        checkExternalRevision()
        if loadState == .loaded {
            applyAddMany(texts)
        } else {
            let now = Date()
            let batch = texts.map {
                ClipboardItem(text: $0, date: now)
            }
            Self.ioQueue.async {
                ClipboardHistory.appendJournal(batch)
            }
        }
    }

    private func applyAddMany(_ texts: [String]) {
        revision &+= 1
        // Sequential add() leaves the last text added at the front, so
        // walk the input backwards and keep the first sighting of each.
        let now = Date()
        var seen = Set<String>()
        var added: [ClipboardItem] = []
        added.reserveCapacity(texts.count)
        for text in texts.reversed() where seen.insert(text).inserted {
            added.append(ClipboardItem(text: text, date: now))
        }
        for item in items where seen.contains(item.text) {
            totalTextBytes -= item.text.utf8.count
        }
        items.removeAll { seen.contains($0.text) }
        items.insert(contentsOf: added, at: 0)
        totalTextBytes += added.reduce(0) { $0 + $1.text.utf8.count }
        trimToCap()
        publishStats()
        save()
    }

    private func trimToCap() {
        guard items.count > maxItems else { return }
        totalTextBytes -= items[maxItems...].reduce(0) {
            $0 + $1.text.utf8.count
        }
        items = Array(items.prefix(maxItems))
    }

    func remove(at index: Int) {
        whenLoaded { [self] in
            guard items.indices.contains(index) else { return }
            let removed = items[index].text
            revision &+= 1
            totalTextBytes -= removed.utf8.count
            items.remove(at: index)
            let pasteboard = UIPasteboard.general
            if pasteboard.string == removed {
                suppress(pasteboard.changeCount)
            }
            let tombstone = Self.tombstoneHash(removed)
            tombstones.removeAll {
                $0.hasPrefix(tombstone + ":")
            }
            tombstones.append(
                "\(tombstone):\(pasteboard.changeCount)")
            if tombstones.count > 64 {
                tombstones.removeFirst(tombstones.count - 64)
            }
            defaults.set(tombstones, forKey: Self.tombstonesKey)
            publishStats()
            save()
            // A journal copy of the deleted text (captured
            // while the history was loading) must not merge
            // back on the next panel open. Serial ioQueue:
            // appends queued before this filter are removed,
            // a fresh copy after it is kept.
            Self.ioQueue.async {
                ClipboardHistory.removeFromJournal(text: removed)
            }
        }
    }

    private func suppress(_ changeCount: Int) {
        suppressedChangeCount = changeCount
        defaults.set(changeCount, forKey: Self.suppressedKey)
    }

    func clear() {
        // Whatever is on the pasteboard now was cleared with the rest:
        // reopening the panel must not capture it again.
        suppress(UIPasteboard.general.changeCount)
        whenLoaded { [self] in
            revision &+= 1
            items = []
            totalTextBytes = 0
            publishStats()
            save()
            // Journal captures from before the clear must
            // not resurrect on the next load.
            ClipboardHistory.clearedAt =
                Date().timeIntervalSinceReferenceDate
            Self.ioQueue.async {
                ClipboardHistory.clearJournal()
            }
        }
    }
}
