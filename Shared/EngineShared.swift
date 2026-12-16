import Foundation

/// Mechanisms both input modes share (2026-12-16
/// reuse rule: nothing written twice; the extension
/// memory ceiling leaves no room for parallels).
/// Mode-only semantics stay in their engines.

/// Score-band constants whose meaning is identical in
/// both modes. One definition: the daily/addon band
/// split and the association admission floor used to
/// be literal 7000/4000 copies in SQL strings, the
/// shuangpin engine, and the controller, free to drift.
enum EngineConstants {
    /// Daily band ceiling. Fetches read this band as a
    /// second page so addon stored scores (8100-9200)
    /// cannot fill a LIMIT and bury daily words.
    static let dailyScoreCeiling = 7000
    /// Association admission floor: a dictionary word
    /// must be at least this common to enter the
    /// association bar (dictionary collocations, model
    /// phrases, and cloud phrases all gate on it).
    static let associationFloor = 4000
    /// Association remainder gates (dictionary
    /// collocation lane): the remainder word must
    /// itself be this common, a single-character
    /// remainder stricter. Distinct constants from
    /// the addon neutral-frequency floor (3500 in
    /// Engine) despite the equal value today.
    static let associationRestFloor = 3500
    static let associationSingleRestFloor = 4500
}

/// QWERTY adjacency, one table for both typo lanes.
/// The two engines each carried a copy (one geometric,
/// one hand-written); the neighbour sets were
/// identical, only iteration order differed -- and
/// the geometric copy iterated a dictionary, so its
/// order was already per-process arbitrary. This
/// fixed order is the hand-written one.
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

/// One merge/dedupe mechanism for every lane in both
/// modes. The winner policy is a parameter, because
/// the lanes genuinely differ: shuangpin lane order
/// is the priority rule (first offer wins, later
/// lanes never displace earlier ones), quanpin lanes
/// compete on score (highest offer wins, ties keep
/// the first). What must not differ is the mechanism
/// itself -- it used to be hand-written at nine sites
/// with the policy implicit in each copy.
struct MergeTable<Key: Hashable, Value> {
    enum Policy {
        case firstWins
        case maxWins
    }

    private let policy: Policy
    /// For maxWins: true when the new value beats the
    /// stored one. Ties keep the stored value at every
    /// existing call site, so this is a strict >.
    private let isBetter: (Value, Value) -> Bool
    private var table: [Key: Value] = [:]
    /// First-offer order, for lanes whose output order
    /// is offer order (shuangpin candidate list, exact
    /// daily-page append).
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
    /// Snapshot of (key, value) pairs for lanes that
    /// post-process the merged table (caps, boosts).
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

