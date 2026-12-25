import Darwin
import Foundation

/// Mechanisms both input modes share (2026-12-16
/// reuse rule: nothing written twice; the extension
/// memory ceiling leaves no room for parallels).
/// Mode-only semantics stay in their engines.

/// Score-band constants identical in both modes
/// (were literal 7000/4000 copies free to drift).
enum EngineConstants {
    /// Daily band ceiling: fetches read it as a
    /// second page so addon scores (8100-9200)
    /// cannot fill a LIMIT and bury daily words.
    static let dailyScoreCeiling = 7000
    /// Association admission floor for every lane
    /// (dictionary collocation, cloud phrases). The
    /// local model no longer generates association
    /// (user decision 2026-12-17); it only reranks.
    static let associationFloor = 4000
    /// Dictionary-collocation remainder gates;
    /// distinct from the addon neutral floor (3500
    /// in Engine) despite today's equal value.
    static let associationRestFloor = 3500
    static let associationSingleRestFloor = 4500
}

/// Learned-word evidence for one word under one
/// code, as the rerank lane consumes it: value is
/// the continuous boost L already priced into the
/// engine score; pinned is the separate strong-
/// habit boolean (repeated picks earn first place
/// after rerank). Pin used to be a 1000 sentinel
/// inside the boost value, which made the blend's
/// learned term jump at the pin threshold; the
/// boolean carries it now and L stays continuous.
struct LearnedBoost {
    let value: Double
    let pinned: Bool
}

/// Single entry for arena pressure relief
/// (2026-12-16: 26 bare malloc_zone_pressure_relief
/// calls across VC/engines/clipboard/model meant the
/// boundary rule -- release, then relief -- had no
/// one place to live, which is how mode release
/// shipped clearing caches without relief).
/// Every release boundary calls boundary(); timing
/// and conditions stay at the call sites.
/// counted: only the idle/commit sweep passes true,
/// preserving the PerfLog reliefs caliber (sweeps
/// landed, not relief calls).
enum ArenaRelief {
    static func boundary(counted: Bool = false) {
        if counted { PerfLog.arenaReliefCount += 1 }
        malloc_zone_pressure_relief(nil, 0)
    }

    /// Arena fragmentation (allocated - inUse, MB):
    /// the typing-load plateau signal. No-typing
    /// rounds sit near 50MB frag at allocated 68.1;
    /// after typing load frag was 63.8 at allocated
    /// 92.1 with reliefs landing (1.0.26 log), i.e.
    /// pages pinned by live residents interleaved
    /// with transients, not a missing sweep.
    static func fragmentationMB() -> Double {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Double(stats.size_allocated
            - stats.size_in_use) / 1_048_576
    }

    /// Pressure-triggered relief for typing
    /// subsystem boundaries: below the threshold
    /// this is one statistics read, no zone scan in
    /// the typing path; above it, relief at the
    /// boundary where transients just died instead
    /// of waiting for hide/idle. Threshold sits
    /// between the no-typing frag (~50) and the
    /// typing plateau (~64).
    static let fragmentedThresholdMB = 56.0
    private static var lastFragmentedReliefAt:
        CFAbsoluteTime = 0
    @discardableResult
    static func boundaryIfFragmented() -> Bool {
        // Throttled: at frag 58 every rerank
        // completion scanned the zone (n=1247 in
        // the 1.0.46 log) while pages were pinned
        // and relief could return nothing -- pure
        // CPU. One scan per 8s keeps the boundary
        // benefit without the churn.
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastFragmentedReliefAt >= 8,
              fragmentationMB()
                  >= fragmentedThresholdMB
        else { return false }
        lastFragmentedReliefAt = now
        boundary()
        return true
    }
}

/// QWERTY adjacency, one table for both typo lanes
/// (the engines' two copies had identical neighbour
/// sets; this fixed order is the hand-written one).
enum QwertyNeighbours {
    static let table: [Character: String] = [
        "q": "wa", "w": "qeas", "e": "wrds",
        "r": "etdf", "t": "ryfg", "y": "tugh",
        "u": "yijh", "i": "uokj", "o": "iplk",
        "p": "ol", "a": "qwsz", "s": "awedxz",
        "d": "serfcx", "f": "drtgcv", "g": "ftyhvb",
        "h": "gyujnb", "j": "huiknm", "k": "jiolm",
        "l": "kop", "z": "asx", "x": "zsdc",
        "c": "xdfv", "v": "cfgb", "b": "vghn",
        "n": "bhjm", "m": "njk",
    ]
}

