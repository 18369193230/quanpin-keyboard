import Foundation
import SQLite3

/// Full-pinyin （拼音） candidate engine, written from
/// scratch for quanpin input. It shares nothing with the
/// shuangpin Engine's coding scheme: typed letters are
/// matched against syllables themselves (exact pinyin,
/// jianpin initials, mixed full+initial tokens, unfinished
/// tail), never transcoded into double-pinyin codes --
/// transcoding was the root cause of the old full-pinyin
/// attempt's candidate garbage.
///
/// Dictionary: the unified base dictionary both engines
/// share (tools/build_unified_dict.py, rime-ice
/// cn_dicts/8105 + base, GPL-3.0), table
/// entries(code, word, score, pinyin, initials). One
/// download serves both input modes: shuangpin queries
/// the code column, this engine queries pinyin/initials.
/// It is the active dictionary file in the shared
/// container's dicts/ directory (dicts/<active id>.db,
/// installed by the same 更新词库 flow as before). An
/// old-format base without pinyin/initials columns (or
/// no dictionary at all) leaves this engine on its
/// raw-letter fallback; it never crashes.
///
/// 13 Pro Max calibration (the quanpin target device; do
/// not design to 17 Pro Max headroom):
/// - every SQL query is indexed and LIMITed (exact 12 in
///   beam / 60 whole-word, initials 120, mixed fetch 300,
///   tail 200, single-letter 300 / 2000 expanded);
/// - beam runs only for buffers of 4...36 letters, spans
///   at most 14 letters, at most 12 edges per span, at
///   most 48 states per position (96 at the final one);
/// - caches are hard-capped: candidates 128 buffers,
///   queries 2048, beam edges 1024, learning 4000 keys,
///   gram pair memo 8192 (fragment cache is GramModel's
///   shared 8192, half-evicted);
/// - gram collocation (wanxiang, same mmap table the
///   shuangpin beam probes) enters beam decoding and
///   whole-word ranking as a pair bonus; new fragment
///   probes are budgeted at 500 per keystroke (cached
///   fragments free; incremental-typing simulation
///   averaged ~100 new probes/key, budget 500 cost no
///   hits vs unbounded, unbounded peaked 2464/key);
/// - offline mirror (tools/eval_quanpin.py) measured at
///   most ~44 new SQL queries on the worst incremental
///   keystroke of an 18-letter sentence, typically < 20,
///   because span/query caches carry across keystrokes.
///
/// tools/eval_quanpin.py mirrors these lanes and constants
/// against the same dictionary; keep them in sync.
final class QuanpinEngine {
    static let shared = QuanpinEngine()

    // MARK: - Syllable table

    /// Complete legal syllable inventory (412), the same
    /// set the rime-ice 8105 single-char dictionary uses.
    private static let syllables: Set<String> = Set(
        ("a ai an ang ao ba bai ban bang bao bei ben beng bi bian biao bie "
        + "bin bing bo bu ca cai can cang cao ce cen ceng cha chai chan "
        + "chang chao che chen cheng chi chong chou chu chua chuai chuan "
        + "chuang chui chun chuo ci cong cou cu cuan cui cun cuo da dai "
        + "dan dang dao de dei den deng di dia dian diao die ding diu "
        + "dong dou du duan dui dun duo e ei en eng er fa fan fang fei "
        + "fen feng fiao fo fou fu ga gai gan gang gao ge gei gen geng "
        + "gong gou gu gua guai guan guang gui gun guo ha hai han hang "
        + "hao he hei hen heng hong hou hu hua huai huan huang hui hun "
        + "huo ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue "
        + "jun ka kai kan kang kao ke kei ken keng kong kou ku kua kuai "
        + "kuan kuang kui kun kuo la lai lan lang lao le lei leng li lia "
        + "lian liang liao lie lin ling liu lo long lou lu luan lun luo "
        + "lv lve ma mai man mang mao me mei men meng mi mian miao mie "
        + "min ming miu mo mou mu na nai nan nang nao ne nei nen neng ni "
        + "nian niang niao nie nin ning niu nong nou nu nuan nuo nv nve "
        + "o ou pa pai pan pang pao pei pen peng pi pian piao pie pin "
        + "ping po pou pu qi qia qian qiang qiao qie qin qing qiong qiu "
        + "qu quan que qun ran rang rao re ren reng ri rong rou ru rua "
        + "ruan rui run ruo sa sai san sang sao se sen seng sha shai "
        + "shan shang shao she shei shen sheng shi shou shu shua shuai "
        + "shuan shuang shui shun shuo si song sou su suan sui sun suo "
        + "ta tai tan tang tao te tei teng ti tian tiao tie ting tong "
        + "tou tu tuan tui tun tuo wa wai wan wang wei wen weng wo wu "
        + "xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun "
        + "ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun za "
        + "zai zan zang zao ze zei zen zeng zha zhai zhan zhang zhao zhe "
        + "zhei zhen zheng zhi zhong zhou zhu zhua zhuai zhuan zhuang "
        + "zhui zhun zhuo zi zong zou zu zuan zui zun zuo")
            .split(separator: " ").map(String.init))

    /// Letters that can stand alone as a syllable initial
    /// in jianpin / mixed input (zh/ch/sh collapse to z/c/s
    /// in the initials column, so ping/qiao-she mixed
    /// typing resolves through one key).
    private static let initialLetters: Set<Character> =
        Set("bcdfghjklmnpqrstwxyz")

    /// Every proper prefix of a syllable, for the
    /// unfinished-tail lane (niha -> ni hao).
    private static let syllablePrefixes: Set<String> = {
        var out = Set<String>()
        for syllable in syllables where syllable.count > 1 {
            for length in 1..<syllable.count {
                out.insert(String(syllable.prefix(length)))
            }
        }
        return out
    }()

    // MARK: - Lane score offsets (mirror eval_quanpin.py)

