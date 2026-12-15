import CryptoKit
import Darwin
import Foundation
import SQLite3

extension Notification.Name {
    /// Posted (main queue) after the async overlay load in Engine
    /// init lands and dictionaryGeneration bumps. The generation
    /// alone only affects the next flush/tap/keystroke; without
    /// this, candidates already on screen stay computed against
    /// the pre-overlay dictionary until the user interacts.
    static let dictionaryOverlayLoaded =
        Notification.Name("shuangpin.dictionaryOverlayLoaded")
}

struct Candidate {
    /// Which lane produced this candidate. The model rerank
    /// must know: a correction guess (fuzzy whole word or
    /// corrected beam sentence) may only reorder against
    /// other correction guesses, never cross exact / clean
    /// beam candidates. Without the lane, strong left
    /// context let the model refund the whole correction
    /// penalty (2600 = 13 log units at weight 200) and
    /// guessed typos displaced what was actually typed
    /// (tsle: 他了/她了/贴了/塌了 over exact 通了).
    enum Source {
        case exact
        case beamClean
        case fuzzy
        case corrected
        /// Cloud dictionary candidate (云端词库候选):
        /// queried from the server lexicon and merged
        /// into the strip. Not cloud LLM association
        /// (green star) and not local model association
        /// (blue diamond); the yellow cloud marker in
        /// the UI keys off this case, so provenance
        /// must survive every merge/reorder.
        case cloudDict
        var isCorrection: Bool {
            self == .fuzzy || self == .corrected
        }
    }
    let text: String
    /// How many code letters selecting this candidate consumes.
    let consumed: Int
    let score: Int
    var source: Source = .exact
}

/// One cloud dictionary in the catalog hosted at jtcdm.xyz/shuangpin/.
/// The app package ships without any dictionary; dictionaries are imported
/// on demand and can be maintained server-side without an app update.
struct CloudDictionary: Codable {
    let id: String
    let name: String
    let version: String
    let url: String
    let sha256: String
    let bytes: Int
    let entries: Int
    let description: String?
    /// nil/"base" = standalone dictionary DB; "addon" = small patch
    /// package merged into the active base dictionary (hot update).
    let kind: String?
    var isAddon: Bool { kind == "addon" }
    /// Incremental updates: small JSON patches chained from an older
    /// version to this one, so updating never re-downloads the full DB.
    let patches: [DictionaryPatch]?
}

struct DictionaryPatch: Codable {
    let from: String
    let to: String
    let url: String
    let sha256: String
    let bytes: Int
}

private struct PatchPayload: Codable {
    let from: String
    let to: String
    let upserts: [[String]]   // [code, word, score]
    let deletes: [[String]]   // [code, word]
    /// Dual-key rows for quanpin: [code, word, pinyin,
    /// initials] for upserts whose pinyin is known.
    /// Optional and additive: older builds decode the
    /// payload ignoring this field and merge the
    /// three-column rows exactly as before (their
    /// quanpin simply does not see addon words), so a
    /// dual-key pack never breaks an old install.
    var dual: [[String]]? = nil
}

/// Local record of one addon pack merged into a base DB: the addon
/// rows themselves plus the base rows they displaced ("shadow").
/// Keeping both is what makes updates truly incremental:
/// - an addon update downloads only the patch between addon
///   versions; deleting an addon row restores its shadow base row
///   instead of deleting the word outright;
/// - a base patch only has to restore addon rows it touched and
///   refresh their shadows, the addon stays 已最新;
/// - a full base re-download re-merges these saved rows locally,
///   without downloading the addon package again.
/// Saved as dicts/<addonID>.addon.json, written only after the DB
/// swap that it describes has succeeded. Installs from before this
/// existed have no state file: their next addon update falls back
/// to one full addon download, which then creates the state.
private struct AddonState: Codable {
    var addonID: String
    /// Addon version `rows` represents.
    var version: String
    /// Base dictionary the rows/shadows were merged into.
    var baseID: String
    var baseVersion: String
    var rows: [[String]]    // [code, word, score] or 5-col dual rows
    var shadow: [[String]]  // displaced base rows, same shape
}

private struct DictionaryCatalog: Codable {
    let dictionaries: [CloudDictionary]
}

/// Bounded memo cache keyed by string. When full it drops the oldest
/// half of its entries instead of being wiped completely, so a busy
/// session never falls off a cliff back to all-cold lookups. Purely a
/// memo: eviction can only cost time, never change a result.
/// Internal (not private): QuanpinEngine shares this
/// mechanism under the unified memory budget instead
/// of bare dictionaries with cliff eviction.
struct HalfEvictingCache<Key: Hashable, Value> {
    // Cost is computed once at insert and stored with the
    // value: eviction used to re-run costOf (a reduce over
    // every row string) for each evicted entry, on whichever
    // keystroke happened to cross the bound.
    private var storage: [Key: (value: Value, cost: Int)] = [:]
    /// Insertion order. May hold stale or duplicate keys (after
    /// removals); eviction and compaction tolerate that.
    private var order: [Key] = []
    private let limit: Int
    /// Byte-cost bound on top of the entry bound: row-list
    /// values vary from empty to hundreds of strings, so a
    /// count-only limit let the caches fill to tens of MB
    /// over a long typing session (mem 26 -> 65MB in 550
    /// keys). Cost is estimated per value at insert.
    private let byteLimit: Int
    private let costOf: (Value) -> Int
    private let keyCost: (Key) -> Int
    private(set) var totalCost = 0

    init(limit: Int, byteLimit: Int = 1_000_000,
         keyCost: @escaping (Key) -> Int,
         costOf: @escaping (Value) -> Int = { _ in 64 }) {
        self.limit = limit
        self.byteLimit = byteLimit
        self.keyCost = keyCost
        self.costOf = costOf
    }

    var count: Int { storage.count }

    subscript(key: Key) -> Value? {
        get { storage[key]?.value }
        set {
            guard let newValue else {
                if let old = storage.removeValue(forKey: key) {
                    totalCost -= old.cost
                }
                return
            }
            if let old = storage[key] {
                totalCost -= old.cost
            } else {
                if storage.count >= limit
                    || totalCost >= byteLimit {
                    evictOldestHalf()
                }
                order.append(key)
                if order.count > limit * 2 { compactOrder() }
            }
            let cost = costOf(newValue) + keyCost(key)
            storage[key] = (newValue, cost)
            totalCost += cost
        }
    }

    mutating func removeAll() {
        storage = [:]
        order = []
        totalCost = 0
    }

    /// Key-predicate variant (quanpin learning
    /// invalidation keys on the cached buffer).
    mutating func removeAll(whereKey shouldRemove: (Key) -> Bool) {
        for key in storage.keys.filter(shouldRemove) {
            if let old = storage.removeValue(forKey: key) {
                totalCost -= old.cost
            }
        }
    }

    mutating func removeAll(where shouldRemove: (Value) -> Bool) {
        let doomed = storage.filter {
            shouldRemove($0.value.value)
        }.map { $0.key }
        for key in doomed {
            if let old = storage.removeValue(forKey: key) {
                totalCost -= old.cost
            }
        }
    }

    /// Drop the oldest half (keyboard hide / pressure):
    /// keeps the warm half, returns the rest to the arena
    /// for malloc_zone_pressure_relief to hand back.
    mutating func trimHalf() {
        // Halve what is actually resident, not the limit:
        // most caches sit below limit/2 in a long session
        // (seg 360/1500, corr 255/1000 in the 2026-12-15
        // mem 55.3 log), so evicting down to limit/2 was
        // a no-op and the sweep returned nothing.
        evictOldestHalf(target: storage.count / 2,
                        byteTarget: totalCost / 2)
        // Rebuild storage/order at the trimmed size:
        // dictionary buckets and the order array keep
        // their peak capacity after eviction, so a cache
        // that once filled stayed allocated at peak for
        // the process lifetime (long-session arena
        // retention). Hide/pressure is not the hot path.
        storage = Dictionary(
            uniqueKeysWithValues: storage.map { ($0.key, $0.value) })
        order = Array(order)
    }

    private mutating func evictOldestHalf(
        target: Int? = nil, byteTarget: Int? = nil
    ) {
        let target = target ?? limit / 2
        let byteTarget = byteTarget ?? byteLimit / 2
        var consumed = 0
        while (storage.count > target || totalCost > byteTarget),
              consumed < order.count {
            let key = order[consumed]
            if let old = storage.removeValue(forKey: key) {
                totalCost -= old.cost
            }
            consumed += 1
        }
        if consumed > 0 {
            order = Array(order.dropFirst(consumed))
        }
    }

    private mutating func compactOrder() {
        var seen = Set<Key>()
        var kept: [Key] = []
        for key in order.reversed()
        where storage[key] != nil && seen.insert(key).inserted {
            kept.append(key)
        }
        order = kept.reversed()
    }
}

extension HalfEvictingCache where Key == String {
    init(limit: Int, byteLimit: Int = 1_000_000,
         costOf: @escaping (Value) -> Int = { _ in 64 }) {
        self.init(limit: limit, byteLimit: byteLimit,
                  keyCost: { $0.utf8.count }, costOf: costOf)
    }
}

/// A memoized candidate list plus everything its computation read from
/// the user's learning state, so learning a word only drops the entries
/// that could actually have changed (hash values; a collision can only
/// cause an unneeded recompute, never a stale result).
private struct CachedCandidates {
    let result: [Candidate]
    /// Words whose personal boost was consulted.
    let words: Set<Int>
    /// Previous words whose bigram row was consulted.
    let prevs: Set<Int>
    /// Codes whose learned phrases were consulted.
    let codes: Set<Int>
    /// Earliest time a consulted word's recency factor changes.
    let expiry: TimeInterval
}

/// Natural-code double pinyin engine backed by an imported SQLite dictionary.
/// Codes are two letters per syllable, so a buffer splits cleanly into pairs.
final class Engine {
    static let shared = Engine()

    private var db: OpaquePointer?
    /// Addon overlay index: hashes of overlay rows plus the
    /// shadow base frequency for rows that displaced a base
    /// row (missing = new addon word, neutral floor below).
    /// A collision only mis-labels one row.
    ///
    /// Resident shape is the memory-mapped overlay-index.bin
    /// (sorted Int64 hashes, then sorted hash/score pairs)
    /// searched in place: the old Set<Int> + [Int: Int] heap
    /// copy cost ~4MB resident for data that already existed
    /// sorted on disk. Mapped clean pages are purgeable and
    /// do not count as heap footprint. Binary search is ~18
    /// unaligned loads versus a hash probe; contains runs
    /// per candidate row, and 18 simple compares is tens of
    /// nanoseconds against the ~0.02ms row queries around
    /// it. The heap fallback only exists when the index
    /// file could not be written/mapped after a rebuild.
    private struct OverlayIndex {
        var data: Data?
        var hashCount = 0
        var frequencyCount = 0
        var fallbackHashes: Set<Int> = []
        var fallbackFrequency: [Int: Int] = [:]

        var count: Int {
            data != nil ? hashCount : fallbackHashes.count
        }
        var isEmpty: Bool { count == 0 }
        var mappedBytes: Int { data?.count ?? 0 }

        func contains(_ hash: Int) -> Bool {
            guard let data else {
                return fallbackHashes.contains(hash)
            }
            return data.withUnsafeBytes { raw in
                var lo = 0
                var hi = hashCount - 1
                while lo <= hi {
                    let mid = (lo + hi) / 2
                    let entry = Int(bitPattern: UInt(
                        raw.loadUnaligned(
                            fromByteOffset: 24 + mid * 8,
                            as: UInt64.self).littleEndian))
                    if entry == hash { return true }
                    if entry < hash { lo = mid + 1 }
                    else { hi = mid - 1 }
                }
                return false
            }
        }

        func frequency(_ hash: Int) -> Int? {
            guard let data else {
                return fallbackFrequency[hash]
            }
            let base = 24 + hashCount * 8
            return data.withUnsafeBytes { raw in
                var lo = 0
                var hi = frequencyCount - 1
                while lo <= hi {
                    let mid = (lo + hi) / 2
                    let offset = base + mid * 12
                    let entry = Int(bitPattern: UInt(
                        raw.loadUnaligned(
                            fromByteOffset: offset,
                            as: UInt64.self).littleEndian))
                    if entry == hash {
                        return Int(Int32(bitPattern:
                            raw.loadUnaligned(
                                fromByteOffset: offset + 8,
                                as: UInt32.self).littleEndian))
                    }
                    if entry < hash { lo = mid + 1 }
                    else { hi = mid - 1 }
                }
                return nil
            }
        }
    }
    private var overlay = OverlayIndex()
    /// Neutral frequency for an addon word with no base row.
    /// Measured on the merged dictionary (base 2026.12.14.1 +
    /// adult/poetry/adult-plus/expand, 163583 overlay keys,
    /// only 12851 with a base shadow): base 2-syllable rows
    /// have median score 3925 and per-code top-1 median 4115,
    /// so the old 4000 floor sat above the common word for
    /// 42% of 2-syllable codes -- an addon-only word the user
    /// never picked ranked first for 1323 codes (2.35%) and
    /// in the exact top 5 for 7.4%. At 3300 addon-first drops
    /// to 0.31% of codes and the merged-dictionary eval
    /// improves top1 169->171, top5 215->216 of 235; 3500
    /// keeps that eval (171/216) with addon-first at 0.70%,
    /// so addon words step back without sinking too far:
    /// typed in full one still shows in the top 10 for at
    /// least 97.9% of codes that have one (the 3300 figure;
    /// a higher floor only ranks it higher), and one pick
    /// then learns it up. Addon packs supplement; they do
    /// not outrank daily words.
    private static let neutralFrequency = 3500
    /// One word boundary in beam scoring (frequency - boundary
    /// per word). This is a fitted constant, not a derived
    /// bound: a split path (f1+f2-boundary+bonuses, where each
    /// word can also carry up to +2000 codeBoost and up to
    /// 2600 of collocation/bigram bonus) competes against a
    /// long-word path whose frequency can be as low as the
    /// 3500 floor, so no single value makes splitting "never
    /// pay". 9750 (raised from 9500, 2026-12-14): blind
    /// sentence set composed from dictionary words (736
    /// samples, no user examples) top1 377->384, top5
    /// 77.0%->77.6%; eval set unchanged 171/216. 9500 was
    /// fitted on the merged dictionary with a
    /// 40-sentence sample (2026-12-11, local simulation):
    /// top-1 exact segmentation 10/40 at the old 4500 (which
    /// made diyigekw come out as 地一个夸, each extra word
    /// netting +2000-3000), 30/40 at 9500, diyigekw/diyipirf
    /// both start with 第一 at 9500. Known cost: it biases
    /// toward fewer, longer words — two daily words
    /// (5700+5700) lose to a 4200 long entry by 2300 — the
    /// same bias the old flat -8500 had, slightly stronger.
    private static let boundaryCost = 9750
    /// Collocation bonus per word boundary: a quarter of the
    /// pair entry's frequency, capped. Combined collocation +
    /// user-bigram bonus over a whole sentence is capped too,
    /// so overlapping pairs (地一 + 一个) cannot double-count
    /// their way past the boundary cost.
    private static let collocationCap = 1000
    private static let sentenceBonusCap = 2000
    /// Gram collocation in beam decoding (octagram shape:
    /// the pairing evidence enters the total score while
    /// decoding, not as a rerank rescue). When no
    /// dictionary collocation fired for a joined 3/4-char
    /// pair, an attested wanxiang gram fragment pays
    /// min(fragment * 600, collocationCap); an unattested
    /// pair pays a 200 non-collocation penalty. Common
    /// combinations that are not dictionary entries
    /// (乌鸡卷/鸡卷: no row in base or any addon) used to
    /// score 0 here, so raw frequency decided and
    /// 无机卷 beat 乌鸡卷; gram evidence only reached
    /// the rerank, which cannot rescue a candidate the
    /// beam never generated. Offline sweep (merged
    /// dictionary + gram table, 235 eval + 129 typo
    /// inject): shipped top1 172 top5 217 inject-top5
    /// 84; weight 600 + penalty 200 top1 180 top5 216
    /// inject-top5 90, 乌鸡卷 first; weight 800 no
    /// penalty top1 179; paying even when a dictionary
    /// collocation fired cost top5. No gram file
    /// installed: fragmentScore is nil and behaviour is
    /// unchanged. One mmap probe per unique pair
    /// (pairMemo), no heap growth.
    private static let gramCollocationWeight = 600
    private static let gramNonCollocationPenalty = 200
    /// Segment-correction penalty, same as whole-word fuzzy.
    /// Eval sweep (tools/eval_rank.py --inject, 129 inject
    /// samples syl3-6 plus 4 targeted exact>=5): 1500 recovers
    /// 93/129 but puts a corrected sentence in the clean top 5
    /// for 130/234 and drops clean top5 hits to 210; 4000
    /// recovers 60/129 with zero clean pollution; 2600
    /// recovers 78/129 (syl3 9/16, syl4 7/8), clean top1/top5
    /// unchanged at 171/215.
    private static let correctionPenalty = 2600
    /// Correction gates, both at the penalty: a corrected
    /// sentence trailing the clean reference by more than the
    /// penalty would lose even with the penalty refunded, so
    /// the typo hypothesis is not credible enough to displace
    /// anything. Merge gate: corrected sentences join the beam
    /// lane only when cleanBest - correctedBest <= this.
    /// Sweep 1000/1500/2000/2600/3000/none: clean
    /// corrected-in-top5 4/9/9/10/15/15 of 234, inject
    /// recovery 74/75/77/78/78/78 of 129 -- 2600 is the knee
    /// (pollution 15 -> 10, recovery unchanged).
    private static let correctionMergeGap = 2600
    /// Position-5 reserve gate: score gate against the weaker
    /// of the best clean sentence and exact #5 expressed on
    /// the sentence scale (stored score - boundaryCost). No
    /// exact-count hard gate: with 5+ exact rows the reserve
    /// may replace exact #5 (never index 0, a learned phrase,
    /// or a clean beam sentence; a disposable partial slot is
    /// preferred). Sweep 0..6000: targeted exact>=5 recovery
    /// 0/4 up to 1500, 1/4 at 2000-3000, 2/4 at 4000+, clean
    /// exact-#5 displacement 0/234 at every gap offline
    /// (exact>=5 at 3+ syllables is rare in the base
    /// dictionary, 4 codes; with addon packages an adult word
    /// at exact #5 can be displaced when this gate passes).
    /// 2600 keeps the penalty principle instead of fitting the
    /// 4 targeted samples. Unconditional reserve control:
    /// recovery 88/129, clean top5 215 -> 210,
    /// corrected-in-top5 218/234.
    private static let correctionReserveGap = 2600
    /// Daily band ceiling. Prefix fetches this band as a second
    /// page so addon stored scores (8100–9200) cannot fill LIMIT.
    private static let dailyScoreCeiling = 7000
    /// Learning tables with unsaved changes. persist writes
    /// only dirty tables: rewriting every table on every
    /// debounced persist re-encoded the whole learning
    /// state (and, for the suite-resident tables, made
    /// CFPreferences re-serialize the shared suite) even
    /// when only one word was learned.
    private enum LearningTable: Hashable {
        case userCounts, codeCounts, codeCountTimes
        case lastLearned, userPhrases, userPhraseTimes
        case bigrams, contextCounts, contextCountTimes
    }
    private var dirtyTables: Set<LearningTable> = []
    private var userCounts: [String: Int] = [:] {
        didSet { dirtyTables.insert(.userCounts) }
    }
    /// Picks keyed by the code they were chosen under.
    /// Legacy userCounts is word-only and is applied on the exact
    /// lane only, so old learning is kept but cannot cross readings
    /// into beam.
    private var codeCounts: [String: [String: Int]] = [:] {
        didSet { dirtyTables.insert(.codeCounts) }
    }
    /// Last pick time per code-counted word (code -> word -> epoch),
    /// in its own file so user_code_counts.json keeps its shape:
    /// counts recorded before this existed have no time and decay
    /// at the middle factor, like legacy phrases.
    private var codeCountTimes: [String: [String: Double]] = [:] {
        didSet { dirtyTables.insert(.codeCountTimes) }
    }
    private var lastLearned: [String: Double] = [:] {
        didSet { dirtyTables.insert(.lastLearned) }
    }
    /// Candidate search runs off the main thread. This lock is the
    /// thread boundary: every public method that touches db, caches
    /// or learning state takes it. Internal helpers assume it is held.
    private let accessLock = NSLock()
    /// Phrases the user actually picked for an exact code
    /// (code -> text -> count). A picked sentence like 午安安 for
    /// wuanan is not a dictionary entry: learn() recorded the whole
    /// text, but no query ever boosted that whole text (beam rows
    /// are its constituent words), so picking it three times
    /// changed nothing. Remembering code -> picked text and
    /// injecting it for that code is what makes it stick.
    private var userPhrases: [String: [String: Int]] = [:] {
        didSet { dirtyTables.insert(.userPhrases) }
    }
    /// Last pick time per learned phrase (code -> text -> epoch),
    /// kept in its own file so user_phrases.json keeps its original
    /// [String: [String: Int]] shape: installs from before this
    /// existed simply have no times file, their phrases decode
    /// exactly as before and rank as oldest (time 0) at the
    /// middle decay factor, so a new pick outranks an equal-count
    /// legacy phrase but not a well-established one. Without times,
    /// one accidental pick pinned its text first forever and ties
    /// broke by dictionary iteration order.
    private var userPhraseTimes: [String: [String: Double]] = [:] {
        didSet { dirtyTables.insert(.userPhraseTimes) }
    }
    /// Learned word-pair counts (previous -> next -> count).
    /// A JSON file in the learning directory like every
    /// other table; it used to live in the shared suite,
    /// where CFPreferences kept a second resident copy of
    /// the nested dictionary and every persist (and every
    /// unrelated suite write, e.g. a settings slider)
    /// re-serialized it.
    private var bigrams: [String: [String: Int]] = [:] {
        didSet { dirtyTables.insert(.bigrams) }
    }
    /// Picks keyed by context as well as code:
    /// context -> code -> word -> count, where the context
    /// is the last two characters of the word committed
    /// before the pick (see contextKey). codeCounts alone
    /// cannot tell 学校 after 去 from 学校 after 在, and
    /// bigrams know the pair but not the code the user
    /// typed, so neither can re-rank the exact lane for a
    /// repeated phrase. Two characters, not the whole
    /// previous word: a picked beam sentence is a whole
    /// clause that never repeats verbatim as a previous
    /// word, while its last two characters still identify
    /// the spot. Bounded like the other tables (5000 leaf
    /// entries, pruned to 4000 by recency in
    /// learnContextUnlocked), so resident size stays in
    /// the same class as codeCounts' 4000-pair cap.
    private var contextCounts:
        [String: [String: [String: Int]]] = [:] {
        didSet { dirtyTables.insert(.contextCounts) }
    }
    /// Last pick time per context-counted word, in its own
    /// file like codeCountTimes, so the boost decays on
    /// the same 7/30-day brackets as codeBoost.
    private var contextCountTimes:
        [String: [String: [String: Double]]] = [:] {
        didSet { dirtyTables.insert(.contextCountTimes) }
    }
    private let userCountsURL: URL
    private let bigramCountsURL: URL
    private let lastLearnedURL: URL
    private let codeCountsURL: URL
    private let codeCountTimesURL: URL
    private let userPhrasesURL: URL
    private let userPhraseTimesURL: URL
    private let contextCountsURL: URL
    private let contextCountTimesURL: URL
    private let dictsURL: URL

    static let catalogURL = URL(string: "https://jtcdm.xyz/shuangpin/manifest.json")!

    /// Lock-free-ish snapshot for the strip path: refreshTopBar
    /// reads hasDictionary/dictionaryGeneration on the main
    /// thread per refresh, and taking accessLock there blocked
    /// the strip behind a whole background compute (strip p95
    /// 24.44ms on device, matching compute p95). Writers hold
    /// accessLock and publish under snapshotLock (lock order
    /// access -> snapshot); readers take snapshotLock only,
    /// held for two word copies, never during compute.
    private let snapshotLock = NSLock()
    private var snapshotHasDictionary = false
    private var snapshotGeneration = 0

    /// Caller must hold accessLock (init excepted).
    private func publishDictionarySnapshot() {
        snapshotLock.lock()
        snapshotHasDictionary = db != nil
        snapshotGeneration = dictionaryGenerationValue
        snapshotLock.unlock()
    }

    var hasDictionary: Bool {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotHasDictionary
    }

    /// Bumped whenever the open dictionary or its addon overlay
    /// changes, so the controller can tell whether its candidate
    /// list was computed against the current dictionary.
    private var dictionaryGenerationValue = 0
    var dictionaryGeneration: Int {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotGeneration
    }

    var activeDictionaryID: String? {
        Settings.defaults.string(forKey: "active_dict_id")
    }

    /// The host app now installs dictionaries into the
    /// shared container while this process may already hold
    /// the old DB open (the open handle keeps the old inode,
    /// so typing is never disturbed mid-update). On keyboard
    /// appear, compare the shared state snapshot and reopen
    /// when the app changed something. Returns true when a
    /// reopen happened, so the controller can recompute the
    /// current buffer against the new dictionary. Cheap:
    /// two suite reads when nothing changed; never called
    /// on the per-key path.
    @discardableResult
    func reloadIfDictionaryChanged() -> Bool {
        let current = Self.dictionaryStateSnapshot()
        accessLock.lock()
        defer { accessLock.unlock() }
        guard current != loadedDictionaryState,
              let active = activeDictionaryID else {
            // Record even when there is nothing to open yet
            // (first install still downloading in the app),
            // so the check stays a no-op until state moves.
            loadedDictionaryState = current
            return false
        }
        // Versions are recorded by the app only after the
        // new file is swapped in, so a changed snapshot
        // means the file on disk is complete. If the open
        // still fails, keep the snapshot stale so the next
        // appear retries instead of wedging on no dictionary.
        guard openDictionaryUnlocked(id: active) else {
            return false
        }
        loadedDictionaryState = Self.dictionaryStateSnapshot()
        return true
    }

    /// Snapshot of the shared dictionary state (active id +
    /// recorded versions) this process has open. The host
    /// app installs dictionaries into the shared container
    /// and records versions in the shared suite; the
    /// keyboard compares on appear and reopens when they
    /// differ (reloadIfDictionaryChanged). Guarded by
    /// accessLock after init.
    private var loadedDictionaryState: String

    private static func dictionaryStateSnapshot() -> String {
        let versions = Settings.defaults
            .dictionary(forKey: "dict_versions")
            as? [String: String] ?? [:]
        let active = Settings.defaults
            .string(forKey: "active_dict_id") ?? ""
        return active + "|" + versions.keys.sorted()
            .map { $0 + "=" + (versions[$0] ?? "") }
            .joined(separator: "|")
    }

