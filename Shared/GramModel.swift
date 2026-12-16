import CryptoKit
import Darwin
import Foundation

/// Wanxiang grammar model (RIME-LMDG by amzxyz, CC BY 4.0),
/// distilled offline from the 384MB upstream .gram into a
/// ~55MB mmap hash table (tools/build_gram_distill.c):
/// collocation fragments of length 3/4/6/7 above per-length
/// value thresholds, common characters only. The host app
/// downloads it into the App Group shared container like
/// the VimeML package; the keyboard only mmaps it. Clean
/// file pages are external/reclaimable, so resident cost is
/// the pages actually touched, not the file size -- the
/// same arrangement as wordfreq.bin and the overlay index,
/// and the reason this also fits the 13 Pro Max.
///
/// Scoring: for each candidate character position, the best
/// attested fragment ending at that position (lengths
/// 3/4/6/7, spanning left context + candidate), value
/// normalized by a per-length baseline and capped at 2,
/// averaged over the candidate. A fragment ending at the
/// position is what discriminates the character actually
/// chosen there; max-over-all-substrings let context-heavy
/// fragments shared by every candidate dominate. Verified
/// offline against the distilled file: 打起字来 0.81 vs
/// 打起自来 0.45, 什么来着 1.50 vs 什么来这 1.00,
/// 那个什么来着 1.00 vs 那个身呢来转 0.00.
enum GramInstaller {
    /// Bump when the distilled file format or filter
    /// changes; recorded in the shared suite so the
    /// keyboard can tell a fresh install from a stale one.
    static let gramVersion = 1

    static var installedVersion: Int {
        Settings.defaults.integer(
            forKey: "gram_model_version")
    }

    static var fileURL: URL {
        SharedContainer.modelDirectory()
            .appendingPathComponent("wanxiang-gram-v1.bin")
    }

    static var isInstalled: Bool {
        installedVersion >= gramVersion
            && FileManager.default.fileExists(
                atPath: fileURL.path)
    }

    enum Progress {
        case downloading(Double)
        case installing
        case done
        case failed(String)
    }

    private static let packageURL = URL(
        string: "https://model.jtcdm.xyz/wanxiang-gram-v1.bin")!
    private static let packageSHA256 =
        "448278b82e1ec01c72c957188c3911a2bf65e1999ec8ef87f772d04b9fe16c01"

    private static let queue = DispatchQueue(
        label: "shuangpin.gram-installer", qos: .userInitiated,
        autoreleaseFrequency: .workItem)
    private static var installing = false
    private static let installingLock = NSLock()

    /// Download + install into the shared container.
    /// Progress fires on the main queue. One install at a
    /// time, mirroring ModelInstaller.
    static func install(
        progress: @escaping (Progress) -> Void
    ) {
        installingLock.lock()
        let busy = installing
        if !busy { installing = true }
        installingLock.unlock()
        guard !busy else {
            DispatchQueue.main.async {
                progress(.failed("正在下载中，请稍候"))
            }
            return
        }
        let report: (Progress) -> Void = { value in
            DispatchQueue.main.async { progress(value) }
        }
        queue.async {
            defer {
                installingLock.lock()
                installing = false
                installingLock.unlock()
            }
            do {
                try downloadAndInstall(report: report)
                report(.done)
            } catch {
                report(.failed(String(describing: error)))
            }
        }
    }

    private static func downloadAndInstall(
        report: @escaping (Progress) -> Void
    ) throws {
        let dir = SharedContainer.modelDirectory()
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        report(.downloading(0))
        let downloaded = try download(report: report)
        defer {
            try? FileManager.default.removeItem(at: downloaded)
        }
        report(.installing)
        guard try sha256Hex(ofFileAt: downloaded)
                == packageSHA256 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Swap only after the hash verifies. The keyboard
        // may hold the old file mapped; replacing the path
        // does not disturb the mapping, and it reopens on
        // next appear when the recorded version changes.
        let staging = dir.appendingPathComponent(
            ".wanxiang-gram-v1.bin.staging")
        try? FileManager.default.removeItem(at: staging)
        try FileManager.default.copyItem(
            at: downloaded, to: staging)
        try? FileManager.default.removeItem(at: fileURL)
        try FileManager.default.moveItem(
            at: staging, to: fileURL)
        Settings.defaults.set(
            gramVersion, forKey: "gram_model_version")
    }