/// One merge/dedupe mechanism for every lane; the
/// winner policy is a parameter (shuangpin lane
/// order is priority: firstWins; quanpin lanes
/// compete on score: maxWins, ties keep first).
/// Was hand-written at nine sites, policy implicit.
struct MergeTable<Key: Hashable, Value> {
    enum Policy { case firstWins, maxWins }

    private let policy: Policy
    /// maxWins: new beats stored (strict >, ties
    /// keep stored at every call site).
    private let isBetter: (Value, Value) -> Bool
    private var table: [Key: Value] = [:]
    /// First-offer order for offer-ordered lanes.
    private var order: [Key] = []

    init(policy: Policy,
         isBetter: @escaping (Value, Value) -> Bool
             = { _, _ in false }) {
        self.policy = policy
        self.isBetter = isBetter
    }

    var count: Int { table.count }
    var isEmpty: Bool { table.isEmpty }
    var values: [Value] { Array(table.values) }
    var entries: [(key: Key, value: Value)] {
        table.map { (key: $0.key, value: $0.value) }
    }
    var orderedValues: [Value] {
        order.compactMap { table[$0] }
    }

    mutating func reserveCapacity(_ capacity: Int) {
        table.reserveCapacity(capacity)
        order.reserveCapacity(capacity)
    }

    subscript(key: Key) -> Value? {
        get { table[key] }
        set {
            if table[key] == nil, newValue != nil {
                order.append(key)
            }
            table[key] = newValue
        }
    }

    /// Offer a value; true when stored.
    @discardableResult
    mutating func offer(_ key: Key, _ value: Value) -> Bool {
        if let existing = table[key] {
            switch policy {
            case .firstWins: return false
            case .maxWins:
                guard isBetter(value, existing) else {
                    return false
                }
                table[key] = value
                return true
            }
        }
        table[key] = value
        order.append(key)
        return true
    }

    func contains(_ key: Key) -> Bool { table[key] != nil }
}

/// A learning mutation broadcast to registered
/// caches. Each cache declares at registration
/// which events stale it; learn sites only emit.
/// Hand invalidation lists at learn sites are how
/// boost-carrying caches went stale (corrected
/// rows kept an old codeBoost until eviction, the
/// best-sentence memo an old context boost).
enum LearningEvent {
    case code(code: String, word: String)
    case phrase(code: String, text: String)
    case context(String)          // contextKey
    case bigram(previous: String)
    case learnedKeys(Set<String>) // quanpin pick
    /// Bulk drop, no single key to target (prune,
    /// migration, forget-word): every learning-
    /// derived cache clears whole. Rare, so the
    /// wider clear costs nothing.
    case prune
}

/// Single reclaim registry for one owner's caches:
/// clear/trim/stats/invalidate walk the registry
/// instead of hand lists per call site (hand lists
/// 漏清 pairFreq/pairMemo). Subset clears name a
/// group declared at registration, not a name list
/// at the call site. No lock of its own: owners
/// call it under their cache lock.
final class CacheRegistry {
    private struct Entry {
        let name: String
        let groups: Set<String>
        let clear: () -> Void
        let trim: () -> Void
        let stats: () -> (count: Int, cost: Int)
        let invalidate: ((LearningEvent) -> Void)?
    }

    private var entries: [Entry] = []

    /// `trim` defaults to `clear` (owners whose
    /// hide/pressure policy drops whole).
    func register(
        _ name: String, groups: Set<String> = [],
        clear: @escaping () -> Void,
        trim: (() -> Void)? = nil,
        stats: @escaping () -> (count: Int, cost: Int),
        invalidate: ((LearningEvent) -> Void)? = nil
    ) {
        entries.removeAll { $0.name == name }
        entries.append(Entry(
            name: name, groups: groups, clear: clear,
            trim: trim ?? clear, stats: stats,
            invalidate: invalidate))
    }

