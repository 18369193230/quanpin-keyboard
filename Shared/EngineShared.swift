import Foundation

/// Mechanisms both input modes share, in one place
/// (2026-12-16 user rule: nothing is written twice;
/// the keyboard extension's memory ceiling leaves no
/// room for parallel implementations). Shuangpin-only
/// semantics (two-letter codes) and quanpin-only
/// semantics (syllable segmentation, jianpin lanes)
/// stay in their engines; everything here is
/// mode-agnostic, with fitted constants passed in.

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

/// Single reclaim registry for one owner's caches.
/// Every cache registers once (name, clear, trim,
/// occupancy); clear/trim/stats then walk the
/// registry instead of a hand-written list per call
/// site. Hand lists are how caches got漏清: the
/// dictionary-swap list missed pairFreq, the quanpin
/// dictionary-change list missed pairMemo, and the
/// open-dictionary list cleared four caches twice.
/// A cache that is not registered does not exist as
/// far as reclaim is concerned, so registration sits
/// next to the cache declarations' owner and new
/// caches must add one line there, nowhere else.
///
/// Threading: the registry itself takes no lock.
/// Owners call it under the same lock that guards
/// their caches (engine accessLock / quanpin lock /
/// main thread for the controller), exactly as the
/// hand lists were called.
final class CacheRegistry {
    private struct Entry {
        let name: String
        let clear: () -> Void
        let trim: () -> Void
        let stats: () -> (count: Int, cost: Int)
    }

    private var entries: [Entry] = []

    func register(
        _ name: String,
        clear: @escaping () -> Void,
        trim: @escaping () -> Void,
        stats: @escaping () -> (count: Int, cost: Int)
    ) {
        entries.removeAll { $0.name == name }
        entries.append(Entry(name: name, clear: clear,
                             trim: trim, stats: stats))
    }

    var names: [String] { entries.map { $0.name } }

    func clearAll(except: Set<String> = []) {
        for entry in entries where !except.contains(entry.name) {
            entry.clear()
        }
    }

    func clear(_ names: Set<String>) {
        for entry in entries where names.contains(entry.name) {
            entry.clear()
        }
    }

    func trimAll(except: Set<String> = []) {
        for entry in entries where !except.contains(entry.name) {
            entry.trim()
        }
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

    var totalCost: Int {
        entries.reduce(0) { $0 + $1.stats().cost }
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
