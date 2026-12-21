import SQLite3
import XCTest
@testable import Shuangpin

/// Shipped base packs are table-only; the four query
/// indexes are rebuilt at import by
/// Engine.ensureWordIndex (download 184MB -> 66MB
/// gzipped for the merged pack). These tests pin that
/// an index-less DB gets all four indexes, queries
/// return the same rows as the indexed original, and
/// a second call is a no-op.
final class DictionaryIndexTests: XCTestCase {

    private func exec(_ path: String, _ sql: String) -> Bool {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle,
                              SQLITE_OPEN_READWRITE, nil)
                == SQLITE_OK, let handle else { return false }
        defer { sqlite3_close(handle) }
        return sqlite3_exec(handle, sql, nil, nil, nil)
            == SQLITE_OK
    }

    private func query(_ path: String, _ sql: String) -> [String] {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle,
                              SQLITE_OPEN_READONLY, nil)
                == SQLITE_OK, let handle else { return [] }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
                == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var rows: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var cols: [String] = []
            for i in 0..<sqlite3_column_count(stmt) {
                if let text = sqlite3_column_text(stmt, i) {
                    cols.append(String(cString: text))
                } else {
                    cols.append("NULL")
                }
            }
            rows.append(cols.joined(separator: "|"))
        }
        return rows
    }

    func testEnsureWordIndexBuildsAllFourOnTableOnlyDB() throws {
        let bundle = Bundle(for: DictionaryIndexTests.self)
        let fixture = try XCTUnwrap(bundle.url(
            forResource: "fixture_dict", withExtension: "db"))
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "dict-index-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("pack.db")
        try FileManager.default.copyItem(at: fixture, to: db)

        // Reference answers from the indexed fixture,
        // one per index lane.
        let lanes = [
            "SELECT word, score FROM entries"
                + " WHERE pinyin='wo men'"
                + " ORDER BY score DESC LIMIT 5",
            "SELECT word, score FROM entries"
                + " WHERE initials='wm'"
                + " ORDER BY score DESC LIMIT 5",
            "SELECT code, score FROM entries"
                + " WHERE word='我们'"
                + " ORDER BY score DESC LIMIT 5",
            "SELECT word, score FROM entries"
                + " WHERE code='womf'"
                + " ORDER BY score DESC LIMIT 5",
        ]
        let expected = lanes.map { query(db.path, $0) }
        XCTAssertTrue(expected.allSatisfy { !$0.isEmpty },
                      "fixture lanes must be non-empty")

        // Strip to the shipped table-only shape.
        XCTAssertTrue(exec(db.path,
            "DROP INDEX IF EXISTS idx_code_word;"
                + "DROP INDEX IF EXISTS idx_qp_pinyin;"
                + "DROP INDEX IF EXISTS idx_qp_initials;"
                + "DROP INDEX IF EXISTS idx_word;"
                + "DROP TABLE IF EXISTS sqlite_stat1;"
                + "VACUUM"))
        XCTAssertEqual(query(db.path,
            "SELECT name FROM sqlite_master"
                + " WHERE type='index'"), [])

        Engine.ensureWordIndex(atPath: db.path)

        XCTAssertEqual(
            query(db.path,
                  "SELECT name FROM sqlite_master"
                      + " WHERE type='index' ORDER BY name"),
            ["idx_code_word", "idx_qp_initials",
             "idx_qp_pinyin", "idx_word"])
        for (lane, want) in zip(lanes, expected) {
            XCTAssertEqual(query(db.path, lane), want, lane)
        }

        // Idempotent: second call changes nothing.
        Engine.ensureWordIndex(atPath: db.path)
        XCTAssertEqual(
            query(db.path,
                  "SELECT count(*) FROM sqlite_master"
                      + " WHERE type='index'"),
            ["4"])

        // Fresh imports build covering pinyin/initials
        // indexes (every quanpin lane selects
        // code/pinyin/word/score; index-only probes
        // avoid scattered cold table pages on device).
        let defs = query(db.path,
            "SELECT name || ':' || sql FROM sqlite_master"
                + " WHERE type='index' ORDER BY name")
        XCTAssertTrue(defs.contains {
            $0.hasPrefix("idx_qp_pinyin:")
                && $0.contains("code")
                && $0.contains("word")
        }, "\(defs)")
        XCTAssertTrue(defs.contains {
            $0.hasPrefix("idx_qp_initials:")
                && $0.contains("code")
                && $0.contains("pinyin")
                && $0.contains("word")
        }, "\(defs)")
    }

    /// A pack imported before the covering indexes
    /// keeps its old definitions: ensureWordIndex
    /// checks existence by name and must never rebuild
    /// on the keyboard open path (a two-index rebuild
    /// over 2.79M rows would block typing); covering
    /// arrives with the next pack import.
    func testEnsureWordIndexLeavesOldDefinitionsAlone()
        throws {
        let bundle = Bundle(for: DictionaryIndexTests.self)
        let fixture = try XCTUnwrap(bundle.url(
            forResource: "fixture_dict", withExtension: "db"))
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "dict-index-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("pack.db")
        try FileManager.default.copyItem(at: fixture, to: db)
        XCTAssertTrue(exec(db.path,
            "DROP INDEX IF EXISTS idx_qp_pinyin;"
                + "CREATE INDEX idx_qp_pinyin"
                + " ON entries (pinyin, score DESC)"))
        let before = query(db.path,
            "SELECT sql FROM sqlite_master"
                + " WHERE name='idx_qp_pinyin'")
        Engine.ensureWordIndex(atPath: db.path)
        XCTAssertEqual(
            query(db.path,
                  "SELECT sql FROM sqlite_master"
                      + " WHERE name='idx_qp_pinyin'"),
            before)
    }
}
