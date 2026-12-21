import Foundation
import SQLite3

/// The one SQLite connection to the active unified
/// dictionary, shared by both engines (2026-12-16
/// reuse rule): one handle, one mmap, one 4MiB
/// page cache, one statement cache, one query path.
/// Reopening is visible to both modes at once; the
/// engines only drop derived caches. Transient
/// handles on other files (import staging, word-
/// frequency build) stay local to those jobs.
///
/// Threading: `lock` is held for the whole query;
/// lock order is engine lock -> this lock, never
/// the reverse. The row closure runs under the
/// lock and must only read columns.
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
    /// Bumped on open/close: file-under-me changed.
    var generation: Int {
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }
    /// Stamp (name-size-mtime) of the open file:
    /// same-version vs replaced-on-disk check.
    var stamp: String? {
        lock.lock()
        defer { lock.unlock() }
        return openStamp
    }
    static func fileStamp(path: String) -> String? {
        PackageInstall.fileStamp(
            of: URL(fileURLWithPath: path))
    }

    /// Statement-cache bound: template-built SQL
    /// with bound values keeps distinct statements
    /// in the dozens; 64 is headroom, valve clears
    /// whole rather than growing.
    private static let stmtLimit = 64

    private init() {}

    /// Return the 4MiB page cache to the OS without
    /// closing the connection or dropping the
    /// statement cache (full trim / long hide only;
    /// next queries re-warm pages they touch).
    func releasePageCache() {
        lock.lock(); defer { lock.unlock() }
        if let handle {
            sqlite3_db_release_memory(handle)
        }
    }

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

    /// Open read-only, closing whatever was open.
    /// Mapped file (purgeable pages, not heap) +
    /// 4MiB page cache: one copy for both modes.
    /// The merged pack is 431MB on disk with the old
    /// non-covering indexes (575MB once a pack import
    /// builds the covering pinyin/initials indexes --
    /// see Engine.ensureWordIndex), so on old packs
    /// every query row is a random table-page touch;
    /// at the old 512KiB cache / 64MB mmap the working
    /// set thrashed cold pages (2026-12-18 log
    /// compute-sp p95 20.09, qp-span p95 9.17,
    /// external 112.9MB). Page cache is bounded
    /// malloc, mmap pages purgeable.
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
                     "PRAGMA mmap_size = 134217728",
                     nil, nil, nil)
        sqlite3_exec(newHandle,
                     "PRAGMA cache_size = -4096",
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

    /// The one entries query template: lanes pass
    /// columns/condition only; LIMIT is a bind so
    /// statement-cache keys stay few.
    static func entriesSQL(columns: String,
                           condition: String,
                           from: String = "entries",
                           ordered: Bool = true) -> String {
        "SELECT \(columns) FROM \(from) WHERE \(condition)"
            + (ordered ? " ORDER BY score DESC" : "")
            + " LIMIT ?"
    }

    /// Run a query; `map` reads one row (nil skips
    /// it). Counts into the PerfLog query ledger.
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
        // template): reserve instead of growing
        // 0->1->2->4... through realloc copies on
        // every query, both modes, every keystroke.
        // Capped at 64: limits run to 300 but most
        // pages return far fewer rows, and reserving
        // the full limit allocated up to ~17KB of
        // transient array per query (25k queries in
        // the 2026-12-16 mixed session) interleaved
        // with resident allocations -- arena
        // fragmentation churn. Full pages realloc
        // once or twice past 64, the rare case.
        if case .int(let limit) = binds.last {
            rows.reserveCapacity(min(limit, 64))
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let row = map(stmt) { rows.append(row) }
        }
        sqlite3_reset(stmt)
        return rows
    }
}
