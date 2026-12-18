import XCTest
@testable import Shuangpin

/// Prune paths that subscript-assign from a snapshot
/// (exclusivity trap regression, 1.0.35 crash).
final class LearningStoreTests: XCTestCase {
    func testPruneNested_leafCapFiltersAndDropsEmpty() {
        var table: [String: [String: Int]] = [
            "a": ["x": 3, "y": 1],
            "b": ["z": 1],
            "c": ["w": 5]
        ]
        let pruned = LearningStore.pruneNested(
            &table, leafCap: 2, keyCap: 100, keepKeys: 50)
        XCTAssertTrue(pruned)
        XCTAssertEqual(table, ["a": ["x": 3], "c": ["w": 5]])
    }

    func testPruneNested_underCapsUntouched() {
        var table: [String: [String: Int]] = ["a": ["x": 1]]
        let pruned = LearningStore.pruneNested(
            &table, leafCap: 10, keyCap: 10, keepKeys: 5)
        XCTAssertFalse(pruned)
        XCTAssertEqual(table, ["a": ["x": 1]])
    }
}