    /// Blocking download on the installer queue, bridging
    /// URLSession delegate callbacks (progress + the
    /// move-out-of-temp-location requirement). Same shape
    /// as ModelInstaller's, with a longer resource timeout
    /// for the 55MB file.
    private static func download(
        report: @escaping (Progress) -> Void
    ) throws -> URL {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<URL, Error>?
        let delegate = DownloadDelegate(
            directory: SharedContainer.modelDirectory(),
            report: report
        ) { outcome in
            result = outcome
            semaphore.signal()
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 300
        let session = URLSession(
            configuration: config, delegate: delegate,
            delegateQueue: nil)
        let task = session.downloadTask(with: packageURL)
        task.resume()
        if semaphore.wait(timeout: .now() + 310) == .timedOut {
            task.cancel()
            session.invalidateAndCancel()
            throw CocoaError(.fileReadUnknown)
        }
        session.invalidateAndCancel()
        return try result!.get()
    }

    private final class DownloadDelegate: NSObject,
        URLSessionDownloadDelegate {
        private let directory: URL
        private let report: (Progress) -> Void
        private let finish: (Result<URL, Error>) -> Void
        private var finished = false
        private let lock = NSLock()

        init(directory: URL,
             report: @escaping (Progress) -> Void,
             finish: @escaping (Result<URL, Error>) -> Void) {
            self.directory = directory
            self.report = report
            self.finish = finish
        }

        private func complete(_ result: Result<URL, Error>) {
            lock.lock()
            let already = finished
            finished = true
            lock.unlock()
            if !already { finish(result) }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesExpectedToWrite > 0 else { return }
            report(.downloading(
                Double(totalBytesWritten)
                    / Double(totalBytesExpectedToWrite)))
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true)
                let target = directory.appendingPathComponent(
                    "gram-package.bin")
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(
                    at: location, to: target)
                complete(.success(target))
            } catch {
                complete(.failure(error))
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            if let error { complete(.failure(error)) }
        }
    }

    /// SHA-256 of a file in 1MB chunks, never whole-file.
    private static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }.joined()
    }
}

/// Read-only mmap access to the distilled gram table.
/// All state is confined to `queue`; scoring runs there so
/// cold page faults never stall the main thread, and the
/// completion fires on the main queue like the model
/// reranker's. Fails closed: any missing/corrupt file
/// scores as unavailable and candidates keep engine order.
final class GramModel {
    static let shared = GramModel()

    private let queue = DispatchQueue(
        label: "shuangpin.gram", qos: .userInitiated,
        autoreleaseFrequency: .workItem)
    private var data: Data?
    private var slotCount: UInt64 = 0
    private var loadedVersion: Int?
    private var loadFailedVersion: Int?
    /// Immutable snapshot for the synchronous fragment
    /// lookup the beam pair bonus uses (beam runs off this
    /// queue and cannot wait per pair). Published by
    /// ensureLoaded on `queue`, read under the lock,
    /// probed outside it: read-only mapping, concurrent
    /// probes safe. Nil until first load; lookup then
    /// kicks the load and reports unavailable.
    private let snapshotLock = NSLock()
    private var snapshot: (Data, UInt64)?
    private var loadKicked = false
    /// Cross-keystroke fragment cache (guarded by
    /// snapshotLock, probed/stored outside the mmap
    /// read). pairMemo only bounds probes within one
    /// beam call; incremental typing re-expands the
    /// last positions every key, so the same joined
    /// pairs were re-probed -- each a hash-scattered
    /// random page in the 55MB table. Cold, that was
    /// the beam-expand spike (device 1.1.25:
    /// expand p95 50ms, gram line 14.92ms early,
    /// 0.04ms once hot). Bounded: 8192 entries,
    /// half-evicted when full, ~0.4MB worst case
    /// (MEMORY-MANAGEMENT.md quota). Misses (0) are
    /// cached too; "unavailable" (nil) never is.
    private var fragmentCache =
        HalfEvictingCache<String, Double>(
            limit: 8192, byteLimit: 500_000,
            costOf: { _ in 16 })
    /// Shaped pair-bonus memo, one for both modes
    /// (key carries the per-mode shaper constants).
    /// Quanpin used to hold its own pairMemo cache and
    /// shuangpin re-probed through the fragment cache
    /// per beam; the shaped result depends only on
    /// the gram table and the constants, so one
    /// bounded memo serves both and dies with the
    /// fragment cache on gram reload/trim. Nil gram
    /// (not installed) is never memoized.
    private struct PairBonusKey: Hashable {
        let threshold: Double
        let weight: Int
        let cap: Int
        let penalty: Int
        let suffixHalf: Bool
        let last: String
        let word: String
    }
    private var pairBonusCache =
        HalfEvictingCache<PairBonusKey, Int>(
            limit: 8192, byteLimit: 250_000,
            keyCost: { 24 + $0.last.utf8.count
                + $0.word.utf8.count },
            costOf: { _ in 16 })

