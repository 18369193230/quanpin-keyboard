import XCTest
@testable import Shuangpin

final class DictionaryDownloaderTests: XCTestCase {
    func testKey_stableAndDistinct() {
        let a = URL(string: "https://jtcdm.xyz/shuangpin/a.db")!
        let b = URL(string: "https://jtcdm.xyz/shuangpin/b.db")!
        XCTAssertEqual(DictionaryDownloader.key(for: a),
                       DictionaryDownloader.key(for: a))
        XCTAssertNotEqual(DictionaryDownloader.key(for: a),
                          DictionaryDownloader.key(for: b))
        XCTAssertEqual(DictionaryDownloader.key(for: a).count, 64)
    }

    func testJobMeta_roundTrip() throws {
        let meta = DictionaryDownloader.JobMeta(
            url: "https://jtcdm.xyz/shuangpin/a.db",
            expectedBytes: 149_889_024,
            receivedBytes: 66_000_000, paused: true)
        let data = try JSONEncoder().encode(meta)
        let decoded = try JSONDecoder().decode(
            DictionaryDownloader.JobMeta.self, from: data)
        XCTAssertEqual(decoded.url, meta.url)
        XCTAssertEqual(decoded.receivedBytes, 66_000_000)
        XCTAssertTrue(decoded.paused)
    }

    /// Metas written by the resumeData design (1.0.37)
    /// lack the chunked fields; they must still decode
    /// so a paused job survives the upgrade.
    func testJobMeta_legacyDecode() throws {
        let legacy = """
        {"url":"https://jtcdm.xyz/shuangpin/a.db",\
        "expectedBytes":149889024,\
        "receivedBytes":66000000,"paused":true}
        """
        let decoded = try JSONDecoder().decode(
            DictionaryDownloader.JobMeta.self,
            from: Data(legacy.utf8))
        XCTAssertTrue(decoded.paused)
        XCTAssertEqual(decoded.totalBytes, 0)
        XCTAssertTrue(decoded.compressed)
        XCTAssertFalse(decoded.compressedUnavailable)
    }

    func testContentRangeTotal() {
        XCTAssertEqual(
            DictionaryDownloader.contentRangeTotal(
                "bytes 0-4194303/66393230"), 66_393_230)
        XCTAssertEqual(
            DictionaryDownloader.contentRangeTotal(
                "bytes 4194304-8388607/66393230"),
            66_393_230)
        XCTAssertNil(
            DictionaryDownloader.contentRangeTotal(
                "bytes 0-4194303/*"))
        XCTAssertNil(
            DictionaryDownloader.contentRangeTotal("junk"))
    }

    func testGzipDecompress_roundTrip() throws {
        // gzip.compress(("自然双拼词库断点续传测试\n" * 200)
        //   .encode(), mtime=0), generated offline.
        let base64 =
            "H4sIAAAAAAACA+3KMQ5AMAAAwN2zRWJADMJsloiJBH0ObZ/"
            + "hG4a7+XK9pOp4+zY2IW/dew1xWlN5pnt9whz3Jm9jkSVJ"
            + "kiRJkiRJkiRJkiRJkiRJkiRJkv6TPqea/PnoHAAA"
        let gz = try XCTUnwrap(
            Data(base64Encoded: base64))
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "gzip-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
        }
        let source = dir.appendingPathComponent("a.gz")
        let target = dir.appendingPathComponent("a.out")
        try gz.write(to: source)
        try GzipFile.decompress(from: source, to: target)
        let out = try Data(contentsOf: target)
        XCTAssertEqual(out.count, 7400)
        XCTAssertEqual(
            String(decoding: out.prefix(37), as: UTF8.self),
            "自然双拼词库断点续传测试\n")
    }

    func testGzipHeaderLength_rejectsNonGzip() {
        XCTAssertThrowsError(
            try GzipFile.gzipHeaderLength(
                Data("not a gzip file at all".utf8)))
    }
}