    /// Offer a value for `key`; returns true when it
    /// was stored (new key, or maxWins and better).
    @discardableResult
    mutating func offer(_ key: Key, _ value: Value) -> Bool {
        if let existing = table[key] {
            switch policy {
            case .firstWins:
                return false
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

/// A learning mutation, broadcast to every registered
/// cache. Each cache declares at registration which
/// events stale it and how (targeted drop or whole
/// clear); learn sites only emit the event. Hand
/// invalidation lists at learn sites are how caches
/// carrying learning boost went stale (corrected rows
/// kept an old codeBoost until eviction, the best-
/// sentence memo kept an old context boost).
enum LearningEvent {
    /// Pick learned under a shuangpin code.
    case code(code: String, word: String)
    /// Phrase learned for a shuangpin code.
    case phrase(code: String, text: String)
    /// Pick learned in a context (contextKey).
    case context(String)
    /// User bigram learned after `previous`.
    case bigram(previous: String)
    /// Quanpin pick: every learned key it wrote.
    case learnedKeys(Set<String>)
    /// Bulk drop with no single key to target:
    /// whole-table prune, legacy migration, or
    /// forgetting one word everywhere. Every
    /// learning-derived cache clears whole; these
    /// are rare, so the wider clear costs nothing.
    case prune
}


/// Single reclaim registry for one owner's caches:
/// clear/trim/stats/invalidate walk the registry
/// instead of hand-written lists per call site
/// (hand lists漏清 pairFreq on dictionary swap and
/// pairMemo on quanpin dictionary change). A new
/// cache adds one registration line, nowhere else.
/// No lock of its own: owners call it under the
/// lock that guards their caches.
final class CacheRegistry {
    private struct Entry {
        let name: String
        let clear: () -> Void
        let trim: () -> Void
        let stats: () -> (count: Int, cost: Int)
        let invalidate: ((LearningEvent) -> Void)?
    }

    private var entries: [Entry] = []

    func register(
        _ name: String,
        clear: @escaping () -> Void,
        trim: @escaping () -> Void,
        stats: @escaping () -> (count: Int, cost: Int),
        invalidate: ((LearningEvent) -> Void)? = nil
    ) {
        entries.removeAll { $0.name == name }
        entries.append(Entry(name: name, clear: clear,
                             trim: trim, stats: stats,
                             invalidate: invalidate))
    }

    /// Register a HalfEvictingCache property in one
    /// line: clear/trim/stats derive from the cache
    /// itself instead of three hand-written closures
    /// per cache (the registration boilerplate was
    /// ~7 lines x 18 caches). `trimIsClear` for owners
    /// whose hide/pressure policy drops whole.
    func register<Owner: AnyObject, Key: Hashable, Value>(
        _ name: String, owner: Owner,
        _ cache: ReferenceWritableKeyPath<
            Owner, HalfEvictingCache<Key, Value>>,
        trimIsClear: Bool = false,
        invalidate: ((LearningEvent, Owner) -> Void)? = nil
    ) {
        register(name,
            clear: { [weak owner] in
                owner?[keyPath: cache].removeAll() },
            trim: { [weak owner] in
                if trimIsClear {
                    owner?[keyPath: cache].removeAll()
                } else {
                    owner?[keyPath: cache].trimHalf()
                } },
            stats: { [weak owner] in
                (owner?[keyPath: cache].count ?? 0,
                 owner?[keyPath: cache].totalCost ?? 0) },
            invalidate: invalidate.map { handler in
                { [weak owner] event in
                    if let owner { handler(event, owner) }
                }
            })
    }

    /// Broadcast a learning mutation to every cache
    /// that declared an interest at registration.
    /// Dictionary-only caches declare none and stay
    /// warm; there is no list at the learn site to
    /// forget an entry from.
    func invalidate(_ event: LearningEvent) {
        for entry in entries {
            entry.invalidate?(event)
        }
    }

    func clearAll() {
        for entry in entries { entry.clear() }
    }

    func clear(_ names: Set<String>) {
        for entry in entries where names.contains(entry.name) {
            entry.clear()
        }
    }

    func trimAll() {
        for entry in entries { entry.trim() }
    }

    /// "name count/KB" per registered cache, in
    /// registration order -- the PerfLog cache line,
    /// generated from the same registry reclaim walks,
    /// so a cache cannot be invisible in the log while
    /// resident (or vice versa).
    func statsLine() -> String {
        entries.map { entry in
            let s = entry.stats()
            return "\(entry.name) \(s.count)/\(s.cost / 1024)KB"
        }.joined(separator: " ")
    }

}

/// Bounded memo cache keyed by string. When full it drops the oldest
/// half of its entries instead of being wiped completely, so a busy
/// session never falls off a cliff back to all-cold lookups. Purely a
/// memo: eviction can only cost time, never change a result.
/// The one cache mechanism for both engines, the
/// controller, and the gram model (unified memory
/// budget, MEMORY-MANAGEMENT.md): bare dictionaries
/// with cliff eviction are not written any more.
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

// The two row-list shapes every owner caches, with
// the one byte-cost estimate (48/entry + word bytes)
// written once instead of per declaration.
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