    /// Load a learning table from its JSON file, migrating
    /// the pre-file suite value on first launch: write the
    /// file first, and only once it is safely on disk
    /// delete the suite key (plus the keyboard's legacy
    /// standard-defaults copy, so Settings.migrateIfNeeded
    /// can never resurrect the stale value). If the file
    /// write fails the legacy keys stay and needsPersist
    /// asks the next debounced persist to retry as a file
    /// write. A corrupt file falls back to the legacy
    /// value when one still exists. Old data is never
    /// dropped before its replacement exists.
    private static func loadMigratedTable<T: Codable>(
        _ type: T.Type, url: URL, legacyKey: String
    ) -> (value: T?, needsPersist: Bool) {
        func clearLegacyKeys() {
            Settings.defaults.removeObject(forKey: legacyKey)
            if SharedContainer.isKeyboardProcess {
                UserDefaults.standard.removeObject(
                    forKey: legacyKey)
            }
        }
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(
               T.self, from: data) {
            // File is authoritative; a leftover suite copy
            // is stale double residency, drop it.
            if Settings.defaults.object(forKey: legacyKey) != nil {
                clearLegacyKeys()
            }
            return (decoded, false)
        }
        guard let legacy = Settings.defaults.dictionary(
            forKey: legacyKey) as? T else {
            return (nil, false)
        }
        if let data = try? JSONEncoder().encode(legacy),
           (try? data.write(to: url, options: .atomic)) != nil {
            clearLegacyKeys()
            return (legacy, false)
        }
        return (legacy, true)
    }