    /// Register a HalfEvictingCache property in one
    /// line: clear/trim/stats derive from the cache
    /// itself (was ~7 lines of closures x 18).
    func register<Owner: AnyObject, Key: Hashable, Value>(
        _ name: String, owner: Owner,
        _ cache: ReferenceWritableKeyPath<
            Owner, HalfEvictingCache<Key, Value>>,
        groups: Set<String> = [],
        trimIsClear: Bool = false,
        invalidate: ((LearningEvent, Owner) -> Void)? = nil
    ) {
        register(name, groups: groups,
            clear: { [weak owner] in
                owner?[keyPath: cache].removeAll() },
            trim: trimIsClear ? nil : { [weak owner] in
                owner?[keyPath: cache].trimHalf() },
            stats: { [weak owner] in
                (owner?[keyPath: cache].count ?? 0,
                 owner?[keyPath: cache].totalCost ?? 0) },
            invalidate: invalidate.map { handler in
                { [weak owner] event in
                    if let owner { handler(event, owner) }
                }
            })
    }

    func invalidate(_ event: LearningEvent) {
        for entry in entries { entry.invalidate?(event) }
    }

    func clearAll() {
        for entry in entries { entry.clear() }
    }

    func clearAll(except group: String) {
        for entry in entries
        where !entry.groups.contains(group) {
            entry.clear()
        }
    }

    func clear(group: String) {
        for entry in entries
        where entry.groups.contains(group) {
            entry.clear()
        }
    }

    func trimAll() {
        for entry in entries { entry.trim() }
    }

    var isEmpty: Bool {
        entries.allSatisfy { $0.stats().count == 0 }
    }

    func isEmpty(group: String) -> Bool {
        entries.allSatisfy {
            !$0.groups.contains(group)
                || $0.stats().count == 0
        }
    }

    /// PerfLog cache line, from the same registry
    /// reclaim walks (no invisible resident cache).
    func statsLine() -> String {
        entries.map { entry in
            let s = entry.stats()
            return "\(entry.name) \(s.count)/\(s.cost / 1024)KB"
        }.joined(separator: " ")
    }
}