    private func pairBonusKey(
        _ shaper: GramPairShaper,
        last: String, word: String) -> PairBonusKey {
        PairBonusKey(threshold: shaper.threshold,
                     weight: shaper.weight,
                     cap: shaper.cap,
                     penalty: shaper.penalty,
                     suffixHalf: shaper.suffixHalf,
                     last: last, word: word)
    }

    /// Memo-only probe (free; quanpin's per-keystroke
    /// probe budget is spent only on a miss).
    func cachedPairBonus(
        _ shaper: GramPairShaper,
        last: String, word: String) -> Int? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return pairBonusCache[
            pairBonusKey(shaper, last: last, word: word)]
    }

    /// Shaped pair bonus through the shared memo.
    /// Nil = gram unavailable, not memoized.
    func pairBonus(
        _ shaper: GramPairShaper,
        last: String, word: String) -> Int? {
        if let hit = cachedPairBonus(
            shaper, last: last, word: word) {
            return hit
        }
        guard let bonus = shaper.bonus(
            last: last, word: word) else { return nil }
        snapshotLock.lock()
        pairBonusCache[pairBonusKey(
            shaper, last: last, word: word)] = bonus
        snapshotLock.unlock()
        return bonus
    }

    var pairBonusStats: (count: Int, cost: Int) {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return (pairBonusCache.count,
                pairBonusCache.totalCost)
    }
    private var prewarmedVersion: Int?
    private var lastPrewarmAt = Date.distantPast

    private init() {}

    /// Drop the mapping when the host app installed a new
    /// version; the next score reopens lazily. Cheap suite
    /// read when nothing changed, called on appear.
    func reloadIfChanged() {
        queue.async { [weak self] in
            guard let self else { return }
            // Also when nothing ever loaded: a beam probe
            // before the gram was installed kicked a load
            // that failed, and loadKicked stayed true, so
            // beam gram never retried after the user
            // installed it in the host app. A version
            // change re-arms the kick; a same-version load
            // failure stays failed (no remap per appear).
            if self.loadedVersion
                   != GramInstaller.installedVersion {
                self.data = nil
                self.slotCount = 0
                self.loadedVersion = nil
                if self.loadFailedVersion
                       != GramInstaller.installedVersion {
                    self.loadFailedVersion = nil
                }
                self.snapshotLock.lock()
                self.snapshot = nil
                self.loadKicked = false
                self.fragmentCache.removeAll()
                self.pairBonusCache.removeAll()
                self.prewarmedVersion = nil
                self.snapshotLock.unlock()
            }
        }
    }

    /// Warm the table before the first keystroke pays
    /// for it: load the mapping and ask the kernel to
    /// readahead the whole file (MADV_WILLNEED) on the
    /// gram queue. Hash-scattered probes fault random
    /// pages; readahead puts them in the page cache
    /// without CPU touches on any typing path and
    /// without dirty resident growth (clean file
    /// pages stay reclaimable). Once per installed
    /// version per process; called on keyboard appear,
    /// enqueued after reloadIfChanged on the same
    /// serial queue so ordering is preserved. Beam
    /// probes use the snapshot directly and never wait
    /// behind this; only score() shares the queue, and
    /// it is debounced rerank work, not per-key.
    func prewarm() {
        queue.async { [weak self] in
            // Readahead once per version was not enough:
            // switching apps evicts/compresses the clean
            // pages, and the next rerank gram score paid
            // them back as faults (device gram 15.78ms
            // after an app switch). Re-issue WILLNEED on
            // appear, throttled to once a minute so rapid
            // keyboard toggles do not re-read 55MB.
            guard let self,
                  Date().timeIntervalSince(self.lastPrewarmAt)
                      > 60,
                  self.ensureLoaded(), let data = self.data
            else { return }
            self.lastPrewarmAt = Date()
            self.prewarmedVersion =
                GramInstaller.installedVersion
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                madvise(UnsafeMutableRawPointer(
                            mutating: base),
                        raw.count, MADV_WILLNEED)
            }
        }
    }

    /// Memory-pressure / hide trim for the fragment
    /// cache (the mapping itself is clean pages and
    /// stays). Full drops it; half keeps the warm set.
    func trimFragmentCache(full: Bool) {
        snapshotLock.lock()
        if full {
            fragmentCache.removeAll()
            pairBonusCache.removeAll()
        } else {
            // trimHalf halves resident entries and
            // rebuilds storage at the trimmed size.
            fragmentCache.trimHalf()
            pairBonusCache.trimHalf()
        }
        snapshotLock.unlock()
    }

    /// Per-candidate gram scores in [0, 2], or [] when the
    /// gram file is not installed / fails validation.
    /// Completion runs on the main queue.
    func score(context: String, candidates: [String],
               completion: @escaping ([Double]) -> Void) {
        queue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let t0 = CFAbsoluteTimeGetCurrent()
            let scores = self.scoreLocked(
                context: context, candidates: candidates)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            PerfLog.gramLine = scores.isEmpty
                ? "gram: n/a"
                : String(
                    format: "gram: n=%d %.2fms mem=%.1fMB top=%.2f",
                    scores.count, ms, PerfLog.footprintMB(),
                    scores.max() ?? 0)
            DispatchQueue.main.async { completion(scores) }
        }
    }

    /// Synchronous single-fragment evidence in [0, 2]
    /// for the beam pair bonus: is this exact joined
    /// pair (table lengths 3/4/6/7) attested as a
    /// collocation fragment?
    /// (乌鸡卷 1.17, 无机卷 unattested 0.) Nil when the
    /// table is not installed / not loaded yet, so the
    /// caller can tell "unattested" (penalty applies)
    /// from "no gram data" (behaviour unchanged). One
    /// hash probe into the mmap snapshot, no queue hop;
    /// pairMemo in the beam bounds this to once per
    /// unique word pair per keystroke.
    func fragmentScore(_ fragment: String) -> Double? {
        let length = fragment.count
        guard length == 3 || length == 4
            || length == 6 || length == 7
        else { return nil }
        snapshotLock.lock()
        if let hit = fragmentCache[fragment] {
            snapshotLock.unlock()
            return hit
        }
        let snap = snapshot
        let kick = snap == nil && !loadKicked
        if kick { loadKicked = true }
        snapshotLock.unlock()
        guard let (mapped, slots) = snap else {
            if kick {
                queue.async { [weak self] in
                    _ = self?.ensureLoaded()
                }
            }
            return nil
        }
        let score: Double = mapped.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return 0 }
            guard let value = Self.lookup(
                fragment: fragment,
                bytes: base.assumingMemoryBound(
                    to: UInt8.self),
                slotCount: slots)
            else { return 0 }
            return min(max(value - Self.baseline(length), 0), 2)
        }
        snapshotLock.lock()
        fragmentCache[fragment] = score
        snapshotLock.unlock()
        return score
    }

    private func scoreLocked(
        context: String, candidates: [String]
    ) -> [Double] {
        guard ensureLoaded(), let data else { return [] }
        let contextTail = Array(context.suffix(6))
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return [] }
            let bytes = base.assumingMemoryBound(
                to: UInt8.self)
            return candidates.map { candidate in
                self.gramScoreCached(
                    contextTail: contextTail,
                    candidate: Array(candidate),
                    bytes: bytes, slotCount: slotCount)
            }
        }
    }

    /// gramScore with the cross-keystroke fragment
    /// cache: rerank re-scores near-identical candidate
    /// sets every key, and the uncached version probed
    /// ~512 hash-scattered pages per call -- cold after
    /// an app switch that was the 15.78ms gram spike.
    /// Cache stores the baseline-adjusted, clamped
    /// fragment value, same shape fragmentScore stores
    /// for lengths 3/4, so both paths share entries.
    private func gramScoreCached(
        contextTail: [Character], candidate: [Character],
        bytes: UnsafePointer<UInt8>, slotCount: UInt64
    ) -> Double {
        guard !candidate.isEmpty else { return 0 }
        let combined = contextTail + candidate
        var sum = 0.0
        for position in contextTail.count..<combined.count {
            var best = 0.0
            for length in [3, 4, 6, 7] {
                let start = position - length + 1
                guard start >= 0 else { continue }
                let fragment = String(
                    combined[start...position])
                snapshotLock.lock()
                let hit = fragmentCache[fragment]
                snapshotLock.unlock()
                let value: Double
                if let hit {
                    value = hit
                } else {
                    let raw = Self.lookup(
                        fragment: combined[start...position],
                        bytes: bytes, slotCount: slotCount)
                    value = min(max(
                        (raw ?? Self.baseline(length))
                            - Self.baseline(length), 0), 2)
                    snapshotLock.lock()
                    fragmentCache[fragment] = value
                    snapshotLock.unlock()
                }
                best = max(best, value)
            }
            sum += min(max(best, 0), 2)
        }
        return sum / Double(candidate.count)
    }

    private func ensureLoaded() -> Bool {
        if data != nil { return true }
        let version = GramInstaller.installedVersion
        guard version >= GramInstaller.gramVersion,
              loadFailedVersion != version else { return false }
        do {
            let mapped = try Data(
                contentsOf: GramInstaller.fileURL,
                options: .alwaysMapped)
            guard mapped.count > 64,
                  String(decoding: mapped.prefix(8),
                         as: UTF8.self) == "SPGRAM01"
            else { throw CocoaError(.fileReadCorruptFile) }
            let slots = mapped.withUnsafeBytes { raw -> UInt64 in
                guard let base = raw.baseAddress else { return 0 }
                var value: UInt64 = 0
                for i in 0..<8 {
                    value |= UInt64(base.load(
                        fromByteOffset: 16 + i,
                        as: UInt8.self)) << (8 * i)
                }
                return value
            }
            // Division form, not 64 + slots * 4: a corrupt
            // header with slots >= 2^62 overflowed the
            // multiplication and trapped instead of failing
            // closed like every other corrupt-file path.
            guard slots > 0,
                  (mapped.count - 64) % 4 == 0,
                  slots == UInt64((mapped.count - 64) / 4)
            else { throw CocoaError(.fileReadCorruptFile) }
            data = mapped
            slotCount = slots
            loadedVersion = version
            snapshotLock.lock()
            snapshot = (mapped, slots)
            snapshotLock.unlock()
            return true
        } catch {
            // One attempt per installed version: a corrupt
            // file must not be re-mapped on every rerank.
            loadFailedVersion = version
            return false
        }
    }

    /// Mean over candidate positions of the best fragment
    /// ending at that position (see file header). Fragment
    /// lengths 3/4/6/7 match the distilled filter; length 5
    /// was dropped at distill time and is never queried.
    private static func gramScore(
        contextTail: [Character], candidate: [Character],
        bytes: UnsafePointer<UInt8>, slotCount: UInt64
    ) -> Double {
        guard !candidate.isEmpty else { return 0 }
        let combined = contextTail + candidate
        var sum = 0.0
        for position in contextTail.count..<combined.count {
            var best = 0.0
            for length in [3, 4, 6, 7] {
                let start = position - length + 1
                guard start >= 0 else { continue }
                let fragment = combined[start...position]
                if let value = lookup(
                    fragment: fragment, bytes: bytes,
                    slotCount: slotCount) {
                    best = max(best, value - baseline(length))
                }
            }
            sum += min(max(best, 0), 2)
        }
        return sum / Double(candidate.count)
    }

    /// Per-length value baselines: upstream values carry a
    /// length bonus (length-4 fragments cluster at 16-18.4,
    /// length-3 at 13-16), so raw values are not comparable
    /// across lengths. Baselines sit near each length's
    /// cluster floor, leaving a 0-2.5 discriminative range.
    private static func baseline(_ length: Int) -> Double {
        switch length {
        case 3: return 12.5
        case 4: return 16.0
        case 6: return 17.5
        case 7: return 20.0
        default: return 99
        }
    }

    /// Hash-table probe. Slot layout and hash must match
    /// tools/build_gram_distill.c exactly: FNV-1a 64 over
    /// the fragment UTF-8 bytes, splitmix64 finalizer,
    /// index = h % slotCount, fingerprint = top 20 bits,
    /// slot = fingerprint << 12 | value*100. A 20-bit
    /// fingerprint keeps false hits around 2e-6 per lookup
    /// (measured 7 hits / 200k random fragments, true
    /// fragments included).
    private static func lookup<C: Collection>(
        fragment: C,
        bytes: UnsafePointer<UInt8>, slotCount: UInt64
    ) -> Double? where C.Element == Character {
        var hash: UInt64 = 14695981039346656037
        for character in fragment {
            // character.utf8, not String(character).utf8:
            // the beam probes this per unique word pair per
            // keystroke, and a fresh String per character
            // was pure allocation churn on that path.
            for byte in character.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1099511628211
            }
        }
        hash ^= hash >> 30
        hash &*= 0xbf58476d1ce4e5b9
        hash ^= hash >> 27
        hash &*= 0x94d049bb133111eb
        hash ^= hash >> 31
        var fingerprint = UInt32(hash >> 44)
        if fingerprint == 0 { fingerprint = 1 }
        var index = hash % slotCount
        // Bounded probe: a corrupt table must not loop,
        // and must not scan the whole 55MB table per miss
        // either (that wedges the candidate queue for
        // minutes and reads as a crash). The shipped
        // table's longest nonzero cluster is 313 slots
        // (measured on wanxiang-gram-v1.bin, load 0.78),
        // so 1024 is >3x the worst legitimate probe.
        for _ in 0..<min(slotCount, 1024) {
            let offset = 64 + Int(index) * 4
            let slot = UInt32(bytes[offset])
                | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16
                | UInt32(bytes[offset + 3]) << 24
            if slot == 0 { return nil }
            if slot >> 12 == fingerprint {
                return Double(slot & 0xFFF) / 100.0
            }
            index = (index + 1) % slotCount
        }
        return nil
    }
}

