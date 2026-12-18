import XCTest
@testable import Shuangpin

/// Latest-only rerank gate: one running, one pending,
/// newer submissions replace the pending request.
final class RerankQueueTests: XCTestCase {
    func testGate_firstStartsImmediately() {
        let gate = LatestOnlyGate<String>()
        let (start, superseded) = gate.submit("a")
        XCTAssertTrue(start)
        XCTAssertNil(superseded)
    }

    func testGate_newerReplacesPending() {
        let gate = LatestOnlyGate<String>()
        _ = gate.submit("a")
        let (startB, supB) = gate.submit("b")
        XCTAssertFalse(startB)
        XCTAssertNil(supB)
        let (startC, supC) = gate.submit("c")
        XCTAssertFalse(startC)
        XCTAssertEqual(supC, "b")
        // Finishing a runs c, never the dropped b.
        XCTAssertEqual(gate.finish(), "c")
        XCTAssertNil(gate.finish())
    }

    func testGate_idleAfterFinishStartsAgain() {
        let gate = LatestOnlyGate<String>()
        _ = gate.submit("a")
        XCTAssertNil(gate.finish())
        let (start, superseded) = gate.submit("b")
        XCTAssertTrue(start)
        XCTAssertNil(superseded)
    }

    func testGate_burstKeepsOnlyLatest() {
        let gate = LatestOnlyGate<Int>()
        _ = gate.submit(0)
        var dropped: [Int] = []
        for i in 1...20 {
            let (_, superseded) = gate.submit(i)
            if let superseded { dropped.append(superseded) }
        }
        XCTAssertEqual(dropped, Array(1...19))
        XCTAssertEqual(gate.finish(), 20)
        XCTAssertNil(gate.finish())
    }
}
