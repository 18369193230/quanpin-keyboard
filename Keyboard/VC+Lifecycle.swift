import Darwin
import UIKit

extension KeyboardViewController {
    // MARK: - Lifecycle

    override func viewDidLoad() {
        let loadBeforeMB = PerfLog.footprintMB()
        super.viewDidLoad()
        countedLive = true
        PerfLog.liveControllers += 1
        Self.controllerRegistry.removeAll { $0.vc == nil }
        Self.controllerRegistry.append(WeakController(vc: self))
        startMemoryPressureMonitor()
        // No view tree here: the system pre-creates
        // controllers that may never appear (live:
        // vc=7 keys=231 in 1.1.14 — viewDidLoad built
        // trees teardown could never reach). Only the
        // height constraints go on the root view now,
        // so sizing is right before first appear;
        // buildViewTreeIfNeeded runs in viewWillAppear.
        installHeightConstraintsIfNeeded()
        PerfLog.recordLifecycle("viewDidLoad")
        PerfLog.recordStageDelta("vcLoad",
                                 beforeMB: loadBeforeMB)
    }

    /// Height constraints on the root view, installed
    /// in viewDidLoad (pre-created controllers still
    /// size correctly) and refreshed on each build.
    private func installHeightConstraintsIfNeeded() {
        let savedHeight = Settings.keyboardHeight
        let clamped = savedHeight > 0 ? min(max(savedHeight, 260), 360) : 302
        if let heightConstraint, let maxHeightConstraint {
            heightConstraint.constant = clamped
            maxHeightConstraint.constant = clamped
        } else {
            let height = view.heightAnchor.constraint(equalToConstant: clamped)
            heightConstraint = height
            height.priority = UILayoutPriority(999)
            height.isActive = true
            // Hard cap: panels' intrinsic heights must never stretch the
            // keyboard past the user's chosen height.
            let cap = view.heightAnchor.constraint(
                lessThanOrEqualToConstant: clamped)
            cap.priority = .required
            cap.isActive = true
            maxHeightConstraint = cap
        }
    }

