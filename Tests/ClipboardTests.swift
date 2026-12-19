import XCTest
@testable import Shuangpin

/// Deleted clipboard items must not resurrect: the journal
/// union merge is filtered at deletion time, and a fresh
/// capture after deletion still merges normally.
final class ClipboardTests: XCTestCase {

    private func item(_ text: String, _ age: Double)
        -> ClipboardItem {
        ClipboardItem(
            text: text,
            date: Date(timeIntervalSinceReferenceDate:
                        Date().timeIntervalSinceReferenceDate
                        - age))
    }

    func testDeletedJournalCopyDoesNotResurrect() {
        let journal = [item("deleted", 60), item("kept", 30)]
        let filtered = ClipboardHistory.filtering(
            journal: journal, removing: "deleted")
        let merged = ClipboardHistory.merging(
            journal: filtered,
            into: [item("kept", 30)],
            maxItems: 5000)
        XCTAssertFalse(
            merged.items.contains { $0.text == "deleted" })
        XCTAssertTrue(
            merged.items.contains { $0.text == "kept" })
    }

    func testRecaptureAfterDeletionMergesToFront() {
        let journal = [item("again", 5)]
        let merged = ClipboardHistory.merging(
            journal: journal,
            into: [item("other", 60)],
            maxItems: 5000)
        XCTAssertEqual(merged.items.first?.text, "again")
    }

    func testFilteringKeepsOtherEntries() {
        let journal = [item("a", 10), item("b", 5),
                       item("a", 1)]
        let filtered = ClipboardHistory.filtering(
            journal: journal, removing: "a")
        XCTAssertEqual(filtered.map(\.text), ["b"])
    }
}
