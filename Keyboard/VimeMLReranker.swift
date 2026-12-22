import CoreML
import Darwin
import Foundation

/// On-device candidate reranking with VimeML vimeml-zh-v2-20m
/// (20M-parameter Chinese LM, INT8 Core ML, GPL-3.0, from
/// huggingface.co/Voltline/vimeml-zh-v2). The dictionary
/// engine still produces the candidates; this only reorders the
/// head of the list by log P(candidate | left context), the
/// usage the model was released for. It never adds or removes
/// candidates, and every failure path leaves the list untouched.
///
/// The 21MB model package is not in the IPA. The host app
/// downloads, verifies, compiles and installs it into the
/// App Group shared container (ModelInstaller); the keyboard
/// only loads the compiled product from there, so the
/// download/unzip/compile memory peak stays out of the
/// extension. Until the app installs it, reranking is
/// silently unavailable and candidates stay untouched.
/// The kvbatch-v4 multifunction package scores a batch of
/// continuations in one call: the `prefix` function prefills
/// the shared BOS+context prefix once, then the `score`
/// function returns per-token log-probs for up to 16
/// candidates against that shared prefix.
final class VimeMLReranker {
    static let shared = VimeMLReranker()

    enum ModelState: Equatable {
        case notDownloaded
        case updateAvailable
        case downloading(Double)
        case installing
        case ready
        case failed(String)
    }

