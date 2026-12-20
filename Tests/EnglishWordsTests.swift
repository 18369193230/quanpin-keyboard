import XCTest
@testable import Shuangpin

/// English pack loader (catalog kind "enwords"): the
/// downloaded list in the shared container wins over the
/// bundled en_words.txt; an invalid downloaded file falls
/// back to the bundled list instead of breaking lookup.
final class EnglishWordsTests: XCTestCase {
    override func tearDown() {
        EnglishWordList.overrideURL = nil
        super.tearDown()
    }

    private func writePack(_ name: String,
                           _ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name)
        try text.write(to: url, atomically: true,
                       encoding: .utf8)
        return url
    }

    func testEnWordsPackValidation() throws {
        // Sorted by lowercase, original casing kept.
        XCTAssertTrue(Engine.isValidEnWordsPack(at: try writePack(
            "enwords-good.txt", "CarPlay\nhappy\niOS\nZZZ\n")))
        // No trailing newline is fine.
        XCTAssertTrue(Engine.isValidEnWordsPack(at: try writePack(
            "enwords-nonl.txt", "apple\nBanana")))
        // Unsorted / duplicate / non-letter / blank / empty.
        XCTAssertFalse(Engine.isValidEnWordsPack(at: try writePack(
            "enwords-unsorted.txt", "happy\nCarPlay\n")))
        XCTAssertFalse(Engine.isValidEnWordsPack(at: try writePack(
            "enwords-dup.txt", "apple\nApple\n")))
        XCTAssertFalse(Engine.isValidEnWordsPack(at: try writePack(
            "enwords-digit.txt", "abc123\n")))
        XCTAssertFalse(Engine.isValidEnWordsPack(at: try writePack(
            "enwords-blank.txt", "apple\n\nbanana\n")))
        XCTAssertFalse(Engine.isValidEnWordsPack(at: try writePack(
            "enwords-empty.txt", "")))
        XCTAssertFalse(Engine.isValidEnWordsPack(
            at: FileManager.default.temporaryDirectory
                .appendingPathComponent("enwords-missing.txt")))
    }

    func testEnWords_downloadedPackWins() throws {
        // CarPlay is in the downloaded pack, not the bundled
        // list: admission with list casing proves the pack
        // is the one being searched.
        EnglishWordList.overrideURL = try writePack(
            "enwords-lookup.txt", "CarPlay\nhappy\niOS\n")
        XCTAssertEqual(
            EnglishWordList.shared.wholeBufferEnglish("carplay"),
            "CarPlay")
        XCTAssertEqual(
            EnglishWordList.shared.wholeBufferEnglish("ios"),
            "iOS")
        XCTAssertEqual(
            EnglishWordList.shared.wholeBufferEnglish("happy"),
            "happy")
        XCTAssertNil(
            EnglishWordList.shared.wholeBufferEnglish("nihk"))
    }

    func testEnWords_invalidPackFallsBackToBundled() throws {
        EnglishWordList.overrideURL = try writePack(
            "enwords-corrupt.txt", "zzz\naaa\n")
        // Bundled list still answers.
        XCTAssertEqual(
            EnglishWordList.shared.wholeBufferEnglish("ios"),
            "iOS")
        XCTAssertEqual(
            EnglishWordList.shared.wholeBufferEnglish("wifi"),
            "WiFi")
    }

    func testEnglishCompletions_prefix_commonFirst() {
        let hel = EnglishWordList.shared
            .completions(prefix: "hel")
        XCTAssertEqual(hel.first, "hello")
        let tha = EnglishWordList.shared
            .completions(prefix: "tha")
        XCTAssertTrue(tha.prefix(2).contains("thank"))
        // Exact word heads its own completions.
        XCTAssertEqual(
            EnglishWordList.shared
                .completions(prefix: "app").first, "app")
        // List casing survives (ios -> iOS).
        XCTAssertEqual(
            EnglishWordList.shared
                .completions(prefix: "ios"), ["iOS"])
    }

    func testEnglishCompletions_emptyAndNoMatch_noCrash() {
        XCTAssertTrue(EnglishWordList.shared
            .completions(prefix: "").isEmpty)
        XCTAssertTrue(EnglishWordList.shared
            .completions(prefix: "zzqqx").isEmpty)
        XCTAssertTrue(EnglishWordList.shared
            .completions(prefix: "he1").isEmpty)
    }

    func testEnglishCompletions_casing_typedPrefix() {
        XCTAssertEqual(
            EnglishWordList.cased(
                "hello", typedPrefix: "Hel",
                capsLock: false), "Hello")
        XCTAssertEqual(
            EnglishWordList.cased(
                "hello", typedPrefix: "hel",
                capsLock: true), "HELLO")
        // Internal capitals in list spelling stay.
        XCTAssertEqual(
            EnglishWordList.cased(
                "iOS", typedPrefix: "Io",
                capsLock: false), "iOS")
        XCTAssertEqual(
            EnglishWordList.cased(
                "WiFi", typedPrefix: "Wi",
                capsLock: false), "WiFi")
    }

    func testEnWords_kindRouting() {
        let dictionary = CloudDictionary(
            id: "natural-english", name: "英文词库",
            version: "2026.12.18.1",
            url: "https://example.invalid/en.txt",
            sha256: "", bytes: 0, entries: 29484,
            description: nil, kind: "enwords", patches: nil)
        XCTAssertTrue(dictionary.isEnWords)
        XCTAssertFalse(dictionary.isAddon)
        XCTAssertFalse(dictionary.isPoetry)
    }
}
