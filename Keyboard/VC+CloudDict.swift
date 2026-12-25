import Darwin
import UIKit

extension KeyboardViewController {
    // MARK: - Cloud dictionary candidates (云端词库候选;
    // not cloud LLM association, which is the green star)

    private var cloudDictCandidatesEnabled: Bool {
        // The endpoint indexes both keys: mode=shuangpin
        // matches the natural code, mode=quanpin matches
        // concatenated pinyin and the initials (jianpin)
        // key. Only the typed buffer and the mode are sent.
        Settings.cloudCandidates
    }

    /// Debounced cloud lookup for the current buffer. Local
    /// candidates never wait on this: the response merges into
    /// the list when it lands, and any failure is silent.
    /// Only the pinyin code itself is sent.
    func requestCloudDictCandidates() {
        let snapshot = buffer
        let quanpin = isQuanpin
        // Extension tolerance: while a lookup is in
        // flight for a prefix of the current buffer
        // (same mode), let it land as partial
        // candidates instead of cancelling it with
        // every keystroke. The landing path re-asks
        // for the full buffer once it stores the
        // partial words, so exact words for the longer
        // buffer still get their own lookup. Only a
        // divergent/shortened buffer or a mode switch
        // cancels.
        if CandidatePipeline.cloudLookupSurvives(
            inFlight: cloudDictInFlightBuffer,
            inFlightQuanpin: cloudDictInFlightQuanpin,
            snapshot: snapshot, quanpin: quanpin) {
            return
        }
        cloudDictTask?.cancel()
        cloudDictInFlightBuffer = nil
        cloudDictGeneration &+= 1
        let generation = cloudDictGeneration
        // Stored cloud words stay valid while the buffer
        // extends their snapshot: they become partial
        // candidates for the longer buffer instead of
        // vanishing the moment typing continues (the
        // 2026-12-16 device log merged 2 cloud words the
        // user never saw -- continuous typing cleared
        // them before the strip could show them).
        if cloudDictQuanpin != quanpin
            || !(cloudDictBuffer.map {
                snapshot.hasPrefix($0)
            } ?? false) {
            cloudDictBuffer = nil
            cloudDictCandidates = []
        }
        // Single syllables are fully covered locally; the cloud
        // only earns its latency on words and phrases. Network
        // in a keyboard extension needs Full Access.
        guard cloudDictCandidatesEnabled, hasFullAccess,
              Date() >= cloudDictRetryAfter,
              // Shuangpin: two syllables. Quanpin: three
              // letters is already a three-char jianpin word.
              snapshot.count >= (quanpin ? 3 : 4),
              snapshot.count <= 40,
              snapshot.allSatisfy({ $0.isLowercase && $0.isASCII })
        else {
            // Diagnostic: a long-enough buffer that never
            // reaches the request (disabled setting, no
            // full access, retry suppression) must be
            // visible in the log, not silent.
            if snapshot.count >= (quanpin ? 3 : 4) {
                PerfLog.recordCounter("cloudSkip")
                PerfLog.cloudLine =
                    "cloudDict: skip q=\(snapshot) "
                    + "enabled=\(cloudDictCandidatesEnabled) "
                    + "fullAccess=\(hasFullAccess) "
                    + "retryWait="
                    + "\(Date() < cloudDictRetryAfter)"
            }
            return
        }
        if cloudDictBuffer == snapshot {
            mergeCloudDictCandidates()
            return
        }
        cloudDictInFlightBuffer = snapshot
        cloudDictInFlightQuanpin = quanpin
        cloudDictTask = Task { [weak self] in
            // 120ms debounce: a pause is the trigger, not a
            // wait. The user pays traffic for these words;
            // at 400ms continuous typing never paused long
            // enough at a word-length buffer for the cloud
            // to surface at all. Heat still stretches it.
            let debounceMs: UInt64 = [120, 600, 1200][self?.heatTier ?? 0]
            try? await Task.sleep(
                nanoseconds: debounceMs * 1_000_000)
            // A newer buffer cancels this task; the generation
            // and buffer are re-checked on the main actor when
            // the response lands.
            guard !Task.isCancelled, let self else { return }
            // Segment queries for long buffers: the whole
            // sentence code exact-matches nothing in the
            // cloud dictionary (device log: q=hdypiull
            // returned=0), so also query the word-length
            // prefixes -- their exact words merge as
            // partial candidates. At most two extra
            // requests, same endpoint and privacy shape
            // (code prefixes only, never context text;
            // context scoring stays on-device in rerank).
            var queries = [snapshot]
            if quanpin {
                if snapshot.count > 8 {
                    queries.append(
                        String(snapshot.prefix(8)))
                }
            } else {
                for length in [6, 4]
                where snapshot.count > length {
                    queries.append(
                        String(snapshot.prefix(length)))
                }
            }
            func makeRequest(_ query: String) -> URLRequest? {
                var components = URLComponents(
                    string: "https://jtcdm.xyz/shuangpin/cloud")!
                components.queryItems = [
                    URLQueryItem(name: "q", value: query),
                    URLQueryItem(name: "limit", value: "20"),
                    URLQueryItem(name: "mode",
                                 value: quanpin ? "quanpin"
                                                : "shuangpin")
                ]
                guard let url = components.url else {
                    return nil
                }
                var request = URLRequest(url: url)
                request.timeoutInterval = 2.5
                return request
            }
            guard makeRequest(snapshot) != nil
            else { return }
            // 2.5s, not 0.8s: the debounce already gates
            // request rate, and a cold TLS handshake plus
            // a slow radio leg routinely eats 0.8s whole
            // (2026-12-16: yellow cloud never appeared in
            // either mode; server-side lookup is ~1ms, the
            // budget died in transit and every failure
            // also armed the 5s retry suppression).
            // Stale responses are dropped by generation,
            // so a longer budget cannot merge late words
            // into a newer buffer.
            struct CloudWord: Decodable {
                let word: String
                let score: Int
                let consumed: Int
            }
            PerfLog.recordCounter("cloudReq")
            let fetchT0 = CFAbsoluteTimeGetCurrent()
            // (query, word) pairs: a segment word's consumed
            // is its own query length, so it lands as a
            // partial candidate of the full buffer.
            var fetched: [(String, CloudWord)] = []
            // Partial retention: one segment failing or
            // timing out must not discard the segments
            // that already answered (the old all-or-
            // nothing loop threw away fetched words).
            // Only a lookup where every segment failed
            // counts as a failure.
            var segmentFailures = 0
            var lastError: Error?
            for query in queries {
                if Task.isCancelled { break }
                guard let segmentRequest =
                    makeRequest(query) else { continue }
                do {
                    let (data, response) = try await Self
                        .cloudDictSession
                        .data(for: segmentRequest)
                    let status = (response
                        as? HTTPURLResponse)?
                        .statusCode ?? -1
                    guard status == 200 else {
                        throw URLError(.badServerResponse)
                    }
                    let decoded = try JSONDecoder().decode(
                        [CloudWord].self, from: data)
                    fetched += decoded.map { (query, $0) }
                } catch {
                    if Task.isCancelled { break }
                    segmentFailures += 1
                    lastError = error
                }
            }
            if Task.isCancelled {
                // A cancelled task is a divergent buffer,
                // not a failure: it must not arm retry
                // suppression or pollute the failure
                // counters, but it is counted so the log
                // can tell cancellation from failure.
                PerfLog.recordCounter("cloudCancelled")
                return
            }
            if fetched.isEmpty, segmentFailures > 0 {
                PerfLog.recordCounter("cloudFail")
                PerfLog.cloudLine = String(
                    format: "cloudDict: fail q=%@ mode=%@ "
                        + "ms=%.0f err=%@",
                    snapshot, quanpin ? "quanpin" : "shuangpin",
                    (CFAbsoluteTimeGetCurrent() - fetchT0)
                        * 1000,
                    lastError.map {
                        String(describing: $0)
                    } ?? "unknown")
                await MainActor.run {
                    if generation == self.cloudDictGeneration {
                        self.cloudDictInFlightBuffer = nil
                        self.cloudDictRetryAfter =
                            Date().addingTimeInterval(5)
                    }
                }
                return
            }
            PerfLog.recordCounter("cloudOK")
            let fetchMs = (CFAbsoluteTimeGetCurrent()
                - fetchT0) * 1000
            await MainActor.run {
                // The buffer may have grown during the
                // fetch; the words are still valid partial
                // candidates for the extended buffer.
                guard generation == self.cloudDictGeneration,
                      self.viewTreeBuilt, self.isOnScreen,
                      self.buffer.hasPrefix(snapshot),
                      self.isQuanpin == quanpin else {
                    if generation
                        == self.cloudDictGeneration {
                        self.cloudDictInFlightBuffer = nil
                    }
                    return
                }
                self.cloudDictInFlightBuffer = nil
                self.cloudDictBuffer = snapshot
                self.cloudDictQuanpin = quanpin
                // Exact matches only: long-word prefix
                // completions from the server (条码标签 for
                // tc'ma) are dropped, same as the local lane.
                // Dropped completions are counted and the
                // first one named in the log line: a
                // returned>0 kept=0 line must say what
                // was dropped, not just that nothing kept
                // (2026-12-18 log: xnzl returned=9 kept=0
                // with no attribution).
                var seenWords = MergeTable<String, Bool>(
                    policy: .firstWins)
                seenWords.reserveCapacity(fetched.count)
                var droppedCompletions = 0
                var firstDropped = ""
                self.cloudDictCandidates =
                    fetched.compactMap { query, item in
                    if item.consumed > query.count {
                        droppedCompletions += 1
                        if firstDropped.isEmpty {
                            firstDropped =
                                "\(item.word)/\(item.consumed)"
                                + "/\(item.score)"
                        }
                        return nil
                    }
                    guard !item.word.isEmpty,
                          seenWords.offer(item.word, true)
                    else { return nil }
                    return Candidate(
                        text: item.word,
                        consumed: min(max(item.consumed, 1),
                                      query.count),
                        score: item.score,
                        source: .cloudDict,
                        // Floor-band cloud (server
                        // floor 3800): no evidence.
                        // Mid words carry some.
                        lowEvidence: item.score <= 3800)
                }
                if droppedCompletions > 0 {
                    PerfLog.recordCounter(
                        "cloudDropConsumed",
                        by: droppedCompletions)
                }
                PerfLog.cloudLine = String(
                    format: "cloudDict: ok q=%@ mode=%@ "
                        + "ms=%.0f returned=%d kept=%d "
                        + "dropped=%d[%@] words=%@",
                    snapshot,
                    quanpin ? "quanpin" : "shuangpin",
                    fetchMs, fetched.count,
                    self.cloudDictCandidates.count,
                    droppedCompletions, firstDropped,
                    // Scores in the log: kept=20 alone
                    // cannot tell junk floor rows from
                    // strong words (2026-12-25 uiui
                    // kept 20, merged count is separate).
                    self.cloudDictCandidates
                        .prefix(5)
                        .map { "\($0.text)/\($0.score)" }
                        .joined(separator: "/"))
                self.mergeCloudDictCandidates()
                // The buffer grew past this snapshot while
                // the lookup was in flight (extension
                // tolerance kept it alive): the stored
                // words are partial candidates now, and
                // the full buffer still deserves its own
                // exact lookup.
                if self.buffer != snapshot {
                    self.requestCloudDictCandidates()
                }
            }
        }
    }