    /// Current model state for the settings panel button.
    /// Written under stateLock from any queue (refresh
    /// computes on `queue`); onStateChange fires on main.
    /// Readers outside this class use the locked getter
    /// value, never a half-updated enum.
    private let stateLock = NSLock()
    private var stateValue: ModelState = .notDownloaded
    var state: ModelState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stateValue
    }
    var onStateChange: ((ModelState) -> Void)?

    private func setState(_ new: ModelState) {
        stateLock.lock()
        stateValue = new
        stateLock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onStateChange?(new)
        }
    }

    /// Published debugState snapshot: aneModels/model
    /// are queue-confined, but the log-copy path reads
    /// debugState on the main thread. Queue-side load
    /// paths republish after every residency change;
    /// the main thread only copies the string out.
    private var debugStateValue = "unloaded"
    /// Published with debugStateValue: a scoring
    /// model is resident right now. score() reads
    /// this instead of queueing behind a cold load.
    private var scoreReadyValue = false
    private var lastLoadTriggerAt: CFAbsoluteTime = 0
    /// Queue-confined: a model load is in flight.
    /// Without this the log read "ane-ready" during
    /// the whole prewarm load (aneModels is assigned
    /// only after MLModel init returns), so a cold
    /// log at mem 51.7 with no typing looked like
    /// unexplained growth instead of load transient.
    private var aneLoading = false
    private func publishDebugState() {
        let value: String
        if aneLoading {
            value = "ane-loading["
                + aneModels.keys.sorted()
                    .joined(separator: ",") + "]"
        } else if aneMode {
            value = aneModels.isEmpty ? "ane-ready"
                : "loaded-ane["
                    + aneModels.keys.sorted()
                        .joined(separator: ",") + "]"
        } else {
            value = model != nil ? "loaded" : "unloaded"
        }
        stateLock.lock()
        debugStateValue = value
        scoreReadyValue = !aneLoading
            && ((aneMode && !aneModels.isEmpty)
                || model != nil)
        stateLock.unlock()
    }

    /// Fallback manual download, kept only for the case
    /// where the App Group container is unavailable (then
    /// the app cannot install into a place the keyboard can
    /// read, and the pending-request flag routes here).
    /// With the group available the app installs directly
    /// and this is never called; automatic download on
    /// first use is gone either way.
    func downloadModel() {
        ModelInstaller.install { [weak self] progress in
            guard let self else { return }
            switch progress {
            case .downloading(let fraction):
                self.setState(.downloading(fraction))
            case .installing:
                self.setState(.installing)
            case .done:
                self.queue.async { _ = self.ensureLoaded() }
            case .failed(let message):
                self.setState(.failed(message))
            }
        }
    }

    /// Installed state lives in the shared container +
    /// shared suite (ModelInstaller); the keyboard reads
    /// both, writes neither (except the fallback above).
    private var installedVersion: Int {
        ModelInstaller.installedVersion
    }
    private var hasModelFiles: Bool {
        ModelInstaller.hasModelFiles
    }
    var isInstalled: Bool {
        ModelInstaller.isInstalled
    }
    /// Version of the model currently loaded in this
    /// process, to notice an app-side update on appear.
    private var loadedVersion: Int?

    /// Called on keyboard appear: if the app installed a
    /// different model version into the shared container,
    /// drop the loaded one so the next rerank loads the
    /// new files. Also refreshes the panel state when a
    /// model appeared since last time.
    func reloadIfModelChanged() {
        queue.async { [weak self] in
            guard let self else { return }
            if (self.model != nil || self.aneMode),
               self.loadedVersion != self.installedVersion {
                self.model = nil
                self.prefixModel = nil
                self.aneModels = [:]
                self.aneMode = false
                self.aneTierSmall = nil
                self.cachedPrefill = nil
                self.aneLoadFailedUntil = .distantPast
                self.tokenizer = nil
                self.cachedContextTokens = nil
                self.loadedVersion = nil
                // A fresh install deserves a fresh try even
                // if the old model was in failure backoff.
                self.loadFailedUntil = .distantPast
                self.publishDebugState()
            }
            self.refreshState()
        }
    }

    /// Recompute panel state on `queue` (model/aneMode
    /// are queue-confined; reading them on the main
    /// thread raced load/release). Completion receives
    /// the fresh state on the main queue -- callers
    /// must not read `state` right after calling, it
    /// is the previous value until the queue runs.
    func refreshState(
        completion: ((ModelState) -> Void)? = nil
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let fresh: ModelState
            if self.model != nil || self.aneMode {
                fresh = .ready
            } else if self.isInstalled {
                fresh = .ready
            } else if case .downloading = self.state {
                fresh = self.state
            } else if case .installing = self.state {
                fresh = self.state
            } else if self.hasModelFiles {
                fresh = .updateAvailable
            } else {
                fresh = .notDownloaded
            }
            self.setState(fresh)
            if let completion {
                DispatchQueue.main.async {
                    completion(fresh)
                }
            }
        }
    }

    /// Appear-time tier prewarm: score+prefix used to load serially
    /// on first rerank/association, the latest possible
    /// trigger, stacking ~5s of load on the first
    /// typed sentence. Prewarm moves that load to
    /// appear, behind the same gates as the lazy path
    /// (localRerank + Full Access from the caller,
    /// avail > 28MB inside ensureANETier / checked
    /// here for legacy): on a tight 13 Pro
    /// Max nothing prewarms and first use lazy-loads
    /// exactly as before -- no function is cut, and
    /// loads stay serial (no parallel-load jetsam
    /// risk). Enqueued after reloadIfModelChanged on
    /// the same serial queue by the caller.
    func prewarmTier(hasFullAccess: Bool) {
        guard hasFullAccess, Settings.localRerank
        else { return }
        // Stagger behind the appear burst: engine
        // substrate init (learning tables, overlay,
        // short-prefix prewarm) and view-tree build
        // allocate in the same first seconds, and the
        // serial MLModel loads' transient stacked on
        // top of them (2026-12-16 cold log: appear
        // mem 12.0 -> 51.7 with no typing, thermal
        // fair, load still in flight). A short delay
        // lets that burst settle and relief first;
        // typing inside the window enqueues rerank
        // work ahead of this item on the same serial
        // queue and lazy-loads exactly as before, so
        // no function waits on the delay. Hide or
        // pressure cancels via cancelPendingPrewarm.
        let generation = currentPrewarmGeneration()
        schedulePrewarm(generation: generation,
                        delay: 1.5, attempt: 0)
    }

    /// Prewarm body, gated on the dictionary
    /// substrate build (Engine.substrateReady): the
    /// fixed stagger alone let the MLModel
    /// specialization transient stack on the
    /// addon-state decode / wordfreq rebuild when
    /// those outlasted 1.5s (fingerprint-mismatch
    /// launch; 1.0.16 cold log mem 50.5 mid-load).
    /// Polls on the rerank queue with the same
    /// generation cancel as hide/pressure; the
    /// attempt cap is a fallback so a wedged
    /// substrate build cannot defer the model
    /// forever (lazy load on first rerank is
    /// unaffected either way).
    private func schedulePrewarm(
        generation: Int, delay: TimeInterval,
        attempt: Int
    ) {
        queue.asyncAfter(delay: delay) {
            [weak self] in
            guard let self,
                  self.currentPrewarmGeneration()
                      == generation,
                  Settings.localRerank else { return }
            if PrewarmGate.decision(
                substrateReady:
                    Engine.shared.substrateReady,
                attempt: attempt) == .wait {
                self.schedulePrewarm(
                    generation: generation,
                    delay: 0.5, attempt: attempt + 1)
                return
            }
            let memBefore = PerfLog.footprintMB()
            defer {
                PerfLog.recordStageDelta(
                    "prewarm", beforeMB: memBefore)
            }
            let availMB = Double(
                os_proc_available_memory()) / 1_048_576
            guard availMB > 28 else { return }
            guard self.ensureLoaded() else { return }
            guard self.aneMode else {
                self.publishDebugState()
                return
            }
            switch self.ensureANETier(small: true) {
            case .ready, .memoryTight, .backoff:
                break
            case .loadFailed:
                // Same legacy fallback scoreLocked
                // used to run inline; it belongs on
                // this load path now that scoring
                // never blocks on a load.
                _ = self.loadLegacyFallback()
            }
            self.publishDebugState()
        }
    }

    private static let bosID: Int32 = 2
    /// Model context is 128 tokens; left context is capped well
    /// below that so candidate suffixes always fit.
    private static let maxContextTokens = 96
    private static let maxSuffixTokens = 32

    /// Dedicated thread, not a serial DispatchQueue:
    /// GCD rotates workers under blocking prediction
    /// and each grows its own malloc arena segment
    /// (rrThreads=43, allocated 108.1 vs inUse 45.4,
    /// 2026-12-22 log). Same FIFO/asyncAfter/pool
    /// semantics; see SerialThreadExecutor.
    private let queue = SerialThreadExecutor(
        name: "shuangpin.vimeml",
        qualityOfService: .userInitiated)
    /// After a memory-pressure release, no reload until
    /// this time (queue-confined); rerank returns nil and
    /// engine order stands.
    private var releasedUntil = Date.distantPast
    private var model: MLModel?
    private var prefixModel: MLModel?
    /// ANE package (v3) function models by name:
    /// score_b16_t8_p32 / score_b16_t32_p96 /
    /// prefix_t32 / prefix_t96. Non-empty = ANE mode;
    /// empty = legacy kvbatch-v4 score/prefix above.
    private var aneModels: [String: MLModel] = [:]
    /// ANE package selected (files installed); models load
    /// lazily per tier on first rerank, not at appear.
    private var aneMode = false
    /// Resident ANE tier: true = small (t8/p32), nil =
    /// nothing loaded yet. The large tier (t32/p96) is
    /// never loaded any more (see ensureANETier); a
    /// false value can only be left by an older build
    /// in the same process and is downgraded on the
    /// next ensureANETier call.
    private var aneTierSmall: Bool?
    /// KV cache of the last prefilled context prefix. While
    /// composing one sentence the committed context does not
    /// change between reranks, so re-prefilling it every time
    /// was pure repeated CPU (heat). Queue only.
    private var cachedPrefill: (tokens: [Int32], key: MLMultiArray,
                                value: MLMultiArray)?
    /// All-zero KV for the no-prefill case is allocated
    /// per use and NOT cached: at the large tier the
    /// cached copy was 1.3MB resident for a path taken
    /// only when the shared prefix is just BOS (sentence
    /// start), while cachedPrefill (2.6MB) is resident
    /// at the same time for the common path. One array
    /// serves as both key and value (prefix_length 0
    /// masks every slot, so values are never read), and
    /// a 1.3MB allocation is mmap-backed -- freed pages
    /// return to the OS instead of fragmenting the
    /// malloc arena the way small churn does.
    /// ANE tier load failure backoff (in-memory): without
    /// it, a failing ANE load with no legacy package to
    /// fall back to retried the full MLModel load on
    /// every rerank. Cleared on model version change.
    private var aneLoadFailedUntil = Date.distantPast
    private var tokenizer: VimeMLTokenizer?
    /// Last context encoding, queue only. While composing
    /// one buffer the committed context is identical
    /// across reranks; re-encoding it (and, below, the
    /// full context+candidate joint for all 16 rows) was
    /// repeated Viterbi work on every keystroke.
    private var cachedContextTokens:
        (context: String, tokens: [Int])?
    private var loading = false
    /// Pending-prewarm generation, guarded by
    /// stateLock (bumped from the main thread on
    /// hide/release, read on `queue` when the
    /// delayed prewarm fires).
    private var prewarmGeneration = 0
    private func currentPrewarmGeneration() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return prewarmGeneration
    }
    /// Hide/pressure: a delayed prewarm must not
    /// load the model off-screen or under pressure.
    /// Already-loaded models keep the existing
    /// hide/pressure residency rules untouched.
    func cancelPendingPrewarm() {
        stateLock.lock()
        prewarmGeneration += 1
        stateLock.unlock()
    }
    /// Failure backoff, persisted so a process restart (the
    /// extension is killed and relaunched often) does not
    /// retry a failing download on every launch.
    private var loadFailedUntil: Date {
        get {
            Date(timeIntervalSince1970: UserDefaults.standard
                .double(forKey: "vimeml_load_failed_until"))
        }
        set {
            UserDefaults.standard.set(
                newValue.timeIntervalSince1970,
                forKey: "vimeml_load_failed_until")
        }
    }

    private init() {}

    /// Score candidates against the left context. Completion runs
    /// on the main queue with per-candidate log-probability sums
    /// (nil entries: not scored, caller keeps their slots), or
    /// nil overall when the model is unavailable. Never blocks
    /// the caller: download/compile/inference all run on `queue`.
    /// One queued scoring request (latest-only gate).
    private struct ScoreRequest {
        let context: String
        let candidates: [String]
        let enqueuedAt: CFAbsoluteTime
        let completion: ([Double?]?, String) -> Void
    }
    private let scoreGate = LatestOnlyGate<ScoreRequest>()

    func score(context: String, candidates: [String],
               completion: @escaping ([Double?]?, String) -> Void) {
        // Cold load never blocks scoring: the ANE
        // tier load (~4.9s) used to run inside
        // scoreLocked on this serial queue, so the
        // first rerank landed seconds late (buffer
        // long moved on, generation guard dropped
        // it) and the next request queued behind
        // the load (queuewait max 2471ms, 1.0.59
        // log) -- while the gram join waited on the
        // model completion too. Now: trigger the
        // existing prewarm load path (throttled)
        // and complete nil at once; engine + gram
        // order stands until the tier is resident,
        // then scoring resumes with no queue debt.
        stateLock.lock()
        let ready = scoreReadyValue
        let now = CFAbsoluteTimeGetCurrent()
        let trigger = !ready
            && now - lastLoadTriggerAt >= 5
        if trigger { lastLoadTriggerAt = now }
        stateLock.unlock()
        if !ready {
            if trigger, Settings.localRerank,
               isInstalled {
                schedulePrewarm(
                    generation:
                        currentPrewarmGeneration(),
                    delay: 0, attempt: 0)
            }
            DispatchQueue.main.async {
                completion(nil, "model-loading")
            }
            return
        }
        // Latest-only: a request still waiting when a
        // newer buffer arrives is dropped (completed
        // nil so the gram join never hangs; the
        // caller's generation guard discards it) instead
        // of running stale inference ahead of the
        // visible buffer on the serial queue.
        let request = ScoreRequest(
            context: context, candidates: candidates,
            enqueuedAt: CFAbsoluteTimeGetCurrent(),
            completion: completion)
        let (startNow, superseded) =
            scoreGate.submit(request)
        if let superseded {
            PerfLog.recordCounter("rerankSuperseded")
            DispatchQueue.main.async {
                superseded.completion(nil, "superseded")
            }
        }
        if startNow { enqueueScore(request) }
    }

    private func enqueueScore(_ request: ScoreRequest) {
        queue.async { [weak self] in
            guard let self else { return }
            // Gate wait + work queued ahead on the
            // serial queue (incl. last rerank's
            // bookkeeping): invisible in `rerank`,
            // which starts inside scoreLocked.
            PerfLog.recordStage(
                "rerank-queuewait", request.enqueuedAt)
            // Inference builds many autoreleased ObjC
            // objects (feature providers, NSNumbers,
            // prediction outputs, KV arrays). Drain them
            // per rerank instead of whenever the worker
            // thread's pool happens to cycle, and hand
            // arena pages back periodically: transient
            // per-rerank allocations (prefill KV alone is
            // ~1.3MB at the large tier) otherwise leave
            // footprint ratcheting up with typing.
            var scores: [Double?]?
            var metaText = ""
            let footprintBefore = PerfLog.footprintMB()
            let rerankTotalBefore = PerfLog.rerankTotal
            autoreleasepool {
                scores = self.scoreLocked(
                    context: request.context,
                    candidates: request.candidates)
                metaText = self.lastScoreMeta
            }
            // Land first, bookkeep after: footprint
            // accounting, arena relief and the alloc
            // stamp used to run on this queue BEFORE the
            // completion was dispatched, adding their
            // whole cost to the visible landing latency
            // of every rerank. None of it feeds the
            // reorder.
            DispatchQueue.main.async {
                request.completion(scores, metaText)
            }
            PerfLog.recordRerankFootprint(
                beforeMB: footprintBefore,
                counted: PerfLog.rerankTotal
                    > rerankTotalBefore)
            // Was every-16th-rerank relief: typing load
            // raised allocated 68.1 -> 92.1 between
            // sweeps and reliefs landing did not lower
            // the plateau (1.0.26 log). Relief at this
            // boundary whenever fragmentation is over
            // threshold (transients just drained, on
            // the worker queue, off the key path), and
            // stamp any allocated step to rerank.
            ArenaRelief.boundaryIfFragmented()
            PerfLog.recordAllocStep("rerank")
            if let next = self.scoreGate.finish() {
                self.enqueueScore(next)
            }
        }
    }


    /// Drop the loaded model and tokenizer (settings off, memory
    /// warning). The compiled model stays on disk; next use
    /// reloads it.
    /// Keyboard hide: drop only the cached prefill KV
    /// (up to ~2.6MB of float32 at 96 tokens); the model
    /// itself stays loaded so reappear reranks instantly.
    func trimPrefill() {
        queue.async { [weak self] in
            self?.cachedPrefill = nil
        }
    }

    var debugState: String {
        // Resident model names encode the tier
        // (score_b16_t8_p32 = small): the log must show which tier and how
        // many models are resident, or footprint
        // accounting guesses at the largest single
        // item. Snapshot published from `queue` (see
        // publishDebugState); never reads queue state.
        stateLock.lock()
        defer { stateLock.unlock() }
        return debugStateValue
    }

    func release(cooldown: TimeInterval = 0) {
        cancelPendingPrewarm()
        queue.async { [weak self] in
            if cooldown > 0 {
                self?.releasedUntil = Date()
                    .addingTimeInterval(cooldown)
            }
            self?.model = nil
            self?.prefixModel = nil
            self?.aneModels = [:]
            self?.aneMode = false
            self?.aneTierSmall = nil
            self?.cachedPrefill = nil
            self?.tokenizer = nil
            self?.cachedContextTokens = nil
            self?.publishDebugState()
            ArenaRelief.boundary()
        }
    }

    /// Compute-plan diagnosis on demand only (copy perf
    /// log): loading plans for four functions right after
    /// model load added its own peak on top of the load
    /// peak. Diagnoses the resident tier only; result
    /// lands in PerfLog.aneLine for the next copy.
    /// Tier already diagnosed this process. Every log
    /// copy used to reload both compute plans; plan
    /// loading allocates program structures in-process
    /// and repeated copies are a growth suspect, so
    /// diagnose each tier at most once.
    ///
    /// The summary is deterministic for a given model
    /// version + OS version, so it persists in the
    /// shared suite like the overlay/wordfreq indexes
    /// persist on disk: plan materialization is a
    /// 20-40MB transient in a memory-capped extension
    /// (2026-12-16 log: copy-log diagnose stacked on
    /// typing + a new controller, footprint 88.6MB,
    /// arena high-water kept frag at 76 after), and
    /// the extension process restarts often enough
    /// that once-per-process still meant regularly.
    /// Persisted, it runs once per model/OS version.
    private var diagnosedTierSmall: Bool?
    private var diagnoseCacheKey: String {
        let os = ProcessInfo.processInfo
            .operatingSystemVersion
        return "ane_diagnose_v\(installedVersion)"
            + "_ios\(os.majorVersion).\(os.minorVersion)"
    }
    func diagnoseOnDemand() {
        queue.async { [weak self] in
            guard let self, self.aneMode,
                  let small = self.aneTierSmall,
                  self.diagnosedTierSmall != small
            else { return }
            let names = ["score_b16_t8_p32", "prefix_t32"]
            let cacheKey = self.diagnoseCacheKey
            if let cached = Settings.defaults
                .string(forKey: cacheKey), !cached.isEmpty {
                self.diagnosedTierSmall = small
                PerfLog.aneLine = cached
                return
            }
            // Admission, same headroom mechanism as the
            // tier load gate: diagnostic materialization
            // never stacks on a tight resident peak. It
            // retries on the next log copy instead of
            // marking the tier diagnosed.
            let availMB = Double(os_proc_available_memory())
                / 1_048_576
            guard availMB > 70 else {
                PerfLog.aneLine = String(
                    format: "ane: diagnose deferred, "
                        + "avail %.0fMB, copy again",
                    availMB)
                return
            }
            self.diagnosedTierSmall = small
            PerfLog.diagnoseCount += 1
            PerfLog.diagnoseLine += String(
                format: " start mem=%.1fMB "
                    + "avail=%.0fMB",
                PerfLog.footprintMB(), availMB)
            PerfLog.aneLine = "ane: diagnosing, copy again"
            self.diagnoseComputePlan(
                compiled: self.cacheDirectory
                    .appendingPathComponent("model-ane.mlmodelc"),
                names: names, cacheKey: cacheKey)
        }
    }

    // MARK: - Scoring (queue only)

    /// Diagnostics only (PerfLog rerank detail): tier, token and
    /// dropped-row counts of the last scoreLocked call. Written and
    /// read on 'queue' only; never feeds back into scoring.
    private var lastScoreMeta = ""

    private func scoreLocked(context: String,
                             candidates: [String]) -> [Double?]? {
        var metaTier = "-"
        var metaCtxTok = 0
        var metaPrefix = 0
        var metaSufMax = 0
        var metaDrop = 0
        var metaTierDrop = 0
        var metaCut = false
        defer {
            let cutText = metaCut ? "(cut32)" : ""
            var text = "tier=\(metaTier) ctxTok=\(metaCtxTok)"
            text += " prefix=\(metaPrefix)\(cutText)"
            text += " sufMax=\(metaSufMax)"
            text += " drop=\(metaDrop)+\(metaTierDrop)/\(candidates.count)"
            lastScoreMeta = text
        }
        guard ensureLoaded(), let tokenizer,
              aneMode || (model != nil && prefixModel != nil)
        else {
            return nil
        }
        // ANE tier load is deferred to here: only the tier
        // this rerank actually needs becomes resident.
        // Tier choice needs suffix/prefix sizes, computed
        // below; ensureANETier is called there.
        let perfT0 = CFAbsoluteTimeGetCurrent()
        PerfLog.rerankTotal += 1
        PerfLog.recordRerankTime()
        defer { PerfLog.record(&PerfLog.rerank, perfT0) }

        // Joint encoding, as the official scorer: encode
        // context+candidate, take the token prefix common to all
        // candidates as shared, score only the suffix tokens.
        //
        // Tail-window fast path: the old code ran 17 full
        // Viterbi encodes (context + 16 joints) over up to
        // 64 context chars on every rerank. Context encoding
        // is cached across reranks (unchanged while composing),
        // and each joint is encoded over only the last
        // 24 context chars + candidate. That is exact when
        // the tail encodes standalone to the same tokens it
        // has inside the full context -- checked at runtime
        // per rerank, full joint encode as fallback -- and
        // any boundary merge lives inside the window (24
        // chars is far beyond the longest vocab piece).
        // The shared prefix is capped to the last 32 tokens
        // below anyway, so nothing before the window can
        // reach the model.
        let tokT0 = CFAbsoluteTimeGetCurrent()
        let contextTokens: [Int]
        if let hit = cachedContextTokens,
           hit.context == context {
            contextTokens = hit.tokens
        } else {
            contextTokens = tokenizer.encode(context)
            cachedContextTokens = (context, contextTokens)
        }
        metaCtxTok = contextTokens.count
        let tail = String(context.suffix(24))
        let tailTokens = tail.count < context.count
            ? tokenizer.encode(tail) : contextTokens
        let tailExact = tailTokens.count
            <= contextTokens.count
            && Array(contextTokens.suffix(tailTokens.count))
                == tailTokens
        let tailBase = contextTokens.count - tailTokens.count
        var suffixes: [[Int32]] = []
        var sharedCount = Int.max
        for candidate in candidates {
            let joint: [Int]
            let jointBase: Int
            if tailExact {
                joint = tokenizer.encode(tail + candidate)
                jointBase = tailBase
                // Candidate merged entirely into the tail:
                // nothing to score (same rule as full path).
                guard joint.count > tailTokens.count else {
                    suffixes.append([])
                    continue
                }
                var common = 0
                while common < min(joint.count,
                                   tailTokens.count),
                      joint[common] == tailTokens[common] {
                    common += 1
                }
                sharedCount = min(sharedCount,
                                  jointBase + common)
                suffixes.append(
                    (Array(contextTokens.prefix(jointBase))
                        + joint).map(Int32.init))
                continue
            }
            joint = tokenizer.encode(context + candidate)
            // The candidate must add at least one token; if the
            // joint encoding merges it entirely into the context
            // tail there is nothing to score.
            guard joint.count > contextTokens.count else {
                suffixes.append([])
                continue
            }
            var common = 0
            while common < min(joint.count, contextTokens.count),
                  joint[common] == contextTokens[common] {
                common += 1
            }
            sharedCount = min(sharedCount, common)
            suffixes.append(joint.map(Int32.init))
        }
        PerfLog.recordStage("rerank-tok", tokT0)
        guard sharedCount != Int.max else { return nil }
        // Shared prefix = BOS + common tokens, capped from the
        // left so the whole sequence stays inside 128 tokens.
        var prefix = [Self.bosID]
            + contextTokens.prefix(sharedCount).map(Int32.init)
        if prefix.count > Self.maxContextTokens {
            prefix = [Self.bosID]
                + Array(prefix.suffix(Self.maxContextTokens - 1))
        }
        var prefixCount = prefix.count
        // Suffix per candidate = joint tokens past the common
        // prefix. When the prefix was left-truncated the suffix
        // is unchanged; only the conditioning context shrinks.
        var rows: [(index: Int, suffix: [Int32])] = []
        for (index, joint) in suffixes.enumerated()
        where !joint.isEmpty {
            let suffix = Array(joint.dropFirst(sharedCount))
            guard !suffix.isEmpty,
                  suffix.count <= Self.maxSuffixTokens,
                  prefixCount + suffix.count <= 128 else { continue }
            rows.append((index, suffix))
        }
        guard !rows.isEmpty else { return nil }
        metaDrop = candidates.count - rows.count

        var maxSuffix0 = rows.map(\.suffix.count).max() ?? 0
        if aneMode {
            // Small tier only, unconditionally. The old
            // rule upgraded to large when a suffix was
            // wider than 8 tokens and avail exceeded
            // 64MB; whole-sentence candidates are wider
            // than 8 tokens routinely (2026-12-15 log:
            // rerank7 upgraded on a long sentence,
            // 4.9s load, mem 32.2->43.2, then sticky
            // large for the process lifetime -- peak
            // 81.8MB with the settings panel stacked).
            // On the 17 Pro Max avail sits far above
            // 64MB, so the gate never fired; on the
            // 13 Pro Max it was the only thing between
            // typing and a +26MB resident tier. Wide
            // rows are scored below in a second batch
            // whose shared prefix extends over their
            // common head (identical log-probability
            // for every row, so ranking is unchanged);
            // rows still wider than 8 after that keep
            // engine order via nil entries. Rerank
            // itself always runs.
            if prefix.count - 1 > 32 {
                prefix = [Self.bosID]
                    + Array(prefix.suffix(32))
                prefixCount = prefix.count
                metaCut = true
            }
            switch ensureANETier(small: true) {
            case .ready:
                break
            case .memoryTight, .backoff:
                // Memory too tight to start an ANE load:
                // do NOT load the legacy CPU package
                // instead (that adds its own peak exactly
                // when memory is short), and keep aneMode
                // plus any resident tier so a later rerank
                // can retry. Engine order stands.
                return nil
            case .loadFailed:
                guard loadLegacyFallback() else {
                    return nil
                }
            }
        }
        metaTier = aneMode ? "small"
            : "cpu"
        metaPrefix = prefixCount
        metaSufMax = maxSuffix0
        do {
            if !aneMode {
                return try scoreBatch(prefix: prefix,
                                      rows: rows,
                                      candidatesCount: candidates.count)
            }
            let narrow = rows.filter { $0.suffix.count <= 8 }
            let wide = rows.filter { $0.suffix.count > 8 }
            var scores = [Double?](repeating: nil,
                                   count: candidates.count)
            if !narrow.isEmpty {
                let part = try scoreBatch(
                    prefix: prefix, rows: narrow,
                    candidatesCount: candidates.count)
                for (index, value) in part.enumerated()
                where value != nil {
                    scores[index] = value
                }
            }
            if !wide.isEmpty {
                let wideT0 = CFAbsoluteTimeGetCurrent()
                defer {
                    PerfLog.recordStage("rerank-wide", wideT0)
                }
                // Extend the shared prefix over the wide
                // rows' common head: those tokens carry
                // the same log-probability in every row,
                // so dropping them from the scored suffix
                // cannot change the ranking, and the
                // divergent tail usually fits width 8
                // (我去现在非常牛逼 / 我去先在非常牛逼
                // share 我去, tails are 6 tokens).
                var head = wide[0].suffix
                for row in wide.dropFirst() {
                    var common = 0
                    while common < min(head.count,
                                       row.suffix.count),
                          head[common] == row.suffix[common] {
                        common += 1
                    }
                    head = Array(head.prefix(common))
                    if head.isEmpty { break }
                }
                // Keep at least one scored token per row.
                let minSuffix = wide.map(\.suffix.count)
                    .min() ?? 0
                let ext = min(head.count, max(0, minSuffix - 1))
                var prefix2 = prefix + Array(head.prefix(ext))
                if prefix2.count - 1 > 32 {
                    prefix2 = [Self.bosID]
                        + Array(prefix2.suffix(32))
                }
                let rows2 = wide.compactMap {
                    row -> (index: Int, suffix: [Int32])? in
                    let suffix = Array(row.suffix.dropFirst(ext))
                    return suffix.count <= 8
                        ? (index: row.index, suffix: suffix)
                        : nil
                }
                metaTierDrop = wide.count - rows2.count
                if !rows2.isEmpty {
                    let part = try scoreBatch(
                        prefix: prefix2, rows: rows2,
                        candidatesCount: candidates.count,
                        cachePrefill: false)
                    for (index, value) in part.enumerated()
                    where value != nil {
                        scores[index] = value
                    }
                }
            }
            return scores
        } catch {
            PerfLog.recordRerankError(error)
            return nil
        }
    }

    /// One scoring batch: shared prefix prefill plus a
    /// single score call. ANE rows must fit width 8 /
    /// 32 KV slots (small tier only); the legacy CPU
    /// package keeps its dynamic width. Queue only.
    private func scoreBatch(
        prefix: [Int32],
        rows: [(index: Int, suffix: [Int32])],
        candidatesCount: Int,
        cachePrefill: Bool = true
    ) throws -> [Double?] {
        let prefillT0 = CFAbsoluteTimeGetCurrent()
        let prefixCount = prefix.count
        let maxSuffix0 = rows.map(\.suffix.count).max() ?? 0
        // Prefill the shared prefix without its last token;
        // the scoring call feeds [last prefix token] +
        // suffix[:-1] and reads log P(suffix) per position.
        var cache: (key: MLMultiArray, value: MLMultiArray)?
        let prefillTokens = Array(prefix.dropLast())
        // KV reuse (CandidatePipeline.prefillReuse),
        // narrow ANE batch only; wide/legacy keep
        // exact-hit behaviour.
        var prefixLengthValue = prefillTokens.count
        var absorb = 0
        if !prefillTokens.isEmpty {
            if aneMode, cachePrefill,
               let hit = cachedPrefill,
               let reuse = CandidatePipeline.prefillReuse(
                   cached: hit.tokens,
                   prefill: prefillTokens,
                   maxSuffix: maxSuffix0) {
                // Hit split counters: prefill is a fixed
                // width-32 inference on every context
                // change, and the log could not tell a
                // hit-rate drop from ANE contention
                // (2026-12-18 log rerank p95 17.45).
                let kind = reuse.absorb > 0
                    ? "rerankPrefillAbsorb"
                    : hit.tokens.count
                        == prefillTokens.count
                        ? "rerankPrefillEqual"
                        : "rerankPrefillShrink"
                PerfLog.recordCounters([
                    ("rerankPrefillHit", 1), (kind, 1)])
                cache = (hit.key, hit.value)
                prefixLengthValue = reuse.prefixLength
                absorb = reuse.absorb
            } else if let hit = cachedPrefill,
               hit.tokens == prefillTokens {
                PerfLog.recordCounters([
                    ("rerankPrefillHit", 1),
                    ("rerankPrefillEqual", 1)])
                cache = (hit.key, hit.value)
            } else if aneMode {
                PerfLog.recordCounters([
                    ("rerankPrefillMiss", 1),
                    ("rerankPrefillRefresh", 1)])
                if cachePrefill {
                    // Drop the stale KV before allocating
                    // the new one: holding both through the
                    // prefill doubled the transient peak
                    // (~2.6MB at the large tier) on every
                    // context change, and the arena keeps
                    // the peak.
                    cachedPrefill = nil
                }
                // Wide-row batches pass cachePrefill=false:
                // their extended prefix is a one-off, and
                // writing it evicted the narrow batch's
                // context KV, so the next rerank paid a
                // full re-prefill. The wide KV is used
                // once and freed with the batch.
                cache = try prefillANE(tokens: prefillTokens)
                if cachePrefill, let cache {
                    cachedPrefill = (prefillTokens, cache.key,
                                     cache.value)
                }
            } else if let prefixModel {
                PerfLog.recordCounters([
                    ("rerankPrefillMiss", 1),
                    ("rerankPrefillRefresh", 1)])
                if cachePrefill { cachedPrefill = nil }
                cache = try prefill(model: prefixModel,
                                    tokens: prefillTokens)
                if cachePrefill, let cache {
                    cachedPrefill = (prefillTokens, cache.key,
                                     cache.value)
                }
            }
        }
        // Wide batches (cachePrefill=false) counted
        // separately: mixed into one stage they made
        // the narrow reuse rate and tail unreadable.
        PerfLog.recordStage(
            cachePrefill ? "rerank-prefill"
                : "rerank-prefill-wide", prefillT0)
        let scoreT0 = CFAbsoluteTimeGetCurrent()
        defer {
            PerfLog.recordStage(
                cachePrefill ? "rerank-score"
                    : "rerank-score-wide", scoreT0)
        }
        // ANE package: fixed shapes. Batch always 16
        // (extra rows repeat row 0, scores discarded),
        // width 8 when suffix+prefix fit the small
        // function, else 32; KV padded to P=32/96.
        let maxSuffix = maxSuffix0
        let batch = aneMode ? 16 : rows.count
        let width = aneMode ? 8 : maxSuffix
        let kvSlots = aneMode ? 32 : 0
        let inputIDs = try MLMultiArray(
            shape: [batch, width].map { NSNumber(value: $0) }, dataType: .int32)
        let targets = try MLMultiArray(
            shape: [batch, width].map { NSNumber(value: $0) }, dataType: .int32)
        // Stride-aware pointer writes, as in the
        // phrase path: subscript writes allocated an
        // [NSNumber] key array plus an NSNumber per
        // element -- up to 1024 small objects per
        // rerank, freed immediately, interleaved with
        // resident allocations. That small-object
        // churn is exactly what fragments the arena.
        guard inputIDs.strides.count == 2,
              targets.strides.count == 2 else {
            throw CocoaError(.featureUnsupported)
        }
        let idPtr = inputIDs.dataPointer
            .assumingMemoryBound(to: Int32.self)
        let targetPtr = targets.dataPointer
            .assumingMemoryBound(to: Int32.self)
        let idStrides = inputIDs.strides.map(\.intValue)
        let targetStrides = targets.strides.map(\.intValue)
        // Absorb: fed starts past the cached KV,
        // targets carry the d appended prefix tokens
        // before the suffix (logp skipped below).
        let fedHead = Array(prefix.dropFirst(
            prefixCount - 1 - absorb))
        let targetHead = Array(prefix.dropFirst(
            prefixCount - absorb))
        for row in 0..<batch {
            let item = rows[min(row, rows.count - 1)]
            let fed = fedHead + item.suffix.dropLast()
            for t in 0..<width {
                idPtr[row * idStrides[0]
                    + t * idStrides[1]] =
                    t < fed.count ? fed[t] : 0
                targetPtr[row * targetStrides[0]
                    + t * targetStrides[1]] =
                    t < absorb ? targetHead[t]
                        : t - absorb < item.suffix.count
                            ? item.suffix[t - absorb] : 0
            }
        }
        // Shared prefix: one copy for every row. With no
        // prefill (prefix is just BOS) length 0 + a zero
        // slot, which the model masks out.
        let prefixLength = try MLMultiArray(
            shape: [1], dataType: .int32)
        prefixLength.dataPointer
            .assumingMemoryBound(to: Int32.self)[0] =
            Int32(prefixLengthValue)
        // Empty-KV slot only when actually sent
        // (legacy, no cache); the old code allocated
        // it on every rerank and discarded it whenever
        // a cached prefill existed.
        var prefixKey: MLMultiArray
        var prefixValue: MLMultiArray
        if let cache {
            prefixKey = cache.key
            prefixValue = cache.value
        } else if aneMode {
            prefixKey = try zeroKVArray(slots: kvSlots)
            prefixValue = prefixKey
        } else {
            prefixKey = try emptyKVArray()
            prefixValue = prefixKey
        }
        if aneMode {
            if cache == nil {
                // No prefill: one fresh zero KV at
                // fixed slots serves as both key and
                // value (see zeroKVArray note).
                let zero = prefixKey
                prefixKey = zero
                prefixValue = zero
            } else {
                prefixKey = try Self.padKV(prefixKey,
                                           slots: kvSlots)
                prefixValue = try Self.padKV(prefixValue,
                                             slots: kvSlots)
            }
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLFeatureValue(multiArray: inputIDs),
            "targets": MLFeatureValue(multiArray: targets),
            "prefix_length": MLFeatureValue(
                multiArray: prefixLength),
            "prefix_key": MLFeatureValue(
                multiArray: prefixKey),
            "prefix_value": MLFeatureValue(
                multiArray: prefixValue),
        ])
        let scoreModel = aneMode
            ? aneModels["score_b16_t8_p32"]
            : model
        guard let scoreModel else {
            throw CocoaError(.featureUnsupported)
        }
        let output = try scoreModel.prediction(from: provider)
        guard let logprobs = output
            .featureValue(for: "target_logprobs")?.multiArrayValue
        else { throw CocoaError(.featureUnsupported) }
        // Pointer reads for the same reason as the
        // input writes above; fail closed on an
        // unexpected shape/dtype instead of walking
        // off the allocation with padded strides.
        guard logprobs.shape.count == 2,
              logprobs.strides.count == 2,
              logprobs.shape[0].intValue >= rows.count,
              logprobs.shape[1].intValue
                  >= absorb + maxSuffix
        else { throw CocoaError(.featureUnsupported) }
        var scores = [Double?](repeating: nil,
                                count: candidatesCount)
        if logprobs.dataType == .float32 {
            // ANE package declares float32 outputs.
            let logPtr = logprobs.dataPointer
                .assumingMemoryBound(to: Float.self)
            let logStrides = logprobs.strides
                .map(\.intValue)
            for (row, item) in rows.enumerated() {
                var sum = 0.0
                for t in absorb ..< (absorb
                    + item.suffix.count) {
                    sum += Double(logPtr[
                        row * logStrides[0]
                            + t * logStrides[1]])
                }
                scores[item.index] = sum
            }
        } else {
            // Legacy package dtype is not declared in
            // this repo; keep the subscript path there
            // rather than failing rerank closed.
            for (row, item) in rows.enumerated() {
                var sum = 0.0
                for t in absorb ..< (absorb
                    + item.suffix.count) {
                    sum += logprobs[[row, t] as [NSNumber]]
                        .doubleValue
                }
                scores[item.index] = sum
            }
        }
        return scores
    }


    /// Fill a [1, width] int32 input from tokens
    /// (zero past tokens.count) via stride-aware pointer
    /// writes; subscript writes allocated NSNumber pairs
    /// per token on every prefill.
    private static func fillRow(
        _ array: MLMultiArray, tokens: [Int32]
    ) throws {
        guard array.strides.count == 2 else {
            throw CocoaError(.featureUnsupported)
        }
        let ptr = array.dataPointer
            .assumingMemoryBound(to: Int32.self)
        let stride = array.strides[1].intValue
        for t in 0..<tokens.count {
            ptr[t * stride] = tokens[t]
        }
    }

    /// Run the prefix through the model once and return its KV
    /// cache as (key, value) shaped (9, 1, 6, T, 64).
    private func prefill(
        model: MLModel, tokens: [Int32]
    ) throws -> (key: MLMultiArray, value: MLMultiArray) {
        let width = tokens.count
        let inputIDs = try MLMultiArray(
            shape: [1, width].map { NSNumber(value: $0) }, dataType: .int32)
        try Self.fillRow(inputIDs, tokens: tokens)
        let prefixLength = try MLMultiArray(
            shape: [1], dataType: .int32)
        let empty = try emptyKVArray()
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLFeatureValue(multiArray: inputIDs),
            "prefix_length": MLFeatureValue(multiArray: prefixLength),
            "prefix_key": MLFeatureValue(multiArray: empty),
            "prefix_value": MLFeatureValue(multiArray: empty),
        ])
        let output = try model.prediction(from: provider)
        guard let key = output.featureValue(for: "new_key")?
                .multiArrayValue,
              let value = output.featureValue(for: "new_value")?
                .multiArrayValue
        else { throw CocoaError(.featureUnsupported) }
        return (key, value)
    }

    /// ANE prefill: fixed width 32/96, zero-padded ids,
    /// prefix_length 0 (from empty). Output KV keeps the
    /// full fixed T; score masks past prefix_length.
    private func prefillANE(
        tokens: [Int32]
    ) throws -> (key: MLMultiArray, value: MLMultiArray) {
        let width = 32
        guard let prefixModel = aneModels["prefix_t\(width)"]
        else { throw CocoaError(.featureUnsupported) }
        let inputIDs = try MLMultiArray(
            shape: [1, width].map { NSNumber(value: $0) },
            dataType: .int32)
        try Self.fillRow(inputIDs, tokens: tokens)
        let prefixLength = try MLMultiArray(
            shape: [1], dataType: .int32)
        let empty = try emptyKVArray()
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLFeatureValue(multiArray: inputIDs),
            "prefix_length": MLFeatureValue(multiArray: prefixLength),
            "prefix_key": MLFeatureValue(multiArray: empty),
            "prefix_value": MLFeatureValue(multiArray: empty),
        ])
        let output = try prefixModel.prediction(from: provider)
        guard let key = output.featureValue(for: "new_key")?
                .multiArrayValue,
              let value = output.featureValue(for: "new_value")?
                .multiArrayValue
        else { throw CocoaError(.featureUnsupported) }
        return (key, value)
    }

    /// Fresh zero KV (9,1,6,slots,64), not cached;
    /// see the zero-KV note at the property declarations.
    private func zeroKVArray(
        slots: Int
    ) throws -> MLMultiArray {
        try MLMultiArray(
            shape: [9, 1, 6, slots, 64]
                .map { NSNumber(value: $0) },
            dataType: .float32)
    }

    /// Shared empty KV (9,1,6,1,64) for prefix_length 0
    /// inputs (prefill from empty, legacy score with no
    /// cache). 13.8KB resident, replacing a fresh zero
    /// array allocated on every prefill -- and, in
    /// scoreLocked, on every rerank even when a cached
    /// prefill made it unused. Same masking argument as
    /// zeroKVArray: length 0, slots never read.
    private var emptyKV: MLMultiArray?
    private func emptyKVArray() throws -> MLMultiArray {
        if let emptyKV { return emptyKV }
        let array = try MLMultiArray(
            shape: [9, 1, 6, 1, 64]
                .map { NSNumber(value: $0) },
            dataType: .float32)
        emptyKV = array
        return array
    }

    /// Copy KV (9,1,6,T,64) into a zero array with the
    /// fixed slot count the ANE score function expects.
    private static func padKV(
        _ kv: MLMultiArray, slots: Int
    ) throws -> MLMultiArray {
        let have = kv.shape.count == 5
            ? kv.shape[3].intValue : 1
        if have == slots { return kv }
        let out = try MLMultiArray(
            shape: [9, 1, 6, slots, 64]
                .map { NSNumber(value: $0) },
            dataType: .float32)
        let copy = min(have, slots)
        // Stride-aware both sides: model-output KV may
        // carry padded strides, so contiguous slab math
        // can read out of bounds. Fail closed on any
        // unexpected shape/dtype.
        guard kv.dataType == .float32,
              kv.shape.count == 5,
              kv.shape[0].intValue == 9,
              kv.shape[1].intValue == 1,
              kv.shape[2].intValue == 6,
              kv.shape[4].intValue == 64,
              kv.strides.count == 5,
              out.strides.count == 5
        else { throw CocoaError(.featureUnsupported) }
        let src = kv.dataPointer
            .assumingMemoryBound(to: Float.self)
        let dst = out.dataPointer
            .assumingMemoryBound(to: Float.self)
        let sStrides = kv.strides.map(\.intValue)
        let dStrides = out.strides.map(\.intValue)
        for layer in 0..<9 {
            for head in 0..<6 {
                for t in 0..<copy {
                    let sBase = layer * sStrides[0]
                        + head * sStrides[2]
                        + t * sStrides[3]
                    let dBase = layer * dStrides[0]
                        + head * dStrides[2]
                        + t * dStrides[3]
                    for d in 0..<64 {
                        dst[dBase + d * dStrides[4]] =
                            src[sBase + d * sStrides[4]]
                    }
                }
            }
        }
        return out
    }

    // MARK: - Load (queue only)

    /// Shared container model directory, resolved once per
    /// process: during the migration launch this may still
    /// be the legacy directory while the background copy
    /// runs; the next keyboard launch resolves to shared.
    private lazy var cacheDirectory: URL =
        SharedContainer.modelDirectory()

    private func ensureLoaded() -> Bool {
        if (aneMode || (model != nil && prefixModel != nil)),
           tokenizer != nil { return true }
        if loading || Date() < loadFailedUntil
            || Date() < releasedUntil { return false }
        loading = true
        defer { loading = false }
        let dir = cacheDirectory
        let vocab = dir.appendingPathComponent("vimeml-vocab.txt")
        guard isInstalled else {
            setState(hasModelFiles
                ? .updateAvailable : .notDownloaded)
            return false
        }
        guard #available(iOS 18, *) else {
            PerfLog.recordRerankError(
                CocoaError(.featureUnsupported))
            loadFailedUntil = Date().addingTimeInterval(300)
            return false
        }
        // ANE package first when installed+recorded; any
        // load failure falls back to the legacy CPU
        // package in the same call (old model never
        // deleted by the installer). Mem snapshots around
        // load go to PerfLog via availMem + ane line.
        if ModelInstaller.hasANEModel {
            // Select ANE package only; MLModels load lazily
            // per tier in ensureANETier on first rerank, so
            // keyboard appear pays no model peak at all.
            do {
                tokenizer = try VimeMLTokenizer(vocabURL: vocab)
                aneMode = true
                aneModels = [:]
                aneTierSmall = nil
                model = nil
                prefixModel = nil
                cachedPrefill = nil
                loadedVersion = installedVersion
                publishDebugState()
                setState(.ready)
                return true
            } catch {
                PerfLog.recordRerankError(error)
                aneMode = false
                tokenizer = nil
                cachedContextTokens = nil
                // fall through to legacy
            }
        }
        do {
            guard #available(iOS 18, *) else {
                setState(.failed("needs iOS 18"))
                return false
            }
            try loadLegacy(dir: dir, vocab: vocab)
            return true
        } catch {
            PerfLog.recordRerankError(error)
            model = nil
            prefixModel = nil
            aneModels = [:]
            aneMode = false
            aneTierSmall = nil
            cachedPrefill = nil
            tokenizer = nil
            cachedContextTokens = nil
            loadFailedUntil = Date().addingTimeInterval(300)
            publishDebugState()
            setState(.failed(String(describing: error)))
            return false
        }
    }

    enum ANETierResult {
        case ready
        /// Available memory too tight to start a load;
        /// caller must not load anything else either.
        case memoryTight
        /// Load threw; caller may fall back to legacy.
        case loadFailed
        /// Recent load failure, still in backoff.
        case backoff
    }

    /// One MLModel load, pool-drained: specialization
    /// autoreleases many ObjC objects, and the rerank
    /// queue's work-item pool only drains when the whole
    /// prewarm item ends -- score+prefix loads in
    /// one item stacked their transients (1.0.18 cold
    /// log: mem 51.1 mid-load, ane-loading[], no typing;
    /// settled 1.0.17 cold copy was 31.2). Drain + relief
    /// per function so each transient returns before the
    /// next load starts. Every MLModel init goes through
    /// here (tier, legacy).
    @available(iOS 18, *)
    private func loadModel(
        _ url: URL, function name: String
    ) throws -> MLModel {
        let model = try autoreleasepool {
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndNeuralEngine
            config.functionName = name
            return try MLModel(contentsOf: url,
                               configuration: config)
        }
        ArenaRelief.boundary()
        // Price the load's arena step separately from
        // inference: 2026-12-18 log allocated 80.1->120.1
        // stamped only as "rerank", in the session whose
        // score function recompiled for 15.2s.
        PerfLog.recordAllocStep("modelLoad")
        return model
    }

    /// Load the small ANE tier (score+prefix pair).
    /// The large tier is never loaded: its sticky
    /// residency (+26MB, 4.9s load, iosurface growth
    /// stacked under heavy panels) cost far more than
    /// scoring suffixes wider than 8 tokens in one
    /// call earns -- wide rows group-score on small
    /// instead (see scoreLocked). A large tier left
    /// resident by an older build in the same process
    /// is released and replaced with small here, so
    /// residency always comes back down.
    /// Legacy CPU package fallback after an ANE
    /// tier load failure. Queue only. No legacy
    /// files: keep aneMode and let the backoff in
    /// ensureANETier stop retries.
    private func loadLegacyFallback() -> Bool {
        let legacyExists = FileManager.default
            .fileExists(atPath: cacheDirectory
                .appendingPathComponent(
                    "model.mlmodelc").path)
        guard legacyExists, #available(iOS 18, *)
        else { return false }
        aneMode = false
        aneModels = [:]
        aneTierSmall = nil
        do {
            try loadLegacy(
                dir: cacheDirectory,
                vocab: cacheDirectory
                    .appendingPathComponent(
                        "vimeml-vocab.txt"))
            return true
        } catch {
            PerfLog.recordRerankError(error)
            loadFailedUntil = Date()
                .addingTimeInterval(300)
            publishDebugState()
            return false
        }
    }

    private func ensureANETier(
        small: Bool
    ) -> ANETierResult {
        let tierT0 = CFAbsoluteTimeGetCurrent()
        defer { PerfLog.recordStage("rerank-tier", tierT0) }
        let small = true
        if aneTierSmall == true {
            return aneModels.isEmpty ? .loadFailed : .ready
        }
        guard Date() >= aneLoadFailedUntil else {
            return .backoff
        }
        guard #available(iOS 18, *) else { return .loadFailed }
        let availMB = Double(os_proc_available_memory())
            / 1_048_576
        PerfLog.availMemBeforeLoadMB = availMB
        // One tier specialized in ~11MB on device; refuse
        // to start a load when headroom is this thin.
        // 28MB is a behaviour threshold, not a claim
        // about the extension's memory limit.
        guard availMB > 28 else {
            PerfLog.aneLine = String(
                format: "ane: skipped, avail %.0fMB", availMB)
            return .memoryTight
        }
        let compiled = cacheDirectory
            .appendingPathComponent("model-ane.mlmodelc")
        let memBefore = PerfLog.footprintMB()
        // Release old tier before loading the new one.
        aneModels = [:]
        aneTierSmall = nil
        cachedPrefill = nil
        ArenaRelief.boundary()
        let loadT0 = CFAbsoluteTimeGetCurrent()
        let names = ["score_b16_t8_p32", "prefix_t32"]
        aneLoading = true
        publishDebugState()
        do {
            var loaded: [String: MLModel] = [:]
            var perFunction: [String] = []
            for name in names {
                let fnT0 = CFAbsoluteTimeGetCurrent()
                loaded[name] = try loadModel(
                    compiled, function: name)
                perFunction.append(String(
                    format: "%@=%.0f", name,
                    (CFAbsoluteTimeGetCurrent() - fnT0)
                        * 1000))
                // Each MLModel init's specialization
                // transient returns before the next
                // function stacks its own on top --
                // the cold-appear peak was the sum of
                // both transients plus resident.
                ArenaRelief.boundary()
            }
            aneLoading = false
            aneModels = loaded
            aneTierSmall = small
            recordLoadMs(tier: "small["
                             + perFunction.joined(
                                 separator: ",") + "]",
                         ms: (CFAbsoluteTimeGetCurrent()
                             - loadT0) * 1000,
                         memBefore: memBefore)
            ArenaRelief.boundary()
            PerfLog.tierSwitches += 1
            PerfLog.tierSwitchLine = String(
                format: "lastSwitch=%@ %.1f->%.1fMB@rerank%d",
                "small", memBefore,
                PerfLog.footprintMB(), PerfLog.rerankTotal)
            PerfLog.aneLine = String(
                format: "ane: %@ tier loading mem %.1f->%.1fMB",
                "small",
                memBefore, PerfLog.footprintMB())
            publishDebugState()
            return .ready
        } catch {
            PerfLog.recordRerankError(error)
            aneLoading = false
            aneModels = [:]
            aneTierSmall = nil
                aneLoadFailedUntil = Date()
                .addingTimeInterval(300)
            publishDebugState()
            ArenaRelief.boundary()
            return .loadFailed
        }
    }

    /// Persist the last 8 model load durations across
    /// extension process restarts (standard defaults,
    /// same store as the load-failure backoff), so the
    /// log can answer whether ANE specialization is
    /// cached between launches. Read by PerfLog.summary.
    private func recordLoadMs(tier: String, ms: Double,
                              memBefore: Double) {
        let entry = String(
            format: "%d %@ %.0fms mem%.1f->%.1f",
            Int(Date().timeIntervalSince1970), tier, ms,
            memBefore, PerfLog.footprintMB())
        var history = UserDefaults.standard
            .stringArray(forKey: "vimeml_load_ms_history")
            ?? []
        history.append(entry)
        if history.count > 8 {
            history.removeFirst(history.count - 8)
        }
        UserDefaults.standard.set(
            history, forKey: "vimeml_load_ms_history")
    }

    @available(iOS 18, *)
    private func loadLegacy(dir: URL, vocab: URL) throws {
        let loadT0 = CFAbsoluteTimeGetCurrent()
        let memBefore = PerfLog.footprintMB()
        let compiled = dir.appendingPathComponent(
            "model.mlmodelc")
        PerfLog.availMemBeforeLoadMB =
            Double(os_proc_available_memory()) / 1_048_576
        model = try loadModel(compiled, function: "score")
        prefixModel = try loadModel(
            compiled, function: "prefix")
        aneModels = [:]
        aneMode = false
        aneTierSmall = nil
        tokenizer = try VimeMLTokenizer(vocabURL: vocab)
        loadedVersion = installedVersion
        recordLoadMs(tier: "legacy",
                     ms: (CFAbsoluteTimeGetCurrent()
                         - loadT0) * 1000,
                     memBefore: memBefore)
        publishDebugState()
        setState(.ready)
        ArenaRelief.boundary()
    }

    /// Diagnosis only: ask Core ML where score/prefix
    /// operators will actually run (ANE vs CPU fallback)
    /// and cache one summary string for PerfLog. Runs
    /// off the scoring queue at utility priority, one
    /// function at a time, plan released after each.
    private func diagnoseComputePlan(compiled: URL,
                                     names: [String],
                                     cacheKey: String) {
        guard #available(iOS 18.0, *) else {
            PerfLog.aneLine = "ane: needs iOS 18+"
            return
        }
        Task.detached(priority: .utility) {
            var parts: [String] = []
            for name in names {
                let config = MLModelConfiguration()
                config.computeUnits = .cpuAndNeuralEngine
                config.functionName = name
                do {
                    // Scope the plan so it deallocates
                    // before the next function loads, then
                    // return its arena pages. MLComputePlan
                    // .load materializes the model graph;
                    // without relief the transient stayed in
                    // the arena as fragmentation -- entering
                    // settings at ~36MB and leaving at ~56MB
                    // on device (1.1.30 log, copy-log is the
                    // only diagnose trigger and it runs in
                    // settings), which then read as a
                    // panel-switch peak.
                    let summary: String
                    do {
                        let plan = try await MLComputePlan.load(
                            contentsOf: compiled,
                            configuration: config)
                        summary = autoreleasepool {
                            Self.summarize(plan: plan, name: name)
                        }
                    }
                    parts.append(summary)
                } catch {
                    parts.append("\(name): plan failed "
                        + String(describing: error))
                }
                ArenaRelief.boundary()
            }
            let line = "ane: "
                + parts.joined(separator: " | ")
            PerfLog.aneLine = line
            PerfLog.diagnoseLine += String(
                format: " end mem=%.1fMB",
                PerfLog.footprintMB())
            // Persist for every future process (see
            // diagnoseOnDemand); only a complete summary
            // is cached, a failed plan retries next copy.
            if !line.contains("plan failed") {
                Settings.defaults.set(line, forKey: cacheKey)
            }
            ArenaRelief.boundary()
        }
    }

    @available(iOS 17.4, *)
    private static func summarize(
        plan: MLComputePlan, name: String
    ) -> String {
        guard case let .program(program) = plan.modelStructure
        else { return "\(name): not a program" }
        // Only this function: iterating program.functions
        // .values made every function report the whole
        // package's op count (3326 for both tiers).
        guard let function = program.functions[name]
        else { return "\(name): no such function" }
        func deviceName(_ device: MLComputeDevice) -> String {
            switch device {
            case .cpu(_): return "CPU"
            case .gpu(_): return "GPU"
            case .neuralEngine(_): return "ANE"
            @unknown default: return "?"
            }
        }
        var costByDevice: [String: Double] = [:]
        var countByDevice: [String: Int] = [:]
        var nonANE: [String: Double] = [:]
        var nonANESupported: [String: Set<String>] = [:]
        var totalCost = 0.0
        var totalOps = 0
        var constOps = 0
        for op in function.block.operations {
            // Constants (weights) get no device and no
            // cost; counting them polluted ops totals
            // (2913 "unknown" of 3326). Count separately.
            if op.operatorName == "const" {
                constOps += 1
                continue
            }
            let usage = plan.deviceUsage(for: op)
            let device = usage.map {
                deviceName($0.preferred)
            } ?? "unknown"
            let cost = plan.estimatedCost(of: op)?.weight
                ?? 0
            costByDevice[device, default: 0] += cost
            countByDevice[device, default: 0] += 1
            totalCost += cost
            totalOps += 1
            // Enum match, not string contains: the old
            // !device.contains("neural") never matched
            // "MLNeuralEngineComputeDevice" (case), so
            // ANE ops were counted as non-ANE and topOps
            // summed to ~75% against 23% CPU cost.
            if device != "ANE" {
                nonANE[op.operatorName, default: 0] += cost
                // Supported devices tell whether e.g.
                // gather cannot run on ANE at all or was
                // merely not preferred there.
                nonANESupported[op.operatorName, default: []]
                    .formUnion((usage?.supported ?? [])
                        .map(deviceName))
            }
        }
        let devices = costByDevice.keys.sorted()
            .map { device in
                let share = totalCost > 0
                    ? (costByDevice[device] ?? 0)
                        / totalCost * 100 : 0
                return String(
                    format: "%@=%.1f%%/%dops", device, share,
                    countByDevice[device] ?? 0)
            }
            .joined(separator: " ")
        let top = nonANE.sorted { $0.value > $1.value }
            .prefix(5)
            .map { entry in
                let supported = (nonANESupported[entry.key]
                    ?? []).sorted().joined(separator: "+")
                return String(
                    format: "%@ %.1f%% sup[%@]", entry.key,
                    totalCost > 0
                        ? entry.value / totalCost * 100 : 0,
                    supported)
            }
            .joined(separator: ",")
        return String(
            format: "%@ ops=%d const=%d devices[%@] "
                + "topNonANE=[%@]",
            name, totalOps, constOps, devices, top)
    }

}

