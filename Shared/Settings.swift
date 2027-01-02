import Foundation

/// User settings shared between the host app and the keyboard
/// through the App Group suite. Settings UI lives in the host
/// app (keyboard height / haptics stay in the gear panel);
/// both sides read and write through here.
///
/// The keyboard reads cached values only: refresh() runs when
/// the keyboard appears, never on the per-key path. Writes
/// update the cache immediately.
enum Settings {
    /// BariStore appends the team identifier to the app group
    /// when resigning (group.com.bianyuan.shuangpin.<TEAM>),
    /// so probe candidates derived from our bundle id and
    /// keep the first whose container actually exists.
    static let groupID: String? = {
        PerfLog.appGroupCandidates().first {
            FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: $0) != nil
        }
    }()

    static var defaults: UserDefaults {
        if let groupID, let suite = UserDefaults(suiteName: groupID) {
            return suite
        }
        return .standard
    }

    private static let migratedKeys = [
        "cloud_candidates", "local_rerank_v2",
        "falling_leaves", "falling_leaves_style",
        "cat_paw", "cat_paw_style", "cat_paw_mode",
        "kb_height", "haptic_intensity",
        "color_primary", "color_candidate", "color_key",
        "kb_bg_enabled", "kb_bg_dim",
        // Dictionary/model/learning state moved to the
        // shared suite with the files (SharedContainer):
        // the app writes dict_versions/active_dict_id and
        // vimeml_model_version, the keyboard reads them to
        // notice updates on appear.
        "active_dict_id", "dict_versions",
        "vimeml_model_version",
        "user_last_learned", "bigram_counts",
    ]

    /// One-time copy of pre-App-Group settings from the
    /// keyboard's standard defaults into the shared suite.
    /// Old values are kept, not deleted; a key already in the
    /// suite (set from the app) always wins.
    static func migrateIfNeeded() {
        // Keyboard only: the legacy values live in the
        // keyboard's standard defaults. Running this in the
        // host app (whose standard defaults never held them)
        // must not set the done-marker before the keyboard
        // has had its chance to copy.
        guard groupID != nil,
              SharedContainer.isKeyboardProcess else { return }
        let suite = defaults
        // Done-marker: without it every appearance walked
        // all migrated keys (including the then-suite-
        // resident bigram table) just to find them present.
        // It also stops a stale standard-defaults copy from
        // resurrecting keys later deleted from the suite
        // (bigram_counts / user_last_learned moved to files).
        guard !suite.bool(forKey: "settings_migrated_v1")
        else { return }
        for key in migratedKeys where suite.object(forKey: key) == nil {
            if let value = UserDefaults.standard.object(forKey: key) {
                suite.set(value, forKey: key)
            }
        }
        suite.set(true, forKey: "settings_migrated_v1")
    }

    // MARK: - Cached values (keyboard per-key path)

    private static var cache: [String: Any] = [:]
    private static var cacheLoaded = false
    /// Cache is read on candidate/background queues and
    /// written on the main thread (panel sliders, host
    /// app); every access takes this lock. Held only
    /// for dictionary reads/writes, never across suite
    /// IO except the refresh snapshot swap.
    private static let cacheLock = NSLock()

    /// Keys the keyboard reads through the cache. The rest
    /// of migratedKeys (dict_versions, ...) are read
    /// directly where needed; bigram_counts /
    /// user_last_learned are learning-directory files now
    /// and no longer live in the suite at all.
    private static let cachedKeys = [
        "input_mode", "quanpin_layout",
        "shuangpin_scheme", "fuzzy_pinyin",
        "cloud_candidates", "local_rerank_v2",
        "falling_leaves", "falling_leaves_style",
        "cat_paw", "cat_paw_style", "cat_paw_mode",
        "kb_height", "haptic_intensity",
        "color_primary", "color_candidate", "color_key",
        "kb_bg_enabled", "kb_bg_dim",
        "personal_learning", "kb_theme", "key_sound",
        "key_sound_choice", "key_sound_volume",
    ]

    /// Reload the cache from the suite. Cheap (six keys);
    /// call on keyboard appear / app settings display.
    static func refresh() {
        migrateIfNeeded()
        let suite = defaults
        var fresh: [String: Any] = [:]
        for key in cachedKeys {
            if let value = suite.object(forKey: key) {
                fresh[key] = value
            }
        }
        cacheLock.lock()
        cache = fresh
        cacheLoaded = true
        cacheLock.unlock()
    }

    private static func cached(_ key: String) -> Any? {
        cacheLock.lock()
        let loaded = cacheLoaded
        let value = cache[key]
        cacheLock.unlock()
        if !loaded {
            refresh()
            cacheLock.lock()
            defer { cacheLock.unlock() }
            return cache[key]
        }
        return value
    }

    private static func write(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        cacheLock.lock()
        cache[key] = value
        cacheLoaded = true
        cacheLock.unlock()
    }

    /// Input method: "shuangpin" （双拼） or "quanpin"
    /// （拼音， full pinyin). Default shuangpin so an
    /// over-install never silently switches the user's
    /// keyboard; quanpin is opt-in from the host app.
    static var inputMode: String {
        get {
            cached("input_mode") as? String == "quanpin"
                ? "quanpin" : "shuangpin"
        }
        set {
            write(newValue == "quanpin" ? "quanpin" : "shuangpin",
                  "input_mode")
        }
    }

    /// Quanpin keyboard layout: "full" （全键盘） or
    /// "nine_grid" （九宫格）. Quanpin only -- shuangpin
    /// never enters the nine-grid; the keyboard gates
    /// on inputMode, so switching modes keeps the
    /// layout preference for the return trip.
    /// Default full: an over-install never changes
    /// the user's keyboard shape unasked.
    static var quanpinLayout: String {
        get {
            cached("quanpin_layout") as? String
                == "nine_grid" ? "nine_grid" : "full"
        }
        set {
            write(newValue == "nine_grid"
                      ? "nine_grid" : "full",
                  "quanpin_layout")
        }
    }

    /// Direct in-keyboard switch cycle (long-press
    /// the 中英 toggle): 双拼全键盘 -> 拼音全键盘 ->
    /// 拼音九宫格 -> 双拼. Pure so the cycle is
    /// unit-tested; the keyboard writes the result
    /// back through inputMode/quanpinLayout.
    static func nextInputLayout(
        mode: String, layout: String
    ) -> (mode: String, layout: String) {
        if mode != "quanpin" {
            return ("quanpin", "full")
        }
        if layout != "nine_grid" {
            return ("quanpin", "nine_grid")
        }
        return ("shuangpin", "full")
    }

    /// Shuangpin scheme id ("natural" = 自然码， the only
    /// scheme today). Stored and cached now so the host
    /// app's scheme picker has somewhere to write; the
    /// engine consumes it when more schemes land.
    static var shuangpinScheme: String {
        get { cached("shuangpin_scheme") as? String ?? "natural" }
        set { write(newValue, "shuangpin_scheme") }
    }

    /// Fuzzy-pinyin （模糊音） option ids enabled for
    /// quanpin, stored comma-joined. Default empty (all
    /// off): exact readings only. Jianpin initials
    /// already fold zh/ch/sh to z/c/s regardless; these
    /// switches govern whole-word / mixed / tail lanes.
    /// Ids: zh_z, ch_c, sh_s, an_ang, en_eng, in_ing,
    /// l_n, f_h, r_l.
    static var fuzzyPinyin: Set<String> {
        get {
            Set((cached("fuzzy_pinyin") as? String ?? "")
                .split(separator: ",").map(String.init))
        }
        set {
            write(newValue.sorted().joined(separator: ","),
                  "fuzzy_pinyin")
        }
    }

    // Default on: only an explicit off disables.
    static var cloudCandidates: Bool {
        get { cached("cloud_candidates") as? Bool ?? true }
        set { write(newValue, "cloud_candidates") }
    }

    /// Default off since the upstream-original
    /// switch (2026-12-27): candidate order is
    /// upstream libime order, no second scoring.
    /// New key so a stored fork-era "on" does not
    /// silently keep reranking; re-enabling in
    /// settings writes the new key.
    static var localRerank: Bool {
        get { cached("local_rerank_v2") as? Bool ?? false }
        set { write(newValue, "local_rerank_v2") }
    }

    /// Personal learning (input + clipboard words,
    /// local only). Default on; keyboard reads the
    /// same cached key before recording.
    static var personalLearning: Bool {
        get { cached("personal_learning") as? Bool ?? true }
        set { write(newValue, "personal_learning") }
    }

    static var fallingLeaves: Bool {
        get { cached("falling_leaves") as? Bool ?? false }
        set { write(newValue, "falling_leaves") }
    }

    static var fallingLeavesStyle: String {
        get { cached("falling_leaves_style") as? String ?? "maple" }
        set { write(newValue, "falling_leaves_style") }
    }

    // Default on: the user asked for the cat; only an
    // explicit off in the host app disables it.
    static var catPaw: Bool {
        get { cached("cat_paw") as? Bool ?? true }
        set { write(newValue, "cat_paw") }
    }

    static var catPawStyle: String {
        get { cached("cat_paw_style") as? String ?? "orange" }
        set { write(newValue, "cat_paw_style") }
    }

    // "pat" (reach out and pat the key, default) or
    // "sign" (raise a sign showing the pressed key).
    static var catPawMode: String {
        get { cached("cat_paw_mode") as? String ?? "pat" }
        set { write(newValue, "cat_paw_mode") }
    }

    /// 0 = unset (caller applies its default).
    static var keyboardHeight: Double {
        get { (cached("kb_height") as? NSNumber)?.doubleValue ?? 0 }
        set { write(newValue, "kb_height") }
    }

    static var hapticIntensity: Double {
        get { (cached("haptic_intensity") as? NSNumber)?.doubleValue
            ?? 0.75 }
        set { write(newValue, "haptic_intensity") }
    }

    /// Key-press sound, decoupled from the theme
    /// (user 2027-01-02): "off", a fixed sample
    /// type ("typeball" / "typewriter" / "bell")
    /// that plays under every theme, or "theme"
    /// to follow the pack's declaration. Default
    /// "theme" so existing installs sound as
    /// before until the user picks; the 1.0.174
    /// on/off switch migrates: off stays off.
    static let keySoundChoices = [
        "theme", "typeball", "typewriter",
        "bell", "off",
    ]
    static var keySoundChoice: String {
        get {
            if let choice = cached("key_sound_choice")
                as? String,
               keySoundChoices.contains(choice) {
                return choice
            }
            return cached("key_sound") as? Bool == false
                ? "off" : "theme"
        }
        set {
            write(keySoundChoices.contains(newValue)
                      ? newValue : "theme",
                  "key_sound_choice")
        }
    }

    /// Key-sound volume scale 0...1, applied on
    /// top of the resolved sample's level (fixed
    /// choice or theme declaration alike).
    /// Default 1 = as shipped.
    static var keySoundVolume: Double {
        get {
            min(1, max(0,
                (cached("key_sound_volume") as? NSNumber)?
                    .doubleValue ?? 1))
        }
        set { write(min(1, max(0, newValue)),
                    "key_sound_volume") }
    }

    private static func writeOptional(_ value: String?,
                                      _ key: String) {
        if let value {
            write(value, key)
        } else {
            defaults.removeObject(forKey: key)
            cacheLock.lock()
            cache[key] = nil
            cacheLoaded = true
            cacheLock.unlock()
        }
    }

    /// Custom keyboard colours as "#RRGGBB" hex, nil =
    /// system default (adapts to light/dark). Three
    /// independent colours: primary = composing pinyin
    /// + first candidate, candidate = the rest of the
    /// candidate/association text, key = keycap glyphs.
    static var colorPrimaryHex: String? {
        get { cached("color_primary") as? String }
        set { writeOptional(newValue, "color_primary") }
    }

    static var colorCandidateHex: String? {
        get { cached("color_candidate") as? String }
        set { writeOptional(newValue, "color_candidate") }
    }

    static var colorKeyHex: String? {
        get { cached("color_key") as? String }
        set { writeOptional(newValue, "color_key") }
    }

    /// Keyboard background image (downsampled file in
    /// the shared container, KeyboardBackground). Off
    /// by default; clearing deletes the file and the
    /// keyboard releases the image + restores glass.
    static var keyboardBackgroundEnabled: Bool {
        get { cached("kb_bg_enabled") as? Bool ?? false }
        set { write(newValue, "kb_bg_enabled") }
    }

    /// Keyboard theme id: "default" (Liquid Glass)
    /// or "typewriter" （复古打字机）. Unknown values
    /// fall back to default so a future theme id
    /// never leaves an old build unstyled.
    static func normalizedTheme(_ raw: String?) -> String {
        // Any well-formed id sticks: downloaded theme
        // packs (manifest kind theme-pack) add ids
        // without an app update. A missing/invalid
        // pack falls back at render time, not here.
        guard let raw, ThemeStore.isValidID(raw)
        else { return "default" }
        return raw
    }

    static var keyboardTheme: String {
        get { normalizedTheme(cached("kb_theme") as? String) }
        set { write(normalizedTheme(newValue), "kb_theme") }
    }

    /// Dim overlay strength over the background image
    /// (0...0.6), readability floor for candidate and
    /// keycap text.
    static var keyboardBackgroundDim: Double {
        get {
            (cached("kb_bg_dim") as? NSNumber)?.doubleValue
                ?? 0.25
        }
        set { write(min(0.6, max(0, newValue)), "kb_bg_dim") }
    }

    // MARK: - Pending requests (app -> keyboard)
    //
    // Fallback only, for when the App Group container is
    // unavailable: dictionary/model files then still live
    // in the keyboard container, so the app sets a request
    // flag and the keyboard executes it on next appear.
    // With the group available the app installs directly
    // into the shared container and these stay unset
    // (bulk clipboard import still uses its flag: clipboard
    // history remains keyboard-private).

    static var pendingDictionaryUpdate: Bool {
        get { defaults.bool(forKey: "pending_dict_update") }
        set { defaults.set(newValue, forKey: "pending_dict_update") }
    }

    static var pendingModelDownload: Bool {
        get { defaults.bool(forKey: "pending_model_download") }
        set { defaults.set(newValue, forKey: "pending_model_download") }
    }

    static var pendingBulkImport: [String] {
        get { defaults.stringArray(forKey: "pending_bulk_import") ?? [] }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: "pending_bulk_import")
            } else {
                defaults.set(newValue, forKey: "pending_bulk_import")
            }
        }
    }
}
