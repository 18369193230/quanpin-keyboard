import Foundation

/// Serial executor pinned to ONE dedicated thread.
///
/// A serial DispatchQueue guarantees one work item at
/// a time, not the same thread: items that block
/// (Core ML prediction waiting on the ANE) make
/// libdispatch rotate workers, and each new worker
/// grows its own malloc magazine segment that relief
/// cannot hand back. Device evidence 2026-12-22:
/// rrThreads=43 over one session, allocated plateau
/// 108.1MB against inUse 45.4MB, alloc steps landing
/// on a fresh rerank tid each time. Pinning rerank to
/// one thread keeps its arena to one segment set.
///
/// Semantics match the queue it replaces: FIFO among
/// due items, asyncAfter items become eligible at
/// their deadline (later immediate work still runs
/// ahead of a not-yet-due delayed item, as on GCD),
/// autorelease pool drained per item (the queue used
/// autoreleaseFrequency .workItem). No sync API:
/// nothing may block waiting on this thread.
final class SerialThreadExecutor {
    private struct Item {
        let deadline: Date
        let sequence: UInt64
        let work: () -> Void
    }

    private let condition = NSCondition()
    private var items: [Item] = []
    private var nextSequence: UInt64 = 0
    private var thread: Thread?
    private let name: String
    private let qualityOfService: QualityOfService

    init(name: String,
         qualityOfService: QualityOfService) {
        self.name = name
        self.qualityOfService = qualityOfService
    }

    func async(_ work: @escaping () -> Void) {
        enqueue(deadline: Date(), work: work)
    }

    func asyncAfter(delay: TimeInterval,
                    _ work: @escaping () -> Void) {
        enqueue(deadline: Date().addingTimeInterval(
            max(0, delay)), work: work)
    }

    private func enqueue(deadline: Date,
                         work: @escaping () -> Void) {
        condition.lock()
        items.append(Item(deadline: deadline,
                          sequence: nextSequence,
                          work: work))
        nextSequence &+= 1
        if thread == nil {
            let thread = Thread { [weak self] in
                self?.runLoop()
            }
            thread.name = name
            thread.qualityOfService = qualityOfService
            self.thread = thread
            thread.start()
        }
        condition.signal()
        condition.unlock()
    }

    private func runLoop() {
        while true {
            condition.lock()
            while true {
                let now = Date()
                if let index = items.indices
                    .filter({ items[$0].deadline <= now })
                    .min(by: {
                        (items[$0].deadline,
                         items[$0].sequence)
                            < (items[$1].deadline,
                               items[$1].sequence)
                    }) {
                    let item = items.remove(at: index)
                    condition.unlock()
                    autoreleasepool { item.work() }
                    break
                }
                if let next = items
                    .map(\.deadline).min() {
                    _ = condition.wait(until: next)
                } else {
                    condition.wait()
                }
            }
        }
    }
}