    /// Idempotent view-tree build: viewWillAppear
    /// only (never viewDidLoad — pre-created
    /// controllers may never appear), then every
    /// viewWillAppear after a teardown.
    /// Restores the panel the controller was left on
    /// (restoring skips showPanel's commit/clear side
    /// effects, so a retained buffer survives).
    private func buildViewTreeIfNeeded() {
        guard !viewTreeBuilt else { return }
        viewTreeBuilt = true
        view.backgroundColor = UIColor(white: 0, alpha: 0.01)
        view.isMultipleTouchEnabled = true
        installHeightConstraintsIfNeeded()
        backgroundImageView.contentMode = .scaleAspectFill
        backgroundImageView.clipsToBounds = true
        backgroundImageView.isUserInteractionEnabled = false
        backgroundImageView.isHidden =
            backgroundImageView.image == nil
        backgroundDimView.isUserInteractionEnabled = false
        backgroundDimView.isHidden = backgroundImageView.isHidden
        installBackdropIfNeeded()
        leavesView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(leavesView)
        NSLayoutConstraint.activate([
            leavesView.topAnchor.constraint(equalTo: view.topAnchor),
            leavesView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            leavesView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            leavesView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        setupTopBar()
        setupContent()
        let gapPan = UIPanGestureRecognizer(
            target: self, action: #selector(gapPanned(_:)))
        gapPan.cancelsTouchesInView = false
        gapPan.delaysTouchesBegan = false
        gapPan.delaysTouchesEnded = false
        gapPan.delegate = self
        view.addGestureRecognizer(gapPan)
        setupOverlays()
        showPanel(panel, restoring: true)
        refreshTopBar()
        // Cat paw-pat overlay above the keys, below the
        // expanded-candidate grid and flash label. Never
        // intercepts touches (isUserInteractionEnabled
        // is false in CatPawView).
        catView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(catView)
        NSLayoutConstraint.activate([
            catView.topAnchor.constraint(equalTo: view.topAnchor),
            catView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            catView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            catView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        view.bringSubviewToFront(expandOverlay)
        view.bringSubviewToFront(flashLabel)
    }

    /// Shed the whole view tree while off-screen (see
    /// viewTreeBuilt note). Lightweight state (buffer,
    /// candidates, panel, shift, learning) stays on
    /// the controller; the next appear rebuilds.
    /// Main-thread only (lifecycle / pressure source
    /// on .main).
    func tearDownViewTree() {
        guard viewTreeBuilt, viewIfLoaded != nil else { return }
        viewTreeBuilt = false
        isOnScreen = false
        // Invalidate every in-flight landing before the
        // tree comes apart. Teardown used to leave the
        // candidate/rerank/cloud/LLM generations and
        // tasks untouched, so a result landing after a
        // shed (app-switch shedOther, pressure trim)
        // merged into the list and rebuilt strip buttons
        // into the dismantled skeleton -- resurrecting
        // the tree teardown just freed, on a controller
        // that stays off-screen. Generation bumps drop
        // landings already past their cancellation point;
        // the viewTreeBuilt/isOnScreen guards at each
        // landing and in refreshTopBar are the second
        // line. lastRerankSignature resets so the next
        // appear re-reranks instead of treating the
        // dropped order as already applied.
        candidateStateLock.lock()
        candidateGeneration &+= 1
        candidateStateLock.unlock()
        rerankGeneration &+= 1
        pendingRerank = nil
        lastRerankSignature = ""
        llmGeneration += 1
        llmTask?.cancel()
        llmTask = nil
        sentenceTask?.cancel()
        sentenceTask = nil
        cloudDictGeneration &+= 1
        cloudDictTask?.cancel()
        cloudDictTask = nil
        cloudDictInFlightBuffer = nil
        cloudDictCandidates = []
        cloudDictBuffer = nil
        assocSuggestions = []
        englishSuggestions = []
        englishPrefix = ""
        // Clipboard poll/observer and the paste offer
        // are on-screen state: viewWillDisappear cleared
        // them, but the shedOther/pressure paths reached
        // teardown without it, leaving a 0.5s timer and
        // a pasteboard observer running (and a paste
        // offer resident) on every shed controller.
        // Reappear re-arms timer/observer and re-checks
        // the pasteboard (viewWillAppear).
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        if let pasteboardObserver {
            NotificationCenter.default.removeObserver(
                pasteboardObserver)
            self.pasteboardObserver = nil
        }
        pendingPaste = nil
        candidateExpanded = false
        expandSignature = ""
        expandPendingBuild = nil
        expandPendingSignature = ""
        // Per-controller caches die with the tree: the
        // system retains ~5 controllers (live vc=5 in
        // the 2026-12-15 log) and each kept its strip
        // widths / cloud titles / LLM caches resident
        // off-screen, pinning arena pages no sweep on
        // the active controller could return. One
        // registry walk -- the hand list missed
        // modelAssocCache here once, and the settings
        // logo / cached context in every list.
        cacheRegistry.clearAll()
        stripRefreshTimer?.invalidate()
        stripRefreshTimer = nil
        rerankWork?.cancel()
        rerankWork = nil
        stripResetWork?.cancel()
        stripResetWork = nil
        idleReliefWork?.cancel()
        idleReliefWork = nil
        stripTitles = []
        lastVisible = []
        dismissResetPopup()
        leavesView.stop()
        releaseBackgroundImage()
        leavesView.subviews.forEach { $0.removeFromSuperview() }
        catView.stop()
        if KeyButton.onAnyKeyPressOwner == ObjectIdentifier(self) {
            KeyButton.onAnyKeyPress = nil
            KeyButton.onAnyKeyPressOwner = nil
        }
        // Panels and their keys (the bulk: ~33 glass
        // keys per cached panel).
        lettersPanel?.removeFromSuperview()
        lettersPanel = nil
        builtLettersLayout = ""
        numbersPanel?.removeFromSuperview()
        numbersPanel = nil
        heavyPanelView?.removeFromSuperview()
        heavyPanelView = nil
        shiftButton = nil
        toggleButton = nil
        spaceButton = nil
        commaButton = nil
        returnButton = nil
        lettersShiftButton = nil
        lettersToggleButton = nil
        lettersSpaceButton = nil
        lettersReturnButton = nil
        numbersReturnButton = nil
        clipboardPanel = nil
        numberSymbolScroll = nil
        ninePunctScroll = nil
        settingsButton = nil
        // Candidate strip buttons and expand grid.
        stripButtons.forEach { $0.removeFromSuperview() }
        stripButtons = []
        // The strong letter-key array was the one
        // reference teardown missed: every retained
        // idle controller kept 26 glass keys (labels,
        // popup, constraints) alive off-screen, pinning
        // arena pages (keys 111-137 at vc 4-5).
        letterKeyButtons = []
        expandStack.subviews.forEach {
            $0.removeFromSuperview()
        }
        expandSidebar.subviews.forEach { $0.removeFromSuperview() }
        // Expand pools die with the tree (see pool note):
        // a retained controller must not keep ~200 pooled
        // candidate buttons alive off-screen.
        expandButtonPool = []
        expandSeparatorPool = []
        expandSidebarPool = []
        // Toolbar / punctuation children (recreated by
        // setupTopBar on rebuild).
        toolbarStack.arrangedSubviews.forEach {
            $0.removeFromSuperview()
        }
        numberPunctuationStack.arrangedSubviews.forEach {
            $0.removeFromSuperview()
        }
        // Gestures re-added on rebuild (strip pan,
        // expand pan/tap, gap pan); removing all also
        // drops any recognizer a panel left on root.
        candidateScroll.gestureRecognizers?.forEach {
            candidateScroll.removeGestureRecognizer($0)
        }
        expandScroll.gestureRecognizers?.forEach {
            expandScroll.removeGestureRecognizer($0)
        }
        view.gestureRecognizers?.forEach {
            view.removeGestureRecognizer($0)
        }
        expandTapRecognizer = nil
        // Empty the persistent skeleton containers and
        // detach everything from the root view. The
        // `let` views themselves stay, subtree-free.
        candidateScroll.subviews.forEach { $0.removeFromSuperview() }
        candidateContainer.subviews.forEach { $0.removeFromSuperview() }
        expandOverlay.subviews.forEach { $0.removeFromSuperview() }
        topBar.subviews.forEach { $0.removeFromSuperview() }
        contentView.subviews.forEach { $0.removeFromSuperview() }
        view.subviews.forEach { $0.removeFromSuperview() }
        // Skeleton self-constraints (height/width
        // constants on let views) survive detach
        // and setupTopBar re-added a fresh copy
        // every rebuild -- unbounded accumulation
        // per retained controller. Drop them;
        // rebuild re-installs.
        for skeleton in [topBar, expandButton,
                         clearAssocButton,
                         expandTouchOverlay,
                         expandSidebar] {
            NSLayoutConstraint.deactivate(
                skeleton.constraints)
        }
        chevronDownImage = nil
        chevronUpImage = nil
        stripTrailingToExpand = nil
        stripTrailingToClear = nil
        stripTrailingToEdge = nil
        contentTopConstraint = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Manual-frame expand grid: a width change
        // (rotation/resize) repacks via the width in
        // the expand signature; same-width layouts
        // hit the signature guard and cost nothing.
        if viewTreeBuilt, candidateExpanded {
            refreshTopBar()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isOnScreen = true
        // Composition retained across hide restores only
        // into the same field/cursor it was composed in.
        validateComposingHostContext()
        // App-switch stacking: the system retains one
        // controller per host session, and the previous
        // host's viewWillDisappear may not have run (or
        // its tree may still be draining) when this
        // controller appears -- two glass trees plus the
        // resident model stack (2026-12-15 log after
        // switching apps and typing: peak 81.8MB,
        // iosurface 31.1MB). Only one keyboard is ever
        // on screen, so shed every other controller's
        // tree before building this one; they rebuild
        // on their next appear.
        var shedOther = false
        // Drain before relief+rebuild: teardown's
        // autoreleased UIKit/CA temporaries (constraints,
        // recognizers, animations) otherwise stay live
        // through the relief below, their pages cannot
        // return, and this controller's rebuild then
        // allocates in a fresh arena segment -- the
        // +4.0MB allocated step per keyboard show/hide
        // round on device (1.0.25 log: 84.1 -> 88.1 ->
        // 92.1 across letters->letters rounds, mem and
        // inUse flat). Same drain at every teardown
        // site; relief only after the pool empties.
        autoreleasepool {
            for entry in Self.controllerRegistry {
                guard let vc = entry.vc, vc !== self,
                      vc.viewTreeBuilt else { continue }
                vc.isOnScreen = false
                vc.tearDownViewTree()
                shedOther = true
            }
        }
        if shedOther {
            ArenaRelief.boundary()
        }
        // Rebuild after an off-screen teardown before
        // anything below touches views (leaves, paste
        // check, return-key title).
        buildViewTreeIfNeeded()
        // A touch lost across hide/panel switch must not leave the
        // touch-down count stuck > 0.
        pendingTouchDownCount = 0
        // Settings now live in the host app; pick up changes
        // made there. Cached reads only after this point.
        Settings.refresh()
        // A mode/layout switch made in the host app
        // must land now: nine-grid is Chinese-only,
        // so a controller left in English mode would
        // keep showing the full keyboard and the
        // switch would look like it never happened.
        let modeKey = "\(Settings.inputMode)/"
            + Settings.quanpinLayout
        if modeKey != lastAppliedModeKey {
            lastAppliedModeKey = modeKey
            chineseMode = true
        }
        hapticIntensity = Settings.hapticIntensity
        // Turning local rerank off in the host app must
        // free the model: the gear panel's old
        // onLocalRerankChanged -> release() went away when
        // settings moved to the app, so a disabled model
        // stayed resident until a memory warning.
        if !Settings.localRerank {
            VimeMLReranker.shared.release()
        }
        // The host app installs dictionaries/model into the
        // shared container; pick up changes made there.
        // Both checks are cheap suite reads when nothing
        // changed and never run on the per-key path.
        // Poetry pack installed by the app since last appear:
        // drop the mapped copy so the next association reads
        // the new file (two stats when unchanged).
        PoetryLines.reloadIfChanged()
        if Engine.shared.reloadIfDictionaryChanged(),
           !buffer.isEmpty {
            scheduleCandidateRefresh()
        }
        // Upstream libime ranks both modes (profile
        // per mode), so there is no inactive engine
        // to release on a mode switch. Both reload
        // checks run every appear: Engine's substrate
        // (association/bigram/frequency) and the
        // ranking engine's dictionary generation.
        if LibimeBridge.shared
            .reloadIfDictionaryChanged(),
           !buffer.isEmpty {
            scheduleCandidateRefresh()
        }
        letterKeyButtons = letterKeyButtons.filter {
            $0.superview != nil
        }
        for key in letterKeyButtons {
            key.setHintHidden(isQuanpin)
        }
        updateToggleTitles()
        // Layout/mode may have changed in the host
        // app while this controller was retained: a
        // digit buffer cannot be read by the full
        // keyboard (nor letters by the keypad), so
        // a flip drops the retained composition
        // instead of querying it under the wrong
        // reading.
        if lettersPanel != nil,
           builtLettersLayout != lettersLayoutKey {
            if !buffer.isEmpty {
                buffer = ""
                candidates = []
                candidatesBuffer = nil
                composingHostContext = nil
                resetComposingPicks()
            }
            syncLettersLayout()
            refreshTopBar()
        }
        VimeMLReranker.shared.reloadIfModelChanged()
        // Tier prewarm behind the lazy path's gates
        // (localRerank + Full Access here, avail inside):
        // first rerank/association no longer pays the
        // serial score+prefix load. Tight memory
        // skips prewarm and lazy-loads as before.
        VimeMLReranker.shared.prewarmTier(
            hasFullAccess: hasFullAccess)
        prewarmExpandPool()
        // Retained composition after a teardown: the
        // buffer and candidate list survived, but
        // teardown invalidated every in-flight landing
        // (candidate/rerank/cloud/LLM generations and
        // tasks) and reset lastRerankSignature, and
        // nothing on appear re-triggered any of them --
        // the rebuilt strip showed the retained list
        // frozen, with no rerank, cloud words or LLM
        // sentence ever landing until the next
        // keystroke. Re-issue the whole chain for the
        // retained buffer: scheduleCandidateRefresh
        // re-runs the cloud lookup and the async
        // candidate compute (its landing merges cloud
        // and re-requests rerank + LLM sentence over
        // the fresh list); the explicit rerank/LLM
        // requests restore those lanes over the
        // retained list meanwhile, and the landing's
        // re-requests simply reschedule them.
        if !buffer.isEmpty {
            scheduleCandidateRefresh()
            requestRerank()
            requestLLMSentence()
        }
        // User approved deleting legacy container backups;
        // deleteLegacyFiles refuses until dicts/model/
        // learning all exist in the shared container.
        DispatchQueue.global(qos: .utility).async {
            SharedContainer.deleteLegacyFiles()
        }
        runPendingRequests()
        applyLeavesSetting()
        applyCatSetting()
        applyAppearanceSetting()
        hapticGenerator.prepare()
        // Clipboard history is NOT decoded on appear (it was
        // resident for the process lifetime and every capture
        // re-encoded it whole). Captures journal-append; the
        // history decodes when the panel opens and is dropped
        // when it closes. Here we only notice host-app
        // compaction/clear of the shared file.
        ClipboardStore.shared.checkExternalRevision()
        ClipboardStore.shared.captureIfChanged(hasFullAccess: hasFullAccess)
        // Promote personal words that crossed the
        // threshold while no dictionary was installed.
        for fragment
            in PersonalLearning.pruneFragments() {
            LibimeBridge.shared
                .resetFrequency(fragment)
        }
        PersonalLearning.markPromoted(
            LibimeBridge.shared.promotePersonal(
                PersonalLearning.pendingPromotions()))
        checkPendingPaste()
        clipboardTimer?.invalidate()
        // 0.5s instead of 3.0s: a copy made while the keyboard
        // is open otherwise waited up to 3s (tolerance added
        // ~10%). Each tick only compares changeCount unless
        // the pasteboard actually changed.
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Heat: poll less often when warm (notification
            // path below stays instant). 0.5s tick kept so
            // cooling down restores the fast poll by itself.
            let interval = [0.5, 2.0, 5.0][self.heatTier]
            guard Date().timeIntervalSince(
                self.lastClipboardPollAt) >= interval else { return }
            self.lastClipboardPollAt = Date()
            self.pollClipboard()
        }
        // Near-instant path when the system delivers the
        // notification inside the extension; the timer above
        // stays as the fallback.
        if pasteboardObserver == nil {
            pasteboardObserver = NotificationCenter.default.addObserver(
                forName: UIPasteboard.changedNotification,
                object: nil, queue: .main) { [weak self] _ in
                self?.pollClipboard()
            }
        }
        updateReturnKeyTitle()
        PerfLog.recordLifecycle("viewWillAppear")
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        trimMemory(full: true)
    }

    /// Memory-pressure events can arrive before UIKit's
    /// warning (and while hidden); route them into the
    /// same trim as the warning / hide paths. One
    /// process-wide source, not one per controller: the
    /// system retains ~7 controllers, each used to arm
    /// its own source, and one pressure event ran seven
    /// serial full trims (engine/model release, registry
    /// walks, arena relief) back to back. The single
    /// handler trims once, on the on-screen controller
    /// when there is one -- trimMemory(full:) already
    /// sheds every other controller's tree -- and on
    /// any live controller otherwise, so the shared
    /// engines/model still shed while hidden.
    private func startMemoryPressureMonitor() {
        guard Self.sharedMemoryPressureSource == nil
        else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            Self.controllerRegistry.removeAll { $0.vc == nil }
            let live = Self.controllerRegistry
                .compactMap(\.vc)
            let target = live.first(where: { $0.isOnScreen })
                ?? live.first(where: { $0.viewTreeBuilt })
                ?? live.first
            target?.trimMemory(full: true)
        }
        source.resume()
        Self.sharedMemoryPressureSource = source
    }

    /// Single reclaim entry (F2): memory warning, memory
    /// pressure, and keyboard hide all land here instead
    /// of three diverging cleanup lists. full = warning /
    /// pressure (drop model + all engine caches); hide
    /// keeps the warm half + loaded model for reappear.
    func trimMemory(full: Bool) {
        // Full-trim dedup: memory warning is
        // delivered per retained controller
        // (vc=15) and the pressure source routes
        // here too -- one event ran the whole
        // full trim serially per controller.
        if full {
            let now = Date()
            guard now.timeIntervalSince(
                    Self.lastFullTrimAt) > 2
            else { return }
            Self.lastFullTrimAt = now
        }
        // A delayed model prewarm must not fire
        // off-screen (hide) or under pressure; the
        // next appear re-arms it. Loaded-model
        // residency rules below are unchanged.
        VimeMLReranker.shared.cancelPendingPrewarm()
        // Background image is pure decoration: first
        // thing dropped under pressure, reloaded on
        // next appear via the signature reset.
        releaseBackgroundImage()
        cacheRegistry.clear(group: "trim")
        llmTask?.cancel()
        sentenceTask?.cancel()
        cloudDictTask?.cancel()
        cloudDictTask = nil
        cloudDictInFlightBuffer = nil
        cloudDictCandidates = []
        cloudDictBuffer = nil
        if full {
            // Full trim used to clear only the trim
            // group; non-trim per-VC caches stayed
            // resident under real pressure. Clear
            // everything, sparing the open expand
            // grid's pools while it is on screen.
            if candidateExpanded {
                cacheRegistry.clearAll(except: "expandFull")
            } else {
                cacheRegistry.clearAll()
            }
            Engine.shared.clearCaches()
            LibimeBridge.shared.clearCaches()
            // 3D theme scenes are decoration: shed
            // the Metal scenes under pressure (2D
            // static rods / decor carry the themes,
            // rebuild suppressed 60s). Hide needs
            // no branch: viewWillDisappear tears
            // the whole tree down, scenes included.
            teardownThemeScenes()
            // Pressure release: no immediate reload (its
            // load peak would land while memory is short).
            VimeMLReranker.shared.release(cooldown: 60)
            // Cached numbers panel is the one reclaimable
            // panel under real pressure; letters stays
            // (it is the panel typing returns to). Rebuilt
            // on next 123 tap.
            if panel != .numbers {
                numbersPanel?.removeFromSuperview()
                numbersPanel = nil
                numbersReturnButton = nil
            }
            // Idle expand pools are reclaimable under
            // pressure; an open grid keeps its buttons.
            // Rebuilt (re-pooled) on next expansion.
            if !candidateExpanded {
                cacheRegistry.clear(group: "expandFull")
                expandStack.subviews.forEach {
                    $0.removeFromSuperview()
                }
                expandButtonPool = []
                expandSeparatorPool = []
                expandSidebarPool = []
            }
            // Retained idle controllers (other host
            // apps' sessions) hold whole view trees;
            // pressure is exactly when to shed them.
            // The on-screen controller is untouched.
            Self.controllerRegistry.removeAll { $0.vc == nil }
            autoreleasepool {
                for entry in Self.controllerRegistry {
                    guard let vc = entry.vc, vc !== self,
                          !vc.isOnScreen else { continue }
                    vc.tearDownViewTree()
                }
            }
        } else {
            // Hide trim is conditional: unconditional
            // half-trim on every hide geometrically
            // decayed engine caches to zero over ~50
            // appear/disappear rounds (1.0.44 log:
            // qp caches all 0, reappear cold queries
            // feeding compute p95). Short app switches
            // keep the warm caches (byte quotas still
            // cap residency); trim at most once a
            // minute, or immediately when headroom is
            // actually tight.
            let now = Date()
            let availMB = Double(
                os_proc_available_memory()) / 1_048_576
            if now.timeIntervalSince(
                    Self.lastHideTrimAt) > 60
                || availMB <= 96 {
                Self.lastHideTrimAt = now
                Engine.shared.trimCaches()
                VimeMLReranker.shared.trimPrefill()
                trimExpandPoolsToQuota()
            }
        }
        if !full || panel != .clipboard {
            ClipboardStore.shared.unload()
        }
        ArenaRelief.boundary()
    }

    /// Find the letters panel's 3D theme scenes
    /// (typewriter mechanism, Christmas overlay;
    /// same tree-walk shape as applyKeyStyleToTree)
    /// and shed them. Never force-load the view
    /// from a pressure callback.
    private func teardownThemeScenes() {
        guard viewTreeBuilt else { return }
        func walk(_ view: UIView) {
            if let mechanism = view
                as? TypewriterMechanismView {
                mechanism.teardownForMemoryPressure()
            } else if let christmas = view
                as? ChristmasSceneView {
                christmas.teardownForMemoryPressure()
            }
            view.subviews.forEach(walk)
        }
        walk(view)
    }

    /// Occupancy line for PerfLog, published by the gear
    /// panel before copying. Byte estimates are UTF-8 of
    /// keys+values; these caches are capped at 61 entries
    /// each, so anything beyond a few KB here means the
    /// cap logic broke, not normal growth.
    /// Expand pools are reuse, not a warehouse: a
    /// full-set grid (yi: 155 cells) grows the pool to
    /// its peak and it then sits resident (device
    /// candBtn 149 / views 640 after one expansion).
    /// Cap what stays pooled (MEMORY-MANAGEMENT.md
    /// quota) on hide AND on expand close, not just
    /// hide; the next expansion re-pools on demand.
    /// One pool-quota mechanism for every caller
    /// (hide/close keep 96 buttons warm; the arena
    /// sweep keeps a strip-sized 32 -- the sweep
    /// used to hand-roll its own button-only cap and
    /// never trimmed row/separator/sidebar pools).
    func trimExpandPoolsToQuota(
        buttonCap: Int = 96
    ) {
        guard !candidateExpanded else { return }
        // Pooled cells/separators are hidden subviews
        // of expandStack (manual frames): trimming
        // the pool array alone would leave the trimmed
        // views retained by the tree, defeating quota.
        if expandButtonPool.count > buttonCap {
            let excess = expandButtonPool.count - buttonCap
            expandButtonPool.suffix(excess).forEach {
                $0.removeFromSuperview()
            }
            expandButtonPool.removeLast(excess)
        }
        if expandSeparatorPool.count > 32 {
            let excess = expandSeparatorPool.count - 32
            expandSeparatorPool.suffix(excess).forEach {
                $0.removeFromSuperview()
            }
            expandSeparatorPool.removeLast(excess)
        }
        if expandSidebarPool.count > 16 {
            let excess = expandSidebarPool.count - 16
            expandSidebarPool.suffix(excess).forEach {
                $0.removeFromSuperview()
            }
            expandSidebarPool.removeLast(excess)
        }
    }

    func publishSubsystemStats() {
        PerfLog.currentViewCount = viewCount(view)
        let cloudBytes = cloudDictCandidates.reduce(0) {
            $0 + $1.text.utf8.count
        }
        PerfLog.subsystemLine =
            "subsys: llm \(llmCache.count)/\(llmCache.totalCost / 1024)KB"
            + " sentence \(llmSentenceCache.count)/\(llmSentenceCache.totalCost / 1024)KB"
            + " cloud \(cloudDictCandidates.count)/\(cloudBytes / 1024)KB"
            + " stripWidth \(stripWidthCache.count)"
            + " model \(VimeMLReranker.shared.debugState)"
            + " urlCacheMem \(URLCache.shared.currentMemoryUsage / 1024)KB"
        let bgImage = backgroundImageView.image
        let bgBitmapKB = bgImage?.cgImage.map {
            $0.bytesPerRow * $0.height / 1024
        } ?? 0
        PerfLog.ownersLine = PerfLog.formatOwners(
            bgOn: bgImage != nil,
            bgBitmapKB: bgBitmapKB,
            bgLayerAttached:
                backgroundImageView.superview != nil,
            viewCount: PerfLog.currentViewCount,
            modelState: VimeMLReranker.shared.debugState,
            treesBuilt: Self.controllerRegistry
                .filter { $0.vc?.viewTreeBuilt == true }
                .count,
            poolButtons: expandButtonPool.count
                + expandSeparatorPool.count
                + expandSidebarPool.count,
            stripButtons: stripButtons.count,
            skeletonVCs: Self.controllerRegistry
                .filter { $0.vc != nil
                    && $0.vc?.viewTreeBuilt != true }
                .count,
            dictIndex: LibimeBridge.shared.dictVersion,
            rerankThreads: PerfLog.rerankThreadCount,
            engine: LibimeBridge.shared.engineTag)
    }

    override func viewWillDisappear(_ animated: Bool) {
        // Insurance for a slider drag interrupted by hiding
        // the keyboard without a touch-up: persist the
        // in-memory intensity if it never got committed.
        if abs(hapticIntensity - Settings.hapticIntensity) > 0.001 {
            Settings.hapticIntensity = hapticIntensity
        }
        leavesView.stop()
        catView.stop()
        Engine.shared.flushLearning()
        LibimeBridge.shared.flushLearning()
        // Unified reclaim (see trimMemory): llm/sentence/
        // cloud caches + tasks, strip widths, engine warm
        // trim, prefill+zero KV, clipboard unload, arena.
        trimMemory(full: false)
        pendingPaste = nil
        dismissResetPopup()
        super.viewWillDisappear(animated)
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        if let pasteboardObserver {
            NotificationCenter.default.removeObserver(
                pasteboardObserver)
            self.pasteboardObserver = nil
        }
        // The system may retain this controller for the
        // host app's next session instead of deiniting
        // it; shed the view tree now, rebuild on the
        // next appear. Done last so every cleanup
        // above still sees the built tree.
        isOnScreen = false
        // Drain teardown temporaries before relief
        // (see shedOther note): relief while the
        // autoreleased tree pieces are still live
        // returns nothing, and the next appear's
        // rebuild steps allocated +4.0MB into a fresh
        // segment every round (1.0.25 device log).
        autoreleasepool {
            tearDownViewTree()
        }
        ArenaRelief.boundary()
        // UIKit/CA deferred releases (layer backing,
        // animation teardown) land after this
        // runloop, past both the drain and the relief
        // above; one settled relief next runloop,
        // before the next appear rebuilds over those
        // pages. Harmless if already re-shown: relief
        // only returns free pages. The lifecycle stamp
        // (existing 12-entry ring) prices whether the
        // step now stops at hide instead of ratcheting
        // per round.
        DispatchQueue.main.async { [weak self] in
            ArenaRelief.boundary()
            if self?.isOnScreen != true {
                PerfLog.recordLifecycle(
                    "teardownSettled")
            }
        }
        // Recorded so a footprint spike at the next
        // controller's viewDidLoad can be attributed
        // (disappear teardown vs allocation between
        // controllers); without it the ring jumped
        // appear -> next load with no boundary.
        PerfLog.recordLifecycle("viewWillDisappear")
    }

    /// Same work the clipboard timer tick did before.
    private func pollClipboard() {
        ClipboardStore.shared.captureIfChanged(hasFullAccess: hasFullAccess)
        checkPendingPaste()
        if panel == .clipboard {
            clipboardPanel?.hasFullAccess = hasFullAccess
            clipboardPanel?.reload()
        }
    }

    private func hostContextFingerprint() -> String? {
        guard let before = textDocumentProxy
                .documentContextBeforeInput,
              let after = textDocumentProxy
                .documentContextAfterInput
        else { return nil }
        // Fingerprint only needs the neighbourhood
        // of the cursor; storing the whole host
        // document per retained controller (x15)
        // was unbounded resident text.
        return String(before.suffix(128))
            + "\u{1}" + String(after.prefix(128))
    }

    func captureComposingHostContext() {
        composingHostContext = hostContextFingerprint()
    }

    /// Drop a composition whose host field/cursor is no
    /// longer the one it was composed in. Never commits:
    /// inserting the pick into a different field is the
    /// failure this prevents.
    private func validateComposingHostContext() {
        guard !buffer.isEmpty,
              let expected = composingHostContext,
              let now = hostContextFingerprint(),
              now != expected
        else { return }
        buffer = ""
        resetComposingPicks()
        candidates = []
        candidatesBuffer = nil
        candidateExpanded = false
        expandFilterConsumed = 0
        expandFilterSyllable = ""
        expandFilterSyllableIndex = -1
        composingHostContext = nil
        assocSuggestions = []
        llmMarkedWords = []
        assocLearnedCount = 0
        lastCommittedWord = ""
        if viewTreeBuilt {
            updateComposingPreview()
            refreshTopBar()
        }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        // Cursor may have moved; the cached context is stale.
        cachedContextBefore = nil
        if !suppressHostContextCheck {
            validateComposingHostContext()
        }
        // Every host text change is typing activity for
        // idle-relief purposes and arms the sweep: relief
        // used to arm only from the Chinese candidate
        // path, panel switches and picks, so an English/
        // digits/punctuation session (or a session ending
        // in host deletes) never swept and the arena sat
        // at its peak. Arm-once + lastKeyAt gate inside
        // scheduleIdleArenaRelief keeps this off the
        // typing path (one nil check per change).
        lastKeyAt = Date()
        scheduleIdleArenaRelief()
        // Message sent / field cleared: the association bar
        // belongs to the text that was there. Without this
        // it kept showing continuations of a sent sentence
        // over an empty input (device: after sending
        // "...不能是一个东西啊" the bar still offered
        // 到底/显/彼此间的距离◆/间隔的距离). Our own commits
        // leave non-empty context, so they never trip this.
        if buffer.isEmpty, !assocSuggestions.isEmpty,
           (textDocumentProxy.documentContextBeforeInput
                ?? "").isEmpty {
            assocSuggestions = []
            llmMarkedWords = []
            assocLearnedCount = 0
            lastCommittedWord = ""
            invalidateLLMPrediction()
            if viewTreeBuilt { refreshTopBar() }
        }
        if viewTreeBuilt, !englishSuggestions.isEmpty,
           chineseMode
            || !(textDocumentProxy
                .documentContextBeforeInput ?? "")
                .hasSuffix(englishPrefix) {
            updateEnglishSuggestions()
        }
        // May fire before first appear (tree not built);
        // returnButton is nil then, title set on appear.
        guard viewTreeBuilt else { return }
        updateReturnKeyTitle()
    }

}