    private init() {
        // One-time copy of pre-shared-suite state keys from
        // this process's standard defaults (keyboard only
        // has them; in the app this is a no-op).
        Settings.migrateIfNeeded()
        // Dictionary and learning files live in the App
        // Group shared container; SharedContainer resolves
        // to the legacy keyboard-private directory for the
        // first launch while the background copy runs, and
        // to legacy permanently if the group is unavailable.
        let learning = SharedContainer.learningDirectory()
        userCountsURL = learning.appendingPathComponent("user_counts.json")
        bigramCountsURL = learning.appendingPathComponent(
            "bigram_counts.json")
        lastLearnedURL = learning.appendingPathComponent(
            "user_last_learned.json")
        codeCountsURL = learning.appendingPathComponent("user_code_counts.json")
        codeCountTimesURL = learning.appendingPathComponent(
            "user_code_count_times.json")
        userPhrasesURL = learning.appendingPathComponent("user_phrases.json")
        userPhraseTimesURL = learning.appendingPathComponent(
            "user_phrase_times.json")
        contextCountsURL = learning.appendingPathComponent(
            "user_context_counts.json")
        contextCountTimesURL = learning.appendingPathComponent(
            "user_context_count_times.json")
        dictsURL = SharedContainer.dictsDirectory()
        loadedDictionaryState = Self.dictionaryStateSnapshot()
        if let data = try? Data(contentsOf: userCountsURL),
           let decoded = try? JSONDecoder().decode([String: Int].self, from: data) {
            userCounts = decoded
        }
        if let data = try? Data(contentsOf: codeCountsURL),
           let decoded = try? JSONDecoder()
               .decode([String: [String: Int]].self, from: data) {
            codeCounts = decoded
        }
        if let data = try? Data(contentsOf: codeCountTimesURL),
           let decoded = try? JSONDecoder()
               .decode([String: [String: Double]].self, from: data) {
            codeCountTimes = decoded
        }
        if let data = try? Data(contentsOf: userPhrasesURL),
           let decoded = try? JSONDecoder()
               .decode([String: [String: Int]].self, from: data) {
            userPhrases = decoded
        }
        if let data = try? Data(contentsOf: userPhraseTimesURL),
           let decoded = try? JSONDecoder()
               .decode([String: [String: Double]].self, from: data) {
            userPhraseTimes = decoded
        }
        // Context learning: installs from before this table
        // simply have no files, which decode as empty; the
        // first context pick creates them via persist.
        if let data = try? Data(contentsOf: contextCountsURL),
           let decoded = try? JSONDecoder().decode(
               [String: [String: [String: Int]]].self,
               from: data) {
            contextCounts = decoded
        }
        if let data = try? Data(
            contentsOf: contextCountTimesURL),
           let decoded = try? JSONDecoder().decode(
               [String: [String: [String: Double]]].self,
               from: data) {
            contextCountTimes = decoded
        }
        // Cached in memory: userBoost runs per candidate row per
        // keystroke, reading UserDefaults there was a typing lag
        // source. Both tables are JSON files now; first launch
        // migrates them out of the shared suite (see
        // loadMigratedTable) so CFPreferences stops keeping a
        // second resident copy and re-serializing them on
        // every suite write.
        let learnedLoad = Self.loadMigratedTable(
            [String: Double].self, url: lastLearnedURL,
            legacyKey: "user_last_learned")
        lastLearned = learnedLoad.value ?? [:]
        if learnedLoad.needsPersist {
            dirtyTables.insert(.lastLearned)
        }
        let bigramLoad = Self.loadMigratedTable(
            [String: [String: Int]].self, url: bigramCountsURL,
            legacyKey: "bigram_counts")
        bigrams = bigramLoad.value ?? [:]
        if bigramLoad.needsPersist {
            dirtyTables.insert(.bigrams)
        }
        if let active = activeDictionaryID {
            // Do not decode addon state synchronously in init:
            // candidates compute without overlay layering for the
            // first moments, then the index lands, caches drop
            // and generation bumps so the strip recomputes. With
            // the binary index this is milliseconds; the legacy
            // first-launch JSON decode happens off the main
            // thread instead of spiking memory during launch.
            openDictionaryUnlocked(id: active, reloadOverlay: false)
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                accessLock.lock()
                reloadAddonKeys()
                // Every overlay-dependent cache: candidates may
                // already have computed (and memoized) against
                // the pre-overlay dictionary in the first moments.
                candidateCache.removeAll()
                segmentRowsCache.removeAll()
                bestSentenceCache.removeAll()
                lastBeam = nil
                correctedRowsCache.removeAll()
                shortPrefixCache.removeAll()
                fuzzyCache.removeAll()
                fuzzyVariantCache.removeAll()
                pairFreqCache.removeAll()
                assocCache.removeAll()
                dictionaryGenerationValue &+= 1
        publishDictionarySnapshot()
                buildWordFreqIndex(
                    path: dictionaryURL(id: active).path,
                    generation: dictionaryGenerationValue)
                accessLock.unlock()
                prewarmShortPrefixCache()
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: .dictionaryOverlayLoaded, object: nil)
                }
            }
        }
    }

    // MARK: - Cloud dictionary import

    private func dictionaryURL(id: String) -> URL {
        dictsURL.appendingPathComponent("\(id).db")
    }

    func importedVersion(id: String) -> String? {
        let versions = Settings.defaults
            .dictionary(forKey: "dict_versions") as? [String: String]
        guard FileManager.default.fileExists(atPath: dictionaryURL(id: id).path)
        else { return nil }
        return versions?[id]
    }

    /// Addon packs merge into the base DB, so they have no own .db file.
    /// A recorded addon version only counts while it was merged into
    /// the CURRENT base id+version: replacing the base DB drops the
    /// merged rows, so the addon must become pending again instead of
    /// showing 已最新 forever. Older installs have no marker and will
    /// re-merge once (upserts/deletes are idempotent), then record it.
    func importedVersion(_ dictionary: CloudDictionary) -> String? {
        if dictionary.isAddon {
            let versions = Settings.defaults
                .dictionary(forKey: "dict_versions") as? [String: String]
            guard let version = versions?[dictionary.id],
                  let baseID = activeDictionaryID,
                  let baseVersion = versions?[baseID],
                  versions?[dictionary.id + "@base"]
                    == baseID + "|" + baseVersion
            else { return nil }
            // Dual-key repair: an old build that downloaded
            // a dual pack merged only the three-column
            // upserts (pinyin/initials NULL) and recorded
            // the new version. Its addon state has no
            // five-column rows; treat it as not imported
            // so this build re-downloads and re-merges
            // with pinyin instead of claiming 已最新.
            if version == dictionary.version,
               let state = loadAddonState(id: dictionary.id),
               !state.rows.contains(where: { $0.count == 5 }) {
                return nil
            }
            return version
        }
        return importedVersion(id: dictionary.id)
    }

    // MARK: - Addon overlay state

    private func addonStateURL(id: String) -> URL {
        dictsURL.appendingPathComponent("\(id).addon.json")
    }

    private func loadAddonState(id: String) -> AddonState? {
        guard let data = try? Data(contentsOf: addonStateURL(id: id)),
              let state = try? JSONDecoder().decode(AddonState.self, from: data),
              state.addonID == id,
              Self.rowDict(state.rows) != nil,
              Self.rowDict(state.shadow) != nil
        else { return nil }
        return state
    }

    private func allAddonStates() -> [AddonState] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dictsURL, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasSuffix(".addon.json") }
            .compactMap {
                loadAddonState(id: String(
                    $0.lastPathComponent.dropLast(".addon.json".count)))
            }
    }

    /// Best-effort write, but a failed one is detectable: the state
    /// then disagrees with dict_versions (see
    /// addonStateIsConsistent) and the next addon update treats it
    /// as untrusted and rebuilds it from one full addon download
    /// instead of silently trusting its shadows.
    private func saveAddonState(_ state: AddonState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(
            at: dictsURL, withIntermediateDirectories: true)
        try? data.write(to: addonStateURL(id: state.addonID),
                        options: .atomic)
    }

    private static func rowKey(_ code: String, _ word: String) -> String {
        code + "\u{1}" + word
    }

    /// Rows keyed by code+word; nil if any row is
    /// malformed, so a bad payload fails instead of
    /// half-applying. Rows are [code, word, score] or
    /// dual-key [code, word, score, pinyin, initials];
    /// when both shapes carry the same key the dual row
    /// wins (it is strictly more information).
    private static func rowDict(_ rows: [[String]]) -> [String: [String]]? {
        var dict: [String: [String]] = [:]
        for row in rows {
            guard row.count == 3 || row.count == 5,
                  Int32(row[2]) != nil else { return nil }
            let key = rowKey(row[0], row[1])
            if let existing = dict[key], existing.count == 5,
               row.count == 3 {
                continue
            }
            dict[key] = row
        }
        return dict
    }

    /// Merge a payload's dual rows into its upserts:
    /// three-column rows with a dual entry become
    /// five-column rows the merge writes with pinyin.
    private static func dualRows(
        _ payload: PatchPayload
    ) -> [String: [String]]? {
        guard var rows = rowDict(payload.upserts) else {
            return nil
        }
        for dual in payload.dual ?? [] {
            guard dual.count == 4 else { return nil }
            let key = rowKey(dual[0], dual[1])
            if let row = rows[key] {
                rows[key] = [row[0], row[1], row[2],
                             dual[2], dual[3]]
            }
        }
        return rows
    }

    /// Current rows for `keys` in a DB file (missing key = no row).
    /// Used to capture shadow base rows before an overlay lands.
    private static func rows(in dbURL: URL,
                             keys: [String]) -> [String: [String]]? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle,
                              SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle else { return nil }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        // Unified DBs carry pinyin/initials; shadow rows
        // must capture them or restoring a shadow would
        // null the quanpin keys again. Old three-column
        // DBs fall back to the score-only query.
        var dual = true
        if sqlite3_prepare_v2(handle,
              "SELECT score, pinyin, initials FROM entries "
              + "WHERE code=? AND word=?",
              -1, &stmt, nil) != SQLITE_OK {
            dual = false
            guard sqlite3_prepare_v2(handle,
                  "SELECT score FROM entries "
                  + "WHERE code=? AND word=?",
                  -1, &stmt, nil) == SQLITE_OK, let stmt
            else { return nil }
        }
        guard let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var found: [String: [String]] = [:]
        for key in keys {
            let parts = key.split(separator: "\u{1}", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, String(parts[0]), -1, transient)
            sqlite3_bind_text(stmt, 2, String(parts[1]), -1, transient)
            if sqlite3_step(stmt) == SQLITE_ROW {
                var row = [String(parts[0]), String(parts[1]),
                           String(sqlite3_column_int(stmt, 0))]
                if dual,
                   let pinyin = sqlite3_column_text(stmt, 1),
                   let initials = sqlite3_column_text(stmt, 2) {
                    row.append(String(cString: pinyin))
                    row.append(String(cString: initials))
                }
                found[key] = row
            }
        }
        return found
    }

    /// A state is only trusted when it agrees with dict_versions:
    /// the recorded addon version is the state's version and the
    /// "@base" marker names exactly the base the state says its
    /// rows/shadows were merged into. Anything else means a state
    /// write was lost (extension killed between the DB swap that
    /// recorded the versions and the state save, or the save
    /// failed), so the shadows may not describe the DB on disk.
    /// Untrusted states are never used for shadow capture or
    /// restore decisions; the addon is rebuilt from a full
    /// download instead (see downloadFullAddon).
    private func addonStateIsConsistent(
        _ state: AddonState, versions: [String: String]
    ) -> Bool {
        versions[state.addonID] == state.version
            && versions[state.addonID + "@base"]
                == state.baseID + "|" + state.baseVersion
    }

    private enum OverlayPresence { case present, absent, partial }

    /// Whether a DB file actually contains a state's overlay rows,
    /// verified row by row instead of inferred from the marker.
    /// The marker alone cannot tell: switching base A -> B -> A
    /// leaves the overlay in A's file while the marker names B,
    /// and a lost state save leaves the overlay in the DB while
    /// the marker has already moved. Assuming "marker mismatch
    /// means pure base" in those cases recaptures shadows from
    /// overlay rows, after which addon deletes restore the adult
    /// score and dropped words never leave. `.partial` (some rows
    /// present, some not) is an inconsistent DB: callers must not
    /// merge on top of it, they fall back to a full addon
    /// download that cleans the old rows out first. Nil = the DB
    /// could not be read.
    private func overlayPresence(of state: AddonState,
                                 in dbURL: URL) -> OverlayPresence? {
        guard let rows = Self.rowDict(state.rows) else { return nil }
        if rows.isEmpty { return .present }
        guard let found = Self.rows(in: dbURL, keys: Array(rows.keys))
        else { return nil }
        // Compare code/word/score, plus pinyin when the
        // state row carries it: a legacy three-column
        // state over a dual-key DB is still "present".
        let matches = rows.filter { entry in
            guard let row = found[entry.key],
                  row.count >= 3, entry.value.count >= 3,
                  Array(row.prefix(3))
                      == Array(entry.value.prefix(3))
            else { return false }
            return entry.value.count < 5
                || (row.count == 5
                    && row[3] == entry.value[3])
        }.count
        if matches == rows.count { return .present }
        return matches == 0 ? .absent : .partial
    }

    /// Patch chain from `local` to the catalog version, or nil when
    /// no chain reaches it (caller then falls back to full download).
    private func patchChain(for dictionary: CloudDictionary,
                            from local: String) -> [DictionaryPatch]? {
        guard local != dictionary.version,
              let patches = dictionary.patches, !patches.isEmpty
        else { return nil }
        var chain: [DictionaryPatch] = []
        var cursor = local
        var visited: Set<String> = [cursor]
        while cursor != dictionary.version, chain.count < 32,
              let next = patches.first(where: { $0.from == cursor }),
              !visited.contains(next.to) {
            chain.append(next)
            cursor = next.to
            visited.insert(cursor)
        }
        return cursor == dictionary.version && !chain.isEmpty ? chain : nil
    }

    /// Operations that merge `newRows` as the overlay of `state`
    /// into a DB copy, plus the resulting state. `overlayPresent`
    /// says whether the DB copy already contains the state's old
    /// rows (same base) or is a pure base DB (base just replaced):
    /// shadows are kept in the first case and recaptured from the
    /// DB copy in the second. Overlay rows removed by the new pack
    /// restore their shadow base row instead of vanishing.
    private func overlayMerge(state: AddonState,
                              newRows: [String: [String]],
                              version: String,
                              overlayPresent: Bool,
                              dbURL: URL)
        -> (payload: PatchPayload, state: AddonState)? {
        let oldRows = Self.rowDict(state.rows) ?? [:]
        let oldShadow = Self.rowDict(state.shadow) ?? [:]
        // Base rows under keys the overlay does not already cover.
        let uncovered = newRows.keys.filter { oldRows[$0] == nil || !overlayPresent }
        guard let baseRows = Self.rows(in: dbURL, keys: Array(uncovered))
        else { return nil }
        var shadow: [String: [String]] = [:]
        for key in newRows.keys {
            if overlayPresent, oldRows[key] != nil {
                if let row = oldShadow[key] { shadow[key] = row }
            } else if let row = baseRows[key] {
                shadow[key] = row
            }
        }
        var upserts: [[String]] = []
        var deletes: [[String]] = []
        for (key, row) in newRows
        where !overlayPresent || oldRows[key] != row {
            upserts.append(row)
        }
        if overlayPresent {
            for key in oldRows.keys where newRows[key] == nil {
                if let row = oldShadow[key] {
                    upserts.append(row)  // restore displaced base row
                } else {
                    deletes.append([oldRows[key]![0], oldRows[key]![1]])
                }
            }
        }
        var newState = state
        newState.version = version
        newState.rows = newRows.values.sorted { $0[0] + $0[1] < $1[0] + $1[1] }
        newState.shadow = shadow.values.sorted { $0[0] + $0[1] < $1[0] + $1[1] }
        return (PatchPayload(from: state.version, to: version,
                             upserts: upserts, deletes: deletes), newState)
    }

    @discardableResult
    private func openDictionary(id: String) -> Bool {
        accessLock.lock()
        defer { accessLock.unlock() }
        return openDictionaryUnlocked(id: id)
    }

    /// Caller must hold accessLock (init excepted: no other
    /// thread can reach the engine yet).
    @discardableResult
    private func openDictionaryUnlocked(id: String,
                                        reloadOverlay: Bool = true) -> Bool {
        for stmt in stmtCache.values { sqlite3_finalize(stmt) }
        stmtCache.removeAll()
        candidateCache.removeAll()
        segmentRowsCache.removeAll()
        bestSentenceCache.removeAll()
                lastBeam = nil
        correctedRowsCache.removeAll()
        fuzzyCache.removeAll()
        fuzzyVariantCache.removeAll()
        pairFreqCache.removeAll()
        shortPrefixCache.removeAll()
        assocCache.removeAll()
        segmentRowsCache.removeAll()
        bestSentenceCache.removeAll()
                lastBeam = nil
        correctedRowsCache.removeAll()
        if let db { sqlite3_close(db) }
        db = nil
        let path = dictionaryURL(id: id).path
        Self.ensureWordIndex(atPath: path)
        var handle: OpaquePointer?
        guard FileManager.default.fileExists(atPath: path),
              sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
        else {
            if let handle { sqlite3_close(handle) }
            publishDictionarySnapshot()
            return false
        }
        db = handle
        // Root-cause memory shape: the dictionary file is
        // memory-mapped (OS page cache, clean pages are
        // purgeable and not heap footprint) and SQLite's own
        // heap page cache is cut to 512 KiB. The old shape
        // paid three times for the same rows: SQLite page
        // cache + heap memo caches of row lists + arena.
        // Covering indexes (idx_code_word / idx_word) make
        // exact/word lookups index-only, ~0.02ms locally.
        sqlite3_exec(handle, "PRAGMA mmap_size = 67108864", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA cache_size = -512", nil, nil, nil)
        Settings.defaults.set(id, forKey: "active_dict_id")
        if reloadOverlay { reloadAddonKeys() }
        dictionaryGenerationValue &+= 1
        publishDictionarySnapshot()
        // Build the word-frequency index only once the overlay
        // is loaded: it snapshots the overlay index,
        // and building during overlay decode would stack both
        // memory peaks. Callers that defer the overlay reload
        // (init, dictionary swap) start the build themselves
        // after reloading.
        if reloadOverlay {
            buildWordFreqIndex(path: path,
                               generation: dictionaryGenerationValue)
            prewarmShortPrefixCache()
        }
        return true
    }

    /// Stable 64-bit FNV-1a over the row key. String.hashValue is
    /// seeded per process, so it cannot be persisted; the overlay
    /// index below is written to disk and must hash identically
    /// across launches.
    private static func stableHash(_ key: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return Int(bitPattern: UInt(hash))
    }

    private var overlayIndexURL: URL {
        dictsURL.appendingPathComponent("overlay-index.bin")
    }

    /// Cheap fingerprint of everything reloadAddonKeys depends on:
    /// active base, recorded versions, and each addon state file's
    /// name/size/mtime. Stat only -- never decodes state JSON.
    private func overlayFingerprint() -> UInt64 {
        let versions = Settings.defaults
            .dictionary(forKey: "dict_versions") as? [String: String] ?? [:]
        var parts = ["active=" + (activeDictionaryID ?? "")]
        for key in versions.keys.sorted() {
            parts.append(key + "=" + (versions[key] ?? ""))
        }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dictsURL, includingPropertiesForKeys:
                [.fileSizeKey, .contentModificationDateKey])) ?? []
        for file in files
        where file.lastPathComponent.hasSuffix(".addon.json") {
            let values = try? file.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize ?? -1
            let mtime = values?.contentModificationDate?
                .timeIntervalSince1970 ?? -1
            parts.append("\(file.lastPathComponent):\(size):\(mtime)")
        }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in parts.sorted().joined(separator: "|").utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    /// Compact binary overlay index: header (magic, version,
    /// fingerprint, counts), sorted Int64 hashes, then
    /// (Int64 hash, Int32 frequency) pairs. ~104918 hashes +
    /// ~12851 pairs is about 1.0MB on disk and reads in
    /// milliseconds, versus fully JSON-decoding three addon
    /// state files (104918 rows, 20-40MB transient) on every
    /// extension launch -- the jetsam peak this replaces.
    private func loadOverlayIndex(fingerprint: UInt64)
        -> OverlayIndex? {
        // Mapped, not read: the bytes stay file-backed and
        // purgeable; only the header is touched here.
        guard let data = try? Data(
            contentsOf: overlayIndexURL,
            options: .alwaysMapped),
              data.count >= 24 else { return nil }
        func u32(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            }.littleEndian
        }
        func u64(_ offset: Int) -> UInt64 {
            data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            }.littleEndian
        }
        guard u32(0) == 0x5650_4F53,  // magic, LE bytes "SOPV"
              u32(4) == 1,
              u64(8) == fingerprint else { return nil }
        let hashCount = Int(u32(16))
        let freqCount = Int(u32(20))
        guard hashCount >= 0, freqCount >= 0,
              data.count == 24 + hashCount * 8 + freqCount * 12
        else { return nil }
        return OverlayIndex(data: data,
                            hashCount: hashCount,
                            frequencyCount: freqCount)
    }

    private func saveOverlayIndex(
        fingerprint: UInt64,
        hashes: Set<Int>,
        frequency: [Int: Int]
    ) {
        var data = Data()
        func append32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func append64(_ value: UInt64) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        append32(0x5650_4F53)  // magic, LE bytes "SOPV"
        append32(1)
        append64(fingerprint)
        append32(UInt32(hashes.count))
        append32(UInt32(frequency.count))
        for hash in hashes.sorted() {
            append64(UInt64(bitPattern: Int64(hash)))
        }
        for (hash, score) in frequency.sorted(by: { $0.key < $1.key }) {
            append64(UInt64(bitPattern: Int64(hash)))
            append32(UInt32(bitPattern: Int32(score)))
        }
        try? FileManager.default.createDirectory(
            at: dictsURL, withIntermediateDirectories: true)
        try? data.write(to: overlayIndexURL, options: .atomic)
    }

    /// Rebuild overlay indexes from consistent addon state.
    /// Inconsistent states are ignored: the next update rebuilds
    /// them. Until then we do not relabel rows we cannot prove.
    /// Fast path reads the binary index when its fingerprint
    /// still matches; any mismatch (first launch after upgrade,
    /// addon import/update, corrupt index) falls back to decoding
    /// state JSON once and rewriting the index (self-healing).
    private func reloadAddonKeys() {
        let fingerprint = overlayFingerprint()
        if let mapped = loadOverlayIndex(
            fingerprint: fingerprint) {
            overlay = mapped
            return
        }
        let versions = Settings.defaults
            .dictionary(forKey: "dict_versions") as? [String: String] ?? [:]
        let active = activeDictionaryID
        var hashes = Set<Int>()
        var frequency: [Int: Int] = [:]
        // Stream states one file at a time: allAddonStates()
        // retained every decoded state (149k rows of string
        // arrays) at once, a 20-40MB transient whose arena
        // pages stayed in the footprint after release.
        let stateFiles = (try? FileManager.default
            .contentsOfDirectory(at: dictsURL,
                                 includingPropertiesForKeys: nil))
            ?? []
        for file in stateFiles
        where file.lastPathComponent.hasSuffix(".addon.json") {
            let id = String(file.lastPathComponent
                .dropLast(".addon.json".count))
            guard let state = loadAddonState(id: id) else {
                continue
            }
            guard state.baseID == active,
                  addonStateIsConsistent(state, versions: versions)
            else { continue }
            let shadow = Self.rowDict(state.shadow) ?? [:]
            for row in state.rows where row.count >= 2 {
                let key = Self.rowKey(row[0], row[1])
                let hash = Self.stableHash(key)
                hashes.insert(hash)
                if let base = shadow[key], base.count >= 3,
                   let score = Int(base[2]),
                   row[0].count <= 2
                       || score <= Self.dailyScoreCeiling {
                    frequency[hash] = score
                }
            }
        }
        saveOverlayIndex(fingerprint: fingerprint,
                         hashes: hashes, frequency: frequency)
        if let mapped = loadOverlayIndex(
            fingerprint: fingerprint) {
            // Resident shape is the mapping; drop the heap
            // rebuild copies before asking for pages back.
            overlay = mapped
            hashes = []
            frequency = [:]
        } else {
            // Index file unwritable/unmappable: keep the
            // heap copy rather than lose overlay layering.
            overlay = OverlayIndex(
                frequencyCount: frequency.count,
                fallbackHashes: hashes,
                fallbackFrequency: frequency)
        }
        // The JSON decode peak is dead now; hand its pages
        // back instead of sitting at the peak footprint.
        malloc_zone_pressure_relief(nil, 0)
    }

    private func rowHash(_ code: String, _ word: String) -> Int {
        Self.stableHash(Self.rowKey(code, word))
    }

    private func isAddonRow(_ code: String, _ word: String) -> Bool {
        overlay.contains(rowHash(code, word))
    }

    /// Frequency lane. Addon stored scores are source priority, not
    /// frequency: use the displaced base row's score, or the neutral
    /// floor when the addon word is new. Exact full-code does not
    /// call this.
    /// Quanpin frequency lane shares the overlay shadow
    /// discipline (see frequencyScore).
    func quanpinFrequencyScore(_ code: String, _ word: String,
                               _ stored: Int) -> Int {
        frequencyScore(code, word, stored)
    }

    private func frequencyScore(_ code: String, _ word: String, _ stored: Int) -> Int {
        let hash = rowHash(code, word)
        guard overlay.contains(hash) else {
            // Stored score above the daily ceiling on a
            // multi-syllable code is addon source priority
            // (8100-9200), not frequency. It reaches here
            // only when the overlay index has not landed yet
            // (first moments after launch) or its state was
            // lost while the rows stayed merged; either way
            // it must not outrank every daily word. The base
            // dictionary has exactly two such rows, both
            // 5-syllable proper names, and single characters
            // (code.count == 2, 的 7886) are exempt.
            if code.count > 2, stored > Self.dailyScoreCeiling {
                return Self.neutralFrequency
            }
            return stored
        }
        // The shadow score itself can be addon priority:
        // packs merge sequentially, so a later pack
        // displacing an earlier pack's row records that
        // row (8100-9200) as the "base" shadow. Device
        // jide: 己的 shadow 8836 outranked 记得 5809+500
        // even though exact already used frequencyScore.
        // A multi-syllable shadow above the daily ceiling
        // is not frequency evidence; fall to neutral.
        if let shadow = overlay.frequency(hash),
           code.count <= 2 || shadow <= Self.dailyScoreCeiling {
            return shadow
        }
        return Self.neutralFrequency
    }

    /// Associations and sentence learning look entries up by word, but
    /// shipped dictionaries only index code: those queries were full
    /// table scans (tens of ms) on every commit. And the shipped code
    /// index (code, score) does not cover word, so every candidate
    /// query paid a table lookup per row. Add both indexes to the
    /// imported DB once; later opens see them and skip.
    private static func ensureWordIndex(atPath path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil)
                == SQLITE_OK, let handle else { return }
        defer { sqlite3_close(handle) }
        func indexExists(_ name: String) -> Bool {
            var stmt: OpaquePointer?
            var exists = false
            if sqlite3_prepare_v2(handle,
                "SELECT 1 FROM sqlite_master WHERE type='index' AND name=?",
                -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, name, -1,
                    unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                exists = sqlite3_step(stmt) == SQLITE_ROW
            }
            sqlite3_finalize(stmt)
            return exists
        }
        if !indexExists("idx_word") {
            sqlite3_exec(handle,
                "CREATE INDEX idx_word ON entries (word, score DESC)",
                nil, nil, nil)
        }
        if !indexExists("idx_code_word"),
           sqlite3_exec(handle,
               "CREATE INDEX idx_code_word "
                   + "ON entries (code, score DESC, word)",
               nil, nil, nil) == SQLITE_OK {
            // The covering index supersedes the shipped one.
            sqlite3_exec(handle, "DROP INDEX IF EXISTS idx_code",
                         nil, nil, nil)
        }
    }

    /// Download progress: fraction in [0,1], bytes
    /// received, total bytes (manifest-declared when the
    /// server does not send a length). Fires on the main
    /// queue, throttled by the delegate to whole-percent
    /// changes so SwiftUI state does not churn per chunk.
    typealias DictionaryProgress =
        (_ fraction: Double, _ received: Int64,
         _ total: Int64) -> Void

    /// Delegate-based download with real progress (the
    /// closure-based downloadTask/dataTask report none).
    /// One instance per download; the session retains the
    /// delegate until finish, and finish invalidates it.
    private final class ProgressDownloader: NSObject,
        URLSessionDownloadDelegate {
        private let expectedBytes: Int64
        private let progress: DictionaryProgress?
        private let completion: (Result<URL, Error>) -> Void
        private var session: URLSession?
        private var lastPercent = -1
        private var finished = false
        private let lock = NSLock()

        init(expectedBytes: Int64,
             progress: DictionaryProgress?,
             completion: @escaping (Result<URL, Error>) -> Void) {
            self.expectedBytes = expectedBytes
            self.progress = progress
            self.completion = completion
        }

        func start(request: URLRequest) {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest =
                request.timeoutInterval
            config.timeoutIntervalForResource =
                max(request.timeoutInterval, 300)
            let session = URLSession(
                configuration: config, delegate: self,
                delegateQueue: nil)
            self.session = session
            session.downloadTask(with: request).resume()
        }

        private func finish(_ result: Result<URL, Error>) {
            lock.lock()
            let already = finished
            finished = true
            lock.unlock()
            guard !already else { return }
            session?.invalidateAndCancel()
            session = nil
            completion(result)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let total = totalBytesExpectedToWrite > 0
                ? totalBytesExpectedToWrite : expectedBytes
            guard total > 0, let progress else { return }
            let fraction = min(
                1, Double(totalBytesWritten) / Double(total))
            let percent = Int(fraction * 100)
            guard percent != lastPercent else { return }
            lastPercent = percent
            let received = totalBytesWritten
            DispatchQueue.main.async {
                progress(fraction, received, total)
            }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            // The temp file dies when this returns; move it
            // to a stable temp path the caller owns.
            let target = FileManager.default
                .temporaryDirectory
                .appendingPathComponent(
                    "dict-download-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(
                    at: location, to: target)
                finish(.success(target))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            if let error { finish(.failure(error)) }
        }
    }

    /// Download to a temp file with progress; caller
    /// deletes the file. Completion on a background queue
    /// (callers already hop to main for UI).
    private func downloadWithProgress(
        request: URLRequest, expectedBytes: Int64,
        progress: DictionaryProgress?,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        ProgressDownloader(expectedBytes: expectedBytes,
                           progress: progress,
                           completion: completion)
            .start(request: request)
    }

    func fetchCatalog(completion: @escaping (Result<[CloudDictionary], Error>) -> Void) {
        var request = URLRequest(url: Self.catalogURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        URLSession.shared.dataTask(with: request) { data, _, error in
            DispatchQueue.main.async {
                if let error {
                    completion(.failure(error))
                    return
                }
                guard let data,
                      let catalog = try? JSONDecoder()
                          .decode(DictionaryCatalog.self, from: data)
                else {
                    completion(.failure(EngineError.badCatalog))
                    return
                }
                completion(.success(catalog.dictionaries))
            }
        }.resume()
    }

    /// Download (or reuse) a dictionary, verify it, and make it active.
    private var importInProgress = false

    func importDictionary(_ dictionary: CloudDictionary,
                          progress: DictionaryProgress? = nil,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        // One import at a time: concurrent imports replace the same DB
        // file and close each other's handles.
        accessLock.lock()
        let busy = importInProgress
        if !busy { importInProgress = true }
        accessLock.unlock()
        guard !busy else {
            DispatchQueue.main.async {
                completion(.failure(EngineError.importBusy))
            }
            return
        }
        let completion: (Result<Void, Error>) -> Void = { [weak self] result in
            if let self {
                self.accessLock.lock()
                self.importInProgress = false
                self.accessLock.unlock()
            }
            completion(result)
        }
        if dictionary.isAddon {
            importAddon(dictionary, progress: progress,
                        completion: completion)
            return
        }
        if importedVersion(id: dictionary.id) == dictionary.version,
           Self.isValidDictionary(at: dictionaryURL(id: dictionary.id)) {
            let ok = openDictionary(id: dictionary.id)
            DispatchQueue.main.async {
                completion(ok ? .success(()) : .failure(EngineError.badDictionary))
            }
            return
        }
        // Same version but the file is corrupt: fall through to a full
        // re-download (patch chain only from a valid local DB).
        // Incremental path: chain patches from the local version, so
        // an update downloads only the changed rows.
        if let local = importedVersion(id: dictionary.id),
           Self.isValidDictionary(at: dictionaryURL(id: dictionary.id)),
           let chain = patchChain(for: dictionary, from: local) {
            applyPatches(chain, dictionary: dictionary,
                         localVersion: local,
                         progress: progress) { [weak self] result in
                // A patch that fails verification (bad sha/payload)
                // must not wedge updates forever: fall back to the
                // full package once. Network errors just report, a
                // full download would fail the same way.
                if case .failure(let error) = result,
                   let engineError = error as? EngineError,
                   engineError == .badDictionary
                       || engineError == .badCatalog {
                    self?.downloadFullDictionary(
                        dictionary, progress: progress,
                        completion: completion)
                } else {
                    completion(result)
                }
            }
            return
        }
        downloadFullDictionary(dictionary, progress: progress,
                               completion: completion)
    }

    /// Full base package: first install, corrupt local file, or no
    /// patch chain from the local version. Saved addon overlays
    /// belonging to this base are re-merged into the staging DB
    /// locally, so replacing the base never re-downloads an addon
    /// package; an overlay that fails to re-merge is skipped and
    /// left pending instead of blocking the base update.
    private func downloadFullDictionary(
        _ dictionary: CloudDictionary,
        progress: DictionaryProgress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void) {
        guard let url = URL(string: dictionary.url) else {
            completion(.failure(EngineError.badCatalog))
            return
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 120
        downloadWithProgress(
            request: request,
            expectedBytes: Int64(dictionary.bytes),
            progress: progress
        ) { [weak self] result in
            guard let self else { return }
            let finish: (Result<Void, Error>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
            }
            let tempURL: URL
            switch result {
            case .failure(let error):
                finish(.failure(error))
                return
            case .success(let url):
                tempURL = url
            }
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard
                  Self.sha256(of: tempURL) == dictionary.sha256.lowercased(),
                  Self.isValidDictionary(at: tempURL)
            else {
                finish(.failure(EngineError.badDictionary))
                return
            }
            let stagingURL = self.dictsURL
                .appendingPathComponent("\(dictionary.id).staging.db")
            do {
                try FileManager.default.createDirectory(
                    at: self.dictsURL, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: stagingURL)
                try FileManager.default.copyItem(at: tempURL, to: stagingURL)
            } catch {
                finish(.failure(error))
                return
            }
            // Re-merge saved addon overlays into the fresh base and
            // recapture their shadows against it. Only overlays
            // that belong to this base dictionary: an addon merged
            // into a different base stays pending for that base
            // (importAddon merges it locally if this base becomes
            // active), it is not silently carried across. One
            // addon failing to re-merge must not block the base
            // update itself: skip it, leave it pending, and let a
            // later check-updates retry it on its own instead of
            // failing the whole base download forever on the same
            // state.
            let versions = Settings.defaults
                .dictionary(forKey: "dict_versions") as? [String: String] ?? [:]
            var recordVersions = [dictionary.id: dictionary.version]
            var newStates: [AddonState] = []
            for state in self.allAddonStates() {
                // If the marker would claim this addon is merged
                // into the new base but we do not merge it below,
                // invalidate the marker so it shows pending
                // instead of a false 已最新 over a DB without the
                // overlay rows.
                func invalidateMarkerIfClaimingNewBase() {
                    if versions[state.addonID + "@base"]
                        == dictionary.id + "|" + dictionary.version {
                        recordVersions[state.addonID + "@base"] = ""
                    }
                }
                guard state.baseID == dictionary.id else {
                    invalidateMarkerIfClaimingNewBase()
                    continue
                }
                guard self.addonStateIsConsistent(state,
                                                  versions: versions),
                      let rows = Self.rowDict(state.rows),
                      let merged = self.overlayMerge(
                          state: state, newRows: rows,
                          version: state.version,
                          overlayPresent: false, dbURL: stagingURL),
                      Self.apply(merged.payload, to: stagingURL)
                else {
                    invalidateMarkerIfClaimingNewBase()
                    continue
                }
                var newState = merged.state
                newState.baseID = dictionary.id
                newState.baseVersion = dictionary.version
                newStates.append(newState)
                recordVersions[state.addonID] = state.version
                recordVersions[state.addonID + "@base"] =
                    dictionary.id + "|" + dictionary.version
            }
            guard Self.isValidDictionary(at: stagingURL) else {
                finish(.failure(EngineError.badDictionary))
                return
            }
            // Build indexes here on the background thread so the
            // main-thread open finds them and returns immediately.
            Self.ensureWordIndex(atPath: stagingURL.path)
            self.swapInDictionary(
                stagingURL: stagingURL, id: dictionary.id,
                recordVersions: recordVersions,
                onSuccess: { [weak self] in
                    newStates.forEach { self?.saveAddonState($0) }
                },
                completion: completion)
        }
    }

    /// Addon update, cheapest first:
    /// 1. already merged at this version into the current base: done;
    /// 2. saved overlay at this version but the base changed:
    ///    re-merge locally, no download;
    /// 3. patch chain from the merged version: download only the
    ///    changed addon rows (plus local re-merge first if the base
    ///    also changed);
    /// 4. otherwise (first merge, legacy install without overlay
    ///    state, no patch chain, or a state inconsistent with
    ///    dict_versions) download the full addon package, which
    ///    also rebuilds the overlay state.
    private func importAddon(_ dictionary: CloudDictionary,
                             progress: DictionaryProgress? = nil,
                             completion: @escaping (Result<Void, Error>) -> Void) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        if importedVersion(dictionary) == dictionary.version, hasDictionary {
            finish(.success(()))
            return
        }
        guard let baseID = activeDictionaryID, hasDictionary,
              FileManager.default.fileExists(
                atPath: dictionaryURL(id: baseID).path) else {
            finish(.failure(EngineError.noBaseDictionary))
            return
        }
        let versions = Settings.defaults
            .dictionary(forKey: "dict_versions") as? [String: String] ?? [:]
        let baseVersion = versions[baseID] ?? ""
        let recorded = versions[dictionary.id]
        // Local paths require a state that agrees with
        // dict_versions. An inconsistent state (lost save, killed
        // extension) is untrusted: fall through to the full
        // download, which cleans the old overlay rows out and
        // rebuilds the state instead of merging on top of
        // shadows that may not describe this DB.
        if let state = loadAddonState(id: dictionary.id),
           addonStateIsConsistent(state, versions: versions) {
            // Whether the overlay rows are already in this base
            // DB is verified against the DB itself inside
            // mergeAddonLocally, never inferred from the marker:
            // marker mismatch does not mean pure base (switching
            // bases back, lost state save). A partial overlay is
            // inconsistent and falls back to the full download.
            func localOrFull(chain: [DictionaryPatch]) {
                mergeAddonLocally(
                    state: state, dictionary: dictionary,
                    baseID: baseID, baseVersion: baseVersion,
                    chain: chain, progress: progress
                ) { [weak self] result in
                    if case .failure(let error) = result,
                       let engineError = error as? EngineError,
                       engineError == .badDictionary
                           || engineError == .badCatalog {
                        self?.downloadFullAddon(
                            dictionary, baseID: baseID,
                            baseVersion: baseVersion,
                            progress: progress,
                            completion: completion)
                    } else {
                        completion(result)
                    }
                }
            }
            if recorded == dictionary.version {
                // Base changed under a current overlay: local merge.
                localOrFull(chain: [])
                return
            }
            if let recorded,
               let chain = patchChain(for: dictionary, from: recorded) {
                localOrFull(chain: chain)
                return
            }
        }
        downloadFullAddon(dictionary, baseID: baseID,
                          baseVersion: baseVersion,
                          progress: progress,
                          completion: completion)
    }

    /// Apply a saved overlay (and optionally an addon patch chain)
    /// to a copy of the base DB. Downloads only the patch files.
    private func mergeAddonLocally(
        state: AddonState, dictionary: CloudDictionary,
        baseID: String, baseVersion: String,
        chain: [DictionaryPatch],
        progress: DictionaryProgress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        // Copying the DB and re-merging ~14k overlay rows must not
        // run on the caller's (main) thread.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
        let workURL = self.dictsURL.appendingPathComponent("\(baseID).merging.db")
        do {
            try FileManager.default.createDirectory(
                at: self.dictsURL, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: workURL)
            try FileManager.default.copyItem(
                at: self.dictionaryURL(id: baseID), to: workURL)
        } catch {
            finish(.failure(error))
            return
        }
        var current = state
        // Decide from the DB copy itself, using the state's
        // baseID/baseVersion only as part of the consistency
        // check the caller already did: the marker naming another
        // base does not make this DB pure (its file may still
        // carry the overlay from before a base switch).
        switch self.overlayPresence(of: state, in: workURL) {
        case .present:
            // Rows already merged. Shadows may have been captured
            // against another base version; they are kept as the
            // best available approximation (a later addon delete
            // restores that base row) instead of recapturing them
            // from the overlay rows now in the DB, which would
            // make deletes restore the addon score forever.
            break
        case .absent:
            guard let rows = Self.rowDict(state.rows),
                  let merged = self.overlayMerge(
                      state: state, newRows: rows, version: state.version,
                      overlayPresent: false, dbURL: workURL),
                  Self.apply(merged.payload, to: workURL)
            else {
                try? FileManager.default.removeItem(at: workURL)
                finish(.failure(EngineError.badDictionary))
                return
            }
            current = merged.state
        case .partial, nil:
            // Inconsistent DB: do not merge on top of it. The
            // caller falls back to a full addon download, which
            // cleans the old overlay rows out first.
            try? FileManager.default.removeItem(at: workURL)
            finish(.failure(EngineError.badDictionary))
            return
        }
        func step(_ index: Int) {
            if index == chain.count {
                guard Self.isValidDictionary(at: workURL) else {
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(EngineError.badDictionary))
                    return
                }
                var newState = current
                newState.baseID = baseID
                newState.baseVersion = baseVersion
                self.swapInDictionary(
                    stagingURL: workURL, id: baseID,
                    recordVersions: [
                        dictionary.id: dictionary.version,
                        dictionary.id + "@base":
                            baseID + "|" + baseVersion],
                    onSuccess: { [weak self] in
                        self?.saveAddonState(newState)
                    },
                    completion: completion)
                return
            }
            let patch = chain[index]
            guard let url = URL(string: patch.url) else {
                try? FileManager.default.removeItem(at: workURL)
                finish(.failure(EngineError.badCatalog))
                return
            }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 60
            downloadWithProgress(
                request: request,
                expectedBytes: Int64(patch.bytes),
                progress: progress
            ) { [weak self] result in
                guard let self else { return }
                let data: Data?
                switch result {
                case .failure(let error):
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(error))
                    return
                case .success(let fileURL):
                    data = try? Data(contentsOf: fileURL)
                    try? FileManager.default.removeItem(at: fileURL)
                }
                guard let data,
                      Self.sha256(of: data) == patch.sha256.lowercased(),
                      let payload = try? JSONDecoder()
                          .decode(PatchPayload.self, from: data),
                      payload.from == patch.from, payload.to == patch.to,
                      payload.from == current.version,
                      let next = self.applyAddonPatch(
                          payload, state: current, dbURL: workURL)
                else {
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(EngineError.badDictionary))
                    return
                }
                current = next
                step(index + 1)
            }
        }
        step(0)
        }
    }

    /// One addon patch against a DB copy that already contains the
    /// overlay: upserts replace overlay rows (capturing the shadow
    /// base row for keys the overlay did not cover), deletes remove
    /// the overlay row and restore its shadow. A delete for a key
    /// the overlay does not hold is ignored, so it can never remove
    /// a plain base row. Returns the updated overlay state.
    private func applyAddonPatch(_ payload: PatchPayload,
                                 state: AddonState,
                                 dbURL: URL) -> AddonState? {
        guard let upsertRows = Self.dualRows(payload),
              payload.deletes.allSatisfy({ $0.count == 2 })
        else { return nil }
        var rows = Self.rowDict(state.rows) ?? [:]
        var shadow = Self.rowDict(state.shadow) ?? [:]
        let uncovered = upsertRows.keys.filter { rows[$0] == nil }
        guard let baseRows = Self.rows(in: dbURL, keys: Array(uncovered))
        else { return nil }
        var upserts: [[String]] = []
        var deletes: [[String]] = []
        for row in payload.deletes {
            let key = Self.rowKey(row[0], row[1])
            guard rows[key] != nil else { continue }
            rows.removeValue(forKey: key)
            if let shadowRow = shadow.removeValue(forKey: key) {
                upserts.append(shadowRow)
            } else {
                deletes.append(row)
            }
        }
        for (key, row) in upsertRows {
            if rows[key] == nil, let baseRow = baseRows[key] {
                shadow[key] = baseRow
            }
            rows[key] = row
            upserts.append(row)
        }
        let ops = PatchPayload(from: payload.from, to: payload.to,
                               upserts: upserts, deletes: deletes)
        guard Self.apply(ops, to: dbURL) else { return nil }
        var newState = state
        newState.version = payload.to
        newState.rows = rows.values.sorted { $0[0] + $0[1] < $1[0] + $1[1] }
        newState.shadow = shadow.values.sorted { $0[0] + $0[1] < $1[0] + $1[1] }
        return newState
    }

    /// Full addon package: first merge, legacy install without
    /// overlay state, or no patch chain. Rows the previous overlay
    /// held but the new package dropped restore their shadow.
    private func downloadFullAddon(
        _ dictionary: CloudDictionary, baseID: String,
        baseVersion: String,
        progress: DictionaryProgress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        guard let url = URL(string: dictionary.url) else {
            finish(.failure(EngineError.badCatalog))
            return
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 60
        downloadWithProgress(
            request: request,
            expectedBytes: Int64(dictionary.bytes),
            progress: progress
        ) { [weak self] result in
            guard let self else { return }
            let data: Data?
            switch result {
            case .failure(let error):
                finish(.failure(error))
                return
            case .success(let fileURL):
                data = try? Data(contentsOf: fileURL)
                try? FileManager.default.removeItem(at: fileURL)
            }
            guard let data,
                  Self.sha256(of: data) == dictionary.sha256.lowercased(),
                  let payload = try? JSONDecoder()
                      .decode(PatchPayload.self, from: data),
                  payload.to == dictionary.version,
                  var newRows = Self.dualRows(payload),
                  payload.deletes.allSatisfy({ $0.count == 2 })
            else {
                finish(.failure(EngineError.badDictionary))
                return
            }
            for row in payload.deletes {
                newRows.removeValue(forKey: Self.rowKey(row[0], row[1]))
            }
            let workURL = self.dictsURL
                .appendingPathComponent("\(baseID).merging.db")
            do {
                try FileManager.default.createDirectory(
                    at: self.dictsURL, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: workURL)
                try FileManager.default.copyItem(
                    at: self.dictionaryURL(id: baseID), to: workURL)
            } catch {
                finish(.failure(error))
                return
            }
            // Previous overlay counts only when the state agrees
            // with dict_versions AND its rows are verified present
            // in this DB copy; then shadows are kept and rows the
            // new pack dropped restore them. A consistent state
            // whose rows are absent (merged into another base)
            // recaptures shadows from the pure DB copy. Anything
            // else -- state disagreeing with dict_versions (lost
            // save) or a partial overlay -- is untrusted: clean
            // the old overlay rows out of the copy first (delete
            // them, restore their shadows) so no ghost rows
            // survive and shadows for the new pack are captured
            // from base rows, not from leftover overlay scores.
            // One residual approximation: if the DB overlay is
            // newer than the untrusted state (state save lost
            // after an addon update), keys only the newer pack
            // holds are not in the old state to clean, so their
            // recaptured shadow can be the overlay score. The
            // rows themselves are correct; only a later delete of
            // such a word restores that score instead of the base
            // row, until the next base replacement recaptures it.
            // Legacy installs have no state but may already carry
            // overlay rows in the DB: their captured shadows can
            // be the old overlay score rather than the base row,
            // so a later addon delete restores that score instead
            // of the base row. One-time approximation; the word
            // stays findable either way.
            let versions = Settings.defaults
                .dictionary(forKey: "dict_versions") as? [String: String] ?? [:]
            let previous = self.loadAddonState(id: dictionary.id)
            var overlayPresent = false
            var baseState = AddonState(
                addonID: dictionary.id, version: "",
                baseID: baseID, baseVersion: baseVersion,
                rows: [], shadow: [])
            if let previous {
                let presence = self.addonStateIsConsistent(
                        previous, versions: versions)
                    ? self.overlayPresence(of: previous, in: workURL)
                    : nil
                switch presence {
                case .present:
                    overlayPresent = true
                    baseState = previous
                case .absent:
                    baseState = previous
                case .partial, nil:
                    let clean = PatchPayload(
                        from: previous.version, to: dictionary.version,
                        upserts: previous.shadow,
                        deletes: previous.rows.map { [$0[0], $0[1]] })
                    guard Self.apply(clean, to: workURL) else {
                        try? FileManager.default.removeItem(at: workURL)
                        finish(.failure(EngineError.badDictionary))
                        return
                    }
                }
            }
            guard let merged = self.overlayMerge(
                      state: baseState, newRows: newRows,
                      version: dictionary.version,
                      overlayPresent: overlayPresent, dbURL: workURL),
                  Self.apply(merged.payload, to: workURL),
                  Self.isValidDictionary(at: workURL)
            else {
                try? FileManager.default.removeItem(at: workURL)
                finish(.failure(EngineError.badDictionary))
                return
            }
            var newState = merged.state
            newState.baseID = baseID
            newState.baseVersion = baseVersion
            self.swapInDictionary(
                stagingURL: workURL, id: baseID,
                recordVersions: [
                    dictionary.id: dictionary.version,
                    dictionary.id + "@base": baseID + "|" + baseVersion],
                onSuccess: { [weak self] in
                    self?.saveAddonState(newState)
                },
                completion: completion)
        }
    }

    /// Download each base patch in order and apply it to a copy of
    /// the local DB; only swap the copy in after the whole chain
    /// verifies. Addon overlays merged into the old base stay
    /// merged: only overlay rows a patch touched are restored (the
    /// overlay wins over the base row, as a full re-merge would),
    /// their shadows follow the patch, and the addon marker moves
    /// to the new base version so the addon stays 已最新 instead of
    /// re-downloading its whole package.
    private func applyPatches(_ chain: [DictionaryPatch],
                              dictionary: CloudDictionary,
                              localVersion: String,
                              progress: DictionaryProgress? = nil,
                              completion: @escaping (Result<Void, Error>) -> Void) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        let workURL = dictsURL.appendingPathComponent("\(dictionary.id).patching.db")
        do {
            try FileManager.default.createDirectory(
                at: dictsURL, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: workURL)
            try FileManager.default.copyItem(
                at: dictionaryURL(id: dictionary.id), to: workURL)
        } catch {
            finish(.failure(error))
            return
        }
        let versions = Settings.defaults
            .dictionary(forKey: "dict_versions") as? [String: String] ?? [:]
        let overlays = allAddonStates().filter {
            $0.baseID == dictionary.id
                && $0.baseVersion == localVersion
                && versions[$0.addonID + "@base"]
                    == dictionary.id + "|" + localVersion
                && versions[$0.addonID] == $0.version
        }
        // Final base row per touched key: score row, or nil = deleted.
        var touched: [String: [String]?] = [:]
        func step(_ index: Int) {
            if index == chain.count {
                var recordVersions = [dictionary.id: dictionary.version]
                var newStates: [AddonState] = []
                for state in overlays {
                    let rows = Self.rowDict(state.rows) ?? [:]
                    var shadow = Self.rowDict(state.shadow) ?? [:]
                    var restore: [[String]] = []
                    for (key, baseRow) in touched where rows[key] != nil {
                        restore.append(rows[key]!)
                        if let baseRow {
                            shadow[key] = baseRow
                        } else {
                            shadow.removeValue(forKey: key)
                        }
                    }
                    if !restore.isEmpty {
                        let ops = PatchPayload(
                            from: localVersion, to: dictionary.version,
                            upserts: restore, deletes: [])
                        guard Self.apply(ops, to: workURL) else {
                            try? FileManager.default.removeItem(at: workURL)
                            finish(.failure(EngineError.badDictionary))
                            return
                        }
                    }
                    var newState = state
                    newState.baseVersion = dictionary.version
                    newState.shadow = shadow.values
                        .sorted { $0[0] + $0[1] < $1[0] + $1[1] }
                    newStates.append(newState)
                    recordVersions[state.addonID] = state.version
                    recordVersions[state.addonID + "@base"] =
                        dictionary.id + "|" + dictionary.version
                }
                guard Self.isValidDictionary(at: workURL) else {
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(EngineError.badDictionary))
                    return
                }
                Self.ensureWordIndex(atPath: workURL.path)
                swapInDictionary(
                    stagingURL: workURL, id: dictionary.id,
                    recordVersions: recordVersions,
                    onSuccess: { [weak self] in
                        newStates.forEach { self?.saveAddonState($0) }
                    },
                    completion: completion)
                return
            }
            let patch = chain[index]
            guard let url = URL(string: patch.url) else {
                try? FileManager.default.removeItem(at: workURL)
                finish(.failure(EngineError.badCatalog))
                return
            }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 60
            downloadWithProgress(
                request: request,
                expectedBytes: Int64(patch.bytes),
                progress: progress
            ) { result in
                let data: Data?
                switch result {
                case .failure(let error):
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(error))
                    return
                case .success(let fileURL):
                    data = try? Data(contentsOf: fileURL)
                    try? FileManager.default.removeItem(at: fileURL)
                }
                guard let data,
                      Self.sha256(of: data) == patch.sha256.lowercased(),
                      let payload = try? JSONDecoder()
                          .decode(PatchPayload.self, from: data),
                      payload.from == patch.from, payload.to == patch.to,
                      let dual = Self.dualRows(payload),
                      payload.deletes.allSatisfy({ $0.count == 2 }),
                      Self.apply(PatchPayload(
                          from: payload.from, to: payload.to,
                          upserts: Array(dual.values),
                          deletes: payload.deletes),
                          to: workURL)
                else {
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(EngineError.badDictionary))
                    return
                }
                for row in payload.deletes {
                    touched[Self.rowKey(row[0], row[1])] = .some(nil)
                }
                for row in dual.values {
                    touched[Self.rowKey(row[0], row[1])] = .some(row)
                }
                step(index + 1)
            }
        }
        step(0)
    }

    private static func apply(_ payload: PatchPayload, to dbURL: URL) -> Bool {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE, nil)
                == SQLITE_OK, let handle else { return false }
        defer { sqlite3_close(handle) }
        guard sqlite3_exec(handle, "BEGIN", nil, nil, nil) == SQLITE_OK
        else { return false }
        var deleteStmt: OpaquePointer?
        var insertStmt: OpaquePointer?
        // Dual-key insert when the DB has the columns
        // (unified base); three-column DBs keep the old
        // insert and simply drop pinyin.
        var dualInsert = true
        if sqlite3_prepare_v2(handle,
            "INSERT INTO entries (code, word, score, pinyin, "
            + "initials) VALUES (?,?,?,?,?)",
            -1, &insertStmt, nil) != SQLITE_OK {
            dualInsert = false
            sqlite3_finalize(insertStmt)
            insertStmt = nil
            _ = sqlite3_prepare_v2(handle,
                "INSERT INTO entries (code, word, score) "
                + "VALUES (?,?,?)", -1, &insertStmt, nil)
        }
        let prepared = sqlite3_prepare_v2(handle,
            "DELETE FROM entries WHERE code=? AND word=?", -1, &deleteStmt, nil)
            == SQLITE_OK && insertStmt != nil
        guard prepared, deleteStmt != nil, insertStmt != nil else {
            sqlite3_finalize(deleteStmt)
            sqlite3_finalize(insertStmt)
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            return false
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func bindDelete(_ code: String, _ word: String) -> Bool {
            sqlite3_reset(deleteStmt)
            sqlite3_bind_text(deleteStmt, 1, code, -1, transient)
            sqlite3_bind_text(deleteStmt, 2, word, -1, transient)
            return sqlite3_step(deleteStmt) == SQLITE_DONE
        }
        var ok = true
        for row in payload.deletes {
            guard row.count == 2, bindDelete(row[0], row[1]) else {
                ok = false; break
            }
        }
        if ok {
            for row in payload.upserts {
                guard row.count == 3 || row.count == 5,
                      let score = Int32(row[2]),
                      bindDelete(row[0], row[1]) else {
                    ok = false; break
                }
                sqlite3_reset(insertStmt)
                sqlite3_bind_text(insertStmt, 1, row[0], -1, transient)
                sqlite3_bind_text(insertStmt, 2, row[1], -1, transient)
                sqlite3_bind_int(insertStmt, 3, score)
                if dualInsert {
                    if row.count == 5 {
                        sqlite3_bind_text(insertStmt, 4, row[3],
                                          -1, transient)
                        sqlite3_bind_text(insertStmt, 5, row[4],
                                          -1, transient)
                    } else {
                        sqlite3_bind_null(insertStmt, 4)
                        sqlite3_bind_null(insertStmt, 5)
                    }
                }
                guard sqlite3_step(insertStmt) == SQLITE_DONE else {
                    ok = false; break
                }
            }
        }
        sqlite3_finalize(deleteStmt)
        sqlite3_finalize(insertStmt)
        guard ok else {
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            return false
        }
        return sqlite3_exec(handle, "COMMIT", nil, nil, nil) == SQLITE_OK
    }

    private static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256(of fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isValidDictionary(at fileURL: URL) -> Bool {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(fileURL.path, &handle,
                              SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle
        else { return false }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT count(*) FROM entries",
                                 -1, &stmt, nil) == SQLITE_OK,
              let stmt
        else { return false }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW
            && sqlite3_column_int(stmt, 0) > 0
    }

    /// Swap a validated staging DB in for `id` on the main thread,
    /// keeping the old file as backup until the new one opens. On any
    /// failure the old DB is restored and reopened, and no version is
    /// recorded. Versions are recorded only after a successful open.
    private func swapInDictionary(stagingURL: URL, id: String,
                                  recordVersions: [String: String],
                                  onSuccess: (() -> Void)? = nil,
                                  completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.main.async { [self] in
            // Hold accessLock for the whole swap: a background
            // candidate search must never step a statement this
            // thread is finalizing or use the db after close.
            // Completion fires after unlocking so a completion
            // that calls back into the engine cannot deadlock.
            accessLock.lock()
            var outcome: Result<Void, Error> =
                .failure(EngineError.badDictionary)
            defer {
                accessLock.unlock()
                completion(outcome)
            }
            let destination = dictionaryURL(id: id)
            let backupURL = dictsURL.appendingPathComponent("\(id).backup.db")
            for stmt in stmtCache.values { sqlite3_finalize(stmt) }
            stmtCache.removeAll()
            candidateCache.removeAll()
            segmentRowsCache.removeAll()
            bestSentenceCache.removeAll()
                lastBeam = nil
            correctedRowsCache.removeAll()
                fuzzyCache.removeAll()
            fuzzyVariantCache.removeAll()
                shortPrefixCache.removeAll()
            assocCache.removeAll()
            if let db { sqlite3_close(db) }
            db = nil
            do {
                try FileManager.default.createDirectory(
                    at: dictsURL, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: backupURL)
                let hadOld = FileManager.default.fileExists(
                    atPath: destination.path)
                if hadOld {
                    try FileManager.default.moveItem(
                        at: destination, to: backupURL)
                }
                do {
                    try FileManager.default.moveItem(
                        at: stagingURL, to: destination)
                } catch {
                    if hadOld {
                        try? FileManager.default.moveItem(
                            at: backupURL, to: destination)
                    }
                    throw error
                }
                // Overlay reload deferred until versions/state
                // are recorded below: reloading here would decode
                // against the old overlay and then again after,
                // doubling the transient peak on the main thread.
                guard openDictionaryUnlocked(id: id,
                                             reloadOverlay: false) else {
                    try? FileManager.default.removeItem(at: destination)
                    if hadOld {
                        try? FileManager.default.moveItem(
                            at: backupURL, to: destination)
                        _ = openDictionaryUnlocked(id: id)
                    }
                    outcome = .failure(EngineError.badDictionary)
                    return
                }
                try? FileManager.default.removeItem(at: backupURL)
                var versions = Settings.defaults
                    .dictionary(forKey: "dict_versions") as? [String: String] ?? [:]
                for (key, value) in recordVersions { versions[key] = value }
                Settings.defaults.set(versions, forKey: "dict_versions")
                loadedDictionaryState =
                    Self.dictionaryStateSnapshot()
                onSuccess?()
                // The single overlay reload for this swap, now
                // that versions/state are recorded (fingerprint
                // mismatch forces one decode + binary index
                // rewrite), so score lanes apply immediately
                // after import without a restart.
                reloadAddonKeys()
                shortPrefixCache.removeAll()
                candidateCache.removeAll()
                segmentRowsCache.removeAll()
                bestSentenceCache.removeAll()
                lastBeam = nil
                correctedRowsCache.removeAll()
                dictionaryGenerationValue &+= 1
        publishDictionarySnapshot()
                buildWordFreqIndex(
                    path: destination.path,
                    generation: dictionaryGenerationValue)
                outcome = .success(())
            } catch {
                _ = openDictionaryUnlocked(id: id)
                outcome = .failure(error)
            }
        }
    }

    enum EngineError: LocalizedError {
        case badCatalog
        case badDictionary
        case noBaseDictionary
        case importBusy

        var errorDescription: String? {
            switch self {
            case .badCatalog: return "词库目录读取失败"
            case .badDictionary: return "词库文件校验失败"
            case .noBaseDictionary: return "请先导入基础词库"
            case .importBusy: return "正在导入词库，请稍候"
            }
        }
    }

    // MARK: - Dictionary queries

    /// Drop memoization caches (memory warning). They rebuild lazily.
    /// Not called on keyboard hide any more: the dictionary-derived
    /// caches stay valid, and learning invalidates only what it affects.
    func clearCaches() {
        accessLock.lock()
        defer { accessLock.unlock() }
        candidateCache.removeAll()
        segmentRowsCache.removeAll()
        bestSentenceCache.removeAll()
                lastBeam = nil
        correctedRowsCache.removeAll()
        fuzzyCache.removeAll()
        fuzzyVariantCache.removeAll()
        pairFreqCache.removeAll()
        shortPrefixCache.removeAll()
        assocCache.removeAll()
        pairMemoScratch.removeAll()
        // The mapped word-frequency index stays mapped:
        // clean file-backed pages are purgeable and do not
        // count as heap footprint, so dropping the mapping
        // saved almost nothing and left collocation checks
        // on the SQL fallback until the next dictionary
        // open. Same reasoning as the overlay mapping.
    }

    /// Keyboard hide: drop the oldest half of every memo
    /// cache (warm half stays for the next appearance) --
    /// full clear on hide was removed earlier because it
    /// made every reappear cold. Caller follows with
    /// malloc_zone_pressure_relief so the arena actually
    /// returns pages; phys_footprint otherwise stays at
    /// the session peak.
    func trimCaches() {
        accessLock.lock()
        defer { accessLock.unlock() }
        candidateCache.trimHalf()
        segmentRowsCache.trimHalf()
        correctedRowsCache.trimHalf()
        fuzzyCache.trimHalf()
        fuzzyVariantCache.trimHalf()
        pairFreqCache.trimHalf()
        assocCache.trimHalf()
        shortPrefixCache.trimHalf()
        pairMemoScratch.removeAll()
        bestSentenceCache.trimHalf()
        lastBeam = nil
    }

    /// Drop per-sentence beam scratch (lastBeam dp+arena,
    /// up to 12000 arena nodes, and the pair-memo bucket
    /// table) at an arena sweep when no composition is in
    /// flight. These are reuse caches, not ranking state:
    /// the next sentence's beam never reuses the previous
    /// sentence's dp, so retaining them across sentences
    /// only pins arena pages (allocated 100 vs inUse 30,
    /// frag 70 in the 1.0.5 log; sweep relief cannot
    /// return pages a live arena array sits in). Caller
    /// gates on empty buffer so a mid-sentence pause does
    /// not lose incremental beam reuse.
    func releaseTransientScratch() {
        accessLock.lock()
        defer { accessLock.unlock() }
        lastBeam = nil
        pairMemoScratch = [:]
    }

    /// Cache occupancy for PerfLog: entries/estimated KB
    /// per cache, so the next memory log shows which cache
    /// actually fills instead of guessing.
    func cacheStats() -> String {
        accessLock.lock()
        defer { accessLock.unlock() }
        func kb(_ cost: Int) -> Int { cost / 1024 }
        return "caches: seg \(segmentRowsCache.count)/\(kb(segmentRowsCache.totalCost))KB"
            + " corr \(correctedRowsCache.count)/\(kb(correctedRowsCache.totalCost))KB"
            + " cand \(candidateCache.count)/\(kb(candidateCache.totalCost))KB"
            + " fuzzyV \(fuzzyVariantCache.count)/\(kb(fuzzyVariantCache.totalCost))KB"
            + " pair \(pairFreqCache.count)/\(kb(pairFreqCache.totalCost))KB"
            + " assoc \(assocCache.count)/\(kb(assocCache.totalCost))KB"
            + " shortPrefix \(shortPrefixCache.count)/\(kb(shortPrefixCache.totalCost))KB"
            + " wordFreq \(wordFreqCount)"
            + " overlay \(overlay.count)/\(overlay.frequencyCount)"
            + "/\(overlay.mappedBytes / 1024)KBmap"
            + " bigram \(bigrams.count)/"
            + "\(bigrams.values.reduce(0) { $0 + $1.count })"
            + " learn \(userCounts.count)+\(codeCounts.count)"
            + "+\(userPhrases.count)"
            + " ctx \(contextCounts.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } })"
            + " fuzzy \(fuzzyCache.count)/\(kb(fuzzyCache.totalCost))KB"
            + " bestSent \(bestSentenceCache.count)"
            + " learnLeaf \(codeCounts.values.reduce(0) { $0 + $1.count })"
            + "+\(userPhrases.values.reduce(0) { $0 + $1.count })"
            + " lastLearned \(lastLearned.count)"
            + " lastBeam \(lastBeam?.dp.reduce(0) { $0 + $1.count } ?? 0)"
            + "/arena\(lastBeam?.arena.count ?? 0)"
    }

    private var stmtCache: [String: OpaquePointer] = [:]
    // No heap memo of raw dictionary rows: exact/word lookups
    // are covering-index-only against the mmap'd DB (~0.02ms
    // locally, prepared statements reused via stmtCache), so
    // caching [(String, Int)] copies only duplicated SQLite's
    // page cache on the heap -- the 26->68MB typing growth.
    // Remaining caches hold derived/boosted results only
    // (segment top-4/5, corrected top-4, candidate lists),
    // each byte-capped.

    /// Beam segment rows (kept 6, boosted) memoized by code:
    /// typing a sentence re-asks the same segment codes every
    /// keystroke as the buffer grows. Cleared wherever
    /// candidateCache is cleared wholesale (learn, dictionary
    /// swap, memory warning) since rows carry personal boost.
    // Cache byte quotas are unified in MEMORY-MANAGEMENT.md:
    // seg 1.0 + corr 0.75 + shortPrefix 0.5 + cand 1.0 +
    // fuzzy 0.25 + fuzzyV 0.5 + pair 0.25 + assoc 0.25
    // = 4.5MB total estimated cost. Raising one means
    // lowering another; do not grow the sum ad hoc.
    private var segmentRowsCache = HalfEvictingCache<String, [(String, Int)]>(limit: 1500, byteLimit: 1_000_000, costOf: { rows in rows.reduce(48) { $0 + 48 + $1.0.utf8.count } })
    /// Last beam dp for incremental reuse when the buffer grows
    /// by a syllable: positions before the new syllable were
    /// already expanded and pruned last keystroke.
    /// Beam dp state: score, arena node, last word, bonus
    /// taken, corrected flag. The sentence text is NOT
    /// carried per state (that concatenated the whole
    /// sentence on every expansion -- the largest per-key
    /// allocation churn left in the beam); each state
    /// points at an arena node (parent + word) and the
    /// text is reconstructed once for the final states.
    private struct BeamState {
        var score: Int
        var node: Int
        var last: String
        var bonus: Int
        var corrected: Bool
    }
    private struct BeamNode {
        var parent: Int
        var word: String
    }
    private var lastBeam: (buffer: String, correction: Bool,
                           dp: [[BeamState]],
                           arena: [BeamNode])?
    private var correctedRowsCache = HalfEvictingCache<String, [(String, Int)]>(limit: 1000, byteLimit: 750_000, costOf: { rows in rows.reduce(48) { $0 + 48 + $1.0.utf8.count } })
    /// Best clean sentence per (buffer, context), filled by
    /// computeCandidates whenever the beam runs. The odd-
    /// length tail needs it for predictive completions and
    /// used to re-run a whole clean beam for it on every
    /// odd keystroke: lastBeam holds the correction beam
    /// from the even keystroke, so the reuse gate (same
    /// correction flag) always missed and the tail paid a
    /// second full beam (~half of tail avg 5.99ms on
    /// device, 1.1.27 log). 64 entries is plenty: only
    /// the just-typed even prefix is ever asked for.
    private var bestSentenceCache = HalfEvictingCache<String, (String, Int)>(limit: 64, byteLimit: 65_536, costOf: { 64 + $0.0.utf8.count })
    /// Beam pair-bonus memo scratch, reused across calls
    /// with capacity retained (MEMORY-MANAGEMENT.md temp
    /// reuse item): a fresh nested dictionary per keystroke
    /// was pure alloc/free churn in the arena. Only touched
    /// under accessLock (beamSentences callers all hold it),
    /// cleared at the start of every beam.
    private var pairMemoScratch: [String: [String: Int]] = [:]

    private func query(sql: String, bind: String, limit: Int) -> [(String, Int)] {
        let perfT0 = CFAbsoluteTimeGetCurrent()
        defer {
            PerfLog.queryCount += 1
            PerfLog.queryMs += (CFAbsoluteTimeGetCurrent() - perfT0) * 1000
        }
        guard let db else { return [] }
        let stmt: OpaquePointer?
        if let cached = stmtCache[sql] {
            stmt = cached
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK
            else { return [] }
            stmt = prepared
            stmtCache[sql] = prepared
        }
        sqlite3_bind_text(stmt, 1, bind, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        sqlite3_bind_int(stmt, 2, Int32(limit))
        var rows: [(String, Int)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cText = sqlite3_column_text(stmt, 0) {
                rows.append((String(cString: cText), Int(sqlite3_column_int(stmt, 1))))
            }
        }
        return rows
    }

    private func exact(_ code: String, limit: Int) -> [(String, Int)] {
        let rows = query(
            sql: "SELECT word, score FROM entries WHERE code = ? ORDER BY score DESC LIMIT ?",
            bind: code, limit: limit)
        // Fetch-window guard, same shape as prefix's two
        // pages: ORDER BY stored score lets addon rows
        // (8100-9200) fill the whole LIMIT and push daily
        // rows out before frequencyScore ever sees them.
        // Measured on the merged dictionary this is rare
        // today (codes are sparse; no 2-4 syllable code
        // loses its base top-1 at limit 50, fuzzy variants
        // at limit 3 lose it for 0.2% of 2-syllable codes),
        // but it grows with every addon pack. Only pay the
        // second query when the page came back full with
        // addon-band scores in it; callers re-rank by
        // frequency and cut to their own keep count.
        guard rows.count == limit,
              rows.contains(where: { $0.1 > Self.dailyScoreCeiling })
        else { return rows }
        let daily = query(
            sql: "SELECT word, score FROM entries WHERE code = ? "
                + "AND score <= \(Self.dailyScoreCeiling) "
                + "ORDER BY score DESC LIMIT ?",
            bind: code, limit: limit)
        var seen = Set(rows.map { $0.0 })
        return rows + daily.filter { seen.insert($0.0).inserted }
    }

    /// Prefix scans for 1-2 letter codes are the one raw-row
    /// result worth memoizing: ORDER BY score over a code
    /// range needs a temp B-tree sort of the whole slice
    /// (~0.26ms locally vs 0.02ms exact). Key space is a few
    /// hundred codes; byte-capped like every other cache
    /// (it used to be an unbounded dictionary).
    private var shortPrefixCache = HalfEvictingCache<String, [(String, Int)]>(limit: 800, byteLimit: 500_000, costOf: { rows in rows.reduce(48) { $0 + 48 + $1.0.utf8.count } })

    /// Fill the 26 single-initial entries off the typing
    /// path. A cold initial is 26 index seeks plus a
    /// frequencyScore pass over every single under it
    /// (y: 726 rows) with scattered mmap page faults --
    /// that cold scan is the remaining tail-sentence
    /// spike (avg 2.42 / p95 10.45 on device, 1.1.30
    /// log; warm initials are a cache hit). Runs on a
    /// utility queue after the overlay lands (rows carry
    /// frequencyScore, so prewarming before the overlay
    /// would memoize pre-overlay scores), taking
    /// accessLock per initial and releasing it between
    /// initials so typing interleaves; a dictionary swap
    /// mid-prewarm aborts via the generation check (the
    /// swap clears the cache and starts its own prewarm).
    /// Resident cost is the cache's existing byte quota:
    /// 26 entries of <=256 rows, ~340KB estimated, inside
    /// the 500KB shortPrefix budget.
    private func prewarmShortPrefixCache() {
        DispatchQueue.global(qos: .utility).async { [self] in
            accessLock.lock()
            let generation = dictionaryGenerationValue
            accessLock.unlock()
            for initial in "abcdefghijklmnopqrstuvwxyz" {
                accessLock.lock()
                guard dictionaryGenerationValue == generation,
                      db != nil else {
                    accessLock.unlock()
                    return
                }
                _ = prefix(String(initial), limit: 60,
                           singleCharacterOnly: true)
                accessLock.unlock()
            }
        }
    }

    private func prefix(_ code: String, limit: Int,
                        singleCharacterOnly: Bool = false) -> [(String, Int)] {
        if code.count <= 2 {
            // Limit-independent entry: the tail path asks
            // limit 60 for a lone initial, the
            // single-letter lane asks 256/1024 -- keyed by
            // limit, each was a separate cold range scan
            // (tail-sentence avg 5.5-6ms on device, most
            // of it first-touch prefix SQL per initial).
            // Fetch/store the widest head once (256; the
            // 1024 full-set ask still gets its own entry
            // via the >256 branch below) and slice.
            if limit <= 256 {
                let key = "\(code)|\(singleCharacterOnly)"
                if let hit = shortPrefixCache[key] {
                    return Array(hit.prefix(limit))
                }
                let rows = prefixUncached(
                    code, limit: 256,
                    singleCharacterOnly: singleCharacterOnly)
                shortPrefixCache[key] = rows
                return Array(rows.prefix(limit))
            }
            let key = "\(code)|\(limit)|\(singleCharacterOnly)"
            if let hit = shortPrefixCache[key] { return hit }
            let rows = prefixUncached(code, limit: limit,
                                      singleCharacterOnly: singleCharacterOnly)
            shortPrefixCache[key] = rows
            return rows
        }
        return prefixUncached(code, limit: limit,
                              singleCharacterOnly: singleCharacterOnly)
    }

    private func prefixUncached(_ code: String, limit: Int,
                                singleCharacterOnly: Bool = false) -> [(String, Int)] {
        // Range scan on the code index: [code, code + "{") covers all completions.
        guard let db else { return [] }
        // One-letter single-character completion (the odd-
        // length tail's predictive lane and the lone-initial
        // lane): the range form below scans every code
        // starting with the initial -- all lengths -- and
        // temp-B-tree sorts it, because length(code)=2 is
        // not indexable (tail-sentence avg 8.3ms on device,
        // 1.1.29 log, most of it this cold scan per new
        // initial). Length-2 codes under one initial are
        // exactly 26 index seeks; each returns its singles
        // in stored-score order from the covering index.
        // Per-code fetch is capped at the caller's limit:
        // a code contributing more than `limit` rows to a
        // top-`limit` merge is impossible by construction.
        if singleCharacterOnly, code.count == 1 {
            var merged: [String: Int] = [:]
            for second in "abcdefghijklmnopqrstuvwxyz" {
                let full = code + String(second)
                for (word, score) in query(
                    sql: "SELECT word, score FROM entries "
                        + "WHERE code = ? AND length(word) = 1 "
                        + "ORDER BY score DESC LIMIT ?",
                    bind: full, limit: limit) {
                    let layered = frequencyScore(
                        full, word, score)
                    if merged[word] == nil
                        || layered > merged[word]! {
                        merged[word] = layered
                    }
                }
            }
            return merged
                .map { ($0.key, $0.value) }
                .sorted { $0.1 > $1.1 }
                .prefix(limit)
                .map { $0 }
        }
        // The single-character variant filters in SQL, not after LIMIT:
        // high-scored multi-character addon words (aiye 爱液) would
        // otherwise fill the whole page and leave nothing to show.
        // code is selected so an addon overlay can be capped without
        // a second lookup. Two fetches: the raw top (addon packs
        // score 8100–9200 and would fill a single LIMIT) and the
        // daily band (score <= 7000), merged after capping.
        let sql = singleCharacterOnly ? """
            SELECT code, word, score FROM entries
            WHERE code >= ? AND code < ? AND code != ?
              AND length(code) = 2 AND length(word) = 1
            ORDER BY score DESC LIMIT ?
            """ : """
            SELECT code, word, score FROM entries
            WHERE code >= ? AND code < ? AND code != ?
            ORDER BY score DESC LIMIT ?
            """
        let dailySQL = singleCharacterOnly ? """
            SELECT code, word, score FROM entries
            WHERE code >= ? AND code < ? AND code != ?
              AND length(code) = 2 AND length(word) = 1
              AND score <= \(Self.dailyScoreCeiling)
            ORDER BY score DESC LIMIT ?
            """ : """
            SELECT code, word, score FROM entries
            WHERE code >= ? AND code < ? AND code != ?
              AND score <= \(Self.dailyScoreCeiling)
            ORDER BY score DESC LIMIT ?
            """
        // Cached statement: prefix runs every keystroke, re-preparing
        // the SQL each time was wasted main-thread work.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func fetch(_ sql: String) -> [(String, String, Int)] {
            let stmt: OpaquePointer?
            if let cached = stmtCache[sql] {
                stmt = cached
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
            } else {
                var prepared: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK
                else { return [] }
                stmt = prepared
                stmtCache[sql] = prepared
            }
            sqlite3_bind_text(stmt, 1, code, -1, transient)
            sqlite3_bind_text(stmt, 2, code + "{", -1, transient)
            sqlite3_bind_text(stmt, 3, code, -1, transient)
            sqlite3_bind_int(stmt, 4, Int32(limit))
            var rows: [(String, String, Int)] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let codeText = sqlite3_column_text(stmt, 0),
                   let wordText = sqlite3_column_text(stmt, 1) {
                    rows.append((
                        String(cString: codeText),
                        String(cString: wordText),
                        Int(sqlite3_column_int(stmt, 2))))
                }
            }
            return rows
        }
        var merged: [String: Int] = [:]
        let sources = overlay.isEmpty
            ? [fetch(sql)]
            : [fetch(sql), fetch(dailySQL)]
        for rows in sources {
            for (rowCode, word, score) in rows {
                let layered = frequencyScore(rowCode, word, score)
                if merged[word] == nil || layered > merged[word]! {
                    merged[word] = layered
                }
            }
        }
        return merged
            .map { ($0.key, $0.value) }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map { $0 }
    }

    // MARK: - Candidates

    private var candidateCache = HalfEvictingCache<String, CachedCandidates>(limit: 250, byteLimit: 1_000_000, costOf: { c in c.result.reduce(
            256 + (c.words.count + c.prevs.count
                   + c.codes.count) * 16
        ) { $0 + 96 + $1.text.utf8.count } })
    private var fuzzyCache = HalfEvictingCache<String, [(String, Int)]>(limit: 250, byteLimit: 250_000, costOf: { rows in rows.reduce(48) { $0 + 48 + $1.0.utf8.count } })

    // What the computation in flight has read from the learning state
    // (see CachedCandidates). Nested candidates(for:) calls (odd
    // buffers reuse the even prefix) fold their reads into the outer one.
    private var trackDepth = 0
    private var trackWords = Set<Int>()
    private var trackPrevs = Set<Int>()
    private var trackCodes = Set<Int>()
    private var trackExpiry = TimeInterval.infinity

    /// Candidates for `buffer`. `previousWord` is the word
    /// committed just before this composition (empty at a
    /// fresh start): context learning re-ranks by what the
    /// user picked after that word under this code. With
    /// no previous word the result -- and the cache key --
    /// are exactly what they were before context learning.
    /// Head set for the per-keystroke path: the strip
    /// renders 20 buttons and rerank reads 16, so generation
    /// keeps lane heads wide enough that the first 20 rows
    /// are identical to the full set's first 20 (exact keep
    /// 32, partial keep 24 per length, single-letter keep
    /// 32 -- each lane's contribution to a 20-row head is
    /// at most 20). The tail lanes (yi exact 135 rows,
    /// one-letter completion 726) are not fetched, sorted,
    /// deduped or cached on every keystroke; that was the
    /// 1.1.22 compute regression (avg 1.42 -> 7.06ms on a
    /// warmup-heavy sample, lane rows per buffer avg 24 /
    /// p95 47 / max 155 offline). The expanded panel is the
    /// only tail consumer and asks for fullCandidates.
    func candidates(for buffer: String,
                    previousWord: String = "") -> [Candidate] {
        accessLock.lock()
        defer { accessLock.unlock() }
        return candidatesLocked(for: buffer,
                                previousWord: previousWord,
                                fullSet: false)
    }

    /// Full candidate set for the expanded panel: every
    /// exact/partial/completion row, same order as the head
    /// set's prefix. Cached separately from the head set so
    /// opening the panel never evicts the per-keystroke
    /// entries, and typing with the panel open reuses it on
    /// backspace. yi returns all 135 characters here.
    func fullCandidates(for buffer: String,
                        previousWord: String = "") -> [Candidate] {
        accessLock.lock()
        defer { accessLock.unlock() }
        return candidatesLocked(for: buffer,
                                previousWord: previousWord,
                                fullSet: true)
    }

    /// The context-learning key for a previous word: its
    /// last two characters (the whole word when shorter).
    /// One derivation for learning and lookup, so the two
    /// can never disagree about the key.
    private static func contextKey(
        for previousWord: String
    ) -> String {
        String(previousWord.suffix(2))
    }

    private func candidatesLocked(
        for buffer: String, previousWord: String = "",
        fullSet: Bool
    ) -> [Candidate] {
        let now = Date().timeIntervalSince1970
        let context = Self.contextKey(for: previousWord)
        // The result depends on the context now, so the
        // cache key carries it; the no-context key stays
        // the bare buffer.
        let cacheKey = (context.isEmpty
            ? buffer : buffer + "\u{1}" + context)
            + (fullSet ? "\u{2}F" : "")
        if let cached = candidateCache[cacheKey] {
            // Still valid unless a consulted word's age bracket
            // (7d / 30d recency factor) has rolled over since.
            if now < cached.expiry {
                PerfLog.recordCounter("spCandHit")
                if trackDepth > 0 {
                    trackWords.formUnion(cached.words)
                    trackPrevs.formUnion(cached.prevs)
                    trackCodes.formUnion(cached.codes)
                    trackExpiry = min(trackExpiry, cached.expiry)
                }
                return cached.result
            }
            candidateCache[cacheKey] = nil
        }
        PerfLog.recordCounter("spCandMiss")
        boostNow = now
        let outerWords = trackWords
        let outerPrevs = trackPrevs
        let outerCodes = trackCodes
        let outerExpiry = trackExpiry
        trackWords = []
        trackPrevs = []
        trackCodes = []
        trackExpiry = .infinity
        trackDepth += 1
        let result = computeCandidates(for: buffer,
                                       context: context,
                                       fullSet: fullSet)
        trackDepth -= 1
        let entry = CachedCandidates(
            result: result, words: trackWords, prevs: trackPrevs,
            codes: trackCodes, expiry: trackExpiry)
        candidateCache[cacheKey] = entry
        if trackDepth > 0 {
            trackWords = outerWords.union(entry.words)
            trackPrevs = outerPrevs.union(entry.prevs)
            trackCodes = outerCodes.union(entry.codes)
            trackExpiry = min(outerExpiry, entry.expiry)
        } else {
            trackWords = []
            trackPrevs = []
            trackCodes = []
            trackExpiry = .infinity
        }
        return result
    }

    /// Learned phrases for `code`, best first. Ranking is decayed
    /// count (same 7d / 30d age brackets as userBoost), then most
    /// recently picked, then text so the order is deterministic.
    /// One accidental pick (count 1, fresh) is therefore pushed
    /// back below the intended text by a single correct pick:
    /// counts tie and recency decides. Legacy phrases with no
    /// recorded time count as epoch 0 for recency and take the
    /// middle decay factor (their age is unknown, not infinite),
    /// keeping their relative count order among themselves.
    /// Also feeds trackExpiry so a cached candidate list cannot
    /// outlive the next decay-bracket boundary of a phrase it used.
    private func rankedPhrases(
        for code: String
    ) -> [(text: String, effective: Double, lastPicked: Double)] {
        guard let phrases = userPhrases[code] else { return [] }
        let times = userPhraseTimes[code] ?? [:]
        return phrases.map { text, count in
            let last = times[text] ?? 0
            let ageDays = (boostNow - last) / 86400
            if trackDepth > 0, last > 0 {
                if ageDays < 7 {
                    trackExpiry = min(trackExpiry, last + 7 * 86400)
                } else if ageDays < 30 {
                    trackExpiry = min(trackExpiry, last + 30 * 86400)
                }
            }
            let factor = last == 0 ? 0.6
                : (ageDays < 7 ? 1.0 : (ageDays < 30 ? 0.6 : 0.3))
            return (text: text,
                    effective: Double(count) * factor,
                    lastPicked: last)
        }.sorted {
            if $0.effective != $1.effective {
                return $0.effective > $1.effective
            }
            if $0.lastPicked != $1.lastPicked {
                return $0.lastPicked > $1.lastPicked
            }
            return $0.text < $1.text
        }
    }

    /// Dictionary rows for `code` with the user's learned phrases
    /// for that exact code merged in. Boosts only re-rank rows a
    /// query already fetched, so a learned rare character ranked
    /// below the fetch limit could never resurface in partial or
    /// beam candidates no matter how often it was picked. The
    /// phrase table is keyed by code, so merging is a dictionary
    /// lookup, not another query. At most two phrases merge. The
    /// merged score is a target net score tied to the phrase's
    /// decayed count: 2300 + 300 per effective pick, capped at
    /// 3500. Basis: a common dictionary word sits around 4200
    /// (记不住 exact is 4218), so even a well-established learned
    /// phrase stays below common words and cannot push them out
    /// of the segment's kept slots, while 2300 is well above the
    /// rare-character tail it has to beat to enter partial's
    /// top 8; a fresh single pick (effective 1) lands at 2600
    /// and fades with the same 7d/30d decay as the ranking.
    /// Callers add userBoost on top of every row, and the pick
    /// that taught the phrase also fed userCounts via learn(),
    /// so the boost is subtracted back out here: the phrase is
    /// counted once, at the target, not target + boost. A phrase
    /// already in the rows keeps the higher raw score, so a
    /// dictionary row's own score plus its boost is unchanged.
    private func rowsWithLearnedPhrases(
        _ rows: [(String, Int)], code: String
    ) -> [(String, Int)] {
        // The result now depends on this segment code's phrases,
        // not just the whole buffer's: record it so learnPhrase
        // for the segment drops cached lists that merged it in.
        trackCodes.insert(code.hashValue)
        let learned = rankedPhrases(for: code).prefix(2)
        guard !learned.isEmpty else { return rows }
        var merged = rows
        for phrase in learned {
            // Weak phrase (one pick): resurface target only,
            // codeBoost subtracted so it is counted once.
            // Strong phrase (effective >= 2, the front-lane
            // pin grade): the user has taught this code ->
            // text mapping at least twice, so in composition
            // it must compete as a personal common word, not
            // a 3500-capped guest. Device xnzl: 现在/心在
            // both pinned for the code, but the segment row
            // capped at 3500 lost to 心+在 singles carrying
            // stacked codeBoosts, so the whole sentence came
            // out 心在的问题出在那里 and 现在 only existed in
            // the corrected lane (xmzl variant, -2600). A
            // strong phrase therefore targets common-word
            // level (4200 + 300/pick past 2, cap 5400) and
            // keeps its codeBoost stacked on top, the same
            // personal evidence the singles carry. The
            // competing learned phrase for the same code
            // gets the same treatment, so effective count
            // decides between them. No learning state
            // offline, so corpus/235 numbers cannot move.
            let strong = phrase.effective >= 2
            let target = strong
                ? 4200 + Int(min(phrase.effective - 2, 4) * 300)
                : 2300 + Int(min(phrase.effective, 4) * 300)
            let score = strong
                ? target
                : target - codeBoost(code, phrase.text)
            if let index = merged.firstIndex(where: { $0.0 == phrase.text }) {
                merged[index].1 = max(merged[index].1, score)
            } else {
                merged.append((phrase.text, score))
            }
        }
        return merged
    }

    /// One-time migration of legacy word-only counts into
    /// code-keyed counts, under each word's highest-scored
    /// dictionary code. Word-only boost crossed readings
    /// (的 learned under de also boosted di); after this,
    /// userCounts stays empty and only codeCounts learns.
    private var legacyCountsMigrated = false
    private func migrateLegacyCountsIfNeeded() {
        guard !legacyCountsMigrated, db != nil else { return }
        legacyCountsMigrated = true
        guard !userCounts.isEmpty else { return }
        for (word, count) in userCounts {
            let rows = query(
                sql: "SELECT code, score FROM entries "
                    + "WHERE word = ? ORDER BY score DESC LIMIT ?",
                bind: word, limit: 1)
            guard let code = rows.first?.0, code.count >= 2
            else { continue }
            let existing = codeCounts[code]?[word] ?? 0
            codeCounts[code, default: [:]][word] =
                max(existing, min(count, 8))
        }
        userCounts = [:]
        candidateCache.removeAll()
        segmentRowsCache.removeAll()
        bestSentenceCache.removeAll()
                lastBeam = nil
        correctedRowsCache.removeAll()
        schedulePersist()
    }

    private func computeCandidates(
        for buffer: String, context: String = "",
        fullSet: Bool
    ) -> [Candidate] {
        guard !buffer.isEmpty else { return [] }
        migrateLegacyCountsIfNeeded()
        // Context learning consulted this context: record it
        // so a pick in the same context drops this cached
        // list (learnContextUnlocked), the same targeted
        // invalidation learnBigram uses for its prev word.
        if !context.isEmpty {
            trackPrevs.insert(context.hashValue)
        }
        var result: [Candidate] = []
        result.reserveCapacity(fullSet ? 192 : 64)
        // Dedupe key as a value type: interpolating
        // "\(text)|\(consumed)" allocated a fresh string
        // (and hashed it) for every lane row on every
        // keystroke -- hundreds of allocations once the
        // full set landed in generation.
        struct RowKey: Hashable {
            let text: String
            let consumed: Int
        }
        var seen = Set<RowKey>()
        seen.reserveCapacity(fullSet ? 192 : 64)
        func add(_ text: String, _ consumed: Int, _ score: Int,
                 source: Candidate.Source = .exact) {
            let key = RowKey(text: text, consumed: consumed)
            guard !seen.contains(key) else { return }
            seen.insert(key)
            result.append(Candidate(text: text, consumed: consumed,
                                    score: score, source: source))
        }
        // Exact lane: stored score is source priority. Legacy
        // word boost stays here only, so old learning is kept
        // but cannot cross a reading into beam or prefix.
        // Context boost joins here and on clean beam
        // sentences (beamSentences): the two lanes that
        // cover the whole buffer under the code as typed.
        // Partial segments, fuzzy and corrected guesses get
        // none -- the pick was learned under the full code
        // in this context, not under a fragment or a typo.
        func boostedExact(_ rows: [(String, Int)]) -> [(String, Int)] {
            // Frequency lane, not stored score: addon rows carry
            // inflated stored scores (adult 飕飕 8270 vs base
            // 搜搜 4084) and exact ordering by stored score put
            // cold addon words ahead of common base words for
            // the same code. Addon-only words keep the neutral
            // frequency floor, so they still surface near the
            // front when typed in full.
            rows.map {
                ($0.0, frequencyScore(buffer, $0.0, $0.1)
                    + userBoost($0.0) + codeBoost(buffer, $0.0)
                    + contextBoost(context, buffer, $0.0))
            }.sorted { $0.1 > $1.1 }
        }
        func boostedSegment(_ code: String, _ rows: [(String, Int)]) -> [(String, Int)] {
            rows.map { ($0.0, $0.1 + codeBoost(code, $0.0)) }
                .sorted { $0.1 > $1.1 }
        }

        // What the user picked for this exact code before comes
        // first: it is the strongest signal there is, and for a
        // picked sentence that is not a dictionary entry it is the
        // only path by which the pick can ever resurface.
        trackCodes.insert(buffer.hashValue)
        // Texts the correction reserve must never displace:
        // learned phrases for this code and exact whole words
        // (an adult-package word typed in full included).
        var protectedTexts = Set<String>()
        // Only a phrase picked at least twice (decayed) earns
        // the front lane. A single pick used to pin its text
        // first for this code forever (score 100000), so one
        // accidental or context-specific pick (出显的/出线的
        // for iuxmde) buried the common 出现的, whose beam
        // score leads by ~3650. Weak phrases are inserted
        // after the top two below, still visible, and a
        // second pick promotes them to the front lane.
        var weakPhrases: [(text: String, effective: Double)] = []
        for phrase in rankedPhrases(for: buffer).prefix(3) {
            protectedTexts.insert(phrase.text)
            if phrase.effective >= 2 {
                add(phrase.text, buffer.count,
                    100_000 + Int(phrase.effective * 100))
            } else {
                weakPhrases.append((phrase.text, phrase.effective))
            }
        }

        let syllables = buffer.count / 2
        var correctedSentences: [(String, Int)] = []
        var deferredFuzzy: [(String, Int)] = []
        var cleanSentenceBest: Int?
        var exactFifth: (String, Int)?
        if buffer.count % 2 == 0 {
            // One candidate set for strip and expanded panel:
            // the strip renders a head window (20 buttons) and
            // rerank reads the head (16), but generation must
            // not truncate to that window -- it used to keep 30
            // exact rows, so yi showed 30 of its 135 single
            // characters in the expanded panel and 乙 (rank 38)
            // was unreachable there. Fetch the whole exact lane.
            // 512 is a safety bound, not a window: audited
            // 2026-12-14 on the merged dictionary (base
            // 2026.12.14.1 + all addon packs), the largest exact
            // lane of any code is yi with 135 rows, 4-letter
            // codes peak at 32, longer codes at 8.
            var stageT0 = CFAbsoluteTimeGetCurrent()
            // Head mode fetches 64 by stored score and keeps
            // 32 after the frequency re-rank: wider than the
            // pre-full-set fetch (50 -> 30), so a learned or
            // frequency-promoted row still reaches the head,
            // without sorting yi's 135 rows per keystroke.
            let exactFetched = boostedExact(
                exact(buffer, limit: fullSet ? 512 : 64))
            let exactRows = fullSet
                ? exactFetched
                : Array(exactFetched.prefix(32))
            // Adjacent-key typo correction (nihj / nihl -> 你好). Fuzzy
            // rows get NO personal-frequency boost and are capped below
            // the best exact match: a frequently picked 和 (he) must
            // never outrank the exact 呢 for ne.
            // Whole-buffer fuzzy variants cost ~30 SQL lookups
            // per keystroke; at 3+ syllables the beam's segment
            // correction already covers one mistyped letter, so
            // only run whole-buffer fuzzy for 1-2 syllables.
            var fuzzyRows = syllables >= 3 ? [] : fuzzy(buffer)
            if let bestExact = exactRows.first?.1 {
                fuzzyRows = fuzzyRows.map { ($0.0, min($0.1, bestExact - 1)) }
            }
            PerfLog.recordStage("exact+fuzzy", stageT0)
            if exactRows.count >= 5 { exactFifth = exactRows[4] }
            // protectedTexts stays learned phrases only:
            // exact rows are full-coverage by construction
            // and the reserve slot search already requires
            // a non-full row, so unioning every exact text
            // into a Set per keystroke protected nothing.
            // One beam pass: clean and corrected paths share the
            // dp (state carries a corrected flag). The previous
            // two passes re-ran the clean dp inside the correcting
            // beam, ~2.6x the clean expansions per keystroke; the
            // unified beam measures 1.60x (eval_rank.py --inject).
            stageT0 = CFAbsoluteTimeGetCurrent()
            let beamResult: (clean: [(String, Int)],
                             corrected: [(String, Int)]) =
                syllables >= 3
                ? beamSentences(buffer, allowCorrection: true,
                                context: context)
                : (clean: syllables >= 2
                       ? bestSentences(buffer, context: context)
                       : [],
                   corrected: [])
            PerfLog.recordStage("beam", stageT0)
            if let best = beamResult.clean.first {
                bestSentenceCache[buffer + "\u{1}" + context] = best
            }
            stageT0 = CFAbsoluteTimeGetCurrent()
            let sentences = beamResult.clean
            correctedSentences = beamResult.corrected
            cleanSentenceBest = sentences.first?.1
            let corrected = correctedSentences
            if syllables >= 3 {
                // Exact whole words first, then beam sentences, then
                // typo corrections. 5 and 5, not 10 and 3: on the
                // eval set exact10+beam3 put the expected text in
                // the first 5 for 203/234, exact5+beam5 for 215/234,
                // top-1 unchanged at 171 and jibuvu still 记不住.
                // A segmentation guess still cannot lead: exact
                // occupies the front.
                for row in exactRows.prefix(5) {
                    add(row.0, buffer.count, row.1)
                }
                // Clean and corrected sentences merged by score,
                // with one constraint: a corrected sentence never
                // leads the beam lane while a clean sentence
                // exists. Exact rows already lead the list, but
                // with no exact row a corrected sentence could
                // otherwise become the space-commit candidate on
                // clean input. The best clean sentence is placed
                // first; the rest merge by score (the corrected
                // path already carries the penalty).
                var placed = Set<String>()
                if let bestClean = sentences.first {
                    placed.insert(bestClean.0)
                    add(bestClean.0, buffer.count, bestClean.1,
                        source: .beamClean)
                }
                // Merge gate (see correctionMergeGap): when the
                // clean beam is clearly stronger, corrected
                // sentences stay out of the lane -- that is the
                // clean-input pollution source. They remain
                // reserve candidates below.
                var mergeCorrected = corrected
                if let bestClean = sentences.first,
                   let bestCorrected = corrected.first,
                   bestClean.1 - bestCorrected.1
                       > Self.correctionMergeGap {
                    mergeCorrected = []
                }
                let merged = (sentences.map {
                        ($0.0, $0.1, Candidate.Source.beamClean)
                    } + mergeCorrected.map {
                        ($0.0, $0.1, Candidate.Source.corrected)
                    }).sorted { $0.1 > $1.1 }
                for sentence in merged where placed.count < 5 {
                    if placed.insert(sentence.0).inserted {
                        add(sentence.0, buffer.count, sentence.1,
                            source: sentence.2)
                    }
                }
                // The best corrected sentence rides right
                // behind the merged lane even when it did
                // not place there. It used to exist only
                // inside the lane or the position-5
                // reserve; when learning/context boosts
                // pushed five clean variants ahead of it
                // and the reserve found no disposable slot
                // (top 5 all full-coverage, no exact #5),
                // the correction vanished from the list
                // entirely -- yu'gl'hk'ys on device showed
                // no 应该好用 in the expanded panel at all,
                // while offline it ranked 3rd. Behind the
                // lane it stays out of the top 5, but the
                // expanded panel and the rerank head (top
                // 16) always see it, so gram evidence can
                // still promote it (see runRerank).
                if let bestCorrected = corrected.first {
                    add(bestCorrected.0, buffer.count,
                        bestCorrected.1, source: .corrected)
                }
                for row in exactRows.dropFirst(5) {
                    add(row.0, buffer.count, row.1)
                }
                for row in corrected.dropFirst() {
                    add(row.0, buffer.count, row.1,
                        source: .corrected)
                }
                // Beam sentences past the merged lane ride
                // the tail: exact order is untouched, but
                // the rerank head (top 16) can now reach a
                // sentence the engine ranked 6th-16th and
                // promote it through the gate when model +
                // gram agree it belongs. Without this the
                // wider dp pool changed nothing the rerank
                // could see.
                // (add() dedups the ones already placed in
                // the merged lane, which may hold fewer than
                // 5 clean sentences when corrections merge.)
                for sentence in sentences {
                    add(sentence.0, buffer.count, sentence.1,
                        source: .beamClean)
                }
                for row in fuzzyRows {
                    add(row.0, buffer.count, row.1, source: .fuzzy)
                }
            } else {
                // Two syllables: exact whole words first, then the
                // exact sentence, then typo corrections. Merging
                // fuzzy rows into the whole-word list put them ahead
                // of the sentence: dmha has no exact whole word, so
                // the correction dmhw 电话 topped the list and the
                // exact 点哈 sat behind every correction. A guessed
                // typo must never outrank what was actually typed.
                for row in exactRows { add(row.0, buffer.count, row.1) }
                if let sentence = sentences.first {
                    add(sentence.0, buffer.count, sentence.1,
                        source: .beamClean)
                }
                // Front-lane gate for typo guesses. Exact rows
                // already all precede fuzzy, so pollution only
                // happens when exact is sparse (gltb: 2 exact
                // rows, then 包头/摇头/过头 filled the strip).
                // A credible typo target is a common word: its
                // penalised score (frequency - 2600) stays high.
                // Weak guesses defer behind the partial lane --
                // still in the list and the expanded panel,
                // just not occupying the front strip on clean
                // input. Blind test (3000 random 2-syllable
                // codes, merged packs): fuzzy slots in top 6
                // 3.81 -> 1.30 per code; typo recovery (800
                // injected adjacent-key errors on common words)
                // top5 722/800 unchanged. A frequency-scaled
                // penalty was measured and rejected: it pushed
                // intended words under the gate (top5 628/800).
                for row in fuzzyRows {
                    if row.1 >= 2200 {
                        add(row.0, buffer.count, row.1,
                            source: .fuzzy)
                    } else {
                        deferredFuzzy.append(row)
                    }
                }
            }
            // Lane assembly (exact/beam/corrected/fuzzy
            // merge + dedupe) was unmeasured: about half
            // of compute<=8 sat outside the three stages.
            PerfLog.recordStage("merge", stageT0)
            // Partial words: choose the first word, keep the rest composing.
            stageT0 = CFAbsoluteTimeGetCurrent()
            if syllables >= 2 {
                for length in stride(from: min(4, syllables - 1), through: 1, by: -1) {
                    let code = String(buffer.prefix(length * 2))
                    // The whole partial lane, same set the
                    // expanded panel scrolls: it used to keep 8
                    // per length here and the panel patched the
                    // rest in through a second query
                    // (prefixPartialCandidates, limit 200) --
                    // two sources for one list, and the patch
                    // skipped single-syllable buffers entirely.
                    // Learned phrases merge in, so a rare
                    // character picked from the panel resurfaces
                    // even below the fetch bound by raw score.
                    // 512 bound as in the exact lane (largest
                    // segment lane audited: yi, 135 rows).
                    let rows = rowsWithLearnedPhrases(
                        exact(code, limit: fullSet ? 512 : 64),
                        code: code)
                        .map { ($0.0, frequencyScore(code, $0.0, $0.1)) }
                    // Head keep 24 per length: a partial lane
                    // contributes at most 20 rows to the
                    // 20-row head, so the head prefix is
                    // unchanged; the full lane (yi segment:
                    // 135 singles) is panel-only work.
                    let rankedAll = boostedSegment(code, rows)
                    let ranked = fullSet
                        ? rankedAll
                        : Array(rankedAll.prefix(24))
                    for row in ranked {
                        add(row.0, length * 2, row.1)
                    }
                }
            }
            PerfLog.recordStage("partial", stageT0)
            for row in deferredFuzzy {
                add(row.0, buffer.count, row.1, source: .fuzzy)
            }
        }
        let tailT0 = CFAbsoluteTimeGetCurrent()
        // Odd length: one letter into the next syllable. Candidates for
        // the completed part must still show (long sentences went blank
        // here), plus corrected whole words.
        if buffer.count % 2 == 1, buffer.count >= 3 {
            let evenPart = String(buffer.dropLast())
            // Predictive sentence completions: best sentence so far plus
            // the likely next single character starting with the letter
            // just typed (nihk + a -> 你好啊). Only single characters:
            // a lone letter has not committed to a syllable, and the
            // generic prefix scan lets high-scored multi-character
            // addon words in (a -> 爱液 from aiye, nihka -> 你好爱液).
            // Completed-part candidates first: a predictive
            // completion consumes a letter not yet typed, so
            // leading with it made space commit a guessed
            // character mid-typing. Guesses stay visible,
            // after what was actually typed. The nested call
            // passes the context key as its previous word:
            // contextKey is idempotent on a key, so the
            // even part ranks in the same context.
            var subT0 = CFAbsoluteTimeGetCurrent()
            let nested = candidatesLocked(
                for: evenPart, previousWord: context,
                fullSet: fullSet)
            for candidate in nested {
                add(candidate.text, candidate.consumed,
                    candidate.score, source: candidate.source)
            }
            PerfLog.recordStage("tail-nested", subT0)
            subT0 = CFAbsoluteTimeGetCurrent()
            // Predictive base sentence: the cached beam
            // best when present, else the nested list's
            // first full-coverage clean row -- never a
            // fresh clean beam here. bestSentence() on a
            // cache miss re-ran the whole beam on the odd
            // keystroke (tail-sentence p95 22ms on
            // device); the nested candidates were just
            // computed for exactly this even part, and
            // their head is what the user already sees.
            let sentence: (String, Int)? =
                bestSentenceCache[evenPart + "\u{1}" + context]
                ?? nested.first(where: {
                    $0.consumed == evenPart.count
                        && $0.source != .corrected
                        && $0.source != .fuzzy
                }).map { ($0.text, $0.score) }
            if evenPart.count >= 2,
               let sentence,
               let initial = buffer.last {
                var added = 0
                for row in boostedSegment(String(initial), prefix(String(initial), limit: 60,
                                          singleCharacterOnly: true)) {
                    guard row.0.count == 1, added < 8 else { continue }
                    add(sentence.0 + row.0, buffer.count + 1,
                        sentence.1 + row.1, source: .beamClean)
                    added += 1
                }
            }
            PerfLog.recordStage("tail-sentence", subT0)
            subT0 = CFAbsoluteTimeGetCurrent()
            for row in fuzzy(buffer) {
                add(row.0, buffer.count, row.1, source: .fuzzy)
            }
            PerfLog.recordStage("tail-fuzzy", subT0)
        }
        // No long-word prefix completions: typing tc'ma must not
        // offer 条码标签 -- there is no use case for guessing
        // syllables the user has not typed, and they crowd out
        // the real candidates and disturb segmentation. Only a
        // single letter still completes, to the single characters
        // of its two-code syllables (a -> 啊/按/爱), never
        // multi-character words (a -> 爱液 from aiye).
        if buffer.count == 1 {
            // Whole completion set, not a 30-row window: the
            // strip shows the head, the expanded panel scrolls
            // the same list. Distinct single characters per
            // initial peak at 726 (y) in the audited merged
            // dictionary, so 1024 is a safety bound. The prefix
            // scan is memoized in shortPrefixCache.
            // Head mode: fetch 256, keep 32. The full
            // completion set (y: 726) is panel work; sorting
            // and deduping it on the first keystroke was
            // the single largest per-key allocation burst.
            let completions = boostedSegment(
                buffer, prefix(buffer,
                               limit: fullSet ? 1024 : 256,
                               singleCharacterOnly: true))
            for row in fullSet
                ? completions
                : Array(completions.prefix(32)) {
                add(row.0, buffer.count, row.1)
            }
        }
        // Mixed Chinese/English: offer the raw letters as a visible
        // candidate, so English is one tap away without switching
        // mode. It used to be appended after exact+fuzzy+partial+
        // prefix rows and then cut by the strip's 20 buttons,
        // so it effectively never appeared.
        // Insert it near the front instead: second for a common
        // English word (hello/ok/app...), fifth otherwise. Space
        // still picks the Chinese first candidate.
        // Only for a real English word or when nothing Chinese
        // matched at all: inserting the raw letters into every
        // phrase (gudslp among 股东论/股东伦) is pure noise.
        if Self.commonEnglish.contains(buffer) || result.isEmpty,
           !result.contains(where: {
               $0.text == buffer && $0.consumed == buffer.count
           }) {
            let index = Self.commonEnglish.contains(buffer)
                ? min(1, result.count) : result.count
            result.insert(
                Candidate(text: buffer, consumed: buffer.count, score: 0),
                at: index)
        }
        // Chinese prefix + English word at the end (hfnice -> 很nice).
        // Only added, never replacing anything: it ranks second, so
        // space still commits the usual first candidate. Once picked,
        // learnPhrase puts it first for this exact code.
        let mixedT0 = CFAbsoluteTimeGetCurrent()
        let mixed = mixedCandidates(buffer).filter {
            !seen.contains(RowKey(text: $0.text,
                                  consumed: $0.consumed))
        }
        if !mixed.isEmpty {
            result.insert(contentsOf: mixed, at: min(1, result.count))
        }
        PerfLog.recordStage("tail-mixed", mixedT0)
        let finishT0 = CFAbsoluteTimeGetCurrent()
        // Gated position-5 reserve for the best corrected
        // sentence (see correctionReserveGap). Score gate
        // only; no exact-count hard gate, so a typo whose code
        // has 5+ exact rows can still surface. Without the
        // gate this overwrote position 5 on nearly every clean
        // 3+ syllable input (eval control: clean top5
        // 215 -> 210, corrected-in-top5 218/234).
        let full: (Candidate) -> Bool = { $0.consumed == buffer.count }
        if let bestCorrected = correctedSentences.first,
           !result.prefix(5).contains(where: { $0.text == bestCorrected.0 }) {
            var references: [Int] = []
            if let cleanSentenceBest {
                references.append(cleanSentenceBest)
            }
            if let exactFifth {
                references.append(exactFifth.1 - Self.boundaryCost)
            }
            let gapOK = references.min().map {
                $0 - bestCorrected.1 <= Self.correctionReserveGap
            } ?? true
            if gapOK {
                let row = Candidate(
                    text: bestCorrected.0, consumed: buffer.count,
                    score: bestCorrected.1, source: .corrected)
                if result.count < 5 {
                    result.append(row)
                } else if let slot = (1..<5).last(where: {
                    // Prefer a disposable slot: never an exact
                    // whole word, a learned phrase, or any
                    // full-coverage row. Insert there, shifting
                    // the rest down.
                    !full(result[$0])
                        && !protectedTexts.contains(result[$0].text)
                }) {
                    result.insert(row, at: slot)
                } else if let exactFifth,
                          let slot = (1..<5).last(where: {
                              result[$0].text == exactFifth.0
                                  && result[$0].score == exactFifth.1
                                  && full(result[$0])
                          }) {
                    // No disposable slot: replace exact #5
                    // itself. Index 0, learned phrases and
                    // clean beam sentences are never displaced
                    // (the slot holds the exact row by text;
                    // last match so a learned phrase with the
                    // same text earlier in the list survives).
                    result[slot] = row
                }
            }
        }
        // Weak learned phrases (single pick): visible after
        // the top two, never ahead of the common word the
        // engine/model rank first. Score stays on the normal
        // scale so rerank blending treats it as a candidate,
        // not a pin.
        for phrase in weakPhrases.reversed()
        where !result.contains(where: {
            $0.text == phrase.text && $0.consumed == buffer.count
        }) {
            result.insert(
                Candidate(text: phrase.text,
                          consumed: buffer.count,
                          score: 6000 + Int(phrase.effective * 100),
                          source: .exact),
                at: min(2, result.count))
        }
        // Dedupe before the guarantee, so the guarantee counts
        // the list the user actually sees.
        var covered = Set<RowKey>()
        covered.reserveCapacity(result.count)
        var deduped: [Candidate] = []
        deduped.reserveCapacity(result.count)
        for row in result {
            let key = RowKey(text: row.text,
                             consumed: row.consumed)
            if covered.insert(key).inserted { deduped.append(row) }
        }
        result = deduped
        // Full-coverage guarantee. A candidate covers the buffer
        // when it consumes every letter typed. If any such
        // candidate exists, at least min(2, fullCount) of the
        // first five are full-coverage -- including when only one
        // exists. Rows are moved, not copied over a blind slot:
        // the previous slot arithmetic could replace an existing
        // full-coverage row and report the guarantee met while
        // the count never rose. Index 0 is never displaced.
        let fullCount = result.filter(full).count
        if fullCount > 0 {
            var need = min(2, fullCount)
                - result.prefix(5).filter(full).count
            while need > 0 {
                guard let from = result.indices.first(where: {
                    $0 >= 5 && full(result[$0])
                }) else { break }
                let row = result.remove(at: from)
                if result.count < 5 {
                    result.append(row)
                } else if let slot = (1..<5).last(where: {
                    !full(result[$0])
                }) {
                    result.insert(row, at: slot)
                } else {
                    // First five already all full-coverage except
                    // possibly index 0; put the row back at 5.
                    result.insert(row, at: 5)
                }
                need -= 1
            }
        }
        // No result cap in full mode: that list is the set
        // the expanded panel scrolls, and its first 20 rows
        // are the head set the strip renders. The old
        // prefix(60) cut was the strip's window leaking into
        // generation and made exact rows past 60 unreachable
        // anywhere; the fix is lane-head generation per
        // keystroke plus full generation on panel open, not
        // a smaller window. Every lane is bounded at its
        // source (exact/partial fetch bounds above, fuzzy
        // 20, beam pools pruned): yi full is 135 exact +
        // fuzzy, a long buffer a few hundred.
        PerfLog.recordStage("tail-finish", finishT0)
        PerfLog.recordStage("tail", tailT0)
        return result
    }

    /// hfnice -> 很nice. The buffer splits at an even point into a
    /// 1-3 syllable prefix that is a real dictionary word and a tail
    /// of at least 3 letters that is exactly an English word-list
    /// entry (no completion: hfnic gives nothing). Consumes the whole
    /// buffer. At most 2, best prefix score first. The word list is
    /// checked first, so a split costs a SQL query only on a hit.
    private func mixedCandidates(_ buffer: String) -> [Candidate] {
        let chars = Array(buffer)
        guard chars.count >= 5 else { return [] }
        var found: [Candidate] = []
        var split = 2
        while split <= 6, chars.count - split >= 3 {
            let prefixCode = String(chars[..<split])
            if let english = EnglishWordList.shared.lookup(
                String(chars[split...])),
               let best = exact(prefixCode, limit: 8)
                .map({ ($0.0, frequencyScore(prefixCode, $0.0, $0.1)
                            + codeBoost(prefixCode, $0.0)) })
                .max(by: { $0.1 < $1.1 }) {
                found.append(Candidate(
                    text: best.0 + english, consumed: chars.count,
                    score: best.1))
            }
            split += 2
        }
        return Array(found.sorted { $0.score > $1.score }.prefix(2))
    }

    /// Common English words for mixed input: when the buffer is
    /// one of these, the raw letters rank second (visible, one
    /// tap) instead of fifth. Space still commits Chinese first,
    /// so a buffer that is also a valid double-pinyin code keeps
    /// its Chinese behaviour.
    private static let commonEnglish: Set<String> = [
        "ok", "hi", "ai", "id", "ip", "tv", "pc", "app", "web",
        "wifi", "hello", "world", "iphone", "android", "google",
        "apple", "yes", "no", "thanks", "thank", "please", "sorry",
        "good", "great", "love", "happy", "time", "today",
        "tomorrow", "name", "user", "data", "code", "test",
        "work", "home", "life", "day", "night", "morning",
        "email", "phone", "video", "music", "photo", "file",
        "link", "text", "word", "book", "food", "coffee",
        "money", "price", "free", "new", "hot", "cool", "fun",
        "play", "game", "team", "city", "china", "english",
        "chinese", "online", "update", "download", "upload",
        "login", "password", "account", "message", "chat",
        "group", "friend", "family", "school", "company",
        "project", "system", "design", "market", "health",
    ]

    /// QWERTY neighbours of each letter key, for typo correction.
    private static let neighbours: [Character: [Character]] = {
        let rows: [(String, Double)] = [("qwertyuiop", 0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.0)]
        var positions: [Character: (Double, Double)] = [:]
        for (rowIndex, row) in rows.enumerated() {
            for (column, letter) in row.0.enumerated() {
                positions[letter] = (Double(column) + row.1, Double(rowIndex))
            }
        }
        var map: [Character: [Character]] = [:]
        for (letter, pos) in positions {
            map[letter] = positions.compactMap { other, otherPos in
                guard other != letter else { return nil }
                let dx = abs(pos.0 - otherPos.0)
                let dy = abs(pos.1 - otherPos.1)
                return (dy == 0 && dx <= 1.01) || (dy == 1 && dx <= 0.76) ? other : nil
            }
        }
        return map
    }()

    /// Whole-buffer candidates from replacing one letter with a neighbouring
    /// key (one typo), score penalised so exact matches normally win.
    private func fuzzy(_ buffer: String) -> [(String, Int)] {
        if let hit = fuzzyCache[buffer] { return hit }
        let result = fuzzyUncached(buffer)
        fuzzyCache[buffer] = result
        return result
    }

    /// Rows for one fuzzy variant code, memoized separately:
    /// a long buffer generates hundreds of variant codes, most
    /// with no dictionary entry.
    /// Empty results ARE cached here: segment correction re-asks
    /// the same length-1/2 variant codes on every keystroke
    /// (~24 variant lookups per syllable), and most variants of
    /// a mistyped segment are misses, so not caching empties
    /// meant re-running those SQL lookups per key. Sharing this
    /// cache with whole-buffer fuzzy is acceptable: segment
    /// variant keys are 2/4 letters, whole-buffer variant keys
    /// are buffer-length, so they rarely collide, and the
    /// half-evicting bound caps the cost either way. Limit
    /// raised 1500 -> 3000 for the empty entries.
    private var fuzzyVariantCache =
        HalfEvictingCache<String, [(String, Int)]>(limit: 3000, byteLimit: 500_000, costOf: { rows in rows.reduce(48) { $0 + 48 + $1.0.utf8.count } })

    private func fuzzyVariantRows(_ code: String) -> [(String, Int)] {
        if let hit = fuzzyVariantCache[code] { return hit }
        // exact() carries the daily-band second page: at
        // limit 3 a variant code with three addon rows
        // otherwise never fetches its common word at all.
        let rows = exact(code, limit: 3)
        fuzzyVariantCache[code] = rows
        return rows
    }

    private func fuzzyUncached(_ buffer: String) -> [(String, Int)] {
        let chars = Array(buffer)
        var variants = Set<String>()
        variants.reserveCapacity(chars.count * 6)
        // Adjacent-key substitution (nihj / nihl for nihk). Short
        // buffers check every position; past 10 letters the
        // variant count (and SQL) grows linearly while a
        // whole-buffer dictionary entry that long gets rare, so
        // substitutions only cover the last 8 letters -- the part
        // just typed, where an unnoticed typo is most likely and
        // correction still has a word to find. Transpositions and
        // deletions below stay whole-buffer: they cost at most
        // one variant per position. This also bounds the odd-
        // length path, which runs fuzzy for the odd buffer on top
        // of the nested even-prefix computation.
        let substitutionStart = max(0, chars.count - 8)
        let substitutionRange = chars.count <= 10
            ? chars.indices
            : substitutionStart..<chars.count
        for index in substitutionRange {
            for neighbour in Self.neighbours[chars[index]] ?? [] {
                var variant = chars
                variant[index] = neighbour
                variants.insert(String(variant))
            }
        }
        // Transposed letters (nhik for nihk).
        if chars.count >= 2 {
            for index in 0..<(chars.count - 1) {
                var variant = chars
                variant.swapAt(index, index + 1)
                variants.insert(String(variant))
            }
        }
        // One extra letter typed (nihkk / niuhk): delete one.
        if chars.count >= 3, (chars.count - 1) % 2 == 0 {
            for index in chars.indices {
                var variant = chars
                variant.remove(at: index)
                variants.insert(String(variant))
            }
        }
        variants.remove(buffer)
        var best: [String: Int] = [:]
        // Dictionary codes are two letters per syllable, so
        // every code in the table has even length (audited
        // on the standard dictionary: lengths 2/4/6/8/10/
        // 12/14/16, zero odd rows). For an odd buffer the
        // substitution/transposition variants are odd too:
        // ~50 guaranteed-miss SQL lookups on every odd
        // keystroke, the other half of the tail cost. Only
        // deletion variants (even) can hit; query those.
        for variant in variants where variant.count % 2 == 0 {
            for row in fuzzyVariantRows(variant) {
                // Frequency lane, not stored score: an addon
                // row's source priority must not leak into the
                // correction lane (nihj -> 你好 still surfaces:
                // frequency 5522 - 2600 beats other variants).
                let score = frequencyScore(variant, row.0, row.1) - 2600
                if best[row.0] == nil || score > best[row.0]! {
                    best[row.0] = score
                }
            }
        }
        return best.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }.prefix(20).map { $0 }
    }

    /// Beam-search segmentation: keep several paths per position so
    /// a slightly lower-frequency word can still win in context
    /// (白日依山尽 beats 百日一闪进 only as a whole).
    /// Is `word` a dictionary entry? Beam context bonus asks this
    /// for adjacent word pairs -- up to ~1000 pair checks per
    /// keystroke across beam paths; answered by the mapped
    /// word-frequency index, not SQL.
    /// Internal (not private): the association merge in
    /// the controller gates model phrases on this.
    func isDictionaryWord(_ word: String) -> Bool {
        accessLock.lock()
        defer { accessLock.unlock() }
        return dictionaryFrequency(word) > 0
    }

    /// Frequency-lane score for the association gate:
    /// model phrases must be real words AND common
    /// enough to tap (词霸 3596 passed the bare
    /// dictionary gate in the 2026-12-15 phrase log).
    func dictionaryWordScore(_ word: String) -> Int {
        accessLock.lock()
        defer { accessLock.unlock() }
        return dictionaryFrequency(word)
    }


    /// Best frequency-lane score for `word`, 0 if it is not an
    /// entry. Used as collocation evidence, not as a flat bonus.
    /// Word -> frequency index as a memory-mapped binary file
    /// (sorted stable hashes + frequency-lane scores, 16B per
    /// entry): collocation checks ask for up to ~100 unique
    /// word pairs per beam, and each SQL lookup averaged
    /// 0.15ms -- that was the beam-expand spike. It used to be
    /// two heap arrays (~6MB resident forever); mapped clean
    /// pages are OS-managed and purgeable, binary search reads
    /// them in place. Built in the background after dictionary
    /// open (or mmap'd instantly when the on-disk fingerprint
    /// matches); until it lands, dictionaryFrequency falls
    /// back to SQL. Fingerprint = overlayFingerprint (active
    /// base + versions + addon state files), the same inputs
    /// the index content depends on.
    private var wordFreqData: Data?
    private var wordFreqCount = 0
    private var wordFreqURL: URL {
        dictsURL.appendingPathComponent("wordfreq.bin")
    }

    private func loadWordFreqIndex(fingerprint: UInt64) -> Bool {
        guard let data = try? Data(contentsOf: wordFreqURL,
                                   options: .mappedIfSafe),
              data.count >= 24 else { return false }
        func u32(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            }.littleEndian
        }
        func u64(_ offset: Int) -> UInt64 {
            data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            }.littleEndian
        }
        let count = Int(u32(16))
        guard u32(0) == 0x3151_4657,  // magic, LE bytes "WFQ1"
              // v3: neutralFrequency 3300 -> 3500 is baked
              // into addon-only entries; older files rebuild.
              u32(4) == 3,
              u64(8) == fingerprint,
              count > 0,
              data.count == 24 + count * 16 else { return false }
        wordFreqData = data
        wordFreqCount = count
        // Readahead the index: pair checks binary-search
        // it at hash-scattered offsets, and cold page
        // faults there land inside beam-expand. Clean
        // pages, kernel-side, no resident heap growth.
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            madvise(UnsafeMutableRawPointer(mutating: base),
                    raw.count, MADV_WILLNEED)
        }
        return true
    }

    /// Caller must hold accessLock (init's overlay completion
    /// and the dictionary swap do; openDictionaryUnlocked's
    /// callers do): the overlay snapshot below is taken under
    /// that lock, so the background build never races a reload.
    private func buildWordFreqIndex(path: String, generation: Int) {
        wordFreqData = nil
        wordFreqCount = 0
        let fingerprint = overlayFingerprint()
        if loadWordFreqIndex(fingerprint: fingerprint) { return }
        // Snapshot the overlay index (mapped Data is
        // copy-on-write shared; the fallback collections
        // are value copies) for the background build.
        let overlaySnapshot = overlay
        let outURL = wordFreqURL
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var handle: OpaquePointer?
            guard sqlite3_open_v2(path, &handle,
                                  SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  let handle else { return }
            defer { sqlite3_close(handle) }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(
                handle, "SELECT code, word, score FROM entries",
                -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            // One flat array sorted in place, not a 300k
            // dictionary plus a sorted tuple copy plus the
            // output Data: three coexisting copies peaked at
            // 15-20MB in a memory-capped extension and the
            // arena kept it. Entries are (word hash, score);
            // duplicates keep the max during the write pass.
            var entries: [(hash: Int, score: Int32)] = []
            entries.reserveCapacity(400_000)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let cCode = sqlite3_column_text(stmt, 0),
                      let cText = sqlite3_column_text(stmt, 1)
                else { continue }
                let word = String(cString: cText)
                if word.count > 4 { continue }
                // Frequency lane, same as frequencyScore: an
                // overlay row contributes its shadow score, or
                // the neutral floor when it displaced nothing --
                // never its inflated stored source priority.
                let rowHash = Self.stableHash(
                    Self.rowKey(String(cString: cCode), word))
                let stored = Int(sqlite3_column_int(stmt, 2))
                let frequency = overlaySnapshot.contains(rowHash)
                    ? (overlaySnapshot.frequency(rowHash)
                        ?? Self.neutralFrequency)
                    : stored
                entries.append((Self.stableHash(word),
                                Int32(frequency)))
            }
            entries.sort {
                $0.hash != $1.hash
                    ? $0.hash < $1.hash : $0.score > $1.score
            }
            var uniqueCount = 0
            var previousHash: Int?
            for entry in entries where entry.hash != previousHash {
                uniqueCount += 1
                previousHash = entry.hash
            }
            var data = Data()
            data.reserveCapacity(24 + uniqueCount * 16)
            func append32(_ value: UInt32) {
                var v = value.littleEndian
                withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
            }
            func append64(_ value: UInt64) {
                var v = value.littleEndian
                withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
            }
            append32(0x3151_4657)
            append32(3)
            append64(fingerprint)
            append32(UInt32(uniqueCount))
            append32(0)
            previousHash = nil
            for entry in entries where entry.hash != previousHash {
                previousHash = entry.hash
                append64(UInt64(bitPattern: Int64(entry.hash)))
                append32(UInt32(bitPattern: entry.score))
                append32(0)
            }
            entries = []
            try? data.write(to: outURL, options: .atomic)
            data = Data()
            malloc_zone_pressure_relief(nil, 0)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.accessLock.lock()
                // Generation check inside the lock: a dictionary
                // swap must not let a stale index land.
                if self.dictionaryGenerationValue == generation {
                    _ = self.loadWordFreqIndex(
                        fingerprint: fingerprint)
                }
                self.accessLock.unlock()
            }
        }
    }

    private func dictionaryFrequency(_ word: String) -> Int {
        // Cache first even with the mapped index: a
        // binary search is ~19 hash-scattered page
        // touches in wordfreq.bin, and incremental
        // typing re-asks the same pairs every key
        // (pairMemo only bounds one beam call). The
        // bounded pair cache (4000 / 250KB quota) turns
        // repeats into a dictionary hit. Caller holds
        // accessLock, same as every cache here.
        if let hit = pairFreqCache[word] { return hit }
        if let data = wordFreqData, wordFreqCount > 0 {
            let hash = Self.stableHash(word)
            let score = data.withUnsafeBytes { raw in
                var lo = 0
                var hi = wordFreqCount - 1
                while lo <= hi {
                    let mid = (lo + hi) / 2
                    let offset = 24 + mid * 16
                    let entryHash = Int(bitPattern: UInt(
                        raw.loadUnaligned(
                            fromByteOffset: offset,
                            as: UInt64.self).littleEndian))
                    if entryHash == hash {
                        return Int(Int32(bitPattern:
                            raw.loadUnaligned(
                                fromByteOffset: offset + 8,
                                as: UInt32.self).littleEndian))
                    } else if entryHash < hash {
                        lo = mid + 1
                    } else {
                        hi = mid - 1
                    }
                }
                return 0
            }
            pairFreqCache[word] = score
            return score
        }
        let rows = query(
            sql: "SELECT code, score FROM entries "
                + "WHERE word = ? LIMIT ?",
            bind: word, limit: 20)
        let score = rows.map { frequencyScore($0.0, word, $0.1) }
            .max() ?? 0
        pairFreqCache[word] = score
        return score
    }
    private var pairFreqCache = HalfEvictingCache<String, Int>(limit: 4000, byteLimit: 250_000, costOf: { _ in 16 })


    private func bestSentences(
        _ buffer: String, context: String = ""
    ) -> [(String, Int)] {
        beamSentences(buffer, allowCorrection: false,
                      context: context).clean
    }

    /// Unified beam-search segmentation. State carries the last
    /// word (adjacent-word context separates homophone
    /// segmentations raw scores cannot), the bonus already taken
    /// (collocation + bigram cap over the whole sentence), and a
    /// corrected flag. With allowCorrection, length 1-2 segments
    /// may also take one adjacent-key variant row (penalty
    /// correctionPenalty); a path may correct once. Clean and
    /// corrected paths share one dp -- the previous two-pass
    /// version re-ran the clean dp inside the correcting beam,
    /// ~2.6x the clean expansions per keystroke. Unified measures
    /// 2463 vs 1540 expansions/sentence (1.60x, eval_rank.py
    /// --inject; 2603 vs 1629 on 3+ syllables, same ratio).
    /// Pruning: correction on keeps 32 clean + 8 corrected per
    /// landing position so an early correction is not pruned
    /// away; correction off keeps 32 clean. The final clean
    /// list keeps 16 sentences and the corrected list 10: the
    /// merged lane shows 5, the rest ride the candidate tail
    /// for the rerank head. Clean rows carry codeBoost and
    /// learned phrases; corrected rows carry codeBoost under
    /// the variant (correct) code -- the correction hypothesis
    /// is that the user meant that code, and the word was
    /// learned, if at all, under it (dazo -> dazi 打字).
    private func beamSentences(
        _ buffer: String, allowCorrection: Bool,
        context: String = ""
    ) -> (clean: [(String, Int)], corrected: [(String, Int)]) {
        let syllables = buffer.count / 2
        // Incremental reuse: typing grows the buffer one
        // syllable at a time, and dp positions up to the old
        // end were already expanded and pruned. Only positions
        // that can reach past the old end need expanding.
        var reuseSyllables = 0
        var dp: [[BeamState]]
        var arena: [BeamNode]
        if let last = lastBeam, last.correction == allowCorrection,
           buffer.hasPrefix(last.buffer),
           syllables > last.buffer.count / 2,
           syllables - last.buffer.count / 2 <= 2,
           last.arena.count < 12000 {
            reuseSyllables = last.buffer.count / 2
            dp = last.dp + Array(repeating: [],
                                 count: syllables - reuseSyllables)
            arena = last.arena
            for states in last.dp {
                for state in states where !state.last.isEmpty {
                    trackPrevs.insert(state.last.hashValue)
                }
            }
        } else {
            dp = Array(repeating: [], count: syllables + 1)
            arena = [BeamNode(parent: -1, word: "")]
            dp[0] = [BeamState(score: 0, node: 0, last: "",
                               bonus: 0, corrected: false)]
        }
        // Arena nodes are append-only within a beam and
        // across incremental reuse; a long buffer prunes
        // to 36 states/position but expansions still
        // append ~2500 nodes/sentence. Reserve once so
        // the arena itself does not realloc-copy per key.
        // Amortized reserve: reserveCapacity(count+2600)
        // ran every key, and with incremental reuse count
        // keeps growing, so nearly every key realloc-
        // copied the whole arena (up to ~288KB) and handed
        // the old buffer to the malloc arena -- a frag
        // generator. Only grow when headroom runs low.
        if arena.capacity - arena.count < 2600 {
            arena.reserveCapacity(arena.count + 5200)
        }
        let chars = Array(buffer)
        // Pair-bonus memo for this call: dozens of beam paths share
        // the same last word, so the same pair was re-checked (and
        // re-concatenated) for every path. Clean and corrected
        // paths share it.
        // Swap, not copy: assigning the scratch to a local
        // and clearing the local left the scratch holding
        // the same buckets, so the first insert COW-copied
        // the whole table -- the reuse paid for itself.
        var pairMemo = pairMemoScratch
        pairMemoScratch = [:]
        pairMemo.removeAll(keepingCapacity: true)
        defer { pairMemoScratch = pairMemo }
        var rowsMs = 0.0
        var expandMs = 0.0
        for i in max(0, reuseSyllables - 3)..<syllables {
            // Rows per word length are path-independent: fetch once,
            // not once per beam path (was up to 40x redundant queries).
            let rowsT0 = CFAbsoluteTimeGetCurrent()
            // Length-indexed arrays, not dictionaries: four
            // lengths, rebuilt per position per keystroke --
            // dictionary hashing/allocation here was churn
            // with no lookup benefit.
            var rowsByLength: [[(String, Int)]] =
                Array(repeating: [], count: 5)
            var corrByLength: [[(String, Int)]] =
                Array(repeating: [], count: 5)
            for length in 1...4 where i + length <= syllables {
                let code = String(chars[(i * 2)..<((i + length) * 2)])
                if let hit = segmentRowsCache[code] {
                    rowsByLength[length] = hit
                    if allowCorrection, length <= 2 {
                        corrByLength[length] = correctedSegmentRows(
                            code, penalty: Self.correctionPenalty)
                    }
                    continue
                }
                // Boost once per row, not once per beam path per row.
                // Fetch 40 and merge phrases learned for this
                // segment code, then keep the same 8 rows per
                // length: beam path count (the expensive part) is
                // unchanged, only the per-length sort grows.
                let ranked = rowsWithLearnedPhrases(
                    exact(code, limit: 40), code: code)
                    .map { ($0.0,
                            frequencyScore(code, $0.0, $0.1)
                                + codeBoost(code, $0.0)
                                - Self.boundaryCost) }
                    .sorted { $0.1 > $1.1 }
                // Keep per length 4/8/4/4. Length 2 widened
                // 5 -> 8: a rank 6-8 two-character word
                // (wuji 乌鸡 rank 8) never entered the beam
                // at keep 5, so no downstream evidence could
                // ever surface it; same-class audit found
                // 9/130 common combinations cut the same
                // way. Offline: expansions +4%, eval
                // top1/top5 unchanged by widening alone;
                // widening 1/3/4 too cost top5 and ~60%
                // expansions, rejected.
                let keepCount = length == 2 ? 8 : 4
                var kept = Array(ranked.prefix(keepCount))
                if let learned = rankedPhrases(for: code).first,
                   !kept.contains(where: { $0.0 == learned.text }),
                   let row = ranked.first(where: { $0.0 == learned.text }) {
                    if kept.count >= keepCount { kept.removeLast() }
                    kept.append(row)
                }
                rowsByLength[length] = kept
                segmentRowsCache[code] = kept
                if allowCorrection, length <= 2 {
                    corrByLength[length] = correctedSegmentRows(
                        code, penalty: Self.correctionPenalty)
                }
            }
            rowsMs += (CFAbsoluteTimeGetCurrent() - rowsT0) * 1000
            let expandT0 = CFAbsoluteTimeGetCurrent()
            // Pools are path-independent except that an already
            // corrected path may not correct again. Building the
            // pool (and its clean-word set) inside the path loop
            // rebuilt the same arrays up to 40x per position --
            // the main beam cost at p95. Build both variants once.
            var poolClean: [[(String, Int, Bool)]] =
                Array(repeating: [], count: 5)
            var poolMixed: [[(String, Int, Bool)]] =
                Array(repeating: [], count: 5)
            for length in 1...4 where i + length <= syllables {
                let cleanRows = rowsByLength[length]
                let clean = cleanRows.map { ($0.0, $0.1, false) }
                poolClean[length] = clean
                if allowCorrection {
                    let cleanWords = Set(cleanRows.map { $0.0 })
                    poolMixed[length] = clean + corrByLength[length]
                        .filter { !cleanWords.contains($0.0) }
                        .map { ($0.0, $0.1, true) }
                } else {
                    poolMixed[length] = clean
                }
            }
            for current in dp[i] {
                for length in 1...4 {
                    let j = i + length
                    if j > syllables { break }
                    // Already appended in the reused run.
                    if i < reuseSyllables, j <= reuseSyllables { continue }
                    let pool = (current.corrected ? poolClean : poolMixed)[length]
                    for row in pool {
                        var bonus = 0
                        if !current.last.isEmpty {
                            if let memo = pairMemo[current.last]?[row.0] {
                                bonus = memo
                            } else {
                                // Collocation: a quarter of the
                                // pair entry's frequency (frequency
                                // lane, not stored score), capped
                                // per boundary. It recovers a close
                                // call; it cannot pay for an extra
                                // split (boundaryCost derivation).
                                // A collocation entry longer than
                                // 4 characters barely exists;
                                // querying it is a guaranteed SQL
                                // miss per unique pair, and unique
                                // pairs are the beam-expand cost.
                                // Joined once, reused by the
                                // gram probe below: this was
                                // concatenated twice per
                                // unique pair per keystroke.
                                let joinedCount =
                                    current.last.count + row.0.count
                                let joined = joinedCount <= 4
                                    ? current.last + row.0 : ""
                                let pairFreq = joinedCount <= 4
                                    ? dictionaryFrequency(joined)
                                    : 0
                                if pairFreq > 0 {
                                    bonus += min(pairFreq / 4,
                                                 Self.collocationCap)
                                }
                                // Cross-boundary suffix
                                // collocation: the pair that
                                // matters often straddles the
                                // segment boundary inside the
                                // previous word (多万|条: 万条
                                // is the collocation, 多万条
                                // is not an entry, so the
                                // whole-word pair scored 0
                                // while 跳|的 collected the
                                // full 的-boundary bonus and
                                // 二百多万条的 ranked behind
                                // 跳的/挑的). Half weight for
                                // the last-character pair,
                                // max with the whole-word
                                // bonus (never stacked).
                                // Offline sweep alpha=0.5:
                                // top1 171 unchanged, top5
                                // 216->217, 条的 rank 4->2;
                                // alpha=1.0 cost top1 -2.
                                if current.last.count >= 2,
                                   row.0.count <= 3 {
                                    let suffixFreq =
                                        dictionaryFrequency(
                                            String(current.last.suffix(1))
                                                + row.0)
                                    if suffixFreq > 0 {
                                        bonus = max(bonus,
                                            min(suffixFreq / 4,
                                                Self.collocationCap) / 2)
                                    }
                                }
                                if bonus == 0 {
                                    if joinedCount == 3
                                        || joinedCount == 4,
                                       let gram = GramModel.shared
                                           .fragmentScore(joined) {
                                        bonus = gram > 0
                                            ? min(Int(gram * Double(
                                                Self.gramCollocationWeight)),
                                                Self.collocationCap)
                                            : -Self.gramNonCollocationPenalty
                                    }
                                }
                                trackPrevs.insert(current.last.hashValue)
                                if let count = bigrams[current.last]?[row.0] {
                                    bonus += min(count, 4) * 200
                                }
                                pairMemo[current.last, default: [:]][row.0] = bonus
                            }
                            // Sentence-wide cap: overlapping pairs
                            // (地一 + 一个) must not double-count
                            // past the boundary cost.
                            bonus = min(bonus, max(
                                0, Self.sentenceBonusCap - current.bonus))
                        }
                        arena.append(BeamNode(
                            parent: current.node, word: row.0))
                        dp[j].append(BeamState(
                            score: current.score + row.1 + bonus,
                            node: arena.count - 1, last: row.0,
                            bonus: current.bonus + bonus,
                            corrected: current.corrected || row.2))
                        // Cap intermediate states: dp[j] otherwise
                        // accumulates every path from every earlier
                        // position before its prune turn.
                        if dp[j].count > 240 {
                            dp[j] = Array(dp[j].sorted {
                                $0.score > $1.score
                            }.prefix(60))
                        }
                    }
                }
            }
            expandMs += (CFAbsoluteTimeGetCurrent() - expandT0) * 1000
            if i + 1 > reuseSyllables, i + 1 <= syllables,
               !dp[i + 1].isEmpty {
                if allowCorrection {
                    // One sort, then partition in order:
                    // filter+sort twice allocated two extra
                    // state arrays per position per keystroke.
                    var clean: [BeamState] = []
                    var corr: [BeamState] = []
                    clean.reserveCapacity(32)
                    corr.reserveCapacity(8)
                    for state in dp[i + 1].sorted(by: {
                        $0.score > $1.score
                    }) {
                        if state.corrected {
                            if corr.count < 8 { corr.append(state) }
                        } else if clean.count < 32 {
                            clean.append(state)
                        }
                        if clean.count == 32, corr.count == 8 {
                            break
                        }
                    }
                    // Clean pool back to 32 (was halved to
                    // 16+4 for speed): the gram + model rerank
                    // can only rescue a sentence that survived
                    // pruning, and 打起字来 never reached the
                    // candidate list at 16. Corrected 4 -> 8
                    // (the checklist always said 32+8; the
                    // engine had drifted to 32+4): a corrected
                    // path competes with every other variant of
                    // the same segment plus suffix variants, so
                    // at 4 the intended sentence is pruned
                    // before the suffix even lands (dazohbde
                    // 打字后的 absent, while dazo alone shows
                    // 打字 through the fuzzy lane). Offline
                    // (base db, no gram, 129 injected typos):
                    // recovery top5 73 -> 80, top16 92 -> 104
                    // with the final list widened to 10, clean
                    // top1/top5 and corrected-in-top5
                    // unchanged, expansions +6%.
                    dp[i + 1] = clean + corr
                } else {
                    dp[i + 1] = Array(dp[i + 1].sorted {
                        $0.score > $1.score
                    }.prefix(32))
                }
            }
        }
        // The whole sentence text also carries its own learned
        // count (learn() records the picked candidate verbatim);
        // without this term that count was recorded but never
        // read. The context count joins it on the same terms.
        // Corrected sentences get neither term: the buffer
        // is the mistyped code. Both terms apply after the
        // dp, so lastBeam reuse and segmentRowsCache stay
        // context-free and valid across contexts.
        // The reuse gate already rejects arena >= 12000,
        // so storing a larger arena is pure retention
        // (~0.6MB at the 36-letter buffer cap) that no
        // later keystroke can use.
        lastBeam = arena.count < 12000
            ? (buffer, allowCorrection, dp, arena) : nil
        PerfLog.recordStage("beam-rows", CFAbsoluteTimeGetCurrent() - rowsMs / 1000)
        PerfLog.recordStage("beam-expand", CFAbsoluteTimeGetCurrent() - expandMs / 1000)
        // Reconstruct text only for final states (<=40):
        // walk parent pointers, words come out reversed.
        func text(of state: BeamState) -> String {
            var words: [String] = []
            var node = state.node
            while node > 0 {
                words.append(arena[node].word)
                node = arena[node].parent
            }
            return words.reversed().joined()
        }
        var seenClean = Set<String>()
        let clean = dp[syllables].filter { !$0.corrected }
            .map { state -> (Int, String) in
                let sentence = text(of: state)
                return (state.score
                    + codeBoost(buffer, sentence)
                    + contextBoost(context, buffer, sentence),
                    sentence)
            }
            .sorted { $0.0 > $1.0 }.filter {
                !$0.1.isEmpty && seenClean.insert($0.1).inserted
            }.prefix(16).map { ($0.1, $0.0) }
        var seenCorr = Set<String>()
        let corrected = dp[syllables].filter { $0.corrected }
            .sorted { $0.score > $1.score }
            .map { (text(of: $0), $0.score) }
            .filter { !$0.0.isEmpty && seenCorr.insert($0.0).inserted }
            .prefix(10).map { $0 }
        return (clean: clean, corrected: corrected)
    }


    /// Adjacent-key rows for one segment, penalised. Does not use
    /// variant codes are mostly misses and would evict
    /// the exact rows the clean beam needs. Top 4, same width the
    /// eval recovered with; 8 did not recover more.
    private func correctedSegmentRows(
        _ code: String, penalty: Int
    ) -> [(String, Int)] {
        if let hit = correctedRowsCache[code] { return hit }
        let chars = Array(code)
        var best: [String: Int] = [:]
        best.reserveCapacity(16)
        for index in chars.indices {
            for neighbour in Self.neighbours[chars[index]] ?? [] {
                var variant = chars
                variant[index] = neighbour
                let variantCode = String(variant)
                for row in fuzzyVariantRows(variantCode) {
                    // codeBoost under the variant code: the
                    // hypothesis is the user meant that code,
                    // so picks learned under it count. Without
                    // it a personally common word (打字 under
                    // dazi) loses the corrected pool to
                    // dictionary-common variants (动作/打造)
                    // and the long sentence never forms.
                    // correctedRowsCache is cleared everywhere
                    // segmentRowsCache is, so learning cannot
                    // leave a stale boost behind.
                    let score = frequencyScore(variantCode, row.0, row.1)
                        + codeBoost(variantCode, row.0)
                        - Self.boundaryCost - penalty
                    if best[row.0] == nil || score > best[row.0]! {
                        best[row.0] = score
                    }
                }
            }
        }
        let rows = best.map { ($0.key, $0.value) }
            .sorted { $0.1 > $1.1 }.prefix(4).map { $0 }
        correctedRowsCache[code] = rows
        return rows
    }


    // MARK: - Learning


    // MARK: - Local association (primary; LLM only supplements)

    // bigrams is declared with the other learning tables
    // and loaded in init (JSON file, migrated from the
    // shared suite on first launch).

    func learnBigram(previous: String, next: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnBigramUnlocked(previous: previous, next: next)
    }

    private func learnBigramUnlocked(previous: String, next: String) {
        guard !previous.isEmpty, !next.isEmpty, previous != next,
              previous.count <= 8, next.count <= 8 else { return }
        var row = bigrams[previous] ?? [:]
        row[next, default: 0] += 1
        // Prune with hysteresis (48 -> 32, 2200 -> 1800): pruning
        // exactly at the cap re-sorted the whole table on every
        // commit once it filled up, which read as "gets laggier the
        // longer I type".
        if row.count > 48 {
            row = Dictionary(uniqueKeysWithValues:
                row.sorted { $0.value > $1.value }.prefix(32).map { ($0.key, $0.value) })
        }
        bigrams[previous] = row
        let prevHash = previous.hashValue
        candidateCache.removeAll { $0.prevs.contains(prevHash) }
        bestSentenceCache.removeAll()
        assocCache[previous] = nil
        // Leaf cap as well as prev cap: 2200 prevs x 32
        // nexts was a 70k-leaf worst case no audit had
        // bounded. Keep strongest pairs (count, then
        // prev/next for determinism), hysteresis
        // 24000 -> 18000 leaves.
        let bigramLeaves = bigrams.values.reduce(0) {
            $0 + $1.count
        }
        if bigramLeaves > 24000 {
            var pairs: [(String, String, Int)] = []
            pairs.reserveCapacity(bigramLeaves)
            for (previous, row) in bigrams {
                for (next, count) in row {
                    pairs.append((previous, next, count))
                }
            }
            let keep = Set(pairs.sorted {
                if $0.2 != $1.2 { return $0.2 > $1.2 }
                if $0.0 != $1.0 { return $0.0 < $1.0 }
                return $0.1 < $1.1
            }.prefix(18000).map { $0.0 + "\u{1}" + $0.1 })
            for previous in Array(bigrams.keys) {
                // Snapshot before subscript-assign: reading
                // bigrams[previous] on the RHS of a subscript
                // assignment to the same class property is an
                // overlapping modify/read access (exclusivity
                // trap at runtime, 1.1.24 crash).
                if let row = bigrams[previous] {
                    bigrams[previous] = row.filter {
                        keep.contains(previous + "\u{1}" + $0.key)
                    }
                }
                if bigrams[previous]?.isEmpty == true {
                    bigrams.removeValue(forKey: previous)
                }
            }
            candidateCache.removeAll()
            segmentRowsCache.removeAll()
            bestSentenceCache.removeAll()
            lastBeam = nil
            correctedRowsCache.removeAll()
            assocCache.removeAll()
        }
        if bigrams.count > 2200 {
            bigrams = Dictionary(uniqueKeysWithValues:
                bigrams.sorted { ($0.value.values.max() ?? 0) > ($1.value.values.max() ?? 0) }
                    .prefix(1800).map { ($0.key, $0.value) })
            // Many rows dropped at once: forget everything derived.
            candidateCache.removeAll()
            segmentRowsCache.removeAll()
            bestSentenceCache.removeAll()
                lastBeam = nil
            correctedRowsCache.removeAll()
            assocCache.removeAll()
        }
        schedulePersist()
    }

    /// Instant next-word suggestions after `word` is committed:
    /// learned user bigrams first, then dictionary collocations
    /// (entries starting with the word, remainder suggested),
    /// then common function words as filler.
    /// Learned bigram row only, strongest first. The
    /// association bar puts these ahead of model phrases;
    /// dictionary collocations and fillers come after.
    func learnedAssociations(after word: String) -> [String] {
        accessLock.lock()
        defer { accessLock.unlock() }
        guard let row = bigrams[word] else { return [] }
        // Unified association admission: a single
        // accidental commit (count 1) used to pin a
        // bigram to the bar head forever. Habit means
        // at least two picks.
        return row.filter { $0.value >= 2 }
            .sorted(by: { $0.value > $1.value })
            .prefix(8).map(\.key)
    }

    func associations(after word: String) -> [String] {
        accessLock.lock()
        defer { accessLock.unlock() }
        if let hit = assocCache[word] { return hit }
        let result = computeAssociations(after: word)
        assocCache[word] = result
        return result
    }

    /// Memo for associations(after:): the result depends only on the
    /// dictionary and bigrams[word], so it is dropped when the
    /// dictionary changes, when learnBigram touches that word's row,
    /// or on a memory warning.
    private var assocCache = HalfEvictingCache<String, [String]>(limit: 300, byteLimit: 250_000, costOf: { words in words.reduce(48) { $0 + 48 + $1.utf8.count } })

    private func computeAssociations(after word: String) -> [String] {
        var result: [String] = []
        func add(_ text: String) {
            let t = text.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, t != word, !result.contains(t) { result.append(t) }
        }
        if let row = bigrams[word] {
            for (next, count) in row
                .filter({ $0.value >= 2 })
                .sorted(by: { $0.value > $1.value })
                .prefix(8) { add(next) }
        }
        if !word.isEmpty, let db {
            // Fetch wider than the old 60 and re-rank by the
            // frequency lane: stored-score order lets addon rows
            // (8100-9200) fill the page and bury daily
            // associations. Code is selected for frequencyScore.
            let sql = """
                SELECT code, word, score FROM entries
                WHERE word >= ? AND word < ? AND word != ?
                ORDER BY score DESC LIMIT 300
                """
            let stmt: OpaquePointer?
            if let cached = stmtCache[sql] {
                stmt = cached
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
            } else {
                var prepared: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &prepared, nil)
                    == SQLITE_OK {
                    stmtCache[sql] = prepared
                }
                stmt = prepared
            }
            if let stmt {
                let transient = unsafeBitCast(
                    -1, to: sqlite3_destructor_type.self)
                sqlite3_bind_text(stmt, 1, word, -1, transient)
                sqlite3_bind_text(stmt, 2, word + "\u{10FFFF}", -1, transient)
                sqlite3_bind_text(stmt, 3, word, -1, transient)
                var rows: [(String, Int)] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let codeText = sqlite3_column_text(stmt, 0),
                       let wordText = sqlite3_column_text(stmt, 1) {
                        let entry = String(cString: wordText)
                        rows.append((entry, frequencyScore(
                            String(cString: codeText), entry,
                            Int(sqlite3_column_int(stmt, 2)))))
                    }
                }
                sqlite3_reset(stmt)
                // Unified admission gate, same floor as
                // model phrases: dictionary collocations
                // had no gate at all, so a rare/onomatopoeic
                // last word filled the bar with its own
                // compound remainders （嗷 -> 叫/哭/嗷）.
                // Whole entry and remainder must both be
                // common enough to tap; filler below only
                // backfills an empty bar.
                for (entry, score) in rows
                    .sorted(by: { $0.1 > $1.1 }) {
                    if result.count >= 14 { break }
                    guard score >= 4000,
                          entry.hasPrefix(word) else { continue }
                    let rest = String(
                        entry.dropFirst(word.count))
                    if rest.count == 1 {
                        if score >= 4500 { add(rest) }
                    } else if dictionaryFrequency(rest) >= 3500 {
                        add(rest)
                    }
                }
            }
        }
        if result.isEmpty {
            for filler in ["的", "了", "是", "在", "和", "就", "也", "都", "不", "有"] {
                if result.count >= 10 { break }
                add(filler)
            }
        }
        return Array(result.prefix(14))
    }

    /// Personal frequency on top of the imported dictionary:
    /// recently used words count full, older habits fade.
    /// Refreshed once per candidate computation; userBoost runs per
    /// row and Date() per row was pure overhead.
    private var boostNow: TimeInterval = 0

    private func userBoost(_ word: String) -> Int {
        if trackDepth > 0 { trackWords.insert(word.hashValue) }
        let count = min(userCounts[word] ?? 0, 30)
        guard count > 0 else { return 0 }
        // One pick should visibly move a word up; two or three put
        // it first. Front-load the first picks (1400, then 700),
        // then taper so one accidental pick cannot pin a word.
        let base = min(count, 3) * 1400
            + min(max(0, count - 3), 7) * 700
            + max(0, count - 10) * 200
        let last = lastLearned[word] ?? 0
        let ageDays = (boostNow - last) / 86400
        if trackDepth > 0 {
            // The factor below changes when the word turns 7 / 30
            // days old; a cached result must not outlive that.
            if ageDays < 7 {
                trackExpiry = min(trackExpiry, last + 7 * 86400)
            } else if ageDays < 30 {
                trackExpiry = min(trackExpiry, last + 30 * 86400)
            }
        }
        let factor = ageDays < 7 ? 1.0 : (ageDays < 30 ? 0.6 : 0.3)
        return Int(Double(base) * factor)
    }

    /// Personal boost for a word picked under this code.
    /// Capped at 3*500+5*100 = 2000 so a few picks cannot
    /// bury a common word, and it never crosses readings.
    /// Decays on the same 7/30-day brackets as userBoost, so
    /// an accidental pick fades instead of pinning forever;
    /// counts recorded before times existed (no entry in
    /// codeCountTimes) take the middle factor.
    private func codeBoost(_ code: String, _ word: String) -> Int {
        if trackDepth > 0 {
            trackWords.insert(word.hashValue)
            trackCodes.insert(code.hashValue)
        }
        let count = min(codeCounts[code]?[word] ?? 0, 8)
        guard count > 0 else { return 0 }
        let base = min(count, 3) * 500 + max(0, count - 3) * 100
        let last = codeCountTimes[code]?[word] ?? 0
        guard last > 0 else { return Int(Double(base) * 0.6) }
        let ageDays = (boostNow - last) / 86400
        if trackDepth > 0 {
            if ageDays < 7 {
                trackExpiry = min(trackExpiry, last + 7 * 86400)
            } else if ageDays < 30 {
                trackExpiry = min(trackExpiry, last + 30 * 86400)
            }
        }
        let factor = ageDays < 7 ? 1.0 : (ageDays < 30 ? 0.6 : 0.3)
        return Int(Double(base) * factor)
    }

    /// Personal boost for a word picked under this code in
    /// this context (contextKey of the previous word).
    /// 200 per pick capped at 800 -- the user-bigram
    /// magnitude (min(count, 4) * 200 in beam), not
    /// codeBoost's 500: the same pick already earned its
    /// codeBoost, so the context term is the extra for
    /// "in this spot", and 500 here would stack to 1000
    /// for one pick and pin on a single accident. Four
    /// picks in context (800) on top of codeBoost still
    /// cannot bury a common word by itself. Decays on
    /// codeBoost's 7/30-day brackets (the bigram term
    /// itself does not decay; this one stacks on a
    /// decaying term and must not outlive it as a
    /// permanent pin). Empty context is always 0, so
    /// no-context ranking is unchanged.
    private func contextBoost(
        _ context: String, _ code: String, _ word: String
    ) -> Int {
        guard !context.isEmpty else { return 0 }
        let count = min(
            contextCounts[context]?[code]?[word] ?? 0, 4)
        guard count > 0 else { return 0 }
        let base = count * 200
        let last = contextCountTimes[context]?[code]?[word]
            ?? 0
        guard last > 0 else { return Int(Double(base) * 0.6) }
        let ageDays = (boostNow - last) / 86400
        if trackDepth > 0 {
            if ageDays < 7 {
                trackExpiry = min(trackExpiry, last + 7 * 86400)
            } else if ageDays < 30 {
                trackExpiry = min(trackExpiry, last + 30 * 86400)
            }
        }
        let factor = ageDays < 7 ? 1.0 : (ageDays < 30 ? 0.6 : 0.3)
        return Int(Double(base) * factor)
    }

    /// Personal boost of a word under a code, for callers that
    /// must not override strong learning (local model rerank
    /// pins these into the top 3).
    func learnedBoost(code: String, word: String) -> Int {
        accessLock.lock()
        defer { accessLock.unlock() }
        return codeBoost(code, word)
    }

    /// Batch learnedBoost under one lock acquisition, for the
    /// rerank pin check on the main thread.
    func learnedBoosts(code: String,
                       words: [String]) -> [String: Int] {
        accessLock.lock()
        defer { accessLock.unlock() }
        boostNow = Date().timeIntervalSince1970
        var result: [String: Int] = [:]
        for word in words {
            result[word] = codeBoost(code, word)
        }
        return result
    }

    /// Long-press a candidate to forget its personal frequency.
    func resetFrequency(_ word: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        userCounts.removeValue(forKey: word)
        // Code-keyed boost too: forgetting must forget, or the
        // word keeps its personal rank under every code.
        for code in Array(codeCounts.keys) {
            codeCounts[code]?.removeValue(forKey: word)
            codeCountTimes[code]?.removeValue(forKey: word)
            if codeCounts[code]?.isEmpty == true {
                codeCounts.removeValue(forKey: code)
                codeCountTimes.removeValue(forKey: code)
            }
        }
        lastLearned.removeValue(forKey: word)
        for code in Array(userPhrases.keys) {
            userPhrases[code]?.removeValue(forKey: word)
            userPhraseTimes[code]?.removeValue(forKey: word)
            if userPhrases[code]?.isEmpty == true {
                userPhrases.removeValue(forKey: code)
                userPhraseTimes.removeValue(forKey: code)
            }
        }
        bigrams.removeValue(forKey: word)
        for previous in Array(bigrams.keys) {
            bigrams[previous]?.removeValue(forKey: word)
            if bigrams[previous]?.isEmpty == true {
                bigrams.removeValue(forKey: previous)
            }
        }
        // Context counts too: forgetting must forget in
        // every context, or the word keeps its rank after
        // the words it was picked after.
        for context in Array(contextCounts.keys) {
            for code in Array(
                (contextCounts[context] ?? [:]).keys) {
                contextCounts[context]?[code]?
                    .removeValue(forKey: word)
                contextCountTimes[context]?[code]?
                    .removeValue(forKey: word)
                if contextCounts[context]?[code]?.isEmpty
                    == true {
                    contextCounts[context]?
                        .removeValue(forKey: code)
                    contextCountTimes[context]?
                        .removeValue(forKey: code)
                }
            }
            if contextCounts[context]?.isEmpty == true {
                contextCounts.removeValue(forKey: context)
                contextCountTimes.removeValue(forKey: context)
            }
        }
        candidateCache.removeAll()
        segmentRowsCache.removeAll()
        bestSentenceCache.removeAll()
                lastBeam = nil
        correctedRowsCache.removeAll()
        assocCache.removeAll()
        persistNowUnlocked()
    }

    private var persistWork: DispatchWorkItem?
    /// First unsaved learn time: the 3s debounce resets on
    /// every pick, so continuous typing deferred persist
    /// (and with it the persist-time learning-table
    /// prune) without bound. Cap the defer at 10s.
    private var persistFirstScheduledAt: Date?

    /// Learning fires several times per commit (word + sentence parts
    /// + bigram); writing every learning table each
    /// time blocked the main thread. Coalesce into one write.
    private func schedulePersist() {
        if persistFirstScheduledAt == nil {
            persistFirstScheduledAt = Date()
        }
        let waited = Date().timeIntervalSince(
            persistFirstScheduledAt ?? Date())
        let delay = max(0.5, min(3.0, 10.0 - waited))
        persistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.persistNow() }
        persistWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + delay, execute: work)
    }

    /// Serial queue for learning-table persistence: encoding and
    /// writing the (ever-growing) tables on the main thread 1s after
    /// every pause was a recurring hitch that worsened with use.
    private static let persistQueue =
        DispatchQueue(label: "shuangpin.persist", qos: .utility,
                      autoreleaseFrequency: .workItem)
    /// Touched only on persistQueue.
    private static var lastPersistRelief = Date.distantPast

    private func persistNow() {
        accessLock.lock()
        defer { accessLock.unlock() }
        persistNowUnlocked()
    }

    /// Caller must hold accessLock. Snapshot + prune happen
    /// under the lock; encoding/writing stays on persistQueue.
    /// Only dirty tables are written (didSet-tracked): a
    /// single learned word no longer re-encodes every table,
    /// and nothing writes the shared suite any more --
    /// bigram_counts / user_last_learned are JSON files like
    /// the rest, so a persist cannot make CFPreferences
    /// re-serialize the suite.
    private func persistNowUnlocked() {
        persistWork?.cancel()
        persistWork = nil
        persistFirstScheduledAt = nil
        // Prune before snapshot so the written tables stay bounded.
        // pruneLearningTables only runs past 4000 entries and is rare;
        // it clears the candidate cache so the next keystroke recomputes
        // without a stale boost, which is correct but can hitch once.
        pruneLearningTables()
        guard !dirtyTables.isEmpty else { return }
        let dirty = dirtyTables
        dirtyTables = []
        // Snapshot value types (copy-on-write shared until
        // the next mutation), encode/write off the lock.
        var jobs: [(LearningTable, URL, () -> Data?)] = []
        if dirty.contains(.userCounts) {
            let snapshot = userCounts
            jobs.append((.userCounts, userCountsURL,
                         { try? JSONEncoder().encode(snapshot) }))
        }
        if dirty.contains(.codeCounts) {
            let snapshot = codeCounts
            jobs.append((.codeCounts, codeCountsURL,
                         { try? JSONEncoder().encode(snapshot) }))
        }
        if dirty.contains(.codeCountTimes) {
            let snapshot = codeCountTimes
            jobs.append((.codeCountTimes, codeCountTimesURL,
                         { try? JSONEncoder().encode(snapshot) }))
        }
        if dirty.contains(.lastLearned) {
            let snapshot = lastLearned
            jobs.append((.lastLearned, lastLearnedURL,
                         { try? JSONEncoder().encode(snapshot) }))
        }
        if dirty.contains(.userPhrases) {
            let snapshot = userPhrases
            jobs.append((.userPhrases, userPhrasesURL,
                         { try? JSONEncoder().encode(snapshot) }))
        }
        if dirty.contains(.userPhraseTimes) {
            let snapshot = userPhraseTimes
            jobs.append((.userPhraseTimes, userPhraseTimesURL,
                         { try? JSONEncoder().encode(snapshot) }))
        }
        if dirty.contains(.bigrams) {
            let snapshot = bigrams
            jobs.append((.bigrams, bigramCountsURL,
                         { try? JSONEncoder().encode(snapshot) }))
        }
        if dirty.contains(.contextCounts) {
            let snapshot = contextCounts
            jobs.append((.contextCounts, contextCountsURL,
                         { try? JSONEncoder().encode(snapshot) }))
        }
        if dirty.contains(.contextCountTimes) {
            let snapshot = contextCountTimes
            jobs.append((.contextCountTimes,
                         contextCountTimesURL,
                         { try? JSONEncoder().encode(snapshot) }))
        }
        Self.persistQueue.async { [weak self] in
            let persistBeforeMB = PerfLog.footprintMB()
            // One table at a time, dropping each snapshot
            // closure (and its copy-on-write table) before
            // encoding the next, inside its own pool:
            // holding every dirty snapshot plus encoder
            // temporaries for the whole batch set the
            // persist peak the arena then kept. Only
            // dirty tables are in jobs at all; a failed
            // write re-marks its table dirty for retry,
            // so no learning is dropped.
            var pending = jobs
            while !pending.isEmpty {
                let (table, url, encode) = pending.removeFirst()
                var written = false
                autoreleasepool {
                    written = encode().flatMap {
                        try? $0.write(to: url, options: .atomic)
                    } != nil
                }
                if !written {
                    guard let self else { continue }
                    self.accessLock.lock()
                    self.dirtyTables.insert(table)
                    self.accessLock.unlock()
                }
            }
            // At most one arena sweep per 30s of persists
            // (persistQueue is serial): a sweep after every
            // pause returned pages typing faulted right back.
            let now = Date()
            if now.timeIntervalSince(Engine.lastPersistRelief) >= 30 {
                Engine.lastPersistRelief = now
                malloc_zone_pressure_relief(nil, 0)
            }
            PerfLog.recordStageDelta(
                "persist", beforeMB: persistBeforeMB)
        }
    }

    /// userCounts/lastLearned grew without bound (every distinct
    /// word ever picked), inflating every persist and lookup table.
    /// Keep the 3000 most recently learned words.
    private func pruneLearningTables() {
        var pruned = false
        // lastLearned is written on every code pick
        // (learnCodeUnlocked) but the old prune only ran
        // when legacy userCounts exceeded its cap -- and
        // userCounts is migrated to empty, so lastLearned
        // grew without bound. Cap it on its own, by
        // recency, same 4000 -> 3000 hysteresis.
        if lastLearned.count > 4000 {
            let keep = Set(lastLearned
                .sorted { $0.value > $1.value }
                .prefix(3000).map { $0.key })
            lastLearned = lastLearned.filter {
                keep.contains($0.key)
            }
            userCounts = userCounts.filter {
                keep.contains($0.key)
            }
            pruned = true
        }
        if userCounts.count > 4000 {
            let keep = Set(lastLearned
                .sorted { $0.value > $1.value }
                .prefix(3000).map { $0.key })
            userCounts = userCounts.filter { keep.contains($0.key) }
            lastLearned = lastLearned.filter { keep.contains($0.key) }
            pruned = true
        }
        // Code-keyed counts get the same bound: keep the 3000
        // most recently picked (code, word) pairs. Pairs with
        // no recorded time count as oldest.
        let pairCount = codeCounts.values.reduce(0) { $0 + $1.count }
        if pairCount > 4000 {
            var pairs: [(code: String, word: String, time: Double)] = []
            for (code, row) in codeCounts {
                for word in row.keys {
                    pairs.append((code, word,
                                  codeCountTimes[code]?[word] ?? 0))
                }
            }
            let keep = Set(pairs.sorted { $0.time > $1.time }
                .prefix(3000).map { $0.code + "\u{1}" + $0.word })
            for code in Array(codeCounts.keys) {
                // Snapshot rows first: subscript-assigning a
                // class property from a filter over the same
                // subscript overlaps modify/read accesses and
                // traps (exclusivity conflict, 1.1.24 crash in
                // pruneLearningTables via schedulePersist).
                if let row = codeCounts[code] {
                    codeCounts[code] = row.filter {
                        keep.contains(code + "\u{1}" + $0.key)
                    }
                }
                if let row = codeCountTimes[code] {
                    codeCountTimes[code] = row.filter {
                        keep.contains(code + "\u{1}" + $0.key)
                    }
                }
                if codeCounts[code]?.isEmpty == true {
                    codeCounts.removeValue(forKey: code)
                    codeCountTimes.removeValue(forKey: code)
                }
            }
            pruned = true
        }
        // Orphan times: rows pruned from a counts table
        // left their time entries behind in the sibling
        // table, which then grew on its own; loaded
        // residue can also exceed every cap. Sweep times
        // to exactly the surviving keys on every persist
        // (tables are capped, so this is bounded work).
        do {
            // Assign only when the filter removed a row:
            // unconditional re-assignment rebuilt the whole
            // nested table on every persist and, through
            // didSet, marked all three times tables dirty,
            // so every persist re-encoded and rewrote them
            // even when nothing was orphaned -- an
            // allocation/encode spike 0.5-3s after a pick,
            // on the main thread under accessLock.
            for code in Array(codeCountTimes.keys) {
                let live = codeCounts[code] ?? [:]
                if let row = codeCountTimes[code] {
                    let kept = row.filter {
                        live[$0.key] != nil
                    }
                    if kept.count != row.count {
                        codeCountTimes[code] = kept
                    }
                }
                if codeCountTimes[code]?.isEmpty == true {
                    codeCountTimes.removeValue(forKey: code)
                }
            }
            for context in Array(contextCountTimes.keys) {
                for code in Array(
                    (contextCountTimes[context] ?? [:]).keys) {
                    let live = contextCounts[context]?[code]
                        ?? [:]
                    if let row =
                           contextCountTimes[context]?[code] {
                        let kept = row.filter {
                            live[$0.key] != nil
                        }
                        if kept.count != row.count {
                            contextCountTimes[context]?[code]
                                = kept
                        }
                    }
                    if contextCountTimes[context]?[code]?
                        .isEmpty == true {
                        contextCountTimes[context]?
                            .removeValue(forKey: code)
                    }
                }
                if contextCountTimes[context]?.isEmpty
                    == true {
                    contextCountTimes.removeValue(
                        forKey: context)
                }
            }
            for code in Array(userPhraseTimes.keys) {
                let live = userPhrases[code] ?? [:]
                if let row = userPhraseTimes[code] {
                    let kept = row.filter {
                        live[$0.key] != nil
                    }
                    if kept.count != row.count {
                        userPhraseTimes[code] = kept
                    }
                }
                if userPhraseTimes[code]?.isEmpty == true {
                    userPhraseTimes.removeValue(forKey: code)
                }
            }
        }
        if pruned {
            // Pruned words lose their boost: cached results
            // are stale.
            candidateCache.removeAll()
            segmentRowsCache.removeAll()
            bestSentenceCache.removeAll()
            lastBeam = nil
            correctedRowsCache.removeAll()
        }
    }

    /// Learn the words inside a committed sentence (greedy longest
    /// dictionary match), so sentence picks also train word frequency.
    func learnSentence(_ text: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnSentenceUnlocked(text)
    }

    private func learnSentenceUnlocked(_ text: String) {
        guard text.count >= 3 else { return }
        let chars = Array(text)
        var previousWord = ""
        var i = 0
        while i < chars.count {
            var matched: String?
            for length in stride(from: min(4, chars.count - i), through: 2, by: -1) {
                let word = String(chars[i..<(i + length)])
                let rows = query(
                    sql: "SELECT word, score FROM entries "
                        + "WHERE word = ? LIMIT ?",
                    bind: word, limit: 1)
                if !rows.isEmpty { matched = word; break }
            }
            if let matched {
                if matched != text { learnWordUnlocked(matched) }
                // Train the pair too: beam context and association
                // both read bigrams, and a picked sentence is the
                // clearest signal its words belong together.
                if !previousWord.isEmpty {
                    learnBigramUnlocked(previous: previousWord, next: matched)
                }
                previousWord = matched
                i += matched.count
            } else {
                previousWord = ""
                i += 1
            }
        }
    }

    func learn(_ word: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnWordUnlocked(word)
    }

    private func learnWordUnlocked(_ word: String) {
        // Code-keyed only: resolve the word's dictionary code
        // instead of feeding the legacy word-only counts,
        // whose boost crossed readings.
        let rows = query(
            sql: "SELECT code, score FROM entries "
                + "WHERE word = ? ORDER BY score DESC LIMIT ?",
            bind: word, limit: 1)
        if let code = rows.first?.0, code.count >= 2 {
            learnCodeUnlocked(code: code, word: word)
        }
    }

    /// Remember that this word was picked under this code.
    func learn(code: String, word: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnCodeUnlocked(code: code, word: word)
    }

    private func learnCodeUnlocked(code: String, word: String) {
        guard code.count >= 2, !word.isEmpty else { return }
        codeCounts[code, default: [:]][word, default: 0] += 1
        codeCountTimes[code, default: [:]][word] =
            Date().timeIntervalSince1970
        // lastLearned is not written here: its only reader
        // is the legacy userBoost, gated on userCounts,
        // which migration empties. Writing it per pick
        // grew a dead table (capped in prune, but pure
        // persist/encode cost).
        let wordHash = word.hashValue
        let codeHash = code.hashValue
        candidateCache.removeAll {
            $0.words.contains(wordHash) || $0.codes.contains(codeHash)
        }
        segmentRowsCache[code] = nil
        bestSentenceCache.removeAll()
        lastBeam = nil
        schedulePersist()
    }

    /// Remember that `word` was picked under `code` after
    /// `previousWord`, so the same spot offers it higher
    /// next time (contextBoost). Bounds mirror the other
    /// tables, with hysteresis so pruning does not re-sort
    /// on every pick once full: a (context, code) row
    /// keeps 12 of 17+, and the whole table keeps the
    /// 4000 most recent of 5000+ leaf entries (the
    /// codeCounts pair cap class). Only candidate lists
    /// that consulted this context are dropped, like
    /// learnBigram; a whole-table prune drops everything
    /// derived, like the bigram table prune.
    private func learnContextUnlocked(
        previousWord: String, code: String, word: String
    ) {
        let context = Self.contextKey(for: previousWord)
        guard !context.isEmpty, code.count >= 2,
              !word.isEmpty else { return }
        contextCounts[context, default: [:]][code, default: [:]][word, default: 0] += 1
        contextCountTimes[context, default: [:]][code, default: [:]][word] =
            Date().timeIntervalSince1970
        if let row = contextCounts[context]?[code],
           row.count > 16 {
            let times = contextCountTimes[context]?[code] ?? [:]
            let keep = Set(row.sorted {
                if $0.value != $1.value {
                    return $0.value > $1.value
                }
                return (times[$0.key] ?? 0)
                    > (times[$1.key] ?? 0)
            }.prefix(12).map { $0.key })
            contextCounts[context]?[code] =
                row.filter { keep.contains($0.key) }
            contextCountTimes[context]?[code] =
                times.filter { keep.contains($0.key) }
        }
        let leafCount = contextCounts.values.reduce(0) {
            $0 + $1.values.reduce(0) { $0 + $1.count }
        }
        if leafCount > 5000 {
            var leaves: [(context: String, code: String,
                          word: String, time: Double)] = []
            for (context, byCode) in contextCounts {
                for (code, row) in byCode {
                    for word in row.keys {
                        leaves.append((
                            context, code, word,
                            contextCountTimes[context]?[code]?[word]
                                ?? 0))
                    }
                }
            }
            let keep = Set(leaves.sorted { $0.time > $1.time }
                .prefix(4000).map {
                    $0.context + "\u{1}" + $0.code
                        + "\u{1}" + $0.word
                })
            for context in Array(contextCounts.keys) {
                for code in Array(
                    (contextCounts[context] ?? [:]).keys) {
                    contextCounts[context]?[code] =
                        contextCounts[context]?[code]?.filter {
                            keep.contains(
                                context + "\u{1}" + code
                                    + "\u{1}" + $0.key)
                        }
                    contextCountTimes[context]?[code] =
                        contextCountTimes[context]?[code]?
                            .filter {
                                keep.contains(
                                    context + "\u{1}" + code
                                        + "\u{1}" + $0.key)
                            }
                    if contextCounts[context]?[code]?.isEmpty
                        == true {
                        contextCounts[context]?
                            .removeValue(forKey: code)
                        contextCountTimes[context]?
                            .removeValue(forKey: code)
                    }
                }
                if contextCounts[context]?.isEmpty == true {
                    contextCounts.removeValue(forKey: context)
                    contextCountTimes.removeValue(
                        forKey: context)
                }
            }
            candidateCache.removeAll()
            segmentRowsCache.removeAll()
            bestSentenceCache.removeAll()
            lastBeam = nil
            correctedRowsCache.removeAll()
        } else {
            let contextHash = context.hashValue
            candidateCache.removeAll {
                $0.prevs.contains(contextHash)
            }
        }
        schedulePersist()
    }

    /// Remember that `text` was picked for exactly `code`, so the
    /// same code offers it first next time even when the text is a
    /// composed sentence with no dictionary entry of its own.
    func learnPhrase(code: String, text: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnPhraseUnlocked(code: code, text: text)
    }

    private func learnPhraseUnlocked(code: String, text: String) {
        guard code.count >= 2, !text.isEmpty, text != code,
              text.count <= 20 else { return }
        userPhrases[code, default: [:]][text, default: 0] += 1
        userPhraseTimes[code, default: [:]][text] =
            Date().timeIntervalSince1970
        // rankedPhrases reads boostNow; outside a candidate
        // computation it may be stale, so refresh it before the
        // pruning sorts below use decayed counts.
        boostNow = Date().timeIntervalSince1970
        if let row = userPhrases[code], row.count > 10 {
            let keep = Set(rankedPhrases(for: code)
                .prefix(10).map { $0.text })
            userPhrases[code] = row.filter { keep.contains($0.key) }
            if let times = userPhraseTimes[code] {
                userPhraseTimes[code] = times.filter {
                    keep.contains($0.key)
                }
            }
        }
        if userPhrases.count > 3000 {
            // Keep codes by their best phrase's decayed count and
            // recency, not raw count alone: a code learned once
            // yesterday outranks a code picked twice last year, so
            // a fresh count-1 phrase is not pruned on arrival.
            let keep = Set(userPhrases.keys
                .map { code -> (String, Double, Double) in
                    let best = rankedPhrases(for: code).first
                    return (code, best?.effective ?? 0,
                            best?.lastPicked ?? 0)
                }
                .sorted {
                    if $0.1 != $1.1 { return $0.1 > $1.1 }
                    return $0.2 > $1.2
                }
                .prefix(2500).map { $0.0 })
            userPhrases = userPhrases.filter { keep.contains($0.key) }
            userPhraseTimes = userPhraseTimes
                .filter { keep.contains($0.key) }
        }
        // Leaf cap: codes (3000) x row (10) was a 30000-
        // leaf worst case, 5-7x every other table's leaf
        // bound, with long-sentence keys on the heap.
        // Keep the 9000 best by decayed count/recency
        // (rankedPhrases order), hysteresis 12000->9000.
        let phraseLeaves = userPhrases.values.reduce(0) {
            $0 + $1.count
        }
        if phraseLeaves > 12000 {
            boostNow = Date().timeIntervalSince1970
            var leaves: [(String, String, Double, Double)] = []
            leaves.reserveCapacity(phraseLeaves)
            for code in userPhrases.keys {
                for phrase in rankedPhrases(for: code) {
                    leaves.append((code, phrase.text,
                                   phrase.effective,
                                   phrase.lastPicked))
                }
            }
            let keep = Set(leaves.sorted {
                if $0.2 != $1.2 { return $0.2 > $1.2 }
                if $0.3 != $1.3 { return $0.3 > $1.3 }
                return $0.1 < $1.1
            }.prefix(9000).map { $0.0 + "\u{1}" + $0.1 })
            for code in Array(userPhrases.keys) {
                if let row = userPhrases[code] {
                    userPhrases[code] = row.filter {
                        keep.contains(code + "\u{1}" + $0.key)
                    }
                }
                if let row = userPhraseTimes[code] {
                    userPhraseTimes[code] = row.filter {
                        keep.contains(code + "\u{1}" + $0.key)
                    }
                }
                if userPhrases[code]?.isEmpty == true {
                    userPhrases.removeValue(forKey: code)
                    userPhraseTimes.removeValue(forKey: code)
                }
            }
            candidateCache.removeAll()
            segmentRowsCache.removeAll()
            bestSentenceCache.removeAll()
            lastBeam = nil
            correctedRowsCache.removeAll()
        }
        // Only results that consulted this code's phrases can change.
        let codeHash = code.hashValue
        candidateCache.removeAll { $0.codes.contains(codeHash) }
        segmentRowsCache[code] = nil
        bestSentenceCache.removeAll()
        lastBeam = nil
        schedulePersist()
    }

    /// One locked entry for a candidate pick: code boost,
    /// context boost, phrase memory, sentence words and
    /// the pair bigram.
    /// Four separate locked calls per pick each waited on any
    /// background search in flight. A mixed Chinese/English
    /// pick is remembered only as a phrase for its code.
    func learnSelection(code: String, text: String,
                        previousWord: String, mixed: Bool) {
        accessLock.lock()
        defer { accessLock.unlock() }
        if !mixed {
            learnCodeUnlocked(code: code, word: text)
            learnContextUnlocked(previousWord: previousWord,
                                 code: code, word: text)
        }
        learnPhraseUnlocked(code: code, text: text)
        if !mixed {
            learnSentenceUnlocked(text)
            learnBigramUnlocked(previous: previousWord, next: text)
        }
    }

    /// Flush debounced learning persistence now (keyboard going
    /// away): the 1s debounce otherwise loses the last picks if
    /// the extension process is reaped before it fires.
    func flushLearning() {
        accessLock.lock()
        defer { accessLock.unlock() }
        // Also flush a migration retry (dirty tables with
        // no scheduled persist, e.g. the suite->file move
        // could not write during init).
        if persistWork != nil || !dirtyTables.isEmpty {
            persistNowUnlocked()
        }
    }
}

