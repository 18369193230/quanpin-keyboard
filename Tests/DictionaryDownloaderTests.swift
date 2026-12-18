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
}
