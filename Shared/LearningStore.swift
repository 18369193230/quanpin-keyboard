import Foundation
/// Unified learning-table storage for both modes:
/// same JSON files/formats as before, one mechanism.
enum LearningStore {
    static func load<T: Decodable>(_ type: T.Type, url: URL) -> T? {
        guard let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    /// Corrupt file is preserved as `.bak` before any
    /// overwrite; missing main falls back to backup.
    static func loadGuarded<T: Decodable>(_ type: T.Type, url: URL) -> T? {
        if let value = load(type, url: url) { return value }
        let backup = url.appendingPathExtension("bak")
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: url, to: backup)
        }
        return load(type, url: backup)
    }
    @discardableResult
    static func write<T: Encodable>(_ value: T, url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(value)
        else { return false }
        return write(data, url: url)
    }
    @discardableResult
    static func write(_ data: Data, url: URL) -> Bool {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }
    /// Bound a nested count table; true if pruned.
    @discardableResult
    static func pruneNested(
        _ table: inout [String: [String: Int]],
        leafCap: Int, keyCap: Int, keepKeys: Int
    ) -> Bool {
        var pruned = false
        if table.values.reduce(0, { $0 + $1.count }) > leafCap {
            pruned = true
            for key in Array(table.keys) {
                table[key] = table[key]?.filter { $0.value >= 2 }
                if table[key]?.isEmpty == true {
                    table[key] = nil
                }
            }
        }
        if table.count > keyCap {
            pruned = true
            let sorted = table.sorted {
                ($0.value.values.max() ?? 0)
                    > ($1.value.values.max() ?? 0)
            }
            table = Dictionary(uniqueKeysWithValues: Array(sorted.prefix(keepKeys)))
        }
        return pruned
    }
    /// Drop a word from every row (reset frequency).
    static func removeWord<V>(_ word: String, from table: inout [String: [String: V]]) {
        for key in Array(table.keys) {
            table[key]?.removeValue(forKey: word)
            if table[key]?.isEmpty == true {
                table[key] = nil
            }
        }
    }
    /// Sweep a times table to exactly the keys live
    /// in its counts table, assigning only on change
    /// (didSet dirty-marking makes unconditional
    /// assignment re-encode on every persist).
    static func sweepOrphans<V, W>(
        _ times: inout [String: [String: V]],
        liveIn counts: [String: [String: W]]) {
        for code in Array(times.keys) {
            let live = counts[code] ?? [:]
            if let row = times[code] {
                let kept = row.filter { live[$0.key] != nil }
                if kept.count != row.count {
                    times[code] = kept
                }
            }
            if times[code]?.isEmpty == true {
                times[code] = nil
            }
        }
    }
}
/// Shared debounced persist, total defer capped.
final class DebouncedPersist {
    private let queue: DispatchQueue
    private let debounce: TimeInterval
    private var work: DispatchWorkItem?
    private var firstScheduledAt: Date?
    init(queue: DispatchQueue, debounce: TimeInterval) {
        self.queue = queue
        self.debounce = debounce
    }
    func schedule(_ action: @escaping () -> Void) {
        if firstScheduledAt == nil { firstScheduledAt = Date() }
        let waited = Date().timeIntervalSince(firstScheduledAt ?? Date())
        let delay = max(0.5, min(debounce, 10.0 - waited))
        work?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.firstScheduledAt = nil
            action()
        }
        work = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }
    var isPending: Bool { work != nil }
    func cancel() {
        work?.cancel()
        work = nil
        firstScheduledAt = nil
    }
}