/// Decodes natural-code double pinyin codes back to full pinyin for display
/// in the host text field (marked text), e.g. "nihk" -> "nihao".
enum PinyinDisplay {
    // Zero-initial syllables, classic and final-key spellings.
    private static let zeroInitial: [String: String] = [
        "aa": "a", "ai": "ai", "al": "ai", "an": "an", "aj": "an",
        "ah": "ang", "ao": "ao", "ak": "ao",
        "ee": "e", "ei": "ei", "ez": "ei", "en": "en", "ef": "en",
        "eg": "eng", "er": "er",
        "oo": "o", "ou": "ou", "ob": "ou"
    ]

    static func fullPinyin(for buffer: String) -> String {
        let chars = Array(buffer)
        var result = ""
        var index = 0
        while index + 1 < chars.count {
            result += decodePair(chars[index], chars[index + 1])
            index += 2
        }
        if index < chars.count {
            result += initialName(chars[index])
        }
        return result
    }

    /// Marked-text preview of a double-pinyin buffer: complete
    /// syllables in full pinyin, a dangling initial as its pinyin
    /// letters (v -> zh, i -> ch, u -> sh), separated by spaces
    /// ("nihk" -> "ni hao", "erq" -> "er q"). If englishTailLetters
    /// is given, that many letters at the end are an English word and
    /// are shown as given in englishTail after a space
    /// ("hfnice" -> "hen nice"). Display only: fullPinyin is unchanged.
    static func preview(for buffer: String,
                        englishTailLetters: Int = 0,
                        englishTail: String = "") -> String {
        let chars = Array(buffer)
        let chineseCount = max(0, chars.count - englishTailLetters)
        var parts: [String] = []
        var index = 0
        while index + 1 < chineseCount {
            parts.append(decodePair(chars[index], chars[index + 1]))
            index += 2
        }
        if index < chineseCount {
            parts.append(initialName(chars[index]))
        }
        var result = parts.joined(separator: " ")
        if englishTailLetters > 0, !englishTail.isEmpty {
            result = result.isEmpty ? englishTail : result + " " + englishTail
        }
        return result
    }