/// Unified gram pair-bonus shaping for both beams;
/// fitted constants stay per-mode. Nil = gram
/// unavailable, caller must not memoize as 0.
struct GramPairShaper {
    let threshold: Double
    let weight: Int
    let cap: Int
    let penalty: Int
    let suffixHalf: Bool

    func bonus(last: String, word: String) -> Int? {
        func shaped(_ gram: Double) -> Int {
            if gram <= 0 { return -penalty }
            return min(
                Int(max(0, gram - threshold)
                    * Double(weight)), cap)
        }
        var best: Int?
        let joined = last + word
        // Octagram collocation length (2026-12-16):
        // probe every table length the joined pair or a
        // boundary suffix lands on (3/4/6/7; the table
        // has no length 5). Long fragments are
        // bonus-only -- an unattested 6/7-char fragment
        // is sparse evidence, not a non-collocation --
        // so the penalty still comes only from an
        // unattested 3/4-char joined pair with no
        // attested probe anywhere. Suffix probes pay
        // half weight, max not stacked.
        if [3, 4, 6, 7].contains(joined.count),
           let gram = GramModel.shared
               .fragmentScore(joined),
           gram > 0 || joined.count <= 4 {
            best = shaped(gram)
        }
        if suffixHalf, last.count >= 2 {
            for k in 1..<last.count {
                let suffix = String(last.suffix(k)) + word
                guard [3, 4, 6, 7].contains(suffix.count),
                      let gram = GramModel.shared
                          .fragmentScore(suffix), gram > 0
                else { continue }
                let bonus = shaped(gram) / 2
                best = max(best ?? bonus, bonus)
            }
        }
        return best
    }
}