/// Bounded memo: full drops the oldest half, never
/// cliff-wipes. Pure memo -- eviction costs time,
/// never changes a result. The one cache mechanism
/// for both engines, controller, and gram model
/// (MEMORY-MANAGEMENT.md unified budget).
struct HalfEvictingCache<Key: Hashable, Value> {
    // Cost computed once at insert, stored with the
    // value (eviction used to re-run costOf per
    // evicted entry on the crossing keystroke).
    private var storage:
        [Key: (value: Value, cost: Int, stamp: Int)] = [:]
    /// Recency order as (key, stamp) pairs; a touch
    /// re-stamps the entry and appends a fresh pair,
    /// stale pairs are skipped at eviction. Pure FIFO
    /// evicted the typing working set (span/query
    /// entries hit every keystroke were the oldest
    /// residents, so the half-eviction dropped exactly
    /// the hot half and the next keys recomputed it --
    /// qpQuery sat at 432/512 in the 1.0.12 log).
    private var order: [(Key, Int)] = []
    /// Consumed prefix of `order` (eviction advances
    /// this instead of copying the live suffix into a
    /// fresh array); compactOrder / the eviction
    /// rebase below keep capacity bounded.
    private var orderHead = 0
    private var nextStamp = 0
    private let limit: Int
    /// Byte bound atop the entry bound: row lists
    /// vary empty-to-hundreds, count-only limits
    /// filled tens of MB over a long session.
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
            } else if storage.count >= limit
                || totalCost >= byteLimit {
                evictOldestHalf()
            }
            let cost = costOf(newValue) + keyCost(key)
            nextStamp &+= 1
            storage[key] = (newValue, cost, nextStamp)
            order.append((key, nextStamp))
            if order.count - orderHead > limit * 2 {
                compactOrder()
            }
            totalCost += cost
            // Overwrite path used to bypass the byte
            // cap entirely (only new keys checked):
            // a growing value could push totalCost
            // past byteLimit unbounded. Enforce after
            // insert; newest entry is last in order,
            // eviction takes oldest first.
            if totalCost > byteLimit {
                evictOldestHalf()
            }
        }
    }

    /// Mark an entry recently used so eviction drops
    /// cold entries first. Call on cache hits in the
    /// per-key path; a miss is a no-op.
    mutating func touch(_ key: Key) {
        guard var entry = storage[key] else { return }
        // Hot entries are touched every keystroke;
        // appending a fresh order pair each time is
        // pure alloc churn and keeps order capacity
        // at its peak (limit*4 pairs) resident.
        // Recency only needs half-window resolution:
        // an entry stamped within the last limit/2
        // stamps cannot be in the oldest half.
        if nextStamp - entry.stamp < limit / 2 {
            return
        }
        nextStamp &+= 1
        entry.stamp = nextStamp
        storage[key] = entry
        order.append((key, nextStamp))
        if order.count - orderHead > limit * 2 {
            compactOrder()
        }
    }

    mutating func removeAll() {
        storage = [:]
        order = []
        orderHead = 0
        totalCost = 0
    }

    mutating func removeAll(whereKey shouldRemove: (Key) -> Bool) {
        remove(keys: storage.keys.filter(shouldRemove))
    }

    mutating func removeAll(where shouldRemove: (Value) -> Bool) {
        remove(keys: storage.filter {
            shouldRemove($0.value.value)
        }.map { $0.key })
    }

    private mutating func remove(keys: [Key]) {
        for key in keys {
            if let old = storage.removeValue(forKey: key) {
                totalCost -= old.cost
            }
        }
    }

    /// Drop the oldest half (hide/pressure), warm
    /// half stays; caller reliefs the arena after.
    mutating func trimHalf() {
        // Halve what is resident, not the limit:
        // most caches sit below limit/2 long-session,
        // so evicting to limit/2 returned nothing.
        evictOldestHalf(target: storage.count / 2,
                        byteTarget: totalCost / 2)
        // Rebuild only when capacity is far above
        // count: every-trim rebuild copied the whole
        // cache; never rebuilding pins peak buckets.
        // 4x bounds post-trim capacity/count.
        if storage.capacity > max(64, storage.count * 4) {
            storage = Dictionary(
                uniqueKeysWithValues: storage.map {
                    ($0.key, $0.value)
                })
        }
        let live = order.count - orderHead
        if order.capacity > max(64, live * 4) {
            order = Array(order[orderHead...])
            orderHead = 0
        }
    }

    private mutating func evictOldestHalf(
        target: Int? = nil, byteTarget: Int? = nil
    ) {
        let target = target ?? limit / 2
        let byteTarget = byteTarget ?? byteLimit / 2
        var consumed = orderHead
        while (storage.count > target || totalCost > byteTarget),
              consumed < order.count {
            let (key, stamp) = order[consumed]
            if storage[key]?.stamp == stamp,
               let old = storage.removeValue(forKey: key) {
                totalCost -= old.cost
            }
            consumed += 1
        }
        orderHead = consumed
        // Rebase when the dead prefix is half the
        // buffer: in-place memmove, capacity stays
        // ~2x the live window (bounded at limit*2).
        if orderHead >= 1024,
           orderHead * 2 >= order.count {
            order.removeFirst(orderHead)
            orderHead = 0
        }
    }

    private mutating func compactOrder() {
        var seen = Set<Key>()
        var kept: [(Key, Int)] = []
        kept.reserveCapacity(storage.count)
        for (key, stamp) in order[orderHead...].reversed()
        where storage[key]?.stamp == stamp
            && seen.insert(key).inserted {
            kept.append((key, stamp))
        }
        order = kept.reversed()
        orderHead = 0
    }
}

extension HalfEvictingCache where Key == String {
    // No default costOf: it would make the row-list
    // constrained inits below ambiguous.
    init(limit: Int, byteLimit: Int = 1_000_000,
         costOf: @escaping (Value) -> Int) {
        self.init(limit: limit, byteLimit: byteLimit,
                  keyCost: { $0.utf8.count }, costOf: costOf)
    }
}

// The two row-list shapes every owner caches, one
// byte-cost estimate (48/entry + word bytes) each.
extension HalfEvictingCache
where Key == String, Value == [(String, Int)] {
    init(limit: Int, byteLimit: Int) {
        self.init(limit: limit, byteLimit: byteLimit,
                  costOf: { rows in
                      rows.reduce(48) {
                          $0 + 48 + $1.0.utf8.count
                      }
                  })
    }
}

extension HalfEvictingCache
where Key == String, Value == [String] {
    init(limit: Int, byteLimit: Int) {
        self.init(limit: limit, byteLimit: byteLimit,
                  costOf: { words in
                      words.reduce(48) {
                          $0 + 48 + $1.utf8.count
                      }
                  })
    }
}
