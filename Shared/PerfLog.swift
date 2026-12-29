import Darwin
import Foundation

/// Temporary perf instrumentation for the long-input hitch:
/// per-stage timings bucketed by buffer length, copied out
/// from the gear panel. Remove once located.
enum PerfLog {
    /// Guards the state below that is written off the main
    /// thread (vimeml queue, persist queue, candidate queue,
    /// clipboard io) and read by summary(). Recursive: the
    /// record helpers call each other. Held only for
    /// in-memory reads/writes, never across IO.
    private static let lock = NSRecursiveLock()
    static var key: [Double] = []
    static var strip: [Double] = []
    static var flush: [Double] = []
    static var rerank: [Double] = []
    // compute bucketed by buffer letters: <=8, <=16, <=24,
    // >24, split by input mode. The split is the point:
    // a mixed-mode session's compute<=16 p95 (76ms,
    // 1.0.5 log) could not be attributed to shuangpin or
    // quanpin at all, and the stage lines below only
    // existed for the shuangpin engine, so 465 compute
    // samples had 6-13 stage samples. Every compute
    // sample now carries its mode, both engines record
    // stages, and candidate-cache hit/miss counters say
    // how much of compute never reached a lane.
    static var computeSP: [[Double]] = [[], [], [], []]
    static var computeQP: [[Double]] = [[], [], [], []]
    static var computeNG: [[Double]] = [[], [], [], []]
    static var counters: [String: Int] = [:]
    static func recordCounter(_ name: String, by: Int = 1) {
        lock.lock(); defer { lock.unlock() }
        counters[name, default: 0] += by
    }
    /// Gauge form: current value, not a delta.
    /// Passing a table size to the cumulative
    /// counters summed it per event (personalWords
    /// read 24843 for a <=5000 table, 2026-12-29).
    static func recordGauge(
        _ name: String, _ value: Int
    ) {
        lock.lock(); defer { lock.unlock() }
        counters[name] = value
    }
    /// Batch form: one lock for a whole lane's
    static func recordCounters(
        _ entries: [(String, Int)]
    ) {
        lock.lock(); defer { lock.unlock() }
        for (name, by) in entries where by != 0 {
            counters[name, default: 0] += by
        }
    }
    /// Last cloud-dictionary lookup outcome (trigger /
    /// returned / kept / merged / latency / failure), so a
    /// copied log can convict which link of the cloud
    /// chain broke instead of guessing from absence.
    private static var _cloudLine: String = ""
    static var cloudLine: String {
        get { lock.lock(); defer { lock.unlock() }; return _cloudLine }
        set { lock.lock(); _cloudLine = newValue; lock.unlock() }
    }
    static func record(_ list: inout [Double], _ t0: CFAbsoluteTime) {
        lock.lock(); defer { lock.unlock() }
        list.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        if list.count > 600 { list.removeFirst(list.count - 600) }
    }
    /// Segmentation samples: buffer -> top candidates, so
    /// word-splitting patterns are visible in the same log.
    static var segSamples: [String] = []
    static var stages: [String: [Double]] = [:]
    static func recordStage(_ name: String, _ t0: CFAbsoluteTime) {
        lock.lock(); defer { lock.unlock() }
        // In place: copying the list out and back COW-
        // copied up to 600 doubles per stage record
        // (~6 records per keystroke, both engines).
        stages[name, default: []].append(
            (CFAbsoluteTimeGetCurrent() - t0) * 1000)
        if stages[name]!.count > 600 {
            stages[name, default: []].removeFirst(
                stages[name]!.count - 600)
        }
    }
    /// Stage sample from an accumulated duration
    static func recordStageMs(_ name: String, _ ms: Double) {
        lock.lock(); defer { lock.unlock() }
        stages[name, default: []].append(ms)
        if stages[name]!.count > 600 {
            stages[name, default: []].removeFirst(
                stages[name]!.count - 600)
        }
    }
    private static var _queryCount: Int = 0
    static var queryCount: Int {
        get { lock.lock(); defer { lock.unlock() }; return _queryCount }
        set { lock.lock(); _queryCount = newValue; lock.unlock() }
    }
    private static var _queryMs: Double = 0.0
    static var queryMs: Double {
        get { lock.lock(); defer { lock.unlock() }; return _queryMs }
        set { lock.lock(); _queryMs = newValue; lock.unlock() }
    }
    // Clipboard history size, published by ClipboardStore
    // (keyboard only; the host app never sets these). Count
    // and bytes are last-known when unloaded.
    private static var _clipboardCount: Int = 0
    static var clipboardCount: Int {
        get { lock.lock(); defer { lock.unlock() }; return _clipboardCount }
        set { lock.lock(); _clipboardCount = newValue; lock.unlock() }
    }
    private static var _clipboardTextBytes: Int = 0
    static var clipboardTextBytes: Int {
        get { lock.lock(); defer { lock.unlock() }; return _clipboardTextBytes }
        set { lock.lock(); _clipboardTextBytes = newValue; lock.unlock() }
    }
    private static var _clipboardLoaded: Bool = false
    static var clipboardLoaded: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _clipboardLoaded }
        set { lock.lock(); _clipboardLoaded = newValue; lock.unlock() }
    }
    private static var _clipboardTombstones: Int = 0
    static var clipboardTombstones: Int {
        get { lock.lock(); defer { lock.unlock() }; return _clipboardTombstones }
        set { lock.lock(); _clipboardTombstones = newValue; lock.unlock() }
    }
    // Engine cache occupancy, published by the gear panel
    // right before summary() (Engine is keyboard/app only).
    static var cacheLine = ""
    // Subsystem occupancy (LLM/cloud caches, model state),
    // published by the gear panel before summary().
    static var subsystemLine = ""
    // Owner attribution (框架补强 3): who holds what,
    // published by the gear panel before summary() --
    // copy-log time only, never per key. Fixed fields,
    // formatter below caps the line at 160 chars, so
    // the probe cost is one string format per copy.
    // bg state separates the three cases the log must
    // distinguish: image on / deleted / never set;
    // iosurface total stays in the vmtags line, this
    // line says how much of it the background bitmap
    // and the glass tree (viewCount) can explain.
    static var ownersLine = ""
    // Engine identity (ENGINE-DESIGN §3.1): every
    // log must say which engine and dictionary pack
    // produced it. LibimeBridge publishes the real
    // versions on configure/reload; the default
    // keeps the field present before first configure.
    static var engineLine =
        "engine=libime version=unknown"
        + " dict=unknown"

    static func formatOwners(
        bgOn: Bool, bgBitmapKB: Int,
        bgLayerAttached: Bool, viewCount: Int,
        modelState: String,
        treesBuilt: Int = -1, poolButtons: Int = -1,
        stripButtons: Int = -1, skeletonVCs: Int = -1,
        dictIndex: String = "?", rerankThreads: Int = -1,
        engine: String = "libime"
    ) -> String {
        // trees/pool/strip (2026-12-17 typing log
        // mem 60.5/frag 71.3/vc=4): vc alone cannot
        // say whether retained controllers still hold
        // view trees, nor how much of the arena the
        // expand pool + strip pin. Fixed fields,
        // still capped (200) like every probe line.
        let line = "owners: engine=\(engine)"
            + " bg=\(bgOn ? "on" : "off")"
            + " bgBitmap=\(bgBitmapKB)KB"
            + " bgLayer=\(bgLayerAttached ? "attached" : "detached")"
            + " views=\(viewCount)"
            + " model=\(modelState)"
            + " trees=\(treesBuilt)"
            + " pool=\(poolButtons)"
            + " strip=\(stripButtons)"
            // 2026-12-21 long session: vc=13 with
            // trees=1 -- skeleton count separates iOS
            // per-host retained controllers (tree shed)
            // from a tree leak; dictIndex says whether
            // the covering pack actually imported (exact
            // avg alone could not); rerankThreads prices
            // GCD worker churn against arena steps.
            + " skel=\(skeletonVCs)"
            + " dictIdx=\(dictIndex)"
            + " rrThreads=\(rerankThreads)"
        return String(line.prefix(200))
    }
    // Panel open/close footprint snapshots (last 12), so a
    // footprint jump can be attributed to a panel transition
    // instead of guessed from the final number alone.
    static var panelSnapshots: [String] = []
    /// KeyboardViewController deinits this process, so the
    /// log can confirm controllers are actually released
    /// between appearances instead of accumulating.
    static var controllerDeinitCount = 0
    /// View-tree size, published once when the log is
    /// copied (counting recursively per panel switch put
    /// diagnostic cost on the switch hot path).
    static var currentViewCount = -1
    // ANE diagnostics (diagnosis only, no behaviour):
    // compute-plan summary cached as one string after
    // model load, rerank error count + last error text,
    // available memory recorded before model load, and
    // total rerank calls for a per-minute rate.
    private static var _aneLine: String = ""
    static var aneLine: String {
        get { lock.lock(); defer { lock.unlock() }; return _aneLine }
        set { lock.lock(); _aneLine = newValue; lock.unlock() }
    }
    private static var _assocLine: String = ""
    static var assocLine: String {
        get { lock.lock(); defer { lock.unlock() }; return _assocLine }
        set { lock.lock(); _assocLine = newValue; lock.unlock() }
    }
    private static var _lmLine: String = ""
    static var lmLine: String {
        get { lock.lock(); defer { lock.unlock() }; return _lmLine }
        set { lock.lock(); _lmLine = newValue; lock.unlock() }
    }
    /// LM state for the copied log, published by
    /// LibimeBridge after every configure. Three
    /// independent facts, because each breaks
    /// alone: the engine loaded a dictionary, the
    /// .lm file present in engine/ with its size,
    /// and the recorded data pack version. Not
    /// installed reads file=missing /
    /// version=none, never n/a.
    static func formatLM(
        loaded: Bool, file: String?,
        bytes: Int64?, version: String?
    ) -> String {
        "lm: loaded=\(loaded ? 1 : 0)"
            + " file=\(file ?? "missing")"
            + " bytes=\(bytes.map { String($0) } ?? "missing")"
            + " version=\(version ?? "none")"
    }
    private static var _rerankErrorCount: Int = 0
    static var rerankErrorCount: Int {
        get { lock.lock(); defer { lock.unlock() }; return _rerankErrorCount }
        set { lock.lock(); _rerankErrorCount = newValue; lock.unlock() }
    }
    private static var _rerankLastError: String = ""
    static var rerankLastError: String {
        get { lock.lock(); defer { lock.unlock() }; return _rerankLastError }
        set { lock.lock(); _rerankLastError = newValue; lock.unlock() }
    }
    private static var _availMemBeforeLoadMB: Double = -1.0
    static var availMemBeforeLoadMB: Double {
        get { lock.lock(); defer { lock.unlock() }; return _availMemBeforeLoadMB }
        set { lock.lock(); _availMemBeforeLoadMB = newValue; lock.unlock() }
    }
    private static var _rerankTotal: Int = 0
    static var rerankTotal: Int {
        get { lock.lock(); defer { lock.unlock() }; return _rerankTotal }
        set { lock.lock(); _rerankTotal = newValue; lock.unlock() }
    }
    // Footprint tracking across reranks (1.1.6 grew
    // 28.8 -> 43.3MB with typing while every cache
    // stayed in the hundreds of KB): first/last/peak
    // footprint sampled after each rerank, tier switch
    // count + footprint around the last switch, and
    // compute-plan diagnosis count, so the next log
    // attributes growth to per-rerank creep, a tier
    // switch, or repeated diagnosis instead of guessing.
    static var memFirstMB = -1.0
    static var memLastMB = -1.0
    static var memPeakMB = -1.0
    static var memPeakAtRerank = 0
    private static var _tierSwitches: Int = 0
    static var tierSwitches: Int {
        get { lock.lock(); defer { lock.unlock() }; return _tierSwitches }
        set { lock.lock(); _tierSwitches = newValue; lock.unlock() }
    }
    private static var _tierSwitchLine: String = ""
    static var tierSwitchLine: String {
        get { lock.lock(); defer { lock.unlock() }; return _tierSwitchLine }
        set { lock.lock(); _tierSwitchLine = newValue; lock.unlock() }
    }
    /// Diagnose/copy-click footprint attribution: the
    /// settings-panel growth suspect is the copy-log
    /// MLComputePlan transient, not the panel itself;
    /// these stamps separate click, diagnose start
    /// and diagnose end footprints in the next log.
    private static var _diagnoseLine: String = ""
    static var diagnoseLine: String {
        get { lock.lock(); defer { lock.unlock() }; return _diagnoseLine }
        set { lock.lock(); _diagnoseLine = newValue; lock.unlock() }
    }
    private static var _diagnoseCount: Int = 0
    static var diagnoseCount: Int {
        get { lock.lock(); defer { lock.unlock() }; return _diagnoseCount }
        set { lock.lock(); _diagnoseCount = newValue; lock.unlock() }
    }
    // Per-rerank footprint delta (after - before, sampled
    // around scoreLocked): cumulative sum + last value, so
    // growth can be attributed to reranks themselves vs
    // everything else between them (panels, VC rebuilds,
    // glyph caches). Counted only when the rerank counter
    // actually advanced (model unavailable = no rerank).
    static var rerankDeltaSumMB = 0.0
    static var rerankDeltaLastMB = 0.0
    static var rerankDeltaCount = 0
    static func recordRerankFootprint(beforeMB: Double,
                                       counted: Bool) {
        lock.lock(); defer { lock.unlock() }
        let mb = footprintMB()
        guard mb > 0 else { return }
        if counted, beforeMB > 0 {
            rerankDeltaLastMB = mb - beforeMB
            rerankDeltaSumMB += rerankDeltaLastMB
            rerankDeltaCount += 1
        }
        if memFirstMB < 0 { memFirstMB = mb }
        memLastMB = mb
        if mb > memPeakMB {
            memPeakMB = mb
            memPeakAtRerank = rerankTotal
        }
    }
    /// Live malloc bytes across all zones (size_in_use).
    /// Compared against footprint this separates live
    /// objects from pages malloc took and never returned:
    /// footprint up + in-use flat = arena retention;
    /// both up together = something is really retained.
    static func mallocInUseMB() -> Double {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Double(stats.size_in_use) / 1_048_576
    }
    /// Arena high-water (size_allocated) at the same
    /// lifecycle points: the 2026-12-17 logs sit at
    /// allocated 92.1 across settings/leaves/mode
    /// switches with mem floating 42.6-45.6, but no
    /// snapshot recorded allocated, so which event
    /// raised the platform could not be priced.
    static func mallocAllocatedMB() -> Double {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Double(stats.size_allocated) / 1_048_576
    }
    /// Full malloc ledger, copied-log only: allocated minus
    /// in-use is fragmentation / arena retention, in-use
    /// climbing is live objects, max is the high-water mark.
    static func mallocStatsLine() -> String {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        func mb(_ v: Int) -> Double { Double(v) / 1_048_576 }
        return String(
            format: "malloc: blocksInUse=%d inUse=%.1f "
                + "allocated=%.1f frag=%.1f",
            Int(stats.blocks_in_use), mb(stats.size_in_use),
            mb(stats.size_allocated),
            mb(stats.size_allocated - stats.size_in_use))
    }
    // Live-object counts (init/deinit pairs): old panels /
    // keys / controllers really released, or accumulating?
    // Main-thread view lifecycle only, except candidate
    // buttons which are also created on the main thread.
    /// Idle/commit arena sweeps landed this process:
    /// the log can now tell "sweep never ran" from
    /// "sweep ran and the arena still sits at peak"
    /// (frag with reliefs climbing = pages pinned by
    /// live objects, not a missing sweep).
    static var arenaReliefCount = 0
    static var liveControllers = 0
    static var liveKeys = 0
    static var liveCandidateButtons = 0
    static var livePanelViews = 0
    static func liveLine() -> String {
        String(format: "live: vc=%d keys=%d candBtn=%d panels=%d",
               liveControllers, liveKeys,
               liveCandidateButtons, livePanelViews)
    }
    // Per-stage footprint delta accumulation (panel build /
    // VC load / learning persist): sum + count + last, so
    // baseline lift is attributed by operation class.
    static var stageDeltaSum: [String: Double] = [:]
    static var stageDeltaCount: [String: Int] = [:]
    static var stageDeltaLast: [String: Double] = [:]
    static func recordStageDelta(_ name: String,
                                 beforeMB: Double) {
        lock.lock(); defer { lock.unlock() }
        guard beforeMB > 0 else { return }
        let delta = footprintMB() - beforeMB
        stageDeltaSum[name, default: 0] += delta
        stageDeltaCount[name, default: 0] += 1
        stageDeltaLast[name] = delta
    }
    static func stageDeltaLine() -> String {
        lock.lock(); defer { lock.unlock() }
        let parts = stageDeltaCount.keys.sorted().map {
            name -> String in
            // persist runs on a background queue; its delta is
            // whole-process footprint and mixes in other
            // threads' work, so it is a trend only.
            String(format: "%@ sum=%.1f n=%d last=%.2f",
                   name == "persist" ? "persist(trend-only)" : name,
                   stageDeltaSum[name] ?? 0,
                   stageDeltaCount[name] ?? 0,
                   stageDeltaLast[name] ?? 0)
        }
        return "stagedelta: "
            + (parts.isEmpty ? "none"
               : parts.joined(separator: " | "))
    }
    /// Headroom before jetsam, for reference only: the
    /// real limit is not a fixed number we may assume,
    /// footprint + available is only an estimate of it.
    static func availMB() -> Double {
        Double(os_proc_available_memory()) / 1_048_576
    }
    // Lifecycle snapshots (viewDidLoad / viewWillAppear /
    // deinit, last 12): footprint + malloc in-use + avail,
    // so VC rebuilds (vcDeinit climbing) can be priced
    // separately from rerank creep.
    static var lifecycleSnapshots: [String] = []
    static func recordLifecycle(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        lifecycleSnapshots.append(String(
            format: "%@ mem=%.1f mallocInUse=%.1f "
                + "allocated=%.1f avail=%.1f",
            name, footprintMB(), mallocInUseMB(),
            mallocAllocatedMB(), availMB()))
        if lifecycleSnapshots.count > 12 {
            lifecycleSnapshots.removeFirst(
                lifecycleSnapshots.count - 12)
        }
    }
    // Allocated-step attribution (2026-12-17 1.0.26
    // log): no-typing show/hide rounds held allocated
    // at 68.1, but after typing load the platform sat
    // at 88.1-92.1 (inUse 28.3, frag 63.8, reliefs 10,
    // caches near zero) -- reliefs land, pages stay
    // pinned, and no snapshot priced which typing
    // subsystem raised the platform. Subsystem
    // boundaries (rerank/phrase done, cloud merge,
    // expand close, arena sweep) call this; only a
    // >=2MB allocated move since the last stamp is
    // recorded, so the bounded ring holds step
    // events, not per-key noise. First call seeds.
    static var allocStepStamps: [String] = []
    private static var lastAllocStampMB: Double = -1
    /// Distinct worker threads the rerank queue has run
    /// on this process (bounded by the GCD pool). Each
    /// new thread grows its own malloc magazine segment;
    /// the count beside allocated steps decides whether
    /// a dedicated rerank thread is worth its risk.
    private static var rerankThreadIDs: Set<UInt32> = []
    static var rerankThreadCount: Int {
        lock.lock(); defer { lock.unlock() }
        return rerankThreadIDs.count
    }
    static func recordAllocStep(_ subsystem: String) {
        let allocated = mallocAllocatedMB()
        // 1.0.27 stamps: every subsystem boundary
        // stepped exactly +4.0 (one malloc segment)
        // while inUse also rose -- first-touch
        // resident pools, not relief failing. But
        // cloudMerge/expandClose/sweep all stamp on
        // main and rerank/phrase on the model queue,
        // so thread identity is the discriminator
        // between per-thread magazine segments and
        // plain working-set growth; record it (mach
        // tid, stable per thread) plus frag.
        let tid = pthread_mach_thread_np(pthread_self())
        lock.lock(); defer { lock.unlock() }
        if subsystem == "rerank" {
            rerankThreadIDs.insert(tid)
        }
        guard lastAllocStampMB >= 0 else {
            lastAllocStampMB = allocated
            return
        }
        guard abs(allocated - lastAllocStampMB) >= 2
        else { return }
        allocStepStamps.append(String(
            format: "%@ tid=%u %.1f->%.1f inUse=%.1f frag=%.1f",
            subsystem, tid, lastAllocStampMB, allocated,
            mallocInUseMB(),
            allocated - mallocInUseMB()))
        lastAllocStampMB = allocated
        if allocStepStamps.count > 16 {
            allocStepStamps.removeFirst(
                allocStepStamps.count - 16)
        }
    }
    // Last panel close (settings/clipboard -> letters):
    // footprint before the switch vs next runloop after,
    // answering whether opening a panel to copy the log
    // inflates the number permanently or only while open.
    static var panelCloseLine = ""
    static func recordPanelClose(from: String,
                                 beforeMB: Double,
                                 afterMB: Double,
                                 delayedMB: Double) {
        lock.lock(); defer { lock.unlock() }
        // before = heavy panel open (letters detached, its
        // glass surfaces released), after = next runloop
        // (letters re-attached, surfaces re-allocated, the
        // closed panel's surfaces may not have drained
        // through CA yet), delayed = +0.6s settled. The
        // 1.0.5 settings->letters 47.6->49.5 was read as
        // "close leaks"; with only before/after that is
        // indistinguishable from surface re-attach. The
        // delayed sample is the leak test: settled above
        // the pre-open letters baseline is a leak, after
        // alone is not.
        panelCloseLine = String(
            format: "panelClose: %@->letters %.1f->%.1f"
                + " settled=%.1fMB",
            from, beforeMB, afterMB, delayedMB)
    }
    /// VM region attribution by user_tag, run only when
    /// the log is copied: dirtied+swapped pages per tag
    /// into a fixed 256-entry table (no per-region
    /// allocation), bucketed malloc / CoreGraphics /
    /// IOSurface / CoreAnimation / other, plus the top
    /// raw tags so bucket labels stay verifiable.
    /// Tag numbers are VM_MEMORY_* from
    /// <mach/vm_statistics.h>: malloc family 1-13,
    /// LayerKit/CoreAnimation 51, CGImage 52, CG data
    /// 54-57, ImageIO 70, IOSurface 88. (The old bucket
    /// table had these shifted, so the 13MB IOSurface
    /// head hid inside "other" for several logs.)
    static func vmTagSummary() -> String {
        var totals = [UInt64](repeating: 0, count: 256)
        var address: vm_address_t = 0
        var depth: UInt32 = 0
        let page = UInt64(vm_kernel_page_size)
        var iterations = 0
        while iterations < 200_000 {
            iterations += 1
            var size: vm_size_t = 0
            var info = vm_region_submap_info_64()
            var count = mach_msg_type_number_t(
                MemoryLayout<vm_region_submap_info_64>.stride
                    / MemoryLayout<Int32>.stride)
            let kr = withUnsafeMutablePointer(to: &info) {
                pointer in
                pointer.withMemoryRebound(
                    to: Int32.self, capacity: Int(count)) {
                    vm_region_recurse_64(
                        mach_task_self_, &address, &size,
                        &depth, $0, &count)
                }
            }
            guard kr == KERN_SUCCESS, size > 0 else { break }
            if info.is_submap != 0 {
                depth += 1
                continue
            }
            let dirty = (UInt64(info.pages_dirtied)
                + UInt64(info.pages_swapped_out)) * page
            let tag = Int(info.user_tag)
            if tag < totals.count {
                totals[tag] += dirty
            } else {
                totals[0] += dirty
            }
            address += size
        }
        func bucket(_ tags: [Int]) -> Double {
            Double(tags.reduce(UInt64(0)) { $0 + totals[$1] })
                / 1_048_576
        }
        let mallocMB = bucket([1, 2, 3, 4, 6, 7, 8, 9, 11,
                               12, 13])
        let cgMB = bucket([52, 54, 55, 56, 57, 70])
        let surfaceMB = bucket([88])
        let caMB = bucket([51])
        let totalMB = Double(totals.reduce(0, +)) / 1_048_576
        let otherMB = max(0, totalMB - mallocMB - cgMB
            - surfaceMB - caMB)
        let top = totals.enumerated()
            .filter { $0.element > 0 }
            .sorted { $0.element > $1.element }
            .prefix(6)
            .map { String(format: "tag%d=%.1f", $0.offset,
                          Double($0.element) / 1_048_576) }
            .joined(separator: " ")
        return String(
            format: "vmtags(dirtyMB): malloc=%.1f cg=%.1f "
                + "iosurface=%.1f ca=%.1f other=%.1f "
                + "total=%.1f top[%@]",
            mallocMB, cgMB, surfaceMB, caMB, otherMB,
            totalMB, top)
    }
    // Rerank timestamps for the trailing-60s rate.
    // The old processStart was a lazy static let:
    // first read at first log copy, so elapsed was
    // always ~0 and rerankPerMin printed total*60
    // (19 -> 1140.0 in the 2026-12-19 log).
    private static var rerankTimes: [Date] = []
    static func recordRerankTime(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        rerankTimes.append(now)
        let cutoff = now.addingTimeInterval(-60)
        rerankTimes.removeAll { $0 < cutoff }
    }
    static func reranksLastMinute(
        now: Date = Date()
    ) -> Int {
        lock.lock(); defer { lock.unlock() }
        let cutoff = now.addingTimeInterval(-60)
        return rerankTimes.filter { $0 >= cutoff }.count
    }
    static func recordRerankError(_ error: Error) {
        lock.lock(); defer { lock.unlock() }
        rerankErrorCount += 1
        rerankLastError = String(describing: error)
    }
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size
                / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self,
                                 capacity: Int(count)) {
                task_info(mach_task_self_,
                          task_flavor_t(TASK_VM_INFO),
                          $0, &count)
            }
        } == KERN_SUCCESS
        return ok ? Double(info.phys_footprint) / 1_048_576 : -1
    }
    static func recordPanel(_ name: String, phase: String) {
        lock.lock(); defer { lock.unlock() }
        // allocated alongside mem: panel switches
        // are a candidate arena-step event (long-use
        // log allocated 92.1 -> 104.1, panelClose
        // numbers settled 59.6), and mem alone
        // cannot price the step.
        panelSnapshots.append(String(
            format: "%@ %@ mem=%.1f allocated=%.1f",
            name, phase, footprintMB(),
            mallocAllocatedMB()))
        if panelSnapshots.count > 12 {
            panelSnapshots.removeFirst(
                panelSnapshots.count - 12)
        }
    }
    static func recordSeg(buffer: String, top: [String]) {
        lock.lock(); defer { lock.unlock() }
        // >= 6, not 8: nikande/qunping (7 letters) fell
        // under the old gate, so the log could not show
        // the very buffers under dispute (2026-12-15).
        guard buffer.count >= 6, !top.isEmpty else { return }
        let line = "\(buffer) -> \(top.prefix(3).joined(separator: " / "))"
        if segSamples.last == line { return }
        segSamples.append(line)
        if segSamples.count > 60 { segSamples.removeFirst(segSamples.count - 60) }
    }
    /// Rerank outcome for the same buffer: top 3 after
    /// reranking and whether the order was actually
    /// applied to the strip. recordSeg alone only shows
    /// engine order, so same-sound misses could not be
    /// attributed to beam vs blend weight vs stale drop.
    static func recordSegRerank(buffer: String,
                                top: [String],
                                applied: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard buffer.count >= 6, !top.isEmpty else { return }
        let line = "\(buffer) -> rerank["
            + (applied ? "applied" : "not-applied") + "]: "
            + top.prefix(3).joined(separator: " / ")
        if segSamples.last == line { return }
        segSamples.append(line)
        if segSamples.count > 60 {
            segSamples.removeFirst(segSamples.count - 60)
        }
    }
    /// Rerank diagnostics (diagnosis only, no behaviour): the
    /// last 20 reranks with top-10 before/after, engine score,
    /// model logp, source, context, tier and dropped rows.
    /// Bounded ring (a few KB), same lock as the rest.
    private static var rerankDetails: [String] = []
    private static var rerankDetailSeq = 0
    static func recordRerankDetail(_ entry: String) {
        lock.lock(); defer { lock.unlock() }
        rerankDetailSeq += 1
        rerankDetails.append("#\(rerankDetailSeq) " + entry)
        if rerankDetails.count > 20 {
            rerankDetails.removeFirst(rerankDetails.count - 20)
        }
    }
    private static func rerankDetailSnapshot() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return rerankDetails
    }
    static func recordCompute(_ t0: CFAbsoluteTime,
                              bufferCount: Int,
                              quanpin: Bool,
                              nineGrid: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        let bucket = bufferCount <= 8 ? 0
            : bufferCount <= 16 ? 1 : bufferCount <= 24 ? 2 : 3
        if nineGrid {
            record(&computeNG[bucket], t0)
        } else if quanpin {
            record(&computeQP[bucket], t0)
        } else {
            record(&computeSP[bucket], t0)
        }
    }

    /// BariStore appends the team identifier to App IDs and
    /// app groups when resigning, so the group that actually
    /// exists may carry the team suffix from our bundle id.
    static func appGroupCandidates() -> [String] {
        let base = "group.com.bianyuan.shuangpin"
        var groups = [base]
        if let bundleID = Bundle.main.bundleIdentifier {
            for part in bundleID.split(separator: ".")
            where part.count == 10
                && part.allSatisfy({ $0.isLetter || $0.isNumber }) {
                groups.append(base + "." + part)
                groups.append("group." + part
                              + ".com.bianyuan.shuangpin")
            }
        }
        return groups
    }

    static func summary() -> String {
        func line(_ name: String, _ v: [Double]) -> String {
            guard !v.isEmpty else { return "\(name): none" }
            let sorted = v.sorted()
            let avg = v.reduce(0, +) / Double(v.count)
            let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
            return String(format: "%@: n=%d avg=%.2f p95=%.2f max=%.2f ms",
                          name, v.count, avg, p95, sorted.last ?? 0)
        }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size
                / MemoryLayout<integer_t>.size)
        let footprint = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self,
                                 capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO),
                          $0, &count)
            }
        } == KERN_SUCCESS
            ? Double(info.phys_footprint) / 1_048_576 : -1
        var appGroupLine = "appgroup: nil bundle="
            + (Bundle.main.bundleIdentifier ?? "?")
        for group in appGroupCandidates() {
            if FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group) != nil {
                let probe = UserDefaults(suiteName: group)?
                    .string(forKey: "appgroup_probe")
                appGroupLine = "appgroup: ok " + group + " "
                    + (probe ?? "no-probe")
                break
            }
        }
        // phys_footprint decomposition: internal = dirty
        // anonymous heap (the part that can jetsam us),
        // external = file-backed/mmap resident (clean pages
        // the OS can purge), compressed = swapped-out dirty.
        // A high footprint with low internal is mostly
        // purgeable mmap (dictionary/model/wordfreq), not a
        // heap leak; internal tracking footprint is heap.
        // NOTE: footprint is the jetsam ledger and does NOT
        // equal internal + compressed (it also counts e.g.
        // IOKit-mapped dirty pages and excludes some
        // internal accounting); mem < internal is expected,
        // not a formula change. avail is os_proc_available_
        // memory at copy time; footprint+avail only
        // estimates the limit, it is not a fixed cap.
        func mb(_ v: UInt64) -> Double { Double(v) / 1_048_576 }
        let avail = availMB()
        let memLine = String(
            format: "mem: %.1f MB internal=%.1f external=%.1f "
                + "compressed=%.1f resident=%.1f "
                + "mallocInUse=%.1f avail=%.1f sum~%.1f",
            footprint, mb(info.internal), mb(info.external),
            mb(info.compressed), mb(info.resident_size),
            mallocInUseMB(), avail, footprint + avail)
        // Model load history persisted across extension
        // process restarts (written by VimeMLReranker):
        // answers whether ANE specialization is cached
        // between launches or paid again every time.
        let loadHistory = UserDefaults.standard
            .stringArray(forKey: "vimeml_load_ms_history")
            ?? []
        let vmLine = vmTagSummary()
        let clipboardFileKB = Double(ClipboardHistory.fileSize) / 1024
        // Everything below only formats in-memory state.
        lock.lock()
        defer { lock.unlock() }
        let mallocLine = mallocStatsLine()
            + " reliefs=\(arenaReliefCount)"
        let liveObjectsLine = liveLine()
        let stageLine = stageDeltaLine()
        // Mode marker at the head of the log: which
        // input mode produced these numbers was guesswork
        // from stage names. Read once here, at log
        // generation only -- never on the per-key path.
        // Settings lives in Shared/ beside PerfLog, so
        // no dependency cycle.
        let modeLine = Settings.inputMode == "quanpin"
            ? (Settings.quanpinLayout == "nine_grid"
                   ? "mode=quanpin/nine-grid"
                   : "mode=quanpin")
            : "mode=shuangpin/\(Settings.shuangpinScheme)"
        var lines: [String] = [appGroupLine, modeLine,
                engineLine, memLine,
                mallocLine, liveObjectsLine, stageLine,
                String(format: "clipboard: items=%d textKB=%.0f "
                    + "fileKB=%.0f loaded=%d tombstones=%d",
                    clipboardCount,
                    Double(clipboardTextBytes) / 1024,
                    clipboardFileKB,
                    clipboardLoaded ? 1 : 0,
                    clipboardTombstones),
                cacheLine.isEmpty ? "caches: n/a" : cacheLine,
                subsystemLine.isEmpty
                    ? "subsys: n/a" : subsystemLine,
                ownersLine.isEmpty
                    ? "owners: n/a" : ownersLine,
                String(format: "memtrack: rerank n=%d "
                    + "first=%.1f last=%.1f peak=%.1f@%d "
                    + "deltaSum=%.1f deltaLast=%.2f deltaN=%d "
                    + "tierSwitches=%d diag=%d %@",
                    rerankTotal, memFirstMB, memLastMB,
                    memPeakMB, memPeakAtRerank,
                    rerankDeltaSumMB, rerankDeltaLastMB,
                    rerankDeltaCount,
                    tierSwitches, diagnoseCount,
                    tierSwitchLine),
                vmLine,
                "lifecycle: " + (lifecycleSnapshots.isEmpty
                    ? "none"
                    : lifecycleSnapshots
                        .joined(separator: " | ")),
                panelCloseLine.isEmpty
                    ? "panelClose: none" : panelCloseLine,
                "allocsteps: " + (allocStepStamps.isEmpty
                    ? "none"
                    : allocStepStamps
                        .joined(separator: " | ")),
                "loadMs: " + (loadHistory.isEmpty
                    ? "none"
                    : loadHistory.joined(separator: " | ")),
                "panels: " + (panelSnapshots.isEmpty
                    ? "none"
                    : panelSnapshots.joined(separator: " | "))
                    + " viewsNow=\(currentViewCount)"
                    + " vcDeinit=\(controllerDeinitCount)",
                aneLine.isEmpty ? "ane: n/a" : aneLine,
                diagnoseLine.isEmpty
                    ? "diagnose: n/a" : diagnoseLine,
                cloudLine.isEmpty
                    ? "cloudDict: n/a" : cloudLine,
                assocLine.isEmpty ? "assoc: n/a" : assocLine,
                // Empty only before first bridge
                // configure; say so instead of n/a.
                lmLine.isEmpty
                    ? "lm: not-configured" : lmLine,
                String(format: "rerankErr: n=%d last=%@",
                       rerankErrorCount,
                       rerankLastError.isEmpty
                           ? "none" : rerankLastError),
                String(format: "thermal: %@ rerankPerMin=%.1f "
                           + "availMemBeforeLoad=%.1fMB",
                       String(describing:
                           ProcessInfo.processInfo.thermalState),
                       Double(reranksLastMinute()),
                       availMemBeforeLoadMB),
                line("key", key), line("strip", strip),
                line("flush", flush), line("rerank", rerank),
                line("compute-sp<=8", computeSP[0]),
                line("compute-sp<=16", computeSP[1]),
                line("compute-sp<=24", computeSP[2]),
                line("compute-sp>24", computeSP[3]),
                line("compute-qp<=8", computeQP[0]),
                line("compute-qp<=16", computeQP[1]),
                line("compute-qp<=24", computeQP[2]),
                line("compute-qp>24", computeQP[3]),
                line("compute-ng<=8", computeNG[0]),
                line("compute-ng<=16", computeNG[1]),
                line("compute-ng<=24", computeNG[2]),
                line("compute-ng>24", computeNG[3]),
                "counters: " + (counters.isEmpty ? "none"
                    : counters.keys.sorted().map {
                        "\($0)=\(counters[$0] ?? 0)"
                    }.joined(separator: " "))]
        var text = lines
            .joined(separator: "\n")
            + "\n" + stages.keys.sorted().map { line($0, stages[$0] ?? []) }
                .joined(separator: "\n")
            + String(format: "\nquery(cum sp+qp): n=%d total=%.1f ms", queryCount, queryMs)
            + "\n--- seg ---\n" + segSamples.joined(separator: "\n")
        text += "\n--- rerank detail (last 20; bN>aN = rank before>after, "
        text += "e = engine score, m = model logp sum, "
        text += "bl = bounded(m)*200+e+300*g-L/2, "
        text += "L = learned boost) ---\n"
        text += rerankDetailSnapshot().joined(separator: "\n")
        return text
    }
}
