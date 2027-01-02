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

/// Dedicated-thread executor replacing the rerank
/// serial DispatchQueue (worker rotation grew one
/// malloc arena segment per thread, rrThreads=43).
final class SerialThreadExecutorTests: XCTestCase {
    func testExecutor_allWorkOnOneThreadFIFO() {
        let executor = SerialThreadExecutor(
            name: "test.serial",
            qualityOfService: .userInitiated)
        let lock = NSLock()
        var order: [Int] = []
        var threads = Set<ObjectIdentifier>()
        let done = expectation(description: "drained")
        for i in 0..<50 {
            executor.async {
                lock.lock()
                order.append(i)
                threads.insert(ObjectIdentifier(
                    Thread.current))
                lock.unlock()
                if i == 49 { done.fulfill() }
            }
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(order, Array(0..<50))
        XCTAssertEqual(threads.count, 1)
        XCTAssertFalse(threads.contains(
            ObjectIdentifier(Thread.current)))
    }

    func testExecutor_delayedDoesNotBlockImmediate() {
        let executor = SerialThreadExecutor(
            name: "test.serial.delay",
            qualityOfService: .userInitiated)
        let lock = NSLock()
        var order: [String] = []
        let done = expectation(description: "both ran")
        executor.asyncAfter(delay: 0.3) {
            lock.lock(); order.append("delayed")
            lock.unlock(); done.fulfill()
        }
        executor.async {
            lock.lock(); order.append("immediate")
            lock.unlock()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(order, ["immediate", "delayed"])
    }

    func testExecutor_workCanEnqueueMoreWork() {
        // schedulePrewarm/enqueueScore re-enqueue onto
        // the same executor from inside a work item.
        let executor = SerialThreadExecutor(
            name: "test.serial.requeue",
            qualityOfService: .userInitiated)
        let done = expectation(description: "nested")
        executor.async {
            executor.async { done.fulfill() }
        }
        wait(for: [done], timeout: 5)
    }
}

/// Pin-block coverage discipline in rerank order:
/// a partial-coverage pin must never surface ahead
/// of the best full-coverage candidate, including
/// when that candidate is itself pinned.
final class PinBlockOrderTests: XCTestCase {
    private func order(
        _ texts: [String], pinned: [String],
        consumed: [String: Int], bufferCount: Int = 4
    ) -> [String] {
        LibimeBridge.pinBlockOrder(
            texts, pinned: pinned,
            bufferCount: bufferCount) { consumed[$0] }
    }

    func testBestFullPinned_partialPinNotFirst() {
        // The defect: best full （全词） is pinned, so
        // removing the block removed the anchor and
        // the partial pin landed at index 0.
        let out = order(
            ["单", "全词", "其他", "乙"],
            pinned: ["单", "全词"],
            consumed: ["单": 2, "全词": 4,
                       "其他": 4, "乙": 2])
        XCTAssertEqual(out, ["全词", "单", "其他", "乙"])
    }

    func testBestFullNotPinned_blockAfterAnchor() {
        // Unchanged placement; inside the block the
        // full pin now precedes the partial pin.
        let out = order(
            ["全词", "单", "全钉", "乙"],
            pinned: ["单", "全钉"],
            consumed: ["全词": 4, "单": 2,
                       "全钉": 4, "乙": 2])
        XCTAssertEqual(out, ["全词", "全钉", "单", "乙"])
    }

    func testPartialPinOnly_afterBestFull() {
        let out = order(
            ["单", "全词", "乙"],
            pinned: ["单"],
            consumed: ["单": 2, "全词": 4, "乙": 2])
        XCTAssertEqual(out, ["全词", "单", "乙"])
    }

    func testFullPinOnly_holdsFirstPlace() {
        let out = order(
            ["甲词", "乙词", "丙词"],
            pinned: ["乙词"],
            consumed: ["甲词": 4, "乙词": 4, "丙词": 4])
        XCTAssertEqual(out, ["乙词", "甲词", "丙词"])
    }

    func testNoFullCandidate_partialPinLeads() {
        let out = order(
            ["甲", "单"],
            pinned: ["单"],
            consumed: ["甲": 2, "单": 2])
        XCTAssertEqual(out, ["单", "甲"])
    }

    func testNoPins_orderUntouched() {
        let out = order(
            ["甲", "全词"],
            pinned: [],
            consumed: ["甲": 2, "全词": 4])
        XCTAssertEqual(out, ["甲", "全词"])
    }
}

/// Multi-pick code accumulation: quanpin segments
/// keep their syllable boundary, shuangpin code
/// pairs concatenate exactly as before.
final class AppendPickCodeTests: XCTestCase {
    func testQuanpinSegments_spaceSeparated() {
        var code = LibimeBridge
            .appendPickCode("", segment: "xi",
                            spaced: true)
        code = LibimeBridge
            .appendPickCode(code, segment: "an",
                            spaced: true)
        XCTAssertEqual(code, "xi an")
    }

    func testNineGridMultiSyllableSegment_keepsSpaces() {
        let code = LibimeBridge
            .appendPickCode("ni hao", segment: "ma",
                            spaced: true)
        XCTAssertEqual(code, "ni hao ma")
    }

    func testShuangpinSegments_concatenated() {
        var code = LibimeBridge
            .appendPickCode("", segment: "bi",
                            spaced: false)
        code = LibimeBridge
            .appendPickCode(code, segment: "bi",
                            spaced: false)
        XCTAssertEqual(code, "bibi")
    }

    func testEmptySegment_addsNothing() {
        XCTAssertEqual(
            LibimeBridge.appendPickCode(
                "xi", segment: "", spaced: true),
            "xi")
        XCTAssertEqual(
            LibimeBridge.appendPickCode(
                "", segment: "", spaced: true),
            "")
    }
}
