import Darwin
import UIKit

extension KeyboardViewController {
    // MARK: - Expand-grid pools (see expandButtonPool)

    @objc private func expandSidebarTapped(_ sender: UIButton) {
        expandFilterConsumed = sender.tag
        // "index|syllable" for a nine-grid reading
        // filter; empty for 全部 / plain boundaries.
        let parts = (sender.accessibilityValue ?? "")
            .split(separator: "|", maxSplits: 1)
        if parts.count == 2, let index = Int(parts[0]) {
            expandFilterSyllableIndex = index
            expandFilterSyllable = String(parts[1])
        } else {
            expandFilterSyllableIndex = -1
            expandFilterSyllable = ""
        }
        refreshTopBar()
    }

    /// Prepare the expanded grid's full set off the main
    /// thread (first open / filter switch). Typing while
    /// expanded already prepares it in
    /// scheduleCandidateRefresh; this covers the paths
    /// where no keystroke lands to trigger that. On
    /// landing, rebuild only if the grid is still open
    /// on the same key -- a stale prepare just fills the
    /// cache for backspace/reopen.
    private func prepareExpandFullAsync(
        key: String, filterBuffer: String
    ) {
        guard expandFullInFlightKey != key else { return }
        expandFullInFlightKey = key
        let previousWord = lastCommittedWord
        let quanpin = isQuanpin
        let nineGrid = isNineGrid
        candidateQueue.async { [weak self] in
            guard let self else { return }
            let fullT0 = CFAbsoluteTimeGetCurrent()
            let full = self.engineFullCandidates(
                for: filterBuffer,
                previousWord: previousWord,
                quanpin: quanpin, nineGrid: nineGrid)
            PerfLog.recordStage(
                nineGrid ? "full-ng"
                    : quanpin ? "full-qp" : "full-sp",
                fullT0)
            PerfLog.recordAllocStep("expandFull")
            DispatchQueue.main.async {
                if self.expandFullInFlightKey == key {
                    self.expandFullInFlightKey = ""
                }
                // Torn down while preparing: filling the
                // cache would re-resident exactly what
                // teardown's registry clear just shed, on
                // a controller that may stay off-screen.
                guard self.viewTreeBuilt else { return }
                self.expandFullCacheKey = key
                self.expandFullCache = full
                // Rebuild only when the grid still wants
                // exactly this set; the key embeds filter
                // buffer, previous word and dictionary
                // generation, so a match means current.
                let currentFilter = self.expandFilterConsumed == 0
                    ? self.buffer
                    : String(self.buffer.prefix(
                        self.expandFilterConsumed))
                let currentKey = currentFilter + "\u{1}"
                    + self.lastCommittedWord + "\u{1}"
                    + "\(self.engineGeneration)"
                if self.candidateExpanded, currentKey == key {
                    self.refreshTopBar()
                }
            }
        }
    }

    private func nextExpandSidebarButton() -> UIButton {
        if expandSidebarCursor < expandSidebarPool.count {
            let button = expandSidebarPool[expandSidebarCursor]
            expandSidebarCursor += 1
            return button
        }
        let button = UIButton(type: .system)
        button.titleLabel?.font = .systemFont(ofSize: 16)
        button.setTitleColor(.label, for: .normal)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        // Target-action with the consumed count in tag:
        // a fresh UIAction per rebuild would stack on a
        // pooled button (no remove-all API).
        button.addTarget(self,
                         action: #selector(expandSidebarTapped(_:)),
                         for: .touchUpInside)
        expandSidebarPool.append(button)
        expandSidebarCursor += 1
        return button
    }

    private func nextExpandSeparator() -> UIView {
        if expandSeparatorCursor < expandSeparatorPool.count {
            let separator =
                expandSeparatorPool[expandSeparatorCursor]
            expandSeparatorCursor += 1
            return separator
        }
        let separator = UIView()
        separator.backgroundColor = UIColor.separator
        expandSeparatorPool.append(separator)
        expandSeparatorCursor += 1
        return separator
    }