    // Unified scoring model (fitted offline on the
    // eval sets in tools/eval_quanpin.py, see
    // tools/FITTING.md): candidate score = dictionary
    // score + lane prior + gram pair bonus + learning
    // boost - boundary/syllable penalties. The constants
    // below are the fitted feature weights.
    private static let offInitials = -450
    private static let offMixed = -250
    private static let offTail = -800
    /// Extra tail prior when the buffer classifies as
    /// jianpin (no syllable segmentation, exact initials
    /// hits): unfinished-syllable completions (sh -> shi)
    /// must not bury exact initials words (sh -> 生活).
    private static let offTailJianpin = -2600
    private static let offSingleInitial = -2200
    private static let offPrefix = -1300
    private static let beamWordPenalty = 4800
    /// Gram pair bonus: attested 3/4-char joined pair
    /// pays min(fragment * 250, 1000), unattested -100.
    /// Swept offline (sentences top1 11/33 no gram,
    /// 16/33 at the shuangpin 600/200, 22/33 at
    /// 200-250/50-100 plateau; this beam normalises per
    /// syllable so the same bonus weighs more here).
    /// Gram bonus shaping (2026-12-15 long-jianpin
    /// batch): fragment scores are bimodal -- a weak
    /// band ~1.05-1.3 (cross-boundary char trigrams:
    /// 开数据 inside 打开数据/公开数据） and a strong
    /// band at the 2.0 clamp (real collocations
    /// 存在感/开始后）. Linear fragment*250 paid the
    /// weak band ~290 against the strong band's 500,
    /// so pseudo-phrases kept most of the collocation
    /// bonus and variant strings （开/可/快/空数据）
    /// filled the head. Convex shaping: only evidence
    /// above the weak band pays, 500/unit (weak ~175,
    /// strong 600; swept T 0/0.8/1.0/1.2 x W
    /// 500/600/750/900 -- 0.8/500 is the knee,
    /// sentences top3 28 -> 29, long-jianpin top16
    /// up, guards unchanged; tools/FITTING.md).
    private static let gramThreshold = 0.8
    private static let gramWeight = 500
    private static let gramPenalty = 400
    private static let gramCap = 1000
    private static let gramSentenceCap = 2000
    private static let gramProbeBudget = 500
    private static let beamEdgeCap = 5200
    private static let beamZeroInitialPenalty = -1000
    /// A multi-syllable exact reading (xi an = 西安） must
    /// stay visible next to the single-syllable reading
    /// (xian = 先） without burying it: 600 since the
    /// wordfreq rescore spread word scores out (1200 put
    /// 西安 over 先）.
    private static let exactMultiBonus = 300
    /// Fuzzy-pinyin （模糊音） penalty per substituted
    /// syllable: an attested fuzzy reading ranks below
    /// the exact reading of the same word but stays
    /// reachable (zidao -> 知道 with zh/z on).
    private static let offFuzzy = -650
    /// Beam lane intercept on jianpin buffers:
    /// beamNormalised is a per-syllable average minus
    /// boundary penalties (~1250 for a 3-letter
    /// composition) while exact initials words carry
    /// raw dictionary scores (~3900+), so a composition
    /// like yhl -> 也好了 could never compete with
    /// 氧化铝 -- and short jianpin buffers never reached
    /// the beam at all (n >= 4 gate). Fitted offline
    /// (tools/FITTING.md): 3000 is the knee -- initials
    /// top1/top3 unchanged on base and merged dicts,
    /// 3100+ starts burying exact initials words under
    /// beam garbage (zssm/sjh). Jianpin buffers beam
    /// from n = 2; full-pinyin buffers keep n >= 4.
    private static let beamJianpinIntercept = 3000
    /// Composition evidence for guessed lanes
    /// (initials/mixed): abbreviation typing signals a
    /// spoken productive phrase （先给/你给）, but the
    /// lane score was written-corpus word score plus a
    /// flat prior, so lexicalised formal words （献给）
    /// systematically buried them (device xgei: 先给
    /// rank 6). Constituent-char average above the word
    /// score is compositionality evidence; a fitted
    /// share of the gap is added back (mixed 80%,
    /// initials 30% -- sweep in tools/FITTING.md).
    private static let charBlendMixed = 80
    private static let charBlendInitials = 30
    /// Beam word-edge soft cap divisor: the hard cap
    /// flattened every edge above 5200 to one score
    /// (kjkj/guandog whole rows tied, order by text).
    /// Above the cap the spread survives compressed.
    private static let beamEdgeSoftDiv = 3
    /// Full-coverage credibility floor for
    /// non-segmentable buffers: best full score below
    /// this is beam garbage, not a reading -- prefix
    /// segment-commit candidates must not be capped
    /// under it and the typo lane must still run
    /// (guandog -> 管道工 via one edit).
    private static let fullCredibleFloor = 1000
    /// Long initials strings (>= 6 letters, low syllable
    /// coverage = initials intent): whole-string beam
    /// compositions scored ~0 to -1650 against
    /// 3000-4500 partial-word candidates and never
    /// reached the rerank head -- the fitting sets had
    /// initials cases of length 1-5 only, so this
    /// regime was never fitted (device cshyxchshj
    /// 2026-12-15; long-jianpin eval top5 1/280
    /// before). Length-scaled intercept fitted on
    /// tools/eval_long_jianpin.py (real-corpus
    /// initials strings, strata 6-12, fit/test split):
    /// 1500 + 130/letter is the knee -- whole-string
    /// compositions reach the top 5 in 140/140 fit
    /// cases while partial segment-commit candidates
    /// stay in the head in 85/140 (2600+220 buried
    /// them, 1200+100 left compositions out).
    private static let longInterceptBase = 1500
    private static let longInterceptPerLetter = 130
    /// Tail completions guess a longer final syllable
    /// than typed (pin -> ping). When an exact word
    /// already covers the buffer as typed, that guess
    /// is weaker evidence and pays extra (jianpin:
    /// 建平 tail over exact 简拼； niha has no exact
    /// word, 你好 tail completion unaffected). A
    /// global tail penalty increase broke niha.
    private static let tailExactExtra = 600
    /// Beam admission window: compositions further
    /// than this below the best candidate are garbage
    /// tail, not choices. Admitting them filled the
    /// expand grid (and its button pool, device
    /// candBtn 312) with negative-score rows.
    /// Exact/fuzzy/learned lanes are exempt (the yi
    /// full set of single chars stays whole); at
    /// least admissionKeep candidates always stay.
    private static let admissionWindow = 2600
    private static let admissionKeep = 24
    /// Final-list diversity (MMR over the head 48):
    /// a candidate sharing its first/last two
    /// characters with already-placed candidates pays
    /// per shared neighbour beyond the first, capped.
    /// Breaks variant strings （开/可/快/空数据，
    /// 常见品/拼/贫， X还有） without touching model
    /// scores. Fitted 45/free-1: audit top-8 max
    /// same-family count 5-7 -> 3-4, device guards
    /// （候选词/存在感 ranks) unchanged; 60+ buried
    /// 候选词. Head-bounded so the greedy pass stays
    /// off the per-key cost curve.
    private static let diversityPenalty = 45
    private static let diversityCap = 480
    private static let diversityFree = 1
    private static let diversityHead = 48

    // MARK: - State

    private let lock = NSLock()
    private var db: OpaquePointer?
    private var dbPath: String?
    private var dbStamp: String?
    /// File stat happens on appear (reload) and first use
    /// only, never per query / per key.
    private var dbChecked = false
    private var generationValue = 0

    private struct Row {
        let code: String
        let pinyin: String
        let word: String
        let score: Int
        /// Frequency-lane score: addon overlay rows carry
        /// source-priority scores (8100-9200) that also
        /// overwrite daily words (我们 8451); Engine's
        /// overlay shadow map restores the displaced
        /// base score or the neutral floor, exactly the
        /// shuangpin frequency lane. Without this the
        /// merged dictionary buries daily words in
        /// initials lanes (offline top1 18 -> 5).
        var freq: Int {
            Engine.shared.quanpinFrequencyScore(
                code, word, score)
        }
    }
    private struct SpanWord {
        let word: String
        let score: Int
        let syllables: Int
    }

    // Unified memory budget (MEMORY-MANAGEMENT.md):
    // quanpin caches share the shuangpin HalfEvictingCache
    // mechanism with byte quotas -- bare dictionaries with
    // key-count-only caps and removeAll() cliff eviction
    // pinned 3-7MB and churned arena pages (long-session
    // mem 22.8 -> 53.7MB, frag 75). Quotas: query 1.0MB,
    // edge 0.25MB, candidate 0.5MB, pairMemo 0.25MB.
    private var queryCache = HalfEvictingCache<[Row]>(
        limit: 512, byteLimit: 1_000_000,
        costOf: { rows in rows.reduce(48) {
            $0 + 56 + $1.word.utf8.count
                + $1.pinyin.utf8.count + $1.code.utf8.count } })
    private var edgeCache = HalfEvictingCache<[SpanWord]>(
        limit: 512, byteLimit: 250_000,
        costOf: { words in words.reduce(48) {
            $0 + 32 + $1.word.utf8.count } })
    private var candidateCache = HalfEvictingCache<[Candidate]>(
        limit: 128, byteLimit: 500_000,
        costOf: { cands in cands.reduce(48) {
            $0 + 48 + $1.text.utf8.count } })
    /// (last word, word) -> gram pair bonus, across
    /// keystrokes; the fragment cache inside GramModel
    /// is the second level. Capped, cleared whole.
    private var pairMemo = HalfEvictingCache<Int>(
        limit: 8192, byteLimit: 250_000,
        costOf: { _ in 16 })
    /// New fragment probes spent this candidates() call.
    private var gramProbesUsed = 0
    /// Fuzzy options for the candidates() call in
    /// flight (lock held throughout); empty = all off,
    /// zero extra queries.
    private var currentFuzzy: Set<String> = []

    /// Learned picks, isolated from shuangpin learning:
    /// qp_learning.json in the shared learning directory,
    /// keyed by typed code (and, for mutual jianpin/full
    /// learning, by the word's initials and concatenated
    /// pinyin). Never read or written by Engine.
    private var learning: [String: [String: Int]] = [:]
    private var learningLoaded = false
    private var learningDirty = false
    private var learningSaveWork: DispatchWorkItem?
    private let learningQueue = DispatchQueue(
        label: "quanpin.learning", qos: .utility)

    private init() {}

    var generation: Int {
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }

    var hasDictionary: Bool {
        lock.lock()
        defer { lock.unlock() }
        if !dbChecked { openDictionaryIfNeededLocked() }
        return db != nil
    }

