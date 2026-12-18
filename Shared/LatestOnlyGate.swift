import Foundation

/// Latest-only work gate: one request runs at a time,
/// at most one waits, and a newer submission replaces
/// the waiting one instead of queueing behind it.
/// Rerank requests are only worth running for the
/// newest buffer; a serial queue of stale buffers made
/// the visible result wait behind inference whose
/// result the generation guard would discard anyway.
/// The caller completes the superseded request (nil
/// scores) so join logic waiting on it never hangs.
final class LatestOnlyGate<Request> {
    private let lock = NSLock()
    private var running = false
    private var pending: Request?

    /// Returns startNow=true when the caller should
    /// enqueue the request immediately; otherwise the
    /// request is held as the single pending slot.
    /// `superseded` is the previously held request the
    /// caller must complete as dropped, if any.
    func submit(
        _ request: Request
    ) -> (startNow: Bool, superseded: Request?) {
        lock.lock()
        defer { lock.unlock() }
        guard running else {
            running = true
            return (true, nil)
        }
        let superseded = pending
        pending = request
        return (false, superseded)
    }

    /// Called when the running request finishes.
    /// Returns the pending request to run next, or nil
    /// (gate idle; the next submit starts immediately).
    func finish() -> Request? {
        lock.lock()
        defer { lock.unlock() }
        let next = pending
        pending = nil
        if next == nil { running = false }
        return next
    }
}
