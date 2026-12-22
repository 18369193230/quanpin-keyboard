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