    private static func initialName(_ key: Character) -> String {
        switch key {
        case "v": return "zh"
        case "i": return "ch"
        case "u": return "sh"
        default: return String(key)
        }
    }

    private static func decodePair(_ first: Character, _ second: Character) -> String {
        let pair = String([first, second])
        if let syllable = zeroInitial[pair] { return syllable }
        if "aeo".contains(first) { return pair }

        let initial = initialName(first)
        let final: String
        switch second {
        case "q": final = "iu"
        case "w":
            if initial == "y" { final = "a" }
            else if "jqx".contains(first) { final = "ia" }
            else { final = "ua" }
        case "e": final = "e"
        case "r": final = "uan"
        case "t": final = (first == "n" || first == "l") ? "üe" : "ue"
        case "y":
            final = ["g", "k", "h", "zh", "ch", "sh"].contains(initial) ? "uai" : "ing"
        case "u": final = "u"
        case "i": final = "i"
        case "o":
            if initial == "w" { final = "o" }
            else if "bpmf".contains(first) { final = "o" }
            else { final = "uo" }
        case "p": final = "un"
        case "a": final = "a"
        case "s": final = "jqx".contains(first) ? "iong" : "ong"
        case "d":
            final = "jqxnl".contains(first) ? "iang"
                : (initial == "y" ? "ang" : "uang")
        case "f": final = "en"
        case "g": final = "eng"
        case "h": final = "ang"
        case "j": final = "an"
        case "k": final = "ao"
        case "l": final = "ai"
        case "z": final = "ei"
        case "x": final = initial == "y" ? "e" : "ie"
        case "c": final = initial == "y" ? "ao" : "iao"
        case "v":
            if "jqxy".contains(first) { final = "u" }
            else if first == "n" || first == "l" { final = "ü" }
            else { final = "ui" }
        case "b": final = "ou"
        case "n": final = "in"
        case "m": final = "ian"
        default: final = String(second)
        }
        return initial + final
    }
}
