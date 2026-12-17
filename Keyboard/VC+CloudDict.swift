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
        cloudDictTask?.cancel()
        cloudDictGeneration &+= 1
        let generation = cloudDictGeneration
        let snapshot = buffer
        let quanpin = isQuanpin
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
            do {
                for query in queries {
                    guard let segmentRequest =
                        makeRequest(query) else { continue }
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
                }
            } catch {
                // A cancelled task is a newer buffer, not a
                // failure: it must not arm retry suppression
                // or pollute the failure counters.
                guard !Task.isCancelled else { return }
                PerfLog.recordCounter("cloudFail")
                PerfLog.cloudLine = String(
                    format: "cloudDict: fail q=%@ mode=%@ "
                        + "ms=%.0f err=%@",
                    snapshot, quanpin ? "quanpin" : "shuangpin",
                    (CFAbsoluteTimeGetCurrent() - fetchT0)
                        * 1000,
                    String(describing: error))
                await MainActor.run {
                    if generation == self.cloudDictGeneration {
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
                      self.isQuanpin == quanpin else { return }
                self.cloudDictBuffer = snapshot
                self.cloudDictQuanpin = quanpin
                // Exact matches only: long-word prefix
                // completions from the server (条码标签 for
                // tc'ma) are dropped, same as the local lane.
                var seenWords = MergeTable<String, Bool>(
                    policy: .firstWins)
                self.cloudDictCandidates =
                    fetched.compactMap { query, item in
                    guard !item.word.isEmpty,
                          item.consumed <= query.count,
                          seenWords.offer(item.word, true)
                    else { return nil }
                    return Candidate(
                        text: item.word,
                        consumed: min(max(item.consumed, 1),
                                      query.count),
                        score: item.score,
                        source: .cloudDict)
                }
                PerfLog.cloudLine = String(
                    format: "cloudDict: ok q=%@ mode=%@ "
                        + "ms=%.0f returned=%d kept=%d words=%@",
                    snapshot,
                    quanpin ? "quanpin" : "shuangpin",
                    fetchMs, fetched.count,
                    self.cloudDictCandidates.count,
                    self.cloudDictCandidates
                        .prefix(5).map(\.text)
                        .joined(separator: "/"))
                self.mergeCloudDictCandidates()
            }
        }
    }

    /// Cloud quality gate, before any position claim.
    /// Cloud scores share the local log-frequency scale,
    /// but 98% of cloud rows sit at the 3800 floor (no
    /// frequency evidence): offline audit of 400 sampled
    /// two-syllable codes found floor words are mostly
    /// junk next to a local exact word, while score>=4500
    /// words carry real frequency. So: a strong cloud
    /// word (score>=4500) always earns the head; a floor
    /// word merges only into a coverage gap (no local
    /// exact candidate for its consumed length) or as a
    /// 3+ character exact word, where an exact cloud hit
    /// is itself evidence. Quality first -- only then
    /// does position get aggressive.
    private static func cloudWordPassesGate(
        _ cloud: Candidate, localExactConsumed: Set<Int>,
        localFullConsumed: Set<Int>
    ) -> Bool {
        if cloud.score >= 4500 { return true }
        // Floor word (no frequency evidence): only a
        // real coverage gap earns it a slot. The gap
        // test must not key on exact source alone --
        // merged-engine lists carry the full reading
        // as beam/phrase too, and a floor word slipped
        // past the exact-only test into the rerank
        // head next to a strong local word
        // (1.0.13 device: floor cloud word at b13
        // beside the exact top choice).
        if !localExactConsumed.contains(cloud.consumed),
           !localFullConsumed.contains(cloud.consumed) {
            return true
        }
        return cloud.text.count >= 3 && cloud.score >= 3800
            && !localFullConsumed.contains(cloud.consumed)
    }

    /// Merge stored cloud words into a candidate list:
    /// quality-gated, then straight into the visible
    /// head (index 1, or index 0 when a full-consumed
    /// strong cloud word outscores the local first
    /// choice on the shared scale). Never duplicates a
    /// word the list already shows (a local word keeps
    /// its local identity; the marker means the cloud
    /// supplied it). Shared by the strip list and the
    /// expanded grid so the marker and position agree
    /// on every presentation path. Returns merged count.
    @discardableResult
    func mergeCloudDictCandidates(
        into list: inout [Candidate]
    ) -> Int {
        guard cloudDictQuanpin == isQuanpin,
              let stored = cloudDictBuffer,
              buffer.hasPrefix(stored),
              !cloudDictCandidates.isEmpty
        else { return 0 }
        var seen = MergeTable<String, Bool>(
            policy: .firstWins)
        var localExactConsumed = Set<Int>()
        var localFullConsumed = Set<Int>()
        for candidate in list {
            seen.offer(candidate.text, true)
            if candidate.source == .exact {
                localExactConsumed.insert(candidate.consumed)
            }
            if candidate.source != .cloudDict,
               candidate.consumed == buffer.count {
                localFullConsumed.insert(candidate.consumed)
            }
        }
        let gated = cloudDictCandidates
            .filter {
                Self.cloudWordPassesGate(
                    $0,
                    localExactConsumed: localExactConsumed,
                    localFullConsumed: localFullConsumed)
            }
            .sorted { $0.score > $1.score }
        var insertAt = min(1, list.count)
        // Coverage discipline: a partial-coverage
        // cloud word merges below the best
        // full-coverage exact / clean local candidate,
        // never above it.
        if gated.first.map({ $0.consumed < buffer.count })
            == true,
           let fullAt = list.firstIndex(where: {
               $0.consumed == buffer.count
                   && !$0.source.isCorrection
           }), fullAt >= insertAt {
            insertAt = fullAt + 1
        }
        if let best = gated.first,
           best.consumed == buffer.count,
           best.score >= 4500,
           let top = list.first,
           top.source == .exact,
           best.score > top.score {
            insertAt = 0
        }
        var merged = 0
        for cloud in gated {
            guard merged < 3,
                  seen.offer(cloud.text, true) else { continue }
            list.insert(cloud, at: insertAt)
            insertAt += 1
            merged += 1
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