    /// Idle prewarm of the expand pools after appear:
    /// first open paid cold allocation of the first
    /// 30-cell chunk inside strip timing
    /// (expand-cells-cold 12.52 = the cells spike,
    /// 1.0.61 log; prep p95 22.20 same first open).
    /// Allocate one chunk's worth in small idle
    /// slices off the key path, reusing the same
    /// makers the grid uses; teardown clears the
    /// pools, so each appear re-arms. Stops when
    /// torn down or the grid opens (the grid then
    /// allocates whatever is still missing itself).
    func prewarmExpandPool() {
        guard expandButtonPool.count < 30 else { return }
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.3
        ) { [weak self] in
            guard let self, self.viewTreeBuilt,
                  self.isOnScreen,
                  !self.candidateExpanded
            else { return }
            // Yield to typing: slices averaged 4.14ms
            // (max 8.74, n=88) on the main thread
            // right after appear, exactly when the
            // first keys land. Re-arm and retry after
            // a 0.4s pause; the pool still fills in
            // any natural gap.
            if Date().timeIntervalSince(self.lastKeyAt)
                < 0.4 {
                self.prewarmExpandPool()
                return
            }
            let t0 = CFAbsoluteTimeGetCurrent()
            var made = 0
            // Time-budgeted slice (~2ms), not a fixed
            // count: 10 buttons measured avg 4.14ms,
            // max 8.74ms of main-thread time.
            while self.expandButtonPool.count < 30,
                  made < 10,
                  CFAbsoluteTimeGetCurrent() - t0 < 0.002 {
                let button = self.makeCandidateButton()
                button.isHidden = true
                self.expandStack.addSubview(button)
                self.expandButtonPool.append(button)
                made += 1
            }
            while self.expandSeparatorPool.count < 8 {
                let separator = UIView()
                separator.backgroundColor = UIColor.separator
                separator.isHidden = true
                self.expandStack.addSubview(separator)
                self.expandSeparatorPool.append(separator)
            }
            PerfLog.recordCounter("expandPrewarm", by: made)
            PerfLog.recordStage("expand-prewarm", t0)
            if self.expandButtonPool.count < 30 {
                self.prewarmExpandPool()
            }
        }
    }

    private func nextExpandButton() -> CandidateButton {
        if expandButtonCursor < expandButtonPool.count {
            let button = expandButtonPool[expandButtonCursor]
            expandButtonCursor += 1
            return button
        }
        let button = makeCandidateButton()
        expandButtonPool.append(button)
        expandButtonCursor += 1
        return button
    }

    /// Expanded candidate grid (下拉选词): all
    /// candidates laid out in rows over the keyboard
    /// area instead of one long horizontal strip.
    /// Manual frames like the strip: pooled cells and
    /// separators live in expandStack permanently and
    /// are hidden in place on rebuild/close. The old
    /// UIStackView arrange/detach churn cost
    /// expand-detach avg 2.54/p95 5.65ms plus half of
    /// expand-cells (1.0.59 log); hiding is a flag
    /// write per pooled view. Tap closures drop with
    /// the hide so a hidden cell retains no candidate.
    /// Stage name kept for log comparability.
    private func detachExpandGrid() {
        let t0 = CFAbsoluteTimeGetCurrent()
        for button in expandButtonPool where !button.isHidden {
            button.isHidden = true
            button.onTap = nil
            button.resetWord = nil
        }
        for separator in expandSeparatorPool
        where !separator.isHidden {
            separator.isHidden = true
        }
        PerfLog.recordStage("expand-detach", t0)
    }

    func refreshExpandOverlay() {
        let show = candidateExpanded && !buffer.isEmpty && !candidates.isEmpty
        // Guard every assignment: this runs on each keystroke, and
        // re-setting hidden/alpha/image invalidates layout needlessly.
        if expandOverlay.isHidden == show { expandOverlay.isHidden = !show }
        // Expanded grid replaces the candidate strip; otherwise its
        // first row duplicates the strip above it.
        let stripAlpha: CGFloat = show ? 0 : 1
        if candidateScroll.alpha != stripAlpha {
            candidateScroll.alpha = stripAlpha
        }
        if candidateScroll.isUserInteractionEnabled == show {
            candidateScroll.isUserInteractionEnabled = !show
        }
        let expandHidden = buffer.isEmpty || candidates.count <= 6
        if expandButton.isHidden != expandHidden {
            expandButton.isHidden = expandHidden
        }
        // Touch overlay mirrors chevron visibility: candidates <= 6
        // (or no composition) means hidden, so it intercepts
        // nothing; when shown it is brought to the very front of
        // the top bar, above strip/toolbar/punctuation bar.
        if expandTouchOverlay.isHidden != expandHidden {
            expandTouchOverlay.isHidden = expandHidden
        }
        if !expandHidden, view.subviews.last !== expandTouchOverlay {
            view.bringSubviewToFront(expandTouchOverlay)
        }
        let clearHidden = !(buffer.isEmpty && calcCandidates.isEmpty
                            && (!assocSuggestions.isEmpty
                                || pendingPaste != nil))
        if clearAssocButton.isHidden != clearHidden {
            clearAssocButton.isHidden = clearHidden
        }
        if clearTouchOverlay.isHidden != clearHidden {
            clearTouchOverlay.isHidden = clearHidden
        }
        if !clearHidden, view.subviews.last !== clearTouchOverlay {
            view.bringSubviewToFront(clearTouchOverlay)
        }
        // Strip fills all width left of the visible right button
        // (expand 56pt, or clear 48pt, or the edge when neither).
        // Deactivate the old trailing constraint BEFORE activating
        // the new one: activating first creates a transient
        // unsatisfiable set and Auto Layout may break the expand
        // button's 56pt width instead (zone shrank to the chevron,
        // "first time big, then small"). All required priority --
        // 999 trailing constraints (1.0.35) left the scroll width
        // ambiguous and typing froze.
        let wantExpand = !expandHidden
        let wantClear = expandHidden && !clearHidden
        let wantEdge = !wantExpand && !wantClear
        if stripTrailingToExpand?.isActive == true, !wantExpand {
            stripTrailingToExpand?.isActive = false
        }
        if stripTrailingToClear?.isActive == true, !wantClear {
            stripTrailingToClear?.isActive = false
        }
        if stripTrailingToEdge?.isActive == true, !wantEdge {
            stripTrailingToEdge?.isActive = false
        }
        if wantExpand, stripTrailingToExpand?.isActive != true {
            stripTrailingToExpand?.isActive = true
        }
        if wantClear, stripTrailingToClear?.isActive != true {
            stripTrailingToClear?.isActive = true
        }
        if wantEdge, stripTrailingToEdge?.isActive != true {
            stripTrailingToEdge?.isActive = true
        }
        if chevronDownImage == nil {
            let config = UIImage.SymbolConfiguration(
                pointSize: 15, weight: .semibold)
            chevronDownImage = UIImage(systemName: "chevron.down",
                                       withConfiguration: config)
            chevronUpImage = UIImage(systemName: "chevron.up",
                                     withConfiguration: config)
        }
        let chevron = candidateExpanded
            ? chevronUpImage : chevronDownImage
        if expandButton.currentImage !== chevron {
            expandButton.setImage(chevron, for: .normal)
        }
        // Full-page panels (emoji/clipboard) also hide the top bar;
        // refreshTopBar must not resurrect it over them.
        let topHidden = show || panel == .emoji || panel == .clipboard
        if topBar.isHidden != topHidden { topBar.isHidden = topHidden }
        // Leaves also pause under heavy panels
        // (settings/clipboard/emoji/symbols): nothing
        // animates or recomposites glass unseen there.
        leavesView.setPaused(
            show || !(panel == .letters
                      || panel == .numbers))
        // 3D snowfall pauses with it (change-
        // guarded inside; this runs per
        // keystroke).
        setOverlayPaused(
            show || panel != .letters)
        // Expanded grid must be frontmost on EVERY refresh, not
        // only when the signature changes: the expand marker was
        // brought to front above, and leaving it over the collapse
        // button made layering depend on refresh history.
        if show { view.bringSubviewToFront(expandOverlay) }
        guard show else {
            // Closing used to only hide the overlay: the
            // full grid (yi: 155 buttons) stayed arranged
            // in the hidden stack, so the pool quota trim
            // removed buttons from the pool array while
            // the superview kept them resident. Empty the
            // tree on the show->hide transition (signature
            // non-empty marks it), then trim pools to
            // quota; reopening rebuilds from the pools.
            expandPendingBuild = nil
            expandPendingSignature = ""
            if !expandSignature.isEmpty {
                detachExpandGrid()
                expandSidebar.subviews.reversed().forEach {
                    $0.removeFromSuperview()
                }
                trimExpandPoolsToQuota()
                ArenaRelief.boundary()
                PerfLog.recordAllocStep("expandClose")
            }
            expandSignature = ""
            return
        }
        // Rebuilding the whole grid on every keystroke was a major
        // source of lag; only rebuild when something actually changed.
        // expandFullCacheKey in the signature: when the
        // async full set lands for the same buffer, the
        // grid must rebuild from the interim head set to
        // the full set even though buffer/candidates did
        // not change.
        // Head text sequence in the signature: count +
        // first text alone missed a rerank swapping
        // ranks 2-16, leaving the open grid in engine
        // order while the strip showed rerank order.
        // 16 = the rerank head; cloud/LLM inserts land
        // inside it too.
        let headSignature = candidates.prefix(16)
            .map(\.text).joined(separator: "\u{2}")
        // Grid width in the signature: manual frames
        // do not reflow on rotation/resize by
        // themselves (the stack did); a width change
        // must rebuild the packing.
        let signature = "\(buffer)|\(expandSingleOnly)|\(expandFilterConsumed)|\(expandFilterSyllableIndex):\(expandFilterSyllable)|\(candidates.count)|\(headSignature)|\(expandFullCacheKey)|\(Int(view.bounds.width))"
        guard signature != expandSignature else { return }
        // Scroll policy for the rebuild below: a fresh expansion
        // (signature was cleared while hidden), a syllable-filter
        // change or a 词频/单字 tab switch shows a different list,
        // so it starts at the top. A buffer edit while expanded
        // (typing/deleting with the grid open) keeps the position
        // the user scrolled to, clamped to the new content --
        // resetting on every keystroke threw them back to row one.
        let resetExpandScroll = expandSignature.isEmpty
            || expandFilterConsumed != expandLastFilterConsumed
            || expandFilterSyllable != expandLastFilterSyllable
            || expandSingleOnly != expandLastSingleOnly
            || expandResetPending
        expandResetPending = false
        let previousExpandOffsetY = expandScroll.contentOffset.y
        expandSignature = signature
        expandLastFilterConsumed = expandFilterConsumed
        expandLastFilterSyllable = expandFilterSyllable
        expandLastSingleOnly = expandSingleOnly
        view.bringSubviewToFront(expandOverlay)
        // Sub-stage accounting (teardown/prep/cells):
        let expandTeardownT0 =
            CFAbsoluteTimeGetCurrent()
        // Header like WeChat: code on the left (ni'hk), 词频/单字 tabs.
        // One segmentation per rebuild, shared by
        // header, sidebar and single-char tab.
        let quanpinBoundaries = isQuanpin
            ? LibimeBridge.shared.segmentBoundaries(
                for: buffer, nineGrid: isNineGrid)
            : []
        var pairs: [String] = []
        if isQuanpin {
            // Same segmentation as the composing preview
            // (ni'hao, r'sh for jianpin initial units).
            pairs = quanpinBoundaries.isEmpty
                ? [LibimeBridge.shared.preview(
                        for: buffer, quanpin: true,
                        nineGrid: isNineGrid)
                    .replacingOccurrences(
                        of: " ", with: "'")]
                : quanpinBoundaries.map(\.title)
        } else {
            var rest = buffer
            while rest.count >= 2 {
                pairs.append(String(rest.prefix(2)))
                rest = String(rest.dropFirst(2))
            }
            if !rest.isEmpty { pairs.append(rest) }
        }
        expandCodeLabel.text = pairs.joined(separator: "'")
        // Empty old rows before reuse so pooled buttons
        // are never still arranged in a previous row when
        // handed out again; rows/separators/buttons all
        // stay in their pools.
        detachExpandGrid()
        PerfLog.recordCounter(
            "expandTeardownCells", by: expandButtonCursor)
        expandButtonCursor = 0
        expandSeparatorCursor = 0
        expandSidebarCursor = 0
        PerfLog.recordStage(
            "expand-teardown", expandTeardownT0)
        let expandPrepT0 = CFAbsoluteTimeGetCurrent()
        // Left sidebar: 全部 + one entry per syllable; tapping a syllable
        // filters to candidates covering up to that syllable.
        expandSidebar.subviews.reversed()
            .forEach { $0.removeFromSuperview() }
        // Jianpin buffers do not segment into syllables,
        // so segmentBoundaries is empty. Sidebar entries
        // are cumulative typed prefixes (r/rs/rsh,
        // y/yh/yhl): each title is exactly the filter
        // scope it selects, and every initial-unit parse
        // boundary (r|sh and r|s|h) has an entry. Bare
        // per-letter titles (r/s/h) mislabelled the
        // consumed-2/3 filters.
        let boundaries: [(title: String, consumed: Int)]
        if isQuanpin {
            boundaries = quanpinBoundaries.isEmpty
                ? buffer.enumerated().map {
                    (title: String(buffer.prefix(
                        $0.offset + 1)),
                     consumed: $0.offset + 1)
                }
                : quanpinBoundaries
        } else {
            boundaries = []
        }
        // Sidebar entries: 全部, then per boundary.
        // Nine-grid boundaries expand to every
        // reading of that digit segment (9264 shows
        // wang/yang/zang, not just the top wang),
        // each filtering by syllable identity --
        // same consumed length, different reading.
        var sidebarEntries: [(title: String, consumed: Int,
                              syllable: String, index: Int)]
            = [("全部", 0, "", -1)]
        if isQuanpin && isNineGrid && !boundaries.isEmpty {
            let alternatives = LibimeBridge.nineAlternatives(
                boundaries: boundaries, buffer: buffer,
                intendedCodes: (candidates + expandFullCache)
                    .map(\.intendedCode))
            for (index, boundary) in boundaries.enumerated() {
                for syllable in alternatives[index] {
                    sidebarEntries.append(
                        (syllable, boundary.consumed,
                         syllable, index))
                }
            }
        } else if isQuanpin {
            for (index, boundary) in boundaries.enumerated() {
                sidebarEntries.append(
                    (boundary.title, boundary.consumed, "", index))
            }
        } else {
            for (index, pair) in pairs.enumerated() {
                sidebarEntries.append(
                    (PinyinDisplay.fullPinyin(for: pair),
                     (index + 1) * 2, "", index))
            }
        }
        let sidebarItemHeight: CGFloat = 42
        for (itemIndex, entry) in sidebarEntries.enumerated() {
            let title = entry.title
            let consumed = entry.consumed
            let button = nextExpandSidebarButton()
            button.setTitle(title, for: .normal)
            button.tag = consumed
            button.accessibilityValue = entry.syllable.isEmpty
                ? "" : "\(entry.index)|\(entry.syllable)"
            let selected = expandFilterConsumed == consumed
                && expandFilterSyllable == entry.syllable
                && (entry.syllable.isEmpty
                    || expandFilterSyllableIndex == entry.index)
            button.backgroundColor = selected
                ? UIColor.systemGray4
                : UIColor(white: 0, alpha: 0.01)
            button.frame = CGRect(
                x: 0, y: CGFloat(itemIndex) * sidebarItemHeight,
                width: 64, height: sidebarItemHeight)
            expandSidebar.addSubview(button)
        }
        expandSidebar.contentSize = CGSize(
            width: 64,
            height: CGFloat(sidebarEntries.count) * sidebarItemHeight)
        // Keep the scroll position across rebuilds (e.g. after
        // tapping a syllable filter), clamped to the new content.
        let maxSidebarOffset = max(
            0, expandSidebar.contentSize.height
                - expandSidebar.bounds.height)
        if expandSidebar.contentOffset.y > maxSidebarOffset {
            expandSidebar.contentOffset.y = maxSidebarOffset
        }
        // A syllable filter queries that prefix directly, so it always
        // has words even when the full buffer is odd-length.
        // The panel is the only tail consumer, so it asks
        // for the full set here (engine-cached; typing with
        // the panel open reuses it on backspace). The strip
        // list in `candidates` is the head set and must not
        // be scrolled as if it were the whole lane -- that
        // is how yi lost 乙. Filtered prefixes likewise.
        let filterBuffer = expandFilterConsumed == 0
            ? buffer
            : String(buffer.prefix(expandFilterConsumed))
        let fullKey = filterBuffer + "\u{1}" + lastCommittedWord
            + "\u{1}\(engineGeneration)"
        var baseCandidates: [Candidate]
        if expandFullCacheKey == fullKey {
            baseCandidates = expandFullCache
        } else {
            // First open / filter switch used to compute
            // the full set synchronously here, on the main
            // thread, inside strip timing: a single 27ms
            // strip-expand spike on device (1.1.27 log)
            // while every prepared rebuild was ~1ms. Show
            // what is already known now -- the head set
            // for the unfiltered grid (its first 20 rows
            // are the full set's first 20), the previous
            // full set filtered to the prefix for a filter
            // switch -- and prepare the real full set on
            // candidateQueue; it lands in the cache and
            // rebuilds the grid if the key is still
            // current. The panel never blocks on compute
            // or on the engine lock.
            baseCandidates = expandFilterConsumed == 0
                ? candidates
                : expandFullCache.filter {
                    $0.consumed <= expandFilterConsumed
                }
            prepareExpandFullAsync(
                key: fullKey, filterBuffer: filterBuffer)
        }
        // Nine-grid reading filter: keep only
        // candidates whose syllable at the filtered
        // boundary is the picked reading.
        if !expandFilterSyllable.isEmpty,
           expandFilterSyllableIndex >= 0 {
            baseCandidates = baseCandidates.filter { candidate in
                let syllables = candidate.intendedCode
                    .split(separator: " ").map(String.init)
                return syllables.count > expandFilterSyllableIndex
                    && syllables[expandFilterSyllableIndex]
                        == expandFilterSyllable
            }
        }
        // Same cloud merge as the strip (unfiltered grid
        // only): the full set is engine-only, so without
        // this the yellow-cloud words vanished from the
        // grid the moment the async full set landed.
        if expandFilterConsumed == 0 {
            mergeCloudDictCandidates(into: &baseCandidates)
            // The strip order carries rerank + learning
            // (2026-12-17 device: rerank put the learned
            // 狗熊拜棒子 first on the strip while this
            // grid showed raw engine order with it
            // buried). The full set is engine-only, so
            // re-head it with the strip's current order;
            // the rest keeps engine order. Unconditional:
            // the old count> gate skipped the common
            // <=80-candidate case (full set no larger
            // than the strip list), so the grid showed
            // engine order while the strip showed rerank
            // order. Strip texts absent from the base
            // (LLM sentence) are skipped by the queue
            // lookup; base texts the strip never named
            // keep engine order after the head -- except
            // cloud words this grid merge placed but
            // the strip list does not carry (the gate
            // runs against different lists, and the
            // strip merge is buffer-guarded while this
            // one is not): re-heading sank those behind
            // the whole strip-named head, undoing the
            // merge's gated head position. They are
            // held out of the re-head and re-inserted
            // at their post-merge (gated + coverage-
            // finalized) index, so they sit near that
            // position in the grid instead of at the
            // tail of the head.
            do {
                var stripTexts = Set<String>()
                stripTexts.reserveCapacity(candidates.count)
                for candidate in candidates {
                    stripTexts.insert(candidate.text)
                }
                var gatedClouds: [(Int, Candidate)] = []
                for (offset, candidate)
                    in baseCandidates.enumerated()
                where candidate.source == .cloudDict
                    && !stripTexts.contains(candidate.text) {
                    gatedClouds.append((offset, candidate))
                }
                var gatedOffsets = Set<Int>()
                gatedOffsets.reserveCapacity(
                    gatedClouds.count)
                for gated in gatedClouds {
                    gatedOffsets.insert(gated.0)
                }
                // Only strip-named texts need queues
                // (the head, <= strip count); building
                // byText for the whole ~800-row full
                // set every rebuild was pure churn.
                // The rest keeps engine order via
                // usedOffsets below.
                var byText: [String: [(Int, Candidate)]] =
                    [:]
                byText.reserveCapacity(candidates.count)
                for (offset, candidate)
                    in baseCandidates.enumerated()
                where !gatedOffsets.contains(offset)
                    && stripTexts.contains(candidate.text) {
                    byText[candidate.text, default: []]
                        .append((offset, candidate))
                }
                var usedOffsets = gatedOffsets
                var reheaded: [Candidate] = []
                reheaded.reserveCapacity(
                    baseCandidates.count)
                for candidate in candidates {
                    if var queue = byText[candidate.text],
                       !queue.isEmpty {
                        let head = queue.removeFirst()
                        byText[candidate.text] = queue
                        usedOffsets.insert(head.0)
                        reheaded.append(head.1)
                    }
                }
                for (offset, candidate)
                    in baseCandidates.enumerated()
                where !usedOffsets.contains(offset) {
                    reheaded.append(candidate)
                }
                // Increasing gated offsets: each insert
                // shifts later positions by one, which
                // is exactly the next cloud word's own
                // offset accounting (merged cloud words
                // sit consecutively at the gate).
                for (offset, cloud) in gatedClouds {
                    reheaded.insert(
                        cloud,
                        at: min(offset, reheaded.count))
                }
                baseCandidates = reheaded
            }
        }
        // One candidate order, two generation depths: the
        // head set's first 20 rows are the full set's first
        // 20, the strip renders those, this panel scrolls
        // the full set. No second query patches the
        // list here any more -- the old prefixPartialCandidates
        // append (and singleCharacters for the 单字 tab) were
        // separate sources with separate caps, and the patch
        // skipped single-syllable buffers, so yi lost 105 of
        // its 135 characters in this panel. The 单字 tab is a
        // filter over the same set: first-unit singles of
        // the filtered buffer. Shuangpin unit = one code
        // pair (consumed 2, or 1 for a one-letter buffer);
        // quanpin unit = first syllable, whose length
        // varies (a=1, yi=2, zhang=5) -- the old hardcoded
        // 2 selected the wrong set for most quanpin
        // buffers, and buffer.count ignored the sidebar
        // filter.
        let singleConsumed = isQuanpin
            ? (quanpinBoundaries.first?.consumed ?? 1)
            : (filterBuffer.count == 1 ? 1 : 2)
        // Single-char tab materialises (offset,
        // candidate) pairs; the full grid reads
        // baseCandidates in place (offset == index)
        // instead of copying ~800 tuples per rebuild.
        let shown: [(Int, Candidate)] = expandSingleOnly
            ? baseCandidates
                .filter {
                    $0.text.count == 1
                        && $0.consumed == singleConsumed
                }
                .enumerated().map { ($0.offset, $0.element) }
            : []
        let shownCount = expandSingleOnly
            ? shown.count : baseCandidates.count
        // WeChat-style variable cell widths at a fixed 20pt font:
        // long candidates take a wider cell instead of shrinking.
        // Cell width is the measured text width plus moderate
        // padding (not rounded up to column multiples, which made
        // a six-character candidate take over half the row and
        // wrap alone). Cells are packed greedily and wrap to the
        // next row only when they genuinely do not fit.
        let gridWidth = max(view.bounds.width - 64, 200)
        var usedWidth: CGFloat = 0
        var rowY: CGFloat = 0
        var rowCount = 0
        var rowHasCells = false
        // Manual-frame content sizing, strip-style:
        // explicit frame + contentSize, never Auto
        // Layout. 6pt top/bottom padding as before.
        func syncExpandContentSize() {
            let rows = rowCount + (rowHasCells ? 1 : 0)
            let height = CGFloat(rows) * 50.5
            let frame = CGRect(
                x: 0, y: 6, width: gridWidth,
                height: height)
            if self.expandStack.frame != frame {
                self.expandStack.frame = frame
            }
            let size = CGSize(
                width: gridWidth, height: height + 12)
            if self.expandScroll.contentSize != size {
                self.expandScroll.contentSize = size
            }
        }
        func flushRow() {
            guard rowHasCells else { return }
            rowCount += 1
            let separator = self.nextExpandSeparator()
            separator.frame = CGRect(
                x: 0, y: rowY + 50, width: gridWidth,
                height: 0.5)
            if separator.superview == nil {
                self.expandStack.addSubview(separator)
            }
            separator.isHidden = false
            rowY += 50.5
            usedWidth = 0
            rowHasCells = false
            syncExpandContentSize()
        }
        // Build the grid in chunks of 30 cells (60 made
        // the synchronous first chunk the strip max,
        // 27.70ms in the 1.0.5 log, strip max ==
        // strip-expand max; ~25 cells are visible, the
        // rest of the budget lands over the next
        // runloops): a full
        // rebuild (yi: 135+ cells, style + constraints +
        // stack arrange each) in one main-thread pass was
        // the strip-expand 22.8ms single spike on device
        // (1.1.29 log) while prepared rebuilds of small
        // grids sat at ~1ms. Materialisation is also
        // lazy: only the first budget of cells is built
        // up front (enough for the visible rows plus
        // the restored scroll offset); the rest are
        // built when the user scrolls toward them
        // (expandPendingBuild, driven from the pan
        // handler). Building every cell of a 300-400
        // candidate full set on open -- buttons, layers
        // and gesture recognisers the user may never
        // scroll to -- was the candBtn 312 / iosurface
        // cohort in the 2026-12-15 log: pool quota only
        // trimmed after close, so open-state allocation
        // scaled with candidate count, not viewport.
        // Allocation now scales with viewed content;
        // the pool remains the reuse mechanism and the
        // quota trim on close/hide/sweep is unchanged.
        expandPendingBuild = nil
        expandPendingSignature = ""
        if resetExpandScroll {
            expandScroll.setContentOffset(.zero,
                                          animated: false)
        }
        // Budget aligned with the expand pool quota
        // (trimExpandPoolsToQuota keeps 96 buttons):
        // 90 is the largest 30-cell chunk multiple
        // within it, so first materialisation alone
        // cannot grow the pool past what close/hide
        // keeps warm. The old 120 budget pooled 24
        // buttons every close then trimmed away.
        PerfLog.recordStage("expand-prep", expandPrepT0)
        let expandCellsT0 = CFAbsoluteTimeGetCurrent()
        let expandPoolBefore = expandButtonPool.count
        PerfLog.recordCounter(
            "expandPoolBefore", by: expandPoolBefore)
        if expandPoolBefore == 0 {
            PerfLog.recordCounter("expandColdPool")
        }
        // First chunk = visible rows; rest is
        // scroll/idle driven.
        var cellBudget = resetExpandScroll
            ? 30
            : max(30,
                  Int(previousExpandOffsetY / 50.5) * 6 + 30)
        var shownIndex = 0
        var buildExpandChunk: (() -> Void)!
        buildExpandChunk = { [weak self] in
        guard let self else { return }
        let chunkStart = shownIndex
        let chunkEnd = min(shownCount, shownIndex + 30)
        defer {
            PerfLog.recordCounter(
                "expandCellsBuilt",
                by: shownIndex - chunkStart)
        }
        // Pack the chunk with the pure layout first
        // (widths via the strip width derivation/cache),
        // then configure pooled buttons at their frames.
        var chunkItems: [(offset: Int, candidate: Candidate,
                          textWidth: CGFloat,
                          cellWidth: CGFloat)] = []
        chunkItems.reserveCapacity(chunkEnd - chunkStart)
        while shownIndex < chunkEnd {
            let (offset, candidate) = expandSingleOnly
                ? shown[shownIndex]
                : (shownIndex, baseCandidates[shownIndex])
            shownIndex += 1
            let semibold = offset == 0 && !expandSingleOnly
            let textWidth = cachedTitleWidth(
                candidate.text, semibold: semibold) - 24
            // 14pt padding each side; a small minimum keeps
            // single-character cells comfortably tappable.
            let cellWidth = min(
                gridWidth, max(52, ceil(textWidth) + 28
                    + (candidate.showsCloudMarker
                        ? 14 : 0)))
            chunkItems.append(
                (offset, candidate, textWidth, cellWidth))
        }
        let layout = CandidatePipeline
            .expandGridPlacements(
                cellWidths: chunkItems.map {
                    Double($0.cellWidth)
                },
                gridWidth: Double(gridWidth),
                startX: Double(usedWidth),
                startY: Double(rowY))
        for (item, placement) in zip(
            chunkItems, layout.placements) {
            let (offset, candidate, textWidth, cellWidth) =
                item
            let semibold = offset == 0 && !expandSingleOnly
            let font = semibold ? Self.stripFontSemibold
                : Self.stripFont
            if CGFloat(placement.y) != rowY {
                flushRow()
            }
            // Pooled button, reconfigured in full: every
            // property a previous grid cell mutated
            // (title, font, color, insets, shrink, reset
            // word, long-press flag, handler below) is
            // reset here so reuse cannot leak stale state.
            // Touch contract (14pt / 0.49s / suppressTap /
            // 1% fill) is untouched.
            let button = nextExpandButton()
            styleStripButton(button, title: candidate.text,
                             green: false, semibold: semibold,
                             keepAttributed:
                                candidate.showsCloudMarker)
            if button.resetWord != candidate.text {
                button.resetWord = candidate.text
            }
            if button.didLongPressReset {
                button.didLongPressReset = false
            }
            // Whole cell must be a real touch surface, not just
            // the glyphs: invisible 1% fill over the full cell,
            // no visible border. Guarded writes only
            let cellFill = UIColor(white: 0, alpha: 0.01)
            if button.backgroundColor != cellFill {
                button.backgroundColor = cellFill
            }
            let cellInsets = UIEdgeInsets(
                top: 11, left: 2, bottom: 11, right: 2)
            if button.contentEdgeInsets != cellInsets {
                button.contentEdgeInsets = cellInsets
            }
            // No font shrinking: the cell is wide enough. Only a
            // candidate wider than the whole row may shrink to fit.
            let shrink = textWidth > gridWidth - 28
            if button.titleLabel?.adjustsFontSizeToFitWidth
                != shrink {
                button.titleLabel?.adjustsFontSizeToFitWidth =
                    shrink
            }
            if offset == 0, !expandSingleOnly,
               button.titleColor(for: .normal)
                   != primaryTextColor {
                button.setTitleColor(primaryTextColor, for: .normal)
            }
            if candidate.showsCloudMarker {
                let attributed = cloudDictAttributedTitle(
                    candidate.text, font: font,
                    color: offset == 0 && !expandSingleOnly
                        ? primaryTextColor : candidateTextColor)
                if button.currentAttributedTitle !== attributed {
                    button.setAttributedTitle(attributed,
                                              for: .normal)
                }
            }
            // Same touch contract as the strip: tap a cell,
            // select exactly that cell's candidate. No
            // post-scroll guard swallowing the first tap.
            // Weak button: a strong capture here formed a retain
            // cycle (button -> onTap -> button), so every grid
            // rebuild leaked the whole page of buttons and their
            // gesture recognizers. The tap fires from the button's
            // own touchesEnded, so it is alive when this runs.
            button.onTap = { [weak self, weak button] in
                guard let self, let button, !button.didLongPressReset
                else { return }
                self.feedback()
                // Filtered/single-char grids are computed
                // synchronously for a buffer prefix; only the
                // unfiltered grid shares the async strip list.
                if self.expandFilterConsumed == 0,
                   !self.expandSingleOnly {
                    self.selectCandidateTapped(candidate, index: offset)
                } else {
                    self.selectCandidate(candidate)
                }
            }
            let frame = CGRect(
                x: CGFloat(placement.x),
                y: CGFloat(placement.y),
                width: cellWidth, height: 50)
            if button.frame != frame {
                button.frame = frame
            }
            if button.superview == nil {
                self.expandStack.addSubview(button)
            }
            button.isHidden = false
            rowHasCells = true
        }
        usedWidth = CGFloat(layout.endX)
        rowY = CGFloat(layout.endY)
        syncExpandContentSize()
        if shownIndex < shownCount {
            if shownIndex < cellBudget {
                // Idle drive: next chunk on a later
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.016
                ) { [weak self] in
                    guard let self, self.viewTreeBuilt,
                          self.candidateExpanded,
                          self.expandSignature == signature
                    else { return }
                    buildExpandChunk()
                }
            } else {
                // Pause: park the continuation for the
                // scroll handler WITHOUT flushing the
                // partial row. syncExpandContentSize
                // already counts the open row
                // (rowHasCells), and usedWidth/rowY carry
                // into the next chunk, so resumed cells
                // continue the same row. Flushing here
                // forced a row break at every budget
                // boundary (30 cells = 4 rows of 7 + 2 on
                // a 364pt grid), leaving the rest of that
                // row blank (2026-12-22 shi screenshot).
                // The row's separator lands when the row
                // actually fills or the build ends.
                self.expandPendingSignature = signature
                self.expandPendingBuild = { [weak self] in
                    guard let self, self.viewTreeBuilt,
                          self.candidateExpanded,
                          self.expandSignature == signature
                    else { return }
                    cellBudget += 90
                    buildExpandChunk()
                }
                // Idle check: a fast scroll/momentum
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.25
                ) { [weak self] in
                    guard let self,
                          self.expandSignature == signature
                    else { return }
                    self.buildExpandCellsIfNearBottom()
                }
            }
            return
        }
        self.expandPendingBuild = nil
        self.expandPendingSignature = ""
        flushRow()
        if resetExpandScroll {
            expandScroll.setContentOffset(.zero, animated: false)
        } else if expandScroll.bounds.height > 1 {
            // Rows are 50pt + 0.5pt separator, stack padded 6pt
            // top/bottom (see setupOverlays constraints). Clamp
            // arithmetically instead of forcing a layout pass just
            // to read the new contentSize. Skip while bounds are
            // still zero so a not-yet-laid-out grid does not keep
            // a stale offset that later shows blank space.
            if Date() < expandPanMomentumUntil {
                expandScroll.layer.removeAllAnimations()
                expandPanMomentumUntil = .distantPast
            }
            let contentHeight = CGFloat(rowCount) * 50.5 + 12
            let maxOffsetY = max(
                0, contentHeight - expandScroll.bounds.height)
            let offsetY = min(max(previousExpandOffsetY, 0), maxOffsetY)
            if expandScroll.contentOffset.y != offsetY {
                expandScroll.setContentOffset(
                    CGPoint(x: 0, y: offsetY), animated: false)
            }
        }
        }
        buildExpandChunk()
        PerfLog.recordCounter(
            "expandCellsNewButtons",
            by: expandButtonPool.count - expandPoolBefore)
        PerfLog.recordStage(
            "expand-cells", expandCellsT0)
        // Cold-pool split (1.0.60: cells avg 3.01
        // but p95 = max = 11.04 single spike):
        // confirm whether the spike is first-open
        // button allocation before touching chunk
        // budget.
        if expandPoolBefore == 0 {
            PerfLog.recordStage(
                "expand-cells-cold", expandCellsT0)
        }
    }

    /// Flat monochrome toolbar icon (SF Symbol), no emoji.
    /// Rendered settings logo per appearance, cached
    /// process-wide: setupTopBar re-runs on every view-
    /// tree rebuild (each appear after teardown) and
    /// re-rendering allocated a renderer + bitmap each
    /// time for an identical 33.6pt image.
    static var settingsLogoCache: [Bool: UIImage] = [:]

    func updateSettingsLogo() {
        guard let settingsButton else { return }
        // Christmas tree replaces the top-left
        // settings logo (user 2026-12-30: the tree
        // is the left-corner icon, not the expand
        // chevron); tap still opens settings.
        if let tree = ThemeDecorRenderer
            .expandIconImage(
                style: KeyStyle.decor("expandIcon")?
                    .style) {
            settingsButton.setImage(tree, for: .normal)
            settingsButton.imageView?.contentMode =
                .scaleAspectFit
            settingsButton.clipsToBounds = false
            settingsButton.imageEdgeInsets = .zero
            return
        }
        let dark = traitCollection.userInterfaceStyle == .dark
        if let cached = Self.settingsLogoCache[dark] {
            settingsButton.setImage(cached, for: .normal)
            settingsButton.imageView?.contentMode = .scaleAspectFill
            settingsButton.clipsToBounds = true
            settingsButton.imageEdgeInsets = .zero
            return
        }
        if let raw = UIImage(named: dark ? "logo-dark" : "logo-light") {
            let size = CGSize(width: 33.6, height: 33.6)
            let image = UIGraphicsImageRenderer(size: size).image { context in
                // Logo sits inside the circle with padding, WeChat style,
                // clipped round so its square background does not show.
                let rect = CGRect(x: 6, y: 6, width: 21.6, height: 21.6)
                context.cgContext.addEllipse(in: rect)
                context.cgContext.clip()
                raw.draw(in: rect)
            }
            let rendered = image.withRenderingMode(.alwaysOriginal)
            Self.settingsLogoCache[dark] = rendered
            settingsButton.setImage(rendered, for: .normal)
            settingsButton.imageView?.contentMode = .scaleAspectFill
            settingsButton.clipsToBounds = true
            settingsButton.imageEdgeInsets = .zero
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard viewTreeBuilt else { return }
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateSettingsLogo()
            // Day/night typewriter palette (signature
            // carries the style, so this re-applies).
            applyAppearanceSetting()
        }
    }

    func toolbarButton(systemImage: String, size: CGFloat = 31.2,
                               action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        let config = UIImage.SymbolConfiguration(pointSize: 11.2, weight: .regular)
        button.setImage(UIImage(systemName: systemImage, withConfiguration: config),
                        for: .normal)
        button.tintColor = KeyStyle.keyColor ?? .label
        // Circular glass buttons, WeChat toolbar style.
        button.backgroundColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.14)
            : UIColor(white: 1, alpha: 0.55) }
        button.layer.cornerRadius = size / 2
        button.layer.borderWidth = 0.5
        button.layer.borderColor = UIColor(white: 1, alpha: 0.18).cgColor
        button.widthAnchor.constraint(equalToConstant: size).isActive = true
        button.heightAnchor.constraint(equalToConstant: size).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    var calcCandidates: [String] {
        // Evaluated several times per top-bar refresh; cache by input.
        if calcCacheKey == calcBuffer { return calcCacheValue }
        let value = computeCalcCandidates()
        calcCacheKey = calcBuffer
        calcCacheValue = value
        return value
    }

    private func computeCalcCandidates() -> [String] {
        Calculator.candidates(expression: calcBuffer)
    }

    func checkPendingPaste() {
        let count = UIPasteboard.general.changeCount
        guard count != lastPasteboardCount else { return }
        lastPasteboardCount = count
        guard hasFullAccess,
              let text = UIPasteboard.general.string,
              !text.isEmpty,
              !LLMConfig.isExportedConfig(text) else { return }
        pendingPaste = text
        refreshTopBar()
    }

    func refreshTopBar() {
        // Central teardown guard: an async landing
        // (cloud/LLM/rerank/timer) after tearDownViewTree
        // must not rebuild strip buttons into the
        // dismantled skeleton -- that resurrected the
        // view tree teardown just shed. Every legitimate
        // caller runs after buildViewTreeIfNeeded set
        // viewTreeBuilt (it sets it before setup/refresh).
        guard viewTreeBuilt else { return }
        registerCatPatHook()
        let perfT0 = CFAbsoluteTimeGetCurrent()
        defer { PerfLog.record(&PerfLog.strip, perfT0) }
        if buffer.isEmpty {
            lastVisible = []
            candidateExpanded = false
            if !previewLabel.isHidden { previewLabel.isHidden = true }
        }
        // Only expanded refreshes are strip-expand
        // samples: recording every top-bar refresh
        // diluted the stage with ~0ms closed samples
        // and hid how often the grid actually rebuilds.
        let expandT0 = CFAbsoluteTimeGetCurrent()
        let wasExpanded = candidateExpanded
        refreshExpandOverlay()
        if wasExpanded {
            PerfLog.recordStage("strip-expand", expandT0)
        } else {
            PerfLog.recordStage("strip-chrome", expandT0)
        }
        // Body after the overlay pass: strip avg was
        // 92% unattributed (chrome only covers the
        // overlay), so time the rest as one stage.
        let bodyT0 = CFAbsoluteTimeGetCurrent()
        defer { PerfLog.recordStage("strip-body", bodyT0) }
        // Expanded grid covers the strip; don't rebuild hidden buttons.
        if candidateExpanded, !buffer.isEmpty, !candidates.isEmpty { return }
        // English completions die with their partial
        // word: mode/panel switch, punctuation, cursor
        // move or host clear all break the suffix match.
        if !englishSuggestions.isEmpty,
           chineseMode || panel != .letters
            || !buffer.isEmpty
            || !(textDocumentProxy
                .documentContextBeforeInput ?? "")
                .hasSuffix(englishPrefix) {
            englishSuggestions = []
            englishPrefix = ""
        }
        let composing = !buffer.isEmpty || !calcCandidates.isEmpty
            || !assocSuggestions.isEmpty || pendingPaste != nil
            || !englishSuggestions.isEmpty
        let toolbarHidden = composing || punctuationBarVisible
            || panel == .numbers
        let punctHidden = !(panel == .numbers && !composing
                            && !punctuationBarVisible)
        if numberPunctuationStack.isHidden != punctHidden {
            numberPunctuationStack.isHidden = punctHidden
        }
        if toolbarStack.isHidden != toolbarHidden {
            toolbarStack.isHidden = toolbarHidden
        }
        let containerHidden = !composing && !punctuationBarVisible
        if candidateContainer.isHidden != containerHidden {
            candidateContainer.isHidden = containerHidden
        }
        if punctuationBarVisible {
            let marks = ["。", "？", "！", "、", "；", "：", "…", "—",
                         "《", "》", "「", "」", "（", "）"]
            setStrip(count: marks.count) { button, index in
                styleStripButton(button, title: marks[index],
                                 green: false, semibold: false)
                button.tag = index
                button.onTap = { [weak self] in
                    guard let self else { return }
                    self.punctuationBarVisible = false
                    self.commitBuffer()
                    self.insertPairedSymbol(marks[index])
                    self.refreshTopBar()
                }
            }
            return
        }
        guard composing else {
            setStrip(count: 0) { _, _ in }
            return
        }
        if buffer.isEmpty, let paste = pendingPaste {
            // Display only a truncated preview at the normal
            // candidate font size; the tap handler below still
            // inserts the complete pasteboard text.
            let displayTitle = truncatedPasteTitle(paste)
            setStrip(count: 1) { button, _ in
                styleStripButton(button, title: displayTitle,
                                 green: true, semibold: false,
                                 shrinkToFit: false)
                button.tag = 0
                button.onTap = { [weak self] in
                    guard let self else { return }
                    self.feedback()
                    self.pendingPaste = nil
                    self.textDocumentProxy.insertText(paste)
                    self.refreshTopBar()
                }
            }
            return
        }
        if buffer.isEmpty, !englishSuggestions.isEmpty {
            setStrip(count: englishSuggestions.count) {
                button, index in
                let title = englishSuggestions[index]
                styleStripButton(button, title: title,
                                 green: index == 0,
                                 semibold: index == 0)
                button.tag = index
                button.onTap = { [weak self] in
                    guard let self else { return }
                    self.feedback()
                    self.selectEnglishSuggestion(title)
                }
            }
            return
        }
        if buffer.isEmpty, calcCandidates.isEmpty, !assocSuggestions.isEmpty {
            setStrip(count: assocSuggestions.count) { button, index in
                let title = assocSuggestions[index]
                if llmMarkedWords.contains(title) {
                    // Small sparkle marker for large-model suggestions.
                    if button.currentTitle != title {
                        button.setTitle(title, for: .normal)
                    }
                    if button.currentAttributedTitle?.string != title + "✦" {
                        let text = NSMutableAttributedString(
                            string: title,
                            attributes: [.font: UIFont.systemFont(ofSize: 20),
                                         .foregroundColor: candidateTextColor])
                        text.append(NSAttributedString(
                            string: "✦",
                            attributes: [.font: UIFont.systemFont(ofSize: 10),
                                         .foregroundColor: UIColor.systemGreen,
                                         .baselineOffset: 8]))
                        button.setAttributedTitle(text, for: .normal)
                    }
                } else {
                    styleStripButton(button, title: title,
                                     green: false, semibold: false)
                }
                button.tag = index
                button.onTap = { [weak self] in
                    guard let self else { return }
                    self.feedback()
                    self.selectAssoc(title)
                }
            }
            return
        }
        if buffer.isEmpty, !calcCandidates.isEmpty {
            setStrip(count: calcCandidates.count) { button, index in
                let title = calcCandidates[index]
                styleStripButton(button, title: title,
                                 green: index == 0, semibold: index == 0)
                button.tag = index
                button.onTap = { [weak self] in
                    guard let self else { return }
                    self.feedback()
                    self.selectCalcCandidate(title)
                }
            }
            return
        }
        if !LibimeBridge.shared.hasDictionary {
            setStrip(count: 1) { button, _ in
                styleStripButton(button, title: "未导入词库，点此去设置导入",
                                 green: true, semibold: false)
                button.tag = 0
                button.onTap = { [weak self] in
                    self?.showPanel(.settings)
                }
            }
            return
        }
        // Rerank/cloud/LLM refreshes often land with the same
        // visible candidates; rebuilding 20 buttons then is pure
        // main-thread cost (strip p95 spike source). Same text +
        // consumed = same tap behaviour, skip the rebuild.
        let candT0 = CFAbsoluteTimeGetCurrent()
        defer { PerfLog.recordStage("strip-cand", candT0) }
        let visible = candidates.prefix(20)
        if visible.count == lastVisible.count,
           zip(visible, lastVisible).allSatisfy({
               $0.text == $1.text
                   && $0.consumed == $1.consumed
                   && $0.source == $1.source
                   && $0.cloudConfirmed
                       == $1.cloudConfirmed
           }),
           !candidateScroll.isHidden {
            PerfLog.recordCounter("stripSigSkip")
            return
        }
        PerfLog.recordCounter("stripRebuild")
        lastVisible = visible.map {
            ($0.text, $0.consumed, $0.source,
             $0.cloudConfirmed)
        }
        setStrip(count: min(candidates.count, 20)) { button, index in
            let candidate = candidates[index]
            styleStripButton(button, title: candidate.text,
                             green: index == 0, semibold: index == 0,
                             keepAttributed:
                                candidate.showsCloudMarker)
            if candidate.showsCloudMarker {
                let attributed = cloudDictAttributedTitle(
                    candidate.text,
                    font: index == 0
                        ? Self.stripFontSemibold
                        : Self.stripFont,
                    color: index == 0
                        ? primaryTextColor : candidateTextColor)
                if button.currentAttributedTitle !== attributed {
                    button.setAttributedTitle(attributed,
                                              for: .normal)
                }
            }
            button.resetWord = candidate.text
            button.tag = index
            // Capture the candidate value, not button.tag: a
            // deferred refresh between touch-down and up reassigns
            // pooled buttons, and reading the then-current tag
            // selected whatever word landed there instead.
            button.onTap = { [weak self] in
                guard let self else { return }
                self.feedback()
                self.selectCandidateTapped(candidate, index: index)
            }
        }
    }

    /// One-line preview for the paste candidate, truncated with an
    /// ellipsis to the strip's visible width at the normal 20pt
    /// candidate font. Never shrinks the font to squeeze a long
    /// link into the bar; insertion uses the untruncated text.
    private func truncatedPasteTitle(_ paste: String) -> String {
        // Normalize only a bounded prefix: the old version
        // split and re-joined the WHOLE paste (an array of
        // every word plus a second full string) and then
        // binary-searched widths over full-length prefixes,
        // so a multi-MB paste cost several times its size
        // on every top-bar refresh. The strip shows at most
        // a few dozen characters; 200 normalized characters
        // is far past any strip width at 20pt. The full
        // text is untouched and still inserts whole.
        var normalized = ""
        normalized.reserveCapacity(208)
        var pendingSpace = false
        var hasMore = false
        for character in paste {
            if character.isWhitespace {
                pendingSpace = !normalized.isEmpty
                continue
            }
            if normalized.count >= 200 {
                hasMore = true
                break
            }
            if pendingSpace {
                normalized.append(" ")
                pendingSpace = false
            }
            normalized.append(character)
        }
        let stripWidth = candidateScroll.bounds.width > 0
            ? candidateScroll.bounds.width : 340
        // Candidate buttons have 12pt content insets on each side.
        let maxTextWidth = max(80, stripWidth - 24)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.stripFont
        ]
        func width(of text: String) -> CGFloat {
            (text as NSString).size(withAttributes: attributes).width
        }
        if !hasMore, width(of: normalized) <= maxTextWidth {
            return normalized
        }
        let ellipsis = "…"
        var low = 0
        var high = normalized.count
        while low < high {
            let mid = (low + high + 1) / 2
            let prefix = String(normalized.prefix(mid))
            if width(of: prefix + ellipsis) <= maxTextWidth {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return String(normalized.prefix(low)) + ellipsis
    }

    /// Candidate strip buttons live permanently in the stack and are
    /// updated in place: tearing down and re-adding up to 20 arranged
    /// subviews (plus re-measuring every title) on each keystroke was
    /// a steady main-thread and layout cost.
    private func setStrip(count: Int,
                          configure: (CandidateButton, Int) -> Void) {
        while stripButtons.count < count {
            let button = makeCandidateButton()
            stripButtons.append(button)
            candidateScroll.addSubview(button)
        }
        // Manual frame layout with an explicit contentSize: the
        // scrollable width is exactly the sum of the buttons'
        // intrinsic widths, never left to Auto Layout to guess.
        var x: CGFloat = 0
        for (index, button) in stripButtons.enumerated() {
            if index < count {
                button.resetWord = nil
                configure(button, index)
                if button.isHidden { button.isHidden = false }
                // Intrinsic-width measurement for up to 20 buttons on
                // every keystroke is main-thread work in the touch
                // path; candidate titles repeat, so cache by title.
                // Measure the title text directly, not
                // intrinsicContentSize: the latter runs the
                // button's full layout on every new title, and
                // strip refresh spikes measured 22ms p95.
                // Width is text + 12pt insets each side.
                let title = button.currentAttributedTitle?.string
                    ?? button.currentTitle ?? ""
                let semibold = button.titleLabel?.font
                    == Self.stripFontSemibold
                var width = cachedTitleWidth(
                    title, semibold: semibold)
                // A single item (paste candidate) fits the visible
                // width; its title is pre-truncated with an ellipsis
                // at the normal font size instead of shrinking.
                // Long sentence candidates are capped per button.
                if count == 1, candidateScroll.bounds.width > 0 {
                    width = min(width, candidateScroll.bounds.width)
                } else {
                    width = min(width, 500)
                }
                let frame = CGRect(x: x, y: 0, width: width, height: 54)
                if button.frame != frame { button.frame = frame }
                x += width + 2
            } else {
                if !button.isHidden { button.isHidden = true }
                // Drop the tap closure (the paste candidate's
                // captures the whole pasteboard string) and
                // the long-press word, so a hidden pooled
                // button retains neither. Gesture, hit area
                // and thresholds are untouched.
                button.onTap = nil
                button.resetWord = nil
            }
        }
        let contentWidth = count > 0 ? x - 2 : 0
        let contentSize = CGSize(width: contentWidth, height: 54)
        if candidateScroll.contentSize != contentSize {
            candidateScroll.contentSize = contentSize
        }
        // Reset to the first candidate only when the strip content
        // actually changed (new buffer), never on a same-content
        // refresh (LLM streaming, pasteboard timer) and never while
        // the user is sliding the strip: resetting on every refresh
        // snapped the strip back and read as "cannot slide".
        let titles = stripButtons.prefix(count)
            .map { $0.currentAttributedTitle?.string
                ?? $0.currentTitle ?? "" }
        if titles != stripTitles {
            stripTitles = titles
            stripResetWork?.cancel()
            stripResetWork = nil
            if candidateScroll.contentOffset != .zero {
                if !stripPanDragging,
                   Date() >= stripPanMomentumUntil,
                   !candidateScroll.isDragging,
                   !candidateScroll.isDecelerating {
                    candidateScroll.setContentOffset(.zero,
                                                   animated: false)
                } else {
                    // Content changed while the strip was still
                    // sliding (e.g. flick far, tap a candidate,
                    // remaining buffer gets fresh candidates):
                    // the reset must not be dropped just because
                    // momentum is running, or the new list stays
                    // scrolled to the old position. Defer it to
                    // when momentum ends; a new pan cancels it.
                    let delay = max(
                        0.05,
                        stripPanMomentumUntil.timeIntervalSinceNow)
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, !self.stripPanDragging
                        else { return }
                        self.candidateScroll.layer
                            .removeAllAnimations()
                        self.candidateScroll.setContentOffset(
                            .zero, animated: false)
                    }
                    stripResetWork = work
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + delay, execute: work)
                }
            }
        }
    }

    private static var stripFont: UIFont {
        CandidateFont.font(weight: .regular)
    }
    private static var stripFontSemibold: UIFont {
        CandidateFont.font(weight: .semibold)
    }

    /// Only touch properties that actually changed, so unchanged
    /// buttons keep their measured intrinsic size.
    private func styleStripButton(_ button: CandidateButton, title: String,
                                  green: Bool, semibold: Bool,
                                  shrinkToFit: Bool = true,
                                  keepAttributed: Bool = false) {
        if !keepAttributed, button.currentAttributedTitle != nil {
            button.setAttributedTitle(nil, for: .normal)
        }
        if button.currentTitle != title {
            button.setTitle(title, for: .normal)
        }
        let font = CandidateFont.font(
            weight: semibold ? .semibold : .regular,
            title: title)
        if button.titleLabel?.font != font {
            button.titleLabel?.font = font
        }
        let color: UIColor = green ? primaryTextColor : candidateTextColor
        if button.titleColor(for: .normal) != color {
            button.setTitleColor(color, for: .normal)
        }
        // Font shrinking measurement only for long titles. The
        // paste preview opts out: it is truncated with an ellipsis
        // and must stay at the normal candidate font size. Reset
        // both properties on every call because buttons are pooled.
        let shrink = shrinkToFit && title.count > 8
        if button.titleLabel?.adjustsFontSizeToFitWidth != shrink {
            button.titleLabel?.adjustsFontSizeToFitWidth = shrink
        }
        let lineBreakMode: NSLineBreakMode = shrinkToFit
            ? .byClipping : .byTruncatingTail
        if button.titleLabel?.lineBreakMode != lineBreakMode {
            button.titleLabel?.lineBreakMode = lineBreakMode
        }
    }

    /// Yellow cloud marker for cloud-dictionary
    /// candidates (云端词库候选), as a small superscript
    /// SF Symbol attachment after the word. Distinct
    /// from cloud LLM association (green star). The
    /// attachment is ~13pt wide, so the button grows by
    /// that much and the word itself never shrinks or
    /// shifts; touch handling is the button's own and
    /// unchanged. Cached: strip rebuilds are per
    /// keystroke and must not re-render the symbol.
    private static let cloudDictMarker: NSAttributedString = {
        let config = UIImage.SymbolConfiguration(
            pointSize: 10, weight: .semibold)
        let image = UIImage(systemName: "cloud.fill",
                            withConfiguration: config)?
            .withTintColor(.systemYellow,
                           renderingMode: .alwaysOriginal)
        let attachment = NSTextAttachment()
        attachment.image = image
        if let image {
            attachment.bounds = CGRect(
                x: 0, y: 7, width: image.size.width,
                height: image.size.height)
        }
        return NSAttributedString(attachment: attachment)
    }()

    private static let cloudMarkerWidth =
        ceil(cloudDictMarker.size().width)

    /// Cached strip/expand title width (text + 24):
    /// both rebuild paths measured and capped the same
    /// cache with duplicated code before.
    private func cachedTitleWidth(
        _ title: String, semibold: Bool) -> CGFloat {
        // Fullwidth titles derive (1em per scalar at
        // the fixed 20pt strip font): no measurement,
        // no cache insert, no eviction spike. A
        // trailing object-replacement char is the
        // cloud marker attachment; its advance is the
        // marker's own size, added back exactly.
        let marker = title.hasSuffix("\u{FFFC}")
        let bare = marker ? String(title.dropLast()) : title
        if let derived = CandidatePipeline
            .fullwidthTitleWidth(bare, fontSize: 20) {
            return CGFloat(derived) + 24
                + (marker ? Self.cloudMarkerWidth : 0)
        }
        let key = title + (semibold ? "\u{2}b" : "\u{2}r")
        if let cached = stripWidthCache[key] {
            stripWidthCache.touch(key)
            return cached
        }
        PerfLog.recordCounter("stripWidthMiss")
        let font = semibold ? Self.stripFontSemibold
            : Self.stripFont
        let width = ceil((title as NSString).size(
            withAttributes: [.font: font]).width) + 24
        stripWidthCache[key] = width
        return width
    }

    private func cloudDictAttributedTitle(
        _ title: String, font: UIFont, color: UIColor
    ) -> NSAttributedString {
        let key = title + (font == Self.stripFontSemibold
            ? "\u{2}b" : "\u{2}r")
            + "\u{2}" + (KeyboardColorHex.hex(color) ?? "sys")
        if let cached = cloudTitleCache[key] {
            cloudTitleCache.touch(key)
            return cached
        }
        let text = NSMutableAttributedString(
            string: title,
            attributes: [.font: font,
                         .foregroundColor: color])
        text.append(Self.cloudDictMarker)
        cloudTitleCache[key] = text
        return text
    }

    private func makeCandidateButton() -> CandidateButton {
        let button = CandidateButton(frame: .zero)
        let longPress = UILongPressGestureRecognizer(
            target: self, action: #selector(candidateLongPressed(_:)))
        longPress.delaysTouchesEnded = false
        // Default cancelsTouchesInView=true would cancel the
        // candidate's own touch when the hold recognises; the
        // <0.49s duration guard already prevents commit-on-reset.
        longPress.cancelsTouchesInView = false
        // Never hold the touch back from the strip's scroll pan:
        // sliding past allowableMovement fails the long press and
        // the pan takes over; a stationary hold still resets.
        longPress.delaysTouchesBegan = false
        longPress.allowableMovement = 10
        longPress.minimumPressDuration = 1.0
        button.addGestureRecognizer(longPress)
        button.titleLabel?.font = Self.stripFont
        button.setTitleColor(.label, for: .normal)
        button.contentEdgeInsets = UIEdgeInsets(
            top: 15, left: 12, bottom: 9, right: 12)
        // Never let the stack squeeze buttons to fit the frame:
        // intrinsic widths must overflow into scrollable content.
        button.setContentCompressionResistancePriority(
            .required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.titleLabel?.minimumScaleFactor = 0.55
        button.titleLabel?.lineBreakMode = .byClipping
        return button
    }

    /// Replace the typed expression in the text field
    /// with the candidate. The result stays as
    /// calcBuffer (mirrored in the field suffix), so
    /// typing an operator next continues calculating
    /// from it instead of starting operator-first.
    func selectCalcCandidate(_ title: String) {
        for _ in calcBuffer { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(title)
        calcBuffer = title
        refreshTopBar()
    }

}