/// SentencePiece Unigram tokenizer for the VimeML vocabulary:
/// space becomes U+2581, Viterbi over unicode scalars with the
/// piece scores, byte fallback (ids 8+byte) for scalars no piece
/// covers. Mirrors tools/vimeml_tokenizer_check.py, which is
/// verified against the official sentencepiece encoding.
struct VimeMLTokenizer {
    private var byFirstScalar: [Unicode.Scalar:
        [(piece: [Unicode.Scalar], score: Float, id: Int)]] = [:]
    private var minScore: Float = 0

    init(vocabURL: URL) throws {
        let text = try String(contentsOf: vocabURL, encoding: .utf8)
        var id = 0
        for line in text.split(separator: "\n",
                               omittingEmptySubsequences: true) {
            defer { id += 1 }
            let fields = line.split(separator: "\t",
                                    maxSplits: 2,
                                    omittingEmptySubsequences: false)
            guard fields.count == 3,
                  let bits = UInt32(fields[0], radix: 16),
                  let type = Int(fields[1]) else { continue }
            let score = Float(bitPattern: bits)
            minScore = min(minScore, score)
            // Type 0 = normal piece; byte/unknown/control pieces
            // never enter the lattice.
            guard type == 0 else { continue }
            let piece = Self.unescape(String(fields[2]))
            let scalars = Array(piece.unicodeScalars)
            guard let first = scalars.first else { continue }
            byFirstScalar[first, default: []].append(
                (scalars, score, id))
        }
        guard id == 12288 else { throw CocoaError(.fileReadCorruptFile) }
    }

