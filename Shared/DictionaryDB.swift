import Foundation
import SQLite3

/// The one SQLite connection to the active unified
/// dictionary, shared by both engines (2026-12-16
/// reuse rule). Before this, shuangpin and quanpin
/// each opened the same file: two page caches, two
/// statement caches, quanpin without mmap, and a
/// dictionary update that reopened one connection
/// left the other serving the old file until its own
/// change check happened to run. Now there is one
/// handle, one mmap, one 512KiB page cache, one
/// bounded statement cache, and one query path;
/// reopening it is visible to both modes at once and
/// the engines only drop their derived caches.
///
/// Transient handles on *other* files (staging /
/// merging / patching copies during import, the
/// word-frequency index build) are not this
/// connection and stay local to those jobs: they read
/// or write a file that is not the active dictionary.
///
/// Threading: every entry point takes `lock`, held
/// for the whole prepare/bind/step of a query, so a
/// statement is never stepped by two threads or
/// finalized under a running query. Lock order is
/// engine lock -> this lock, never the reverse (this
/// type calls nothing back). The row-mapping closure
/// runs under the lock: it must only read columns.
final class DictionaryDB {
    static let shared = DictionaryDB()

    enum Bind {
        case text(String)
        case int(Int)
    }

    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var stmtCache: [String: OpaquePointer] = [:]
    private var openPath: String?
    private var openStamp: String?
    private var generationValue = 0
    /// Bumped on every open/close so owners can tell
    /// the file under them changed.
    var generation: Int {
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }
    /// Stamp (name-size-mtime) of the open file, so
    /// the other engine can tell "already open, same
    /// file version" from "file replaced on disk"
    /// without reopening.
    var stamp: String? {
        lock.lock()
        defer { lock.unlock() }
        return openStamp
    }
    static func fileStamp(path: String) -> String? {
        let attrs = try? FileManager.default
            .attributesOfItem(atPath: path)
        guard let attrs,
              let size = attrs[.size] as? NSNumber,
              let modified = attrs[.modificationDate]
                as? Date else { return nil }
        return "\((path as NSString).lastPathComponent)"
            + "-\(size.intValue)"
            + "-\(modified.timeIntervalSince1970)"
    }

    /// Statement-cache bound. SQL text is built from
    /// the one template below with LIMIT and filter
    /// values bound, not interpolated, so the distinct
    /// statements both engines use number in the
    /// dozens; 64 is headroom, and the valve clears
    /// whole rather than growing (the old quanpin
    /// valve, now the only one). Each prepared
    /// statement is a few KB of SQLite heap.
    private static let stmtLimit = 64

    private init() {}

    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return handle != nil
    }

    var path: String? {
        lock.lock()
        defer { lock.unlock() }
        return openPath
    }

    /// Open `path` read-only, closing whatever was
    /// open. Memory shape: the file is memory-mapped
    /// (OS page cache, clean pages purgeable, not heap
    /// footprint) and SQLite's heap page cache is cut
    /// to 512KiB -- one copy of each, for both modes,
    /// instead of quanpin paying a second page cache
    /// with no mmap at all.
    @discardableResult
    func open(path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
        var newHandle: OpaquePointer?
        guard FileManager.default.fileExists(atPath: path),
              sqlite3_open_v2(path, &newHandle,
                              SQLITE_OPEN_READONLY,
                              nil) == SQLITE_OK,
              let newHandle else {
            if let newHandle { sqlite3_close(newHandle) }
            generationValue &+= 1
            return false
        }
        sqlite3_exec(newHandle,
                     "PRAGMA mmap_size = 67108864",
                     nil, nil, nil)
        sqlite3_exec(newHandle,
                     "PRAGMA cache_size = -512",
                     nil, nil, nil)
        handle = newHandle
        openPath = path
        openStamp = Self.fileStamp(path: path)
        generationValue &+= 1
        return true
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
        generationValue &+= 1
    }

    private func closeLocked() {
        for stmt in stmtCache.values {
            sqlite3_finalize(stmt)
        }
        stmtCache = [:]
        if let handle { sqlite3_close(handle) }
        handle = nil
        openPath = nil
        openStamp = nil
    }

    /// The one entries-table query template. Lanes
    /// differ only in columns and condition; the
    /// skeleton (table, score order, bound LIMIT) is
    /// written once. LIMIT is a bind, not interpolated
    /// text, so statement-cache keys stay few.
    static func entriesSQL(columns: String,
                           condition: String,
                           ordered: Bool = true) -> String {
        "SELECT \(columns) FROM entries WHERE \(condition)"
            + (ordered ? " ORDER BY score DESC" : "")
            + " LIMIT ?"
    }

    /// Run a query on the shared connection. `map`
    /// reads one row's columns; returning nil skips
    /// the row. Counts into the PerfLog query ledger
    /// for both modes (prefix/association fetches used
    /// to bypass the ledger; the log now counts every
    /// dictionary query, which is what it claimed).
    func query<T>(sql: String, binds: [Bind],
                  map: (OpaquePointer) -> T?) -> [T] {
        let perfT0 = CFAbsoluteTimeGetCurrent()
        defer {
            PerfLog.queryCount += 1
            PerfLog.queryMs +=
                (CFAbsoluteTimeGetCurrent() - perfT0) * 1000
        }
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return [] }
        let stmt: OpaquePointer?
        if let cached = stmtCache[sql] {
            stmt = cached
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(
                handle, sql, -1, &prepared, nil) == SQLITE_OK,
                  let prepared else { return [] }
            if stmtCache.count >= Self.stmtLimit {
                for old in stmtCache.values {
                    sqlite3_finalize(old)
                }
                stmtCache = [:]
            }
            stmtCache[sql] = prepared
            stmt = prepared
        }
        guard let stmt else { return [] }
        let transient = unsafeBitCast(
            -1, to: sqlite3_destructor_type.self)
        for (index, bind) in binds.enumerated() {
            switch bind {
            case .text(let value):
                sqlite3_bind_text(stmt, Int32(index + 1),
                                  value, -1, transient)
            case .int(let value):
                sqlite3_bind_int(stmt, Int32(index + 1),
                                 Int32(value))
            }
        }
        var rows: [T] = []
        // Every caller binds LIMIT last (entriesSQL
        // template): reserve it instead of growing
        // 0->1->2->4... through realloc copies on
        // every query, both modes, every keystroke.
        if case .int(let limit) = binds.last {
            rows.reserveCapacity(min(limit, 1024))
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let row = map(stmt) { rows.append(row) }
        }
        sqlite3_reset(stmt)
        return rows
    }
}