    /// Pick up a unified dictionary installed into the shared
    /// container since last appear. Cheap stat when
    /// nothing changed; never on the per-key path.
    @discardableResult
    func reloadIfDictionaryChanged() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let before = generationValue
        dbChecked = false
        openDictionaryIfNeededLocked()
        return generationValue != before
    }

    func clearCaches() {
        lock.lock()
        defer { lock.unlock() }
        queryCache.removeAll()
        edgeCache.removeAll()
        candidateCache.removeAll()
        pairMemo.removeAll()
    }

    func trimCaches() {
        lock.lock()
        defer { lock.unlock() }
        // True half-trim of what is resident (the old
        // thresholds sat at/above the insert caps, so
        // hide trimmed nothing and pairMemo was not
        // trimmed at all).
        queryCache.trimHalf()
        edgeCache.trimHalf()
        candidateCache.trimHalf()
        pairMemo.trimHalf()
    }

    /// Quanpin cache occupancy for PerfLog, same format
    /// as Engine.cacheStats so the unified budget is
    /// visible in one log line.
    func cacheStats() -> String {
        lock.lock()
        defer { lock.unlock() }
        func kb(_ cost: Int) -> Int { cost / 1024 }
        return " qpQuery \(queryCache.count)/\(kb(queryCache.totalCost))KB"
            + " qpEdge \(edgeCache.count)/\(kb(edgeCache.totalCost))KB"
            + " qpCand \(candidateCache.count)/\(kb(candidateCache.totalCost))KB"
            + " qpPair \(pairMemo.count)/\(kb(pairMemo.totalCost))KB"
    }

    // MARK: - Dictionary file

    /// The same active base-dictionary file the shuangpin
    /// Engine opens (dicts/<active_dict_id>.db); before
    /// any install records an active id, the catalog base
    /// id is the only candidate.
    private func dictionaryURL() -> URL {
        let id = Settings.defaults
            .string(forKey: "active_dict_id")
            ?? "natural-standard"
        return SharedContainer.dictsDirectory()
            .appendingPathComponent("\(id).db")
    }

    private func openDictionaryIfNeededLocked() {
        dbChecked = true
        let url = dictionaryURL()
        let attrs = try? FileManager.default
            .attributesOfItem(atPath: url.path)
        let stamp: String?
        if let attrs,
           let size = attrs[.size] as? NSNumber,
           let modified = attrs[.modificationDate] as? Date {
            stamp = "\(url.lastPathComponent)-\(size.intValue)"
                + "-\(modified.timeIntervalSince1970)"
        } else {
            stamp = nil
        }
        if stamp == dbStamp, (db != nil) == (stamp != nil) {
            return
        }
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        dbPath = nil
        dbStamp = stamp
        queryCache.removeAll()
        edgeCache.removeAll()
        candidateCache.removeAll()
        generationValue &+= 1
        guard stamp != nil else { return }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle,
                              SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            dbStamp = nil
            return
        }
        // Small page cache: the extension memory budget is
        // shared with the shuangpin engine and model; the
        // OS page cache does the heavy lifting.
        sqlite3_exec(handle, "PRAGMA cache_size = -512",
                     nil, nil, nil)
        db = handle
        dbPath = url.path
    }

    // MARK: - Queries (indexed, LIMITed, cached)

    private func query(_ sql: String, _ binds: [String],
                       cacheKey: String) -> [Row] {
        if let cached = queryCache[cacheKey] { return cached }
        if !dbChecked { openDictionaryIfNeededLocked() }
        guard let db else { return [] }
        // Cap is rows, not keys, in effect: an initials
        // entry holds ~140 rows, so 2048 keys could pin
        // ~280k rows resident over a long session
        // (1.1.38 mem 21.6 -> 40.3MB). 512 keys still
        // covers a typing session's working set.
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
                == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(
            -1, to: sqlite3_destructor_type.self)
        for (index, value) in binds.enumerated() {
            sqlite3_bind_text(stmt, Int32(index + 1), value,
                              -1, transient)
        }
        var rows: [Row] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cCode = sqlite3_column_text(stmt, 0),
                  let cPinyin = sqlite3_column_text(stmt, 1),
                  let cWord = sqlite3_column_text(stmt, 2)
            else { continue }
            rows.append(Row(
                code: String(cString: cCode),
                pinyin: String(cString: cPinyin),
                word: String(cString: cWord),
                score: Int(sqlite3_column_int(stmt, 3))))
        }
        queryCache[cacheKey] = rows
        return rows
    }

    private func byPinyin(_ pinyin: String, limit: Int) -> [Row] {
        query("SELECT code, pinyin, word, score FROM entries "
              + "WHERE pinyin = ? ORDER BY score DESC LIMIT \(limit)",
              [pinyin], cacheKey: "p\u{1}\(pinyin)\u{1}\(limit)")
    }

    private func byInitials(_ initials: String, limit: Int) -> [Row] {
        // Two pages: daily band first, addon band capped
        // at 20 -- one ORDER BY score page is filled by
        // addon rows and daily words never get fetched.
        query("SELECT code, pinyin, word, score FROM entries "
              + "WHERE initials = ? AND score <= 7000 "
              + "ORDER BY score DESC LIMIT \(limit)",
              [initials],
              cacheKey: "i\u{1}\(initials)\u{1}\(limit)")
        + query("SELECT code, pinyin, word, score FROM entries "
                + "WHERE initials = ? AND score > 7000 "
                + "ORDER BY score DESC LIMIT 20",
                [initials],
                cacheKey: "ia\u{1}\(initials)")
    }

    private func byPinyinPrefix(_ prefix: String, limit: Int) -> [Row] {
        query("SELECT code, pinyin, word, score FROM entries "
              + "WHERE pinyin >= ? AND pinyin < ? "
              + "AND score <= 7000 "
              + "ORDER BY score DESC LIMIT \(limit)",
              [prefix, prefix + "\u{FFFD}"],
              cacheKey: "x\u{1}\(prefix)\u{1}\(limit)")
        + query("SELECT code, pinyin, word, score FROM entries "
                + "WHERE pinyin >= ? AND pinyin < ? "
                + "AND score > 7000 "
                + "ORDER BY score DESC LIMIT 20",
                [prefix, prefix + "\u{FFFD}"],
                cacheKey: "xa\u{1}\(prefix)")
    }

    private func byWord(_ word: String) -> [Row] {
        query("SELECT code, pinyin, word, score FROM entries "
              + "WHERE word = ? ORDER BY score DESC LIMIT 4",
              [word], cacheKey: "w\u{1}\(word)")
    }

    /// Best single-char score, for composition evidence.
    /// Indexed word lookup through the query cache;
    /// bounded by the same byte quota.
    private func charScore(_ ch: Character) -> Int? {
        byWord(String(ch)).map(\.freq).max()
    }

    private func compositionBonus(word: String,
                                  dailyScore: Int,
                                  percent: Int) -> Int {
        guard word.count >= 2 else { return 0 }
        var total = 0
        for ch in word {
            guard let score = charScore(ch) else { return 0 }
            total += score
        }
        let avg = total / word.count
        guard avg > dailyScore else { return 0 }
        return percent * (avg - dailyScore) / 100
    }

    /// Boolean segmentation DP with no syllable cap
    /// (segmentations() caps at 8, so a 9-syllable
    /// sentence looks non-segmentable to it).
    private func isSegmentable(_ buf: String) -> Bool {
        let chars = Array(buf)
        var reach = [Bool](repeating: false,
                           count: chars.count + 1)
        reach[0] = true
        for pos in 0..<chars.count where reach[pos] {
            var length = 1
            while length <= min(6, chars.count - pos) {
                if Self.syllables.contains(
                    String(chars[pos..<(pos + length)])) {
                    reach[pos + length] = true
                }
                length += 1
            }
        }
        return reach[chars.count]
    }

    // MARK: - Segmentation

    /// Max letters coverable by legal syllables (DP,
    /// gaps allowed). Buffer-class feature: a
    /// full-pinyin buffer with one typo stays
    /// near-fully covered (guandog 5/7, hiuxuanci
    /// 6/9); a pure initials string covers almost
    /// nothing (cshyxchshj 0/10). Separates typo
    /// intent from long-jianpin intent for the typo
    /// lane gate and the long intercept.
    private func syllableCoverage(_ buf: String) -> Int {
        let chars = Array(buf)
        let n = chars.count
        var best = [Int](repeating: 0, count: n + 1)
        for pos in 0..<n {
            best[pos + 1] = max(best[pos + 1], best[pos])
            let maxLen = min(6, n - pos)
            for length in 1...maxLen
            where Self.syllables.contains(
                String(chars[pos..<(pos + length)])) {
                best[pos + length] = max(
                    best[pos + length], best[pos] + length)
            }
        }
        return best[n]
    }

    /// All ways to split `buf` into legal syllables,
    /// fewest syllables first (xian -> [xian], [xi, an]).
    private func segmentations(_ buf: String,
                               maxSyllables: Int = 8,
                               cap: Int = 32) -> [[String]] {
        let chars = Array(buf)
        var out: [[String]] = []
        func walk(_ pos: Int, _ acc: [String]) {
            if out.count >= cap * 4 || acc.count > maxSyllables {
                return
            }
            if pos == chars.count {
                if !acc.isEmpty { out.append(acc) }
                return
            }
            var length = min(6, chars.count - pos)
            while length >= 1 {
                let syllable = String(chars[pos..<(pos + length)])
                if Self.syllables.contains(syllable) {
                    walk(pos + length, acc + [syllable])
                }
                length -= 1
            }
        }
        walk(0, [])
        out.sort {
            if $0.count != $1.count { return $0.count < $1.count }
            for (a, b) in zip($0, $1) where a.count != b.count {
                return a.count > b.count
            }
            return false
        }
        return Array(out.prefix(cap))
    }

    private struct Token {
        let text: String
        let isFullSyllable: Bool
    }

    /// Splits into tokens, each a full syllable or a bare
    /// initial (1 letter, or zh/ch/sh). Most
    /// full-syllable-heavy first.
    private func tokenizations(_ buf: String,
                               maxTokens: Int = 6,
                               cap: Int = 96) -> [[Token]] {
        let chars = Array(buf)
        var out: [[Token]] = []
        func walk(_ pos: Int, _ acc: [Token]) {
            if out.count >= cap * 4 || acc.count > maxTokens {
                return
            }
            if pos == chars.count {
                if !acc.isEmpty { out.append(acc) }
                return
            }
            var length = min(6, chars.count - pos)
            while length >= 1 {
                let token = String(chars[pos..<(pos + length)])
                if Self.syllables.contains(token) {
                    walk(pos + length,
                         acc + [Token(text: token,
                                      isFullSyllable: true)])
                }
                length -= 1
            }
            if pos + 2 <= chars.count {
                let pair = String(chars[pos..<(pos + 2)])
                if pair == "zh" || pair == "ch" || pair == "sh" {
                    walk(pos + 2,
                         acc + [Token(text: pair,
                                      isFullSyllable: false)])
                }
            }
            if Self.initialLetters.contains(chars[pos]) {
                walk(pos + 1,
                     acc + [Token(text: String(chars[pos]),
                                  isFullSyllable: false)])
            }
        }
        walk(0, [])
        out.sort {
            let aFull = $0.filter(\.isFullSyllable).count
            let bFull = $1.filter(\.isFullSyllable).count
            if aFull != bFull { return aFull > bFull }
            return $0.count < $1.count
        }
        return Array(out.prefix(cap))
    }

    /// Composing preview segmentation: syllables separated
    /// by spaces (ni hao), falling back to the raw buffer
    /// when it does not split (jianpin stays as typed).
    func preview(for buffer: String) -> String {
        let buf = buffer.lowercased()
            .replacingOccurrences(of: "'", with: "")
        if let seg = segmentations(buf, cap: 1).first {
            return seg.joined(separator: " ")
        }
        return buffer
    }

    /// Expand-panel sidebar entries: one per syllable of
    /// the best segmentation, with cumulative consumed
    /// letter counts. Empty when the buffer does not split
    /// (jianpin: only 全部 makes sense).
    func segmentBoundaries(
        for buffer: String
    ) -> [(title: String, consumed: Int)] {
        let buf = buffer.lowercased()
            .replacingOccurrences(of: "'", with: "")
        guard let seg = segmentations(buf, cap: 1).first,
              seg.count > 1 else { return [] }
        var out: [(title: String, consumed: Int)] = []
        var consumed = 0
        for syllable in seg {
            consumed += syllable.count
            out.append((syllable, consumed))
        }
        return out
    }

    // MARK: - Fuzzy pinyin （模糊音）

    /// Equivalent syllables under the enabled fuzzy
    /// options, one substitution step, legal syllables
    /// only. Jianpin initials folding (zh/ch/sh -> z/c/s)
    /// is separate and always on; these govern whole-word,
    /// mixed and tail lanes.
    private func fuzzyVariants(_ syllable: String) -> [String] {
        guard !currentFuzzy.isEmpty else { return [] }
        var out: [String] = []
        func add(_ candidate: String) {
            if candidate != syllable,
               Self.syllables.contains(candidate),
               !out.contains(candidate) {
                out.append(candidate)
            }
        }
        func initialSwap(_ id: String, _ a: String, _ b: String) {
            guard currentFuzzy.contains(id) else { return }
            if syllable.hasPrefix(a) {
                add(b + syllable.dropFirst(a.count))
            } else if syllable.hasPrefix(b) {
                add(a + syllable.dropFirst(b.count))
            }
        }
        func finalSwap(_ id: String, _ a: String, _ b: String) {
            guard currentFuzzy.contains(id) else { return }
            if syllable.hasSuffix(b) {
                add(String(syllable.dropLast(b.count)) + a)
            } else if syllable.hasSuffix(a) {
                add(String(syllable.dropLast(a.count)) + b)
            }
        }
        initialSwap("zh_z", "zh", "z")
        initialSwap("ch_c", "ch", "c")
        initialSwap("sh_s", "sh", "s")
        initialSwap("l_n", "l", "n")
        initialSwap("f_h", "f", "h")
        initialSwap("r_l", "r", "l")
        finalSwap("an_ang", "an", "ang")
        finalSwap("en_eng", "en", "eng")
        finalSwap("in_ing", "in", "ing")
        return out
    }

    /// Segmentations with fuzzy substitutions, original
    /// first, each with its substitution count. Bounded:
    /// at most `cap` variants per segmentation (13PM
    /// query budget); empty fuzzy set returns the
    /// original only, zero extra work.
    private func fuzzySegmentations(
        _ seg: [String], cap: Int
    ) -> [(seg: [String], subs: Int)] {
        var out: [(seg: [String], subs: Int)] = [(seg, 0)]
        guard !currentFuzzy.isEmpty else { return out }
        var frontier = out
        for index in seg.indices {
            var next = frontier
            for (current, subs) in frontier {
                for variant in fuzzyVariants(seg[index]) {
                    var copy = current
                    copy[index] = variant
                    next.append((copy, subs + 1))
                    if next.count >= cap { break }
                }
                if next.count >= cap { break }
            }
            frontier = Array(next.prefix(cap))
            if frontier.count >= cap { break }
        }
        // Dedupe identical segmentations (two rules can
        // reach the same syllable, e.g. l/n + r/l).
        var seen = Set<String>()
        return frontier.filter {
            seen.insert($0.seg.joined(separator: " ")).inserted
        }
    }

    // MARK: - Word matching for one typed span

    /// Words whose syllables match a mixed token list:
    /// full tokens equal the syllable, initial tokens match
    /// its first letter(s). Fetched by the initials key,
    /// filtered per syllable -- no transcoding anywhere.
    private func mixedWords(_ tokens: [Token],
                            limit: Int) -> [SpanWord] {
        let initials = String(tokens.map { $0.text.first! })
        // Fuzzy initials (l/n, f/h, r/l) fetch their
        // variant initials keys too, bounded at 8 keys;
        // zh/ch/sh already share the z/c/s initials key.
        var initialsKeys = [initials]
        if !currentFuzzy.isEmpty {
            let swaps: [(String, Character, Character)] = [
                ("l_n", "l", "n"), ("f_h", "f", "h"),
                ("r_l", "r", "l"),
            ]
            for (id, a, b) in swaps
            where currentFuzzy.contains(id) {
                for key in initialsKeys {
                    for (index, letter) in key.enumerated()
                    where letter == a || letter == b {
                        var chars = Array(key)
                        chars[index] = letter == a ? b : a
                        let variant = String(chars)
                        if !initialsKeys.contains(variant) {
                            initialsKeys.append(variant)
                        }
                    }
                }
                initialsKeys = Array(initialsKeys.prefix(8))
            }
        }
        let fetchLimit = initialsKeys.count > 1 ? 150 : 300
        var rows: [Row] = []
        var seenRows = Set<String>()
        for key in initialsKeys {
            for row in byInitials(key, limit: fetchLimit)
            where seenRows.insert(
                row.word + "\u{1}" + row.pinyin).inserted {
                rows.append(row)
            }
        }
        var out: [SpanWord] = []
        for row in rows {
            let syllables = row.pinyin.split(separator: " ")
                .map(String.init)
            guard syllables.count == tokens.count else { continue }
            var subs = 0
            var ok = true
            for (token, syllable) in zip(tokens, syllables) {
                if token.isFullSyllable {
                    if syllable == token.text {
                        continue
                    } else if fuzzyVariants(token.text)
                        .contains(syllable) {
                        subs += 1
                    } else { ok = false; break }
                } else if !syllable.hasPrefix(token.text) {
                    ok = false; break
                }
            }
            if ok {
                out.append(SpanWord(
                    word: row.word,
                    score: row.freq + Self.offFuzzy * subs,
                    syllables: syllables.count))
                if out.count >= limit { break }
            }
        }
        return out
    }

    /// Dictionary words matching exactly this typed span.
    /// Lanes: exact syllables, jianpin initials, mixed
    /// tokens, single bare initial (beam only, heavily
    /// penalised).
    private func spanWords(_ span: String, forBeam: Bool,
                           allowInitials: Bool) -> [SpanWord] {
        let cacheKey = span + (allowInitials ? "\u{1}I" : "\u{1}F")
            + "\u{1}" + currentFuzzy.sorted().joined(separator: ",")
        if forBeam, let cached = edgeCache[cacheKey] {
            return cached
        }
        var best: [String: SpanWord] = [:]
        func offer(_ word: String, _ score: Int, _ syllables: Int) {
            if let existing = best[word], existing.score >= score {
                return
            }
            best[word] = SpanWord(word: word, score: score,
                                  syllables: syllables)
        }
        let limit = forBeam ? 12 : 60
        var fuzzyQueries = 0
        for seg in segmentations(
            span, maxSyllables: forBeam ? 3 : 8,
            cap: forBeam ? 8 : 32) {
            // Fuzzy variants share the exact lane with a
            // per-substitution penalty; total variant
            // queries per span are budgeted (13PM).
            for (variant, subs) in fuzzySegmentations(
                seg, cap: forBeam ? 4 : 8) {
                if subs > 0 {
                    fuzzyQueries += 1
                    if fuzzyQueries > 64 { break }
                }
                for row in byPinyin(
                    variant.joined(separator: " "),
                    limit: limit) {
                    let bonus = (seg.count >= 2 && !forBeam)
                        ? Self.exactMultiBonus : 0
                    offer(row.word,
                          row.freq + bonus
                              + Self.offFuzzy * subs,
                          seg.count)
                }
            }
        }
        if allowInitials,
           span.count >= 2, span.count <= (forBeam ? 4 : 10) {
            for row in byInitials(span, limit: 120)
            where row.pinyin.split(separator: " ").count
                    == span.count {
                offer(row.word, row.freq
                      + compositionBonus(
                          word: row.word,
                          dailyScore: row.freq,
                          percent: Self.charBlendInitials)
                      + Self.offInitials,
                      span.count)
            }
        }
        if allowInitials, span.count <= (forBeam ? 16 : 20) {
            var seen = Set<String>()
            for tokens in tokenizations(
                span, maxTokens: forBeam ? 4 : 6) {
                guard tokens.count >= 2 else { continue }
                let full = tokens.filter(\.isFullSyllable).count
                // Pure lanes handled above.
                guard full > 0, full < tokens.count else { continue }
                let key = tokens.map(\.text)
                    .joined(separator: "\u{1}")
                guard seen.insert(key).inserted else { continue }
                for word in mixedWords(tokens, limit: limit) {
                    offer(word.word, word.score
                          + compositionBonus(
                              word: word.word,
                              dailyScore: word.score,
                              percent: Self.charBlendMixed)
                          + Self.offMixed,
                          word.syllables)
                }
            }
        }
        if forBeam, allowInitials, span.count == 1,
           let letter = span.first,
           Self.initialLetters.contains(letter) {
            // Top chars by frequency across BOTH pages:
            // fetch order is daily page then addon page,
            // and the commonest chars （的 7886, 是 7497,
            // 我 7470, 一 7547) sit in the >7000 page --
            // taking the first 6 fetched excluded them
            // from every jianpin beam composition
            // (wmd could not compose 我们的 at all).
            var chars: [String: Int] = [:]
            for row in byInitials(span, limit: 200)
            where row.word.count == 1 {
                if row.freq > (chars[row.word] ?? -1) {
                    chars[row.word] = row.freq
                }
            }
            for (word, freq) in chars.sorted(
                by: { $0.value > $1.value }).prefix(6) {
                offer(word, freq + Self.offSingleInitial, 1)
            }
        }
        var result = best.values.sorted { $0.score > $1.score }
        result = Array(result.prefix(forBeam ? 24 : 120))
        if forBeam {
            edgeCache[cacheKey] = result
        }
        return result
    }

    /// Gram collocation bonus for appending `word` after
    /// `last`: whole joined pair (3/4 chars) plus
    /// half-weight last-char suffix pair for boundary
    /// straddles, max not stacked -- same shape as the
    /// shuangpin beam. Nil fragment (gram not installed)
    /// means no evidence either way: bonus 0, behaviour
    /// unchanged. Probe budget: pairMemo hits and
    /// GramModel fragment-cache hits are free; only
    /// pairs that would probe the mmap count, capped
    /// per candidates() call (13PM).
    private func pairBonus(last: String, word: String) -> Int {
        guard !last.isEmpty, !word.isEmpty else { return 0 }
        let key = last + "\u{1}" + word
        if let memo = pairMemo[key] { return memo }
        guard gramProbesUsed < Self.gramProbeBudget else {
            return 0
        }
        gramProbesUsed += 1
        func shaped(_ gram: Double) -> Int {
            if gram <= 0 { return -Self.gramPenalty }
            return min(
                Int(max(0, gram - Self.gramThreshold)
                    * Double(Self.gramWeight)),
                Self.gramCap)
        }
        var best: Int?
        let joined = last + word
        if joined.count == 3 || joined.count == 4,
           let gram = GramModel.shared.fragmentScore(joined) {
            best = shaped(gram)
        }
        if last.count >= 2 {
            let suffix = String(last.suffix(1)) + word
            if suffix.count == 3 || suffix.count == 4,
               let gram = GramModel.shared
                   .fragmentScore(suffix), gram > 0 {
                let bonus = shaped(gram) / 2
                best = max(best ?? bonus, bonus)
            }
        }
        // best nil = gram unavailable (not installed /
        // not loaded): do not memoize the 0, or pairs
        // probed before install stay 0 after it lands.
        guard let best else { return 0 }
        pairMemo[key] = best
        return best
    }

    // MARK: - Beam sentence composition

    private struct BeamState {
        let total: Int
        let text: String
        let words: Int
        let syllables: Int
        let last: String
        let bonusTaken: Int
    }

    private func beamNormalised(_ state: BeamState) -> Int {
        // Syllable-count prior: for the same typed string,
        // jin-tian beats jin-ti-an; without it
        // high-frequency single chars win every split.
        // Gram evidence counted again at 1/4 outside the
        // per-syllable average: inside the average an
        // attested collocation was worth ~167 in a
        // 3-syllable composition, noise next to saturated
        // edge scores (czg compositions clustered at
        // ~4200 regardless of collocation). Fitted with
        // gramPenalty 400 (unattested) offline: sentences
        // top1/top3 25/27 -> 26/28, initials unchanged
        // top1 (tools/FITTING.md).
        (state.total - Self.beamWordPenalty * (state.words - 1))
            / max(1, state.syllables) - 350 * state.syllables
            + state.bonusTaken / 4
    }

    /// DP over buffer positions; edges are spanWords.
    /// Returns full-coverage and prefix candidates as
    /// (text, score, consumed). Score is per-syllable
    /// average minus boundary/syllable penalties, so it
    /// ranks on the same scale as whole-word scores.
    private func beam(
        _ buf: String, previous: String = ""
    ) -> (full: [(String, Int, Int)],
          prefix: [(String, Int, Int)]) {
        let chars = Array(buf)
        let n = chars.count
        // A buffer that splits cleanly into syllables is
        // full pinyin: bare-initial edges inside it only
        // manufacture garbage splits (wo -> w + o). Jianpin
        // edges are for buffers that do not split (nssmn,
        // nizs), where they are the only way through.
        let allowInitials = segmentations(buf).isEmpty
        var states: [Int: [BeamState]] = [
            0: [BeamState(total: 0, text: "", words: 0,
                          syllables: 0, last: previous,
                          bonusTaken: 0)]
        ]
        for pos in 0..<n {
            guard let current = states[pos] else { continue }
            let maxEnd = min(n, pos + 14)
            guard maxEnd > pos else { continue }
            for end in (pos + 1)...maxEnd {
                let span = String(chars[pos..<end])
                let edges = spanWords(span, forBeam: true,
                                      allowInitials: allowInitials)
                if edges.isEmpty { continue }
                var bucket = states[end] ?? []
                for state in current {
                    for edge in edges.prefix(12) {
                        let eff: Int
                        if edge.syllables >= 2 {
                            let capped = edge.score
                                <= Self.beamEdgeCap
                                ? edge.score
                                : Self.beamEdgeCap
                                    + (edge.score
                                        - Self.beamEdgeCap)
                                        / Self.beamEdgeSoftDiv
                            eff = capped
                                + 1800 * (edge.syllables - 1)
                        } else {
                            // Compress, don't cap: common
                            // chars must still outrank rare
                            // ones or tie-variants flood beam.
                            var value = 4000
                                + (min(edge.score, 7500) - 4000) / 4
                            if pos > 0,
                               let first = span.first,
                               first == "a" || first == "e"
                                   || first == "o",
                               Self.syllables.contains(span) {
                                // Zero-initial syllable
                                // mid-buffer is almost always
                                // a mis-split.
                                value += Self.beamZeroInitialPenalty
                            }
                            eff = value
                        }
                        // Gram pair bonus with sentence-wide
                        // cap (overlapping pairs must not
                        // double-count), as shuangpin.
                        let bonus = min(
                            pairBonus(last: state.last,
                                      word: edge.word),
                            max(0, Self.gramSentenceCap
                                - state.bonusTaken))
                        bucket.append(BeamState(
                            total: state.total + eff + bonus,
                            text: state.text + edge.word,
                            words: state.words + 1,
                            syllables: state.syllables
                                + edge.syllables,
                            last: edge.word,
                            bonusTaken: state.bonusTaken + bonus))
                    }
                }
                // Prune by final normalised score, not raw
                // total (raw total always favours more
                // single-char edges). Diversity caps per
                // (words, syllables) and per 2-char prefix
                // keep near-identical variants from flooding
                // out the word-edge path.
                bucket.sort {
                    beamNormalised($0) > beamNormalised($1)
                }
                var seen = Set<String>()
                var kept: [BeamState] = []
                var perGroup: [String: Int] = [:]
                var perPrefix: [String: Int] = [:]
                let groupCap = end == n ? 48 : 12
                let keepCap = end == n ? 96 : 48
                for state in bucket {
                    if seen.contains(state.text) { continue }
                    let group = "\(state.words)-\(state.syllables)"
                    if (perGroup[group] ?? 0) >= groupCap {
                        continue
                    }
                    let prefix = String(state.text.prefix(2))
                    // Final bucket keeps 6 same-prefix
                    // variants (intermediate 3): at 3 the
                    // 4th variant （候选词 behind
                    // 候选此/次/刺） never reached the
                    // candidate list or rerank head.
                    if (perPrefix[prefix] ?? 0)
                        >= (end == n ? 6 : 3) { continue }
                    perGroup[group, default: 0] += 1
                    perPrefix[prefix, default: 0] += 1
                    seen.insert(state.text)
                    kept.append(state)
                    if kept.count >= keepCap { break }
                }
                states[end] = kept
            }
        }
        var full: [(String, Int, Int)] = []
        for state in states[n] ?? [] where state.words >= 2 {
            // 1-word paths are the exact lane.
            full.append((state.text, beamNormalised(state), n))
        }
        var prefix: [(String, Int, Int)] = []
        if n > 2 {
            for pos in 2..<n {
                for state in (states[pos] ?? []).prefix(3)
                where !state.text.isEmpty {
                    prefix.append((state.text,
                                   beamNormalised(state)
                                       + Self.offPrefix,
                                   pos))
                }
            }
        }
        return (full, prefix)
    }

    // MARK: - Tail completion (niha -> ni hao)

    /// Fuzzy variants of an unfinished tail: initial
    /// swaps on the first letter and n/ng final swaps,
    /// so xin reaches xing （星） with in/ing on.
    private func fuzzyTailVariants(_ tail: String) -> [String] {
        guard !currentFuzzy.isEmpty, !tail.isEmpty else {
            return []
        }
        var out: [String] = []
        func add(_ candidate: String) {
            if candidate != tail, !candidate.isEmpty,
               !out.contains(candidate) {
                out.append(candidate)
            }
        }
        let initialSwaps: [(String, String, String)] = [
            ("zh_z", "zh", "z"), ("ch_c", "ch", "c"),
            ("sh_s", "sh", "s"), ("l_n", "l", "n"),
            ("f_h", "f", "h"), ("r_l", "r", "l"),
        ]
        for (id, a, b) in initialSwaps
        where currentFuzzy.contains(id) {
            if tail.hasPrefix(a) {
                add(b + tail.dropFirst(a.count))
            } else if tail.hasPrefix(b) {
                add(a + tail.dropFirst(b.count))
            }
        }
        let finalSwaps: [(String, String, String)] = [
            ("an_ang", "an", "ang"), ("en_eng", "en", "eng"),
            ("in_ing", "in", "ing"),
        ]
        for (id, a, b) in finalSwaps
        where currentFuzzy.contains(id) {
            if tail.hasSuffix(b) {
                add(String(tail.dropLast(b.count)) + a)
            } else if tail.hasSuffix(a) {
                add(String(tail.dropLast(a.count)) + b)
            }
        }
        return out
    }

    private func tailWords(_ buf: String) -> [(String, Int)] {
        var out: [(String, Int)] = []
        let chars = Array(buf)
        let maxTail = min(5, chars.count)
        guard maxTail >= 1 else { return out }
        var fuzzyQueries = 0
        for tailLength in 1...maxTail {
            let head = String(chars.dropLast(tailLength))
            let tail = String(chars.suffix(tailLength))
            guard Self.syllablePrefixes.contains(tail)
                    || Self.syllables.contains(tail)
            else { continue }
            let headSegs = head.isEmpty
                ? [[]] : segmentations(head)
            for seg in headSegs.prefix(8) {
                // Original prefix plus fuzzy head/tail
                // variants, budgeted per call (13PM).
                var prefixes: [(String, Int)] = [
                    ((seg + [tail]).joined(separator: " "), 0)
                ]
                if !currentFuzzy.isEmpty {
                    for (variant, subs) in fuzzySegmentations(
                        seg, cap: 4) where subs > 0 {
                        prefixes.append(
                            ((variant + [tail])
                                .joined(separator: " "), subs))
                    }
                    for tailVariant in fuzzyTailVariants(tail) {
                        prefixes.append(
                            ((seg + [tailVariant])
                                .joined(separator: " "), 1))
                    }
                }
                let want = seg.count + 1
                for (prefix, subs) in prefixes {
                    if subs > 0 {
                        fuzzyQueries += 1
                        if fuzzyQueries > 32 { break }
                    }
                    for row in byPinyinPrefix(prefix, limit: 200)
                    where row.pinyin.split(separator: " ").count
                            == want {
                        out.append((row.word,
                                    row.freq + Self.offTail
                                        + Self.offFuzzy * subs))
                    }
                }
            }
        }
        return out
    }

    // MARK: - Candidates

    func candidates(for buffer: String,
                    previousWord: String = "") -> [Candidate] {
        lock.lock()
        defer { lock.unlock() }
        return candidatesLocked(for: buffer, fullSet: false,
                                previousWord: previousWord)
    }

    /// Full candidate set for the expanded panel: same
    /// order, wider tail (single syllable reaches every
    /// character, yi -> 乙 included).
    func fullCandidates(for buffer: String,
                        previousWord: String = "") -> [Candidate] {
        lock.lock()
        defer { lock.unlock() }
        return candidatesLocked(for: buffer, fullSet: true,
                                previousWord: previousWord)
    }

    private func candidatesLocked(for buffer: String,
                                  fullSet: Bool,
                                  previousWord: String = "")
        -> [Candidate] {
        let buf = buffer.lowercased()
            .replacingOccurrences(of: "'", with: "")
        guard !buf.isEmpty,
              buf.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return [] }
        currentFuzzy = Settings.fuzzyPinyin
        let cacheKey = buf + "\u{1}" + previousWord
            + (fullSet ? "\u{2}F" : "")
            + "\u{1}" + currentFuzzy.sorted()
                .joined(separator: ",")
        if let cached = candidateCache[cacheKey] {
            return cached
        }
        loadLearningIfNeededLocked()
        gramProbesUsed = 0
        let n = buf.count
        // text+consumed -> (score, lane). Lane tags feed
        // the shared model rerank: beam compositions are
        // .beamClean, tail completions .fuzzy (a guess at
        // the unfinished syllable, lane-isolated from
        // exact like shuangpin correction guesses),
        // everything else .exact.
        var best: [String: (Int, Candidate.Source)] = [:]
        func offer(_ text: String, _ score: Int, _ consumed: Int,
                   _ source: Candidate.Source = .exact) {
            let key = text + "\u{1}\(consumed)"
            if let existing = best[key], existing.0 >= score {
                return
            }
            best[key] = (score, source)
        }

        if n == 1 {
            // Single letter must produce common characters:
            // exact syllable (a/e/o) plus top chars by
            // initial. Jianpin starts here.
            if Self.syllables.contains(buf) {
                for row in byPinyin(buf,
                                    limit: fullSet ? 400 : 60) {
                    offer(row.word, row.freq, 1)
                }
            }
            for row in byInitials(buf,
                                  limit: fullSet ? 2000 : 300)
            where row.word.count == 1 {
                offer(row.word, row.freq, 1)
            }
        } else {
            for word in spanWords(buf, forBeam: false,
                                  allowInitials: true) {
                offer(word.word,
                      word.score + pairBonus(
                          last: previousWord, word: word.word),
                      n)
            }
            // Buffer-type feature: no syllable segmentation
            // + exact initials hits = jianpin buffer, tail
            // completions get the extra prior (see
            // offTailJianpin).
            let segs = segmentations(buf)
            let coverage = syllableCoverage(buf)
            let jianpin = segs.isEmpty
                && byInitials(buf, limit: 20).contains {
                    $0.pinyin.split(separator: " ").count == n
                }
            let exactExists = segs.contains {
                !byPinyin($0.joined(separator: " "),
                          limit: 1).isEmpty
            }
            for (word, score) in tailWords(buf) {
                offer(word, score
                      + (jianpin ? Self.offTailJianpin : 0)
                      - (exactExists ? Self.tailExactExtra : 0),
                      n, .fuzzy)
            }
            if n <= 36, n >= 4 || (jianpin && n >= 2) {
                let (full, prefix) = beam(buf, previous: previousWord)
                let intercept: Int
                if jianpin {
                    intercept = Self.beamJianpinIntercept
                } else if n >= 6, segs.isEmpty,
                          coverage * 2 <= n {
                    // Long initials string (low syllable
                    // coverage = initials intent, not a
                    // typo'd full-pinyin buffer like
                    // guandog at 5/7 coverage).
                    intercept = Self.longInterceptBase
                        + Self.longInterceptPerLetter * n
                } else {
                    intercept = 0
                }
                for (text, score, consumed) in full {
                    offer(text, score + intercept, consumed,
                          .beamClean)
                }
                for (text, score, consumed) in prefix {
                    offer(text, score, consumed, .beamClean)
                }
            }
            // Longest-prefix word lane: segment commit must
            // always be reachable (nihaoma -> 你好 first,
            // nssmn -> 你说什么）.
            var hits = 0
            var length = n - 1
            while length > max(1, n - 7), hits < 2 {
                let words = spanWords(
                    String(buf.prefix(length)),
                    forBeam: false, allowInitials: true)
                if !words.isEmpty {
                    hits += 1
                    for word in words.prefix(6) {
                        offer(word.word,
                              word.score + Self.offPrefix
                                  - (n - length) * 60,
                              length)
                    }
                }
                length -= 1
            }
        }

        // Typo correction lane: a long buffer with no
        // full-coverage candidate (hiuxuanci for
        // houxuanci, i/o QWERTY neighbours) used to fall
        // through to one fallback char -- candidate-empty
        // class. One-edit variants (adjacent-key
        // substitution / delete / transpose) contribute
        // exact words at a correction penalty, tail
        // completions, or beam compositions when no exact
        // word exists; .fuzzy lane-isolated in rerank.
        // Bounded: dead-end path only, ~5 variants per
        // letter, indexed lookups, beam calls capped at 8.
        let fullNow = best.compactMap { key, value -> Int? in
            key.hasSuffix("\u{1}\(n)") ? value.0 : nil
        }
        // Dead end = no full coverage, or (non-segmentable
        // buffer only) best full coverage is beam garbage
        // below the credibility floor. A segmentable long
        // sentence legitimately scores low normalised and
        // must not trigger correction variants.
        let deadEnd = fullNow.isEmpty
            || (!isSegmentable(buf)
                && (fullNow.max() ?? 0) < Self.fullCredibleFloor)
        // Typo intent is a near-segmentable buffer
        // (coverage at least half the letters). Pure
        // initials strings are jianpin intent: running
        // ~50 one-edit variants x spanWords plus up to
        // 8 beams on every keystroke was both the
        // compute spike cohort and the fuzzy-garbage
        // source （侧后闫相闯-class rows at exact-word
        // scores) on long-jianpin buffers.
        if n >= 5, deadEnd,
           syllableCoverage(buf) * 2 >= n {
            let neighbours: [Character: String] = [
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
            let chars = Array(buf)
            var variants: [String] = []
            var seenVariant = Set<String>()
            func addVariant(_ v: String) {
                if seenVariant.insert(v).inserted {
                    variants.append(v)
                }
            }
            // Adjacent-key substitutions first: commonest
            // typo, beam-call budget must reach them.
            for i in 0..<n {
                for ch in neighbours[chars[i]] ?? "" {
                    var sub = chars
                    sub[i] = ch
                    addVariant(String(sub))
                }
            }
            for i in 0..<n {
                if i + 1 < n {
                    var swapped = chars
                    swapped.swapAt(i, i + 1)
                    addVariant(String(swapped))
                }
                var deleted = chars
                deleted.remove(at: i)
                addVariant(String(deleted))
            }
            var beamCalls = 0
            for variant in variants {
                for (word, score) in tailWords(variant)
                    .prefix(3) {
                    offer(word, score - 1200, n, .fuzzy)
                }
                // Admission by typed evidence: the
                // word's syllables must cover at least
                // half the variant's letters （管道工
                // 3 syl / guandg 6 letters passes;
                // initials-matched garbage like 成熟性
                // 3 / 9 does not).
                let words = spanWords(variant, forBeam: false,
                                      allowInitials: true)
                    .filter { $0.syllables * 2 >= variant.count }
                if !words.isEmpty {
                    for word in words.prefix(3) {
                        offer(word.word, word.score - 1200,
                              n, .fuzzy)
                    }
                } else if beamCalls < 8,
                          syllableCoverage(variant)
                              >= variant.count - 1 {
                    beamCalls += 1
                    let (full, _) = beam(
                        variant, previous: previousWord)
                    for (text, score, _) in full.prefix(6) {
                        offer(text, score - 1200, n, .fuzzy)
                    }
                }
            }
        }

        if best.isEmpty {
            // Candidate list is never empty: fall back to
            // the commonest character for the first letter,
            // consuming one letter, so typing can proceed.
            if let first = buf.first {
                for row in byInitials(String(first), limit: 300)
                where row.word.count == 1 {
                    offer(row.word, row.freq + Self.offPrefix, 1)
                    break
                }
            }
        }
        if best.isEmpty {
            // Dictionary not installed yet (delivery is a
            // later step): raw letters, so the keyboard
            // still functions and nothing crashes.
            offer(buf, 0, n)
        }

        // Learned phrases for the exact typed code merge in
        // even when the dictionary has no such word (a
        // hand-assembled name stays selectable).
        if let learned = learning[buf] {
            for (word, count) in learned
            where best[word + "\u{1}\(n)"] == nil {
                offer(word, 3000 + min(900, count * 300), n)
            }
        }

        // Prefix candidates never outrank the best
        // full-coverage candidate.
        let fullScores = best.compactMap { key, value -> Int? in
            key.hasSuffix("\u{1}\(n)") ? value.0 : nil
        }
        if let bestFull = fullScores.max(),
           isSegmentable(buf)
               || bestFull >= Self.fullCredibleFloor {
            let cap = bestFull - 150
            for (key, value) in best where value.0 > cap {
                let parts = key.split(separator: "\u{1}")
                guard parts.count == 2,
                      let consumed = Int(parts[1]),
                      consumed < n else { continue }
                // Soft cap: hard cap flattened every
                // prefix candidate to one score (anjm
                // 安检/安静/按键 all 3013, order by
                // text sort). Preserve the spread,
                // compressed 4:1 below the cap.
                best[key] = (cap - (n - consumed) * 10
                    - 200 + min(190, (value.0 - cap) / 4),
                    value.1)
            }
        }

        var ranked: [Candidate] = best.map { key, value in
            let (score, source) = value
            let parts = key.split(separator: "\u{1}",
                                  maxSplits: 1)
            let text = String(parts[0])
            let consumed = parts.count > 1
                ? (Int(parts[1]) ?? n) : n
            // Learning boost, capped so a learned word can
            // climb within its lane but cannot bury exact
            // readings it was never picked under.
            let code = String(buf.prefix(consumed))
            let count = learning[code]?[text] ?? 0
            let boost = count == 0 ? 0
                : min(900, 250 + count * 250)
            return Candidate(text: text, consumed: consumed,
                             score: score + boost,
                             source: source)
        }
        // One row per text: the same word via exact
        // (full consumed) and prefix lanes is one
        // candidate; keep its best score (device expand
        // panel showed duplicate rows).
        var byText: [String: Candidate] = [:]
        for candidate in ranked {
            if let existing = byText[candidate.text],
               (existing.score, existing.consumed)
                   >= (candidate.score, candidate.consumed) {
                continue
            }
            byText[candidate.text] = candidate
        }
        ranked = Array(byText.values)
        ranked.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.consumed != $1.consumed {
                return $0.consumed > $1.consumed
            }
            return $0.text < $1.text
        }
        if let bestScore = ranked.first?.score {
            let floor = bestScore - Self.admissionWindow
            ranked = ranked.enumerated().filter { index, cand in
                cand.source != .beamClean
                    || cand.score >= floor
                    || index < Self.admissionKeep
            }.map(\.element)
        }
        if ranked.count > 2 {
            let head = Array(ranked.prefix(Self.diversityHead))
            let tail = Array(ranked.dropFirst(Self.diversityHead))
            var placed: [Candidate] = []
            var rest = head
            var preCount: [String: Int] = [:]
            var sufCount: [String: Int] = [:]
            while !rest.isEmpty {
                var bestIndex = 0
                var bestKey = Int.min
                var bestConsumed = Int.min
                for (index, cand) in rest.enumerated() {
                    var shared = 0
                    if cand.text.count >= 2 {
                        shared = (preCount[String(
                            cand.text.prefix(2))] ?? 0)
                            + (sufCount[String(
                                cand.text.suffix(2))] ?? 0)
                    }
                    let penalty = min(
                        Self.diversityCap,
                        max(0, shared - Self.diversityFree)
                            * Self.diversityPenalty)
                    let key = cand.score - penalty
                    if key > bestKey
                        || (key == bestKey
                            && cand.consumed > bestConsumed) {
                        bestIndex = index
                        bestKey = key
                        bestConsumed = cand.consumed
                    }
                }
                let chosen = rest.remove(at: bestIndex)
                placed.append(chosen)
                if chosen.text.count >= 2 {
                    preCount[String(chosen.text.prefix(2)),
                             default: 0] += 1
                    sufCount[String(chosen.text.suffix(2)),
                             default: 0] += 1
                }
            }
            ranked = placed + tail
        }
        ranked = Array(ranked.prefix(fullSet ? 400 : 80))
        candidateCache[cacheKey] = ranked
        return ranked
    }

    // MARK: - Learning (isolated from shuangpin)

    private func learningURL() -> URL {
        SharedContainer.learningDirectory()
            .appendingPathComponent("qp_learning.json")
    }

    private func loadLearningIfNeededLocked() {
        guard !learningLoaded else { return }
        learningLoaded = true
        guard let data = try? Data(contentsOf: learningURL()),
              let decoded = try? JSONDecoder().decode(
                [String: [String: Int]].self, from: data)
        else { return }
        learning = decoded
    }

    /// Record a pick. Stored under the typed code and,
    /// when the word is in the dictionary, under its
    /// initials and concatenated pinyin too, so jianpin
    /// and full pinyin teach each other. The boost cap in
    /// candidatesLocked keeps this from polluting exact
    /// readings (nabian stays 那边）.
    func learn(code: String, word: String) {
        guard !code.isEmpty, !word.isEmpty else { return }
        lock.lock()
        loadLearningIfNeededLocked()
        var keys: Set<String> = [code]
        for row in byWord(word) {
            let syllables = row.pinyin.split(separator: " ")
            if syllables.count == word.count {
                keys.insert(syllables.joined())
                keys.insert(String(syllables.map { $0.first! }))
            }
        }
        for key in keys {
            learning[key, default: [:]][word, default: 0] += 1
        }
        // Leaf cap as well as key cap: inner rows were
        // unbounded, so 4000 keys could pin far more
        // than the budget intends.
        let leaves = learning.values.reduce(0) {
            $0 + $1.count
        }
        if leaves > 12000 {
            for key in Array(learning.keys) {
                learning[key] = learning[key]?
                    .filter { $0.value >= 2 }
                if learning[key]?.isEmpty == true {
                    learning[key] = nil
                }
            }
        }
        if learning.count > 4000 {
            // Prune weakest keys; learning is a boost, not
            // a database.
            let sorted = learning.sorted {
                ($0.value.values.max() ?? 0)
                    > ($1.value.values.max() ?? 0)
            }
            learning = Dictionary(
                uniqueKeysWithValues: Array(sorted.prefix(3000)))
        }
        learningDirty = true
        candidateCache.removeAll()
        scheduleLearningSaveLocked()
        lock.unlock()
    }

    /// Learned boosts for the shared model rerank's
    /// pinning, same scale contract as
    /// Engine.learnedBoosts: >= 1000 pins into the top
    /// 3. Quanpin's own boost caps at 900 in ranking;
    /// three or more picks under this code is the
    /// strong-habit signal that earns the pin.
    func learnedBoosts(code: String,
                       words: [String]) -> [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        loadLearningIfNeededLocked()
        var result: [String: Int] = [:]
        for word in words {
            let count = learning[code]?[word] ?? 0
            result[word] = count >= 3 ? 1000
                : (count == 0 ? 0 : min(900, 250 + count * 250))
        }
        return result
    }

    /// Long-press 重置词频 in quanpin mode: drop the word
    /// from every learned key.
    func resetFrequency(_ word: String) {
        lock.lock()
        loadLearningIfNeededLocked()
        for key in Array(learning.keys) {
            learning[key]?[word] = nil
            if learning[key]?.isEmpty == true {
                learning[key] = nil
            }
        }
        learningDirty = true
        candidateCache.removeAll()
        scheduleLearningSaveLocked()
        lock.unlock()
    }

    private func scheduleLearningSaveLocked() {
        learningSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flushLearning()
        }
        learningSaveWork = work
        learningQueue.asyncAfter(deadline: .now() + 2,
                                 execute: work)
    }

    func flushLearning() {
        lock.lock()
        guard learningDirty else {
            lock.unlock()
            return
        }
        learningDirty = false
        let snapshot = learning
        let url = learningURL()
        lock.unlock()
        guard let data = try? JSONEncoder().encode(snapshot)
        else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
