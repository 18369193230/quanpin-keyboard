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
        // The cloud dictionary indexes letter codes
        // (shuangpin code / pinyin / initials); a
        // nine-grid digit buffer has no key there.
        // Yellow-cloud candidates are absent on the
        // nine-grid until the endpoint grows a digit
        // key -- local candidates are unaffected.
        guard !isNineGrid else { return }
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
            // Segment queries run concurrently (at
            // most three): serial awaits stacked each
            // segment's radio latency, so a slow first
            // segment pushed the rest past the pause
            // the words were for. Results are
            // assembled back in query order, so
            // fetched order, first-wins dedup below,
            // failure count and lastError match the
            // serial loop exactly. Cancellation
            // propagates into the child requests; a
            // cancelled segment is neither fetched
            // nor a failure (the isCancelled check
            // below owns that path, as before).
            let requests = queries.enumerated()
                .compactMap { index, query in
                    makeRequest(query).map {
                        (index, query, $0)
                    }
                }
            let results = await withTaskGroup(
                of: (Int, String, [CloudWord]?,
                     Error?).self
            ) { group in
                for (index, query, request) in requests {
                    group.addTask {
                        do {
                            let (data, response) =
                                try await Self
                                .cloudDictSession
                                .data(for: request)
                            let status = (response
                                as? HTTPURLResponse)?
                                .statusCode ?? -1
                            guard status == 200 else {
                                throw URLError(
                                    .badServerResponse)
                            }
                            let decoded = try JSONDecoder()
                                .decode([CloudWord].self,
                                        from: data)
                            return (index, query,
                                    decoded, nil)
                        } catch {
                            return (index, query, nil,
                                    Task.isCancelled
                                        ? nil : error)
                        }
                    }
                }
                var collected: [(Int, String,
                                 [CloudWord]?, Error?)] = []
                for await result in group {
                    collected.append(result)
                }
                return collected.sorted { $0.0 < $1.0 }
            }
            for (_, query, decoded, error) in results {
                if let decoded {
                    fetched += decoded.map { (query, $0) }
                } else if let error {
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
                var seenWords: Set<String> = []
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
                          seenWords.insert(item.word).inserted
                    else { return nil }
                    // Server score is not trusted as
                    // a price (ENGINE-DESIGN §3): it
                    // only flags floor-band rows (no
                    // evidence). The merge prices by
                    // rank + coverage against the
                    // local list; logScore 0 here is
                    // a placeholder, never displayed.
                    return Candidate(
                        text: item.word,
                        consumed: min(max(item.consumed, 1),
                                      query.count),
                        logScore: 0,
                        source: .cloudDict,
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
                        .map { "\($0.text)\($0.lowEvidence ? "/floor" : "")" }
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

    /// Merge stored cloud words through the tightened
    /// gate (ENGINE-DESIGN §3): a cloud word enters
    /// only where the local engine genuinely lacks a
    /// word. What counts as local evidence is defined
    /// once in CandidatePipeline
    /// .cloudBlockedByLocalEvidence (exact, sentence
    /// and learned rows; full and partial
    /// coverage both count against floor-band rows,
    /// which enter only a genuine local word gap).
    /// Where local already has the word, the cloud
    /// only confirms it (yellow marker, above). The
    /// server score is never the price: rank +
    /// coverage price it in nats against the local
    /// list, capped below the best local exact
    /// full-coverage row so a cloud word can never
    /// take the head from a local exact reading (the
    /// 佑灰 class: junk compound over a real local
    /// word). At most 3 merge (visibility budget).
    /// Shared by strip and expand grid, both modes.
    @discardableResult
    func mergeCloudDictCandidates(
        into list: inout [Candidate]
    ) -> Int {
        guard cloudDictQuanpin == isQuanpin,
              let stored = cloudDictBuffer,
              buffer.hasPrefix(stored),
              !cloudDictCandidates.isEmpty
        else { return 0 }
        for index in CandidatePipeline
            .cloudConfirmedIndices(
                list: list,
                cloudWords: cloudDictCandidates) {
            list[index].cloudConfirmed = true
        }
        let local = list.filter {
            $0.source != .cloudDict
        }
        let bestExactFull = local.filter {
            $0.consumed == buffer.count
                && ($0.source == .engineExact
                    || $0.source == .engineSentence)
        }.map(\.logScore).max()
        var seen = Set(list.map(\.text))
        var merged = 0
        var blocked = 0
        // Stored order is server rank; rank is the
        // only server signal the price uses.
        for (rank, cloud) in
            cloudDictCandidates.enumerated() {
            guard merged < 3,
                  cloud.consumed <= buffer.count,
                  seen.insert(cloud.text).inserted
            else { continue }
            if CandidatePipeline
                .cloudBlockedByLocalEvidence(
                    cloud: cloud, local: local,
                    bufferCount: buffer.count) {
                blocked += 1
                continue
            }
            // Price: just under the best local row at
            // this span (or the old cloud floor,
            // 3800 points, when the span is empty),
            // minus a rank step; never at or above
            // the best local exact full reading.
            let spanBest = local.filter {
                $0.consumed == cloud.consumed
            }.map(\.logScore).max()
                ?? 3800 / Candidate.pointsPerNat
            var price = spanBest - 0.5
                - 0.3 * Double(rank)
            if let bestExactFull {
                price = min(price, bestExactFull - 0.5)
            }
            let priced = Candidate(
                text: cloud.text,
                consumed: cloud.consumed,
                logScore: price,
                source: .cloudDict,
                lowEvidence: cloud.lowEvidence)
            let at = list.firstIndex {
                $0.score < priced.score
            } ?? list.count
            list.insert(priced, at: at)
            merged += 1
        }
        // First merge into this list only: repeat
        // merges re-walk the same stored words and
        // must not inflate the gate counter.
        if blocked > 0,
           !list.contains(where: {
               $0.source == .cloudDict
           }) || merged > 0 {
            PerfLog.recordCounter(
                "cloudGateBlocked", by: blocked)
        }
        if merged > 0 {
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