    private static func unescape(_ s: String) -> String {
        var out = ""
        var iterator = s.makeIterator()
        while let ch = iterator.next() {
            if ch == "\\", let next = iterator.next() {
                switch next {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                default: out.append(next)
                }
            } else {
                out.append(ch)
            }
        }
        return out
    }

    func encode(_ text: String) -> [Int] {
        let scalars = Array(
            text.replacingOccurrences(of: " ", with: "\u{2581}")
                .unicodeScalars)
        let n = scalars.count
        guard n > 0 else { return [] }
        // best[i] = (score, previous index, token id) for
        // the prefix scalars[..<i]; id -1 marks the byte
        // fallback for scalars[prev], whose byte ids are
        // recomputed on the walk back. The old [[Int]]
        // bestIDs allocated an array buffer per position
        // per encode (17 encodes per rerank), and the
        // piece comparison allocated a fresh Array slice
        // for every candidate entry -- small-object churn
        // on the rerank hot path.
        var bestScore = [Float](repeating: -.infinity, count: n + 1)
        var bestPrev = [Int](repeating: -1, count: n + 1)
        var bestID = [Int](repeating: -1, count: n + 1)
        bestScore[0] = 0
        for i in 0..<n where bestScore[i] > -.infinity {
            var matchedSingle = false
            for entry in byFirstScalar[scalars[i]] ?? [] {
                let length = entry.piece.count
                guard i + length <= n else { continue }
                var matches = true
                for offset in 0..<length
                where scalars[i + offset]
                        != entry.piece[offset] {
                    matches = false
                    break
                }
                guard matches else { continue }
                if length == 1 { matchedSingle = true }
                let candidate = bestScore[i] + entry.score
                if candidate > bestScore[i + length] {
                    bestScore[i + length] = candidate
                    bestPrev[i + length] = i
                    bestID[i + length] = entry.id
                }
            }
            if !matchedSingle {
                // Byte fallback with the SentencePiece unknown
                // penalty (min piece score - 10).
                let candidate = bestScore[i] + minScore - 10
                if candidate > bestScore[i + 1] {
                    bestScore[i + 1] = candidate
                    bestPrev[i + 1] = i
                    bestID[i + 1] = -1
                }
            }
        }
        var out: [Int] = []
        var i = n
        while i > 0 {
            let prev = bestPrev[i]
            if bestID[i] >= 0 {
                out.insert(bestID[i], at: 0)
            } else {
                let bytes = String(scalars[prev]).utf8
                    .map { 8 + Int($0) }
                out.insert(contentsOf: bytes, at: 0)
            }
            i = prev
        }
        return out
    }
}