    /// Merge stored cloud words into a candidate
    /// list: evidence-gated (CandidatePipeline
    /// .cloudWordPassesGate), then head-claim words
    /// (above the floor band) straight into the
    /// visible head -- index 1, or index 0 for a
    /// strong full-coverage word when no local
    /// exact word holds the top slot. At most one
    /// floor-band word merges, only into a true
    /// coverage gap, placed inside the partial tier
    /// by score instead of claiming its head. Never
    /// duplicates a word the list already shows (a
    /// local word keeps its local identity; the
    /// marker means the cloud supplied it). Shared
    /// by the strip list and the expanded grid so
    /// the marker and position agree on every
    /// presentation path. Returns merged count.
    @discardableResult
    func mergeCloudDictCandidates(
        into list: inout [Candidate]
    ) -> Int {
        guard cloudDictQuanpin == isQuanpin,
              let stored = cloudDictBuffer,
              buffer.hasPrefix(stored),
              !cloudDictCandidates.isEmpty
        else { return 0 }
        // Confirmation marking first: a cloud word
        // that duplicates a local candidate flags it
        // for the yellow marker (order/score/source
        // unchanged), so a lookup confirming the
        // local word is visible instead of silent.
        for index in CandidatePipeline
            .cloudConfirmedIndices(
                list: list,
                cloudWords: cloudDictCandidates) {
            list[index].cloudConfirmed = true
        }
        var seen = MergeTable<String, Bool>(
            policy: .firstWins)
        seen.reserveCapacity(
            list.count + cloudDictCandidates.count)
        var exactBest: [Int: Int] = [:]
        var localFullBest: Int? = nil
        for candidate in list {
            seen.offer(candidate.text, true)
            if candidate.source == .exact {
                exactBest[candidate.consumed] = max(
                    exactBest[candidate.consumed]
                        ?? candidate.score,
                    candidate.score)
            }
            if candidate.source != .cloudDict,
               !candidate.source.isCorrection,
               candidate.consumed == buffer.count {
                localFullBest = max(
                    localFullBest ?? candidate.score,
                    candidate.score)
            }
        }
        let gated = cloudDictCandidates
            .filter {
                CandidatePipeline.cloudWordPassesGate(
                    score: $0.score,
                    lowEvidence: $0.lowEvidence,
                    consumed: $0.consumed,
                    bufferCount: buffer.count,
                    localExactBest:
                        exactBest[$0.consumed],
                    localFullBest: localFullBest)
            }
            .sorted { $0.score > $1.score }
        let headBest = gated.first { $0.score > 3800 }
        var insertAt = CandidatePipeline
            .cloudInsertIndex(
                bestConsumed: headBest?.consumed,
                bestScore: headBest?.score ?? 0,
                bufferCount: buffer.count,
                listCount: list.count,
                topIsExactFull: list.first.map {
                    $0.source == .exact
                        && $0.consumed == buffer.count
                } ?? false,
                topScore: list.first?.score ?? 0)
        var merged = 0
        for cloud in gated where cloud.score > 3800 {
            guard merged < 3,
                  seen.offer(cloud.text, true)
            else { continue }
            list.insert(cloud, at: insertAt)
            insertAt += 1
            merged += 1
        }
        // One floor word at most, inside the partial
        // tier by score: before the first partial
        // candidate it outscores, never at index 1
        // or the partial tier's head by construction.
        // (A full-coverage floor word in a coverage
        // gap is still lifted into the full tier by
        // finalize below -- the coverage invariant
        // outranks its floor evidence; it is the only
        // full-coverage word there is.)
        for cloud in gated where cloud.score <= 3800 {
            guard merged < 3,
                  seen.offer(cloud.text, true)
            else { continue }
            let at = list.firstIndex {
                $0.consumed != buffer.count
                    && $0.score < cloud.score
            } ?? list.count
            list.insert(cloud, at: at)
            merged += 1
            break
        }
        if merged > 0 {
            // The merge runs after the engine list was
            // disciplined; a partial cloud row inserted
            // near the head would sit above full rows
            // below it. Re-run the one partition so the
            // invariant holds for the merged list too
            // (stable: deliberate cloud placement among
            // full rows is preserved).
            list = CandidatePipeline.finalize(
                list, bufferCount: buffer.count)
        }
        return merged
    }

    /// Strip-list merge with refresh handling.
    /// Idempotent: safe to call after every local refresh.
    func mergeCloudDictCandidates(refresh: Bool = true) {
        guard candidatesBuffer == buffer else { return }
        let merged = mergeCloudDictCandidates(into: &candidates)
        guard merged > 0 else { return }
        PerfLog.recordCounter("cloudMerged", by: merged)
        // Relief before the stamp, same boundary as
        // rerank: without it the stamp absorbed
        // arena drift the merge never caused.
        ArenaRelief.boundaryIfFragmented()
        PerfLog.recordAllocStep("cloudMerge")
        // refresh:false callers rebuild or schedule themselves
        // (local landing, flush, the timer); scheduling here too
        // left a stray timer that rebuilt the strip after commit.
        if shouldDeferStripRefresh {
            if refresh { scheduleDeferredStripRefresh() }
        } else if refresh {
            refreshTopBar()
        }
    }

}
