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
///   queries 512, beam edges 512, learning 4000 keys;
///   the gram pair-bonus memo is GramModel's shared
///   8192-entry cache, one for both modes;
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

    /// Syllables packed base-27: DP probes (6 lengths x
    /// positions x lanes) used to allocate+hash a String
    /// slice each; value-type key, as shuangpin RowKey.
    private static let packedSyllables: Set<Int> = Set(
        syllables.map { SyllablePack.pack(Array($0)) })
    private static func isSyllable(
        _ chars: [Character], _ pos: Int, _ length: Int
    ) -> Bool {
        // Length guard is load-bearing: see SyllablePack.
        guard SyllablePack.isValidSpan(
            pos: pos, length: length,
            count: chars.count)
        else { return false }
        return packedSyllables.contains(
            SyllablePack.pack(chars, pos, length))
    }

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
    // 500 -> 750 (2026-12-24 audit + offline
    // retest: sentences top3 14 -> 16/33, typo
    // audit unchanged, zero compute cost).
    private static let gramWeight = 750
    private static let gramPenalty = 400
    private static let gramCap = 1000
    private static let gramSentenceCap = 2000
    private static let gramProbeBudget = 500
    /// Corrected paths probe gram fragments from
    /// their own pool: sharing the clean budget
    /// starved the clean beam of gram evidence
    /// (tail-complete fit top1 85 -> 78 offline;
    /// separate 1500 pool restored 85 and lifted
    /// typo-long). Probes are mmap slot reads.
    private static let gramCorrProbeBudget = 1500
    private static let beamEdgeCap = 5200
    /// Beam diversity reserves (2026-12-17 device
    /// gouxiongbaibangzi, wanted 狗熊掰棒子， absent
    /// from candidates): homophone variants filled
    /// every cap at three layers -- exact char 掰
    /// crowded out of the bai span's beam edges by
    /// initials/mixed guesses, the 狗熊掰 state pruned
    /// mid-beam by prefix caps, and the final bucket's
    /// group cap filled by 狗熊x帮子 variants. Exact
    /// single chars reserve edge slots; mid-beam the
    /// best state per (last word, lane) within the
    /// window survives caps (distinct last words are
    /// distinct hypotheses for gram evidence); the
    /// final bucket caps per (first-2,last-2) skeleton
    /// and greedily reserves MMR extras per lane
    /// (clean 48 / corrected 16, window 600 norm).
    /// Offline: 狗熊掰棒子 shuangpin absent -> rank 38,
    /// quanpin absent -> 27; eval_quanpin FAIL count
    /// and sentences unchanged, typo audit identical
    /// (tools/FITTING.md).
    private static let beamEdgeCharReserve = 8
    private static let beamLastReserveWindow = 600
    /// Hard caps on the mid-beam last-word reserve set
    /// itself (per lane, best norm first): uncapped, the
    /// reserve bypassed every keep cap, the next bucket
    /// inherited the surplus as parents and reserved
    /// again -- positive feedback (offline reserved set
    /// reached 100 states, kept bucket 166). With caps
    /// a mid bucket is bounded by keep+reserve per lane
    /// (32+24 clean, 16+12 corrected).
    private static let beamLastReserveCleanCap = 24
    private static let beamLastReserveCorrCap = 12
    private static let beamFinalSkelCap = 3
    private static let beamFinalMMRExtraClean = 48
    private static let beamFinalMMRExtraCorr = 16
    private static let beamFinalMMRPenalty = 25
    private static let beamFinalMMRCap = 480
    private static let beamFinalMMRWindow = 600
    /// Corrected rows offered downstream: final corr
    /// keep (32) + corr MMR extras (16). Offering only
    /// the first 24 made the MMR extras a dead pool --
    /// appended after the kept head, never reached.
    /// Tiered by admission (2026-12-17 review round 2):
    /// the dead-end/typo lane and a segmentable buffer
    /// admitted to the corrSegBoost offer the full
    /// 48; a segmentable buffer at the base intercept
    /// offers only the kept head 24 -- the clean reading
    /// is coherent there, and the MMR extras at base
    /// intercept only flood the expand grid ahead of
    /// it. (A boosted buffer keeps 48 even when its
    /// clean reading is the intent: gouxiongbaibangzi
    /// is boost-admitted, so its rank does not move.)
    /// Mirror:
    /// CORR_OFFER_CAP / CORR_OFFER_CAP_SEG_BASE.
    private static let beamCorrOfferCap = 48
    private static let beamCorrOfferCapSegBase = 24
    /// Final bucket accumulates raw expansions from
    /// every feeder and prunes (caps + MMR) once after
    /// the last feeder; past this size it prunes early
    /// as a memory safety valve (amortised: each early
    /// prune needs another threshold of appends).
    private static let beamFinalPruneThreshold = 8192
    /// Single-char beam edge compression anchor/cap:
    /// value = anchor + (min(score, cap) - anchor)/4.
    /// Numerically 4000 like the association floor but
    /// a different fitted constant -- named apart so
    /// the two never merge by accident.
    private static let singleCharScoreAnchor = 4000
    private static let singleCharScoreCap = 7500
    /// Learning table key cap (count, not a score):
    /// also 4000, also unrelated to the floors above.
    private static let learningKeyCap = 4000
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
    /// Unified beam intercept for jianpin / low-coverage
    /// buffers: interceptBase + interceptPerLetter * n
    /// (fitted on tools/eval_audit.py short-jianpin fit
    /// half + long-jianpin fit; see FITTING.md). The flat
    /// 3000 put every 3-letter composition at ~4100-4500
    /// regardless of length, flattening exact initials
    /// words (mkm beam row 4216..3802 over exact 木卡姆
    /// 3871), and 4-5 letter initials strings with no
    /// exact initials word got no intercept at all.
    private static let interceptBase = 2200
    private static let interceptPerLetter = 100
    /// Mixed-lane penalty per bare-initial token when
    /// the span segmentable as full pinyin (shuozhe).
    private static let guessSegPenalty = 600
    /// Corrected-composition intercept: a corrected
    /// sentence is a composition intent with one edit,
    /// scored segBeamIntercept minus the correction
    /// penalty onto the word scale (fitted 1400 on
    /// eval_audit typo-long fit; the old normalised
    /// score buried it under prefix exact words and
    /// the rerank head never saw it). Merged-engine
    /// stage 2 joint refit with segBeamIntercept
    /// 3400: correction lanes move by the same scale
    /// (2200/1000, probe penalty 0,
    /// final-equivalence bonus 400, probe margin
    /// 1300) or the intercept raise buries
    /// corrections (typo fit top1 168 -> 136 flat,
    /// held joint; tools/FITTING.md).
    private static let typoBeamIntercept = 2200
    private static let typoSegBeamIntercept = 1000
    /// Segmentable composition correction
    /// (2026-12-17 device gj'dr'pc'ld
    /// gan-duan-piao-liang: expand grid all
    /// incoherent 1+1+2 stitchings, no corrected
    /// composition anywhere). Corrected rows were
    /// offered only when the exact-word probe found
    /// a whole-buffer variant, which a 4-syllable
    /// composition typo never has (eval_audit
    /// comp4-typo recovery 0/160 fit+test), so they
    /// are now always admitted in the segmentable
    /// lane at typoSegBeamIntercept. When the best
    /// corrected normalised score beats the best
    /// clean beam normalised score by corrSegMargin
    /// and the clean top is weak in absolute terms
    /// (<= corrSegCleanMax; device buffer clean 146
    /// vs corr 695, coherent phrases sit higher),
    /// they are offered at corrSegBoostIntercept
    /// (composition intercept minus a correction
    /// penalty) so a coherent one-edit reading can
    /// reach the head. Fitted on comp4-typo fit,
    /// verified on test (tools/FITTING.md).
    private static let corrSegMargin = 250
    /// Margin ceiling (2026-12-17 womldmnl): a
    /// huge margin means the corrected reading
    /// is a common phrase one syllable away
    /// from an exact clean composition -- the
    /// overreach trap （我买电脑 over 我买点奶，
    /// margin ~650) vs composition typo
    /// （干点漂亮 margin ~391). Above the
    /// ceiling the base intercept applies and
    /// the clean reading stays top. Mirror:
    /// CORR_SEG_MARGIN_MAX.
    private static let corrSegMarginMax = 550
    /// Boost split by clean coherence (2026-12-17
    /// device baishiwanzi vs CI replay gjdrpcld: no
    /// single intercept separates them -- flat 3100
    /// floods the coherent clean 百十万字 composition
    /// with corrected 还是丸子 (norm ~819 lands ~3919
    /// over clean ~3775), flat 2900 drops the
    /// gjdrpcld 干点漂亮 recovery out of top5
    /// (corrected 3557 under clean stitching 3666 on
    /// the fixture dict; the earlier 3595 > 3546
    /// norm arithmetic used the wrong clean top).
    /// The clean path shape separates them:
    /// baishiwanzi clean top is a coherent two-word
    /// composition （百十+万字）, gjdrpcld clean top is
    /// single-char stitching （感+断+漂亮）. A coherent
    /// clean path (two-word, 3-5 syllables) within
    /// corrSegCoherentWindow of the clean top norm
    /// gets the lower boost; incoherent clean gets
    /// the full one. Mirror: CORR_SEG_BOOST_INT /
    /// CORR_SEG_BOOST_COH_INT / CORR_SEG_COH_WINDOW.
    private static let corrSegBoostIntercept = 3100
    private static let corrSegBoostCoherentIntercept = 2900
    private static let corrSegCoherentWindow = 150
    private static let corrSegCleanMax = 400
    /// One-edit exact-word correction penalty.
    private static let typoExactPenalty = 1200
    /// Per uncovered letter beyond two, corrected
    /// compositions sink: a wrong-mode code still
    /// beams a sentence out of initials edges, and
    /// its uncovered span is the evidence against it.
    private static let corrUncovWeight = 300
    /// Same evidence against the as-typed beam on a
    /// non-segmentable buffer (jianpin exempt).
    private static let beamUncovWeight = 400
    /// Other-mode code evidence (2026-12-16 device:
    /// shuangpin code typed in quanpin mode beamed a
    /// garbage sentence to the head): buffer parses
    /// as two-letter code pairs (natural-code
    /// syllable codes, the dictionary's own code
    /// column) while quanpin coverage is mid-zone
    /// and no initials word matches. Measured hit
    /// rate 0.90 on the sp-misinput audit class vs
    /// 0.03 typo-long / 0.00 mixed, short-jianpin,
    /// composition. Beam/corrected invention pays
    /// this times the pair-parse ratio and cannot
    /// anchor the prefix cap; honest prefix/single/
    /// exact lanes untouched. Garbage head fit
    /// 65 -> 10, test 71 -> 14 (eval_audit
    /// sp-misinput; tools/FITTING.md).
    private static let misinputPenalty = 900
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
    /// Productive function-char composition in beam
    /// exact edges (2026-12-17 device: shi wei qiang
    /// jie wanted 是为抢劫， got 是位/视为/示威抢劫 --
    /// the 是为 row scores 3724, a written-corpus
    /// rarity, while its chars 是7497/为6863 are
    /// ultra-common; the spoken productive reading
    /// lost to lexicalised homophone words, and the
    /// 是+为+抢劫 char path pays an extra 4800
    /// boundary penalty). Same composition evidence
    /// as the guessed lanes, gated hard: ungated
    /// char-average blend boosted garbage homophones
    /// （的点/他说/要是） and offline sentences fell
    /// 28 -> 23-26. Only when every constituent char
    /// scores >= 6800 AND the word row sits >= 3000
    /// below the char average -- the row is then not
    /// measuring the spoken phrase -- 60% of the gap
    /// is added back (sweep: 50% rank 2, 60/80% rank
    /// 0, sentences 28/31 intact, function-combo
    /// sweep top1 27 -> 28/39; tools/FITTING.md).
    private static let exactCompPercent = 60
    private static let exactCompMinChar = 6800
    private static let exactCompGapMin = 3000
    /// Second, weaker tier (2026-12-17 device
    /// zhengjuchu: wanted 整句出， got 证据出/证据处/
    /// 政局出 -- 整句 row 3634 vs chars 整5959/句5405,
    /// min-char 5405 and gap 2048 both under the
    /// strong tier, so the productive reading got no
    /// bonus while lexicalised homophones won; same
    /// class as baishiwanzi 百十万字 behind homophone
    /// stitchings). Same evidence at lower
    /// confidence: chars >= 5400 and gap >= 2000 earn
    /// 50% of the gap (sweep 30/40/50/60/80: 整句出
    /// rank 12/10/6/5/1, sentences gram-on top1
    /// 11 -> 17/33 at 50, comp4-typo clean4 test
    /// top1 22 -> 24, fit 17 -> 15; 80 regressed
    /// clean4 test to 19. tools/FITTING.md).
    private static let exactComp2Percent = 50
    private static let exactComp2MinChar = 5400
    private static let exactComp2GapMin = 2000
    /// Weak-tier bonus cap (2026-12-17 CI replay
    /// womldmnk: uncapped, 我卖 row 3887 with chars
    /// 7470/5482 earned +1294 and inverted over the
    /// commoner 我买 row 4652 -- the gap bonus is
    /// anti-frequency among same-pinyin productive
    /// words, the rarer row earns more). Capping at
    /// 650 keeps 我买电脑 top on fixture and merged
    /// dicts while 整句出 still improves rank
    /// 21 -> 12 (uncapped 6); percent cut to 25 was
    /// worse (sentences/passed both lower).
    /// Mirror: EXACT_COMP2_CAP.
    private static let exactComp2Cap = 650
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
    /// scores. Head-bounded so the greedy pass
    /// stays off the per-key cost curve.
    private static let diversityPenalty = 25
    private static let diversityCap = 480
    private static let diversityFree = 1
    private static let diversityHead = 48
    /// Non-segmentable mixed-lane guess penalty per
    /// bare-initial token when the span already carries
    /// full-syllable evidence (haowjd: hao+w+j+d). The
    /// segmentable-span penalty is guessSegPenalty; a
    /// non-segmentable span paid nothing, so guessed
    /// readings rode the composition blend over the
    /// typed syllables. Swept 0/150/200/300 on
    /// eval_audit mixed+typo fit: 150 is the knee
    /// (mixed top3 +2, typo top1 +3 vs 0).
    private static let guessNonsegPenalty = 150
    /// Tail fetch limit per prefix (was 200): with the
    /// syllable-count filter in SQL, 48 matching rows
    /// are audit-identical to 200 unfiltered and the
    /// query-cache entries shrink ~4x (fat tail entries
    /// were evicting the span working set).
    private static let tailFetchLimit = 48
    /// Segmentable typo probe length cap (probe
    /// penalty fitted to 0; final-equivalence
    /// bonus below, tools/FITTING.md).
    private static let typoSegMaxLetters = 12
    /// Probe admission margin: if the best variant
    /// exact word, penalty paid, still trails the best
    /// full-coverage candidate by more than this, the
    /// buffer is a sentence composition, not a typo --
    /// offer nothing and spend no beam calls.
    private static let typoSegMargin = 1300
    /// segBeamIntercept: a cleanly segmentable
    /// buffer is composition intent; beam rows get
    /// this intercept onto the word scale, evidence-
    /// scaled by evidenceIntercept (3400, stage 2
    /// joint refit with the correction lanes,
    /// tools/FITTING.md).
    /// Beam partial-final char guessing a longer
    /// syllable than a complete typed tail pays this
    /// (fitted: tail-complete guard vs syl-mid curve).
    private static let partialFinalCompletePen = 1000
    /// Joint stage2 x prefix-curve refit (mirror
    /// eval_quanpin.py, tools/FITTING.md): an exact
    /// <=2-syllable word head + 1-2 letter non-particle
    /// tail is typing the next word, not a finished
    /// reading -- the beam re-segmentation intercept
    /// tapers and the partial-final complete-tail
    /// penalty drops there. Particle tails
    /// (a/ba/ma/ne/sha) are finished-reading evidence
    /// and keep both guards at full strength.
    private static let partialFinalHeadwordPen = 600
    private static let segHeadwordTaper = 400
    private static let particleSyllables: Set<String> = [
        "a", "ba", "ma", "ne", "sha",
    ]
    private static let segBeamIntercept = 3400
    /// Prefix-cap anchor evidence (2026-12-16 addon-name
    /// batch, mirror eval_quanpin.py): a full-coverage
    /// candidate whose frequency is the addon neutral
    /// floor carries no frequency evidence. Anchoring
    /// the prefix cap on it buried high-frequency
    /// prefix/mixed word guesses under any addon name
    /// by the full cap margin (an addon name at exact
    /// 3400 capped a common-word guess to 3210, and
    /// the intermediate buffer read 2700 vs 2520). Two-tier
    /// anchor: single-char prefix candidates cap under
    /// the best full score as before; multi-char prefix
    /// words cap only under a credible evidence anchor
    /// (>= capAnchorFloor), and when the neutral-floor
    /// candidate is the best full reading they sit a
    /// fitted lead over it instead: user decision
    /// 2026-12-16, addon names need not rank that high,
    /// common words first. Lead 45 swept on the
    /// addon-vs-common / addon-exact audit halves:
    /// common top1 fit 3 -> 39, test 2 -> 29; addon
    /// top5 fit 141 -> 137, test 150 -> 149, top16
    /// near-unchanged (name stays reachable) --
    /// tools/FITTING.md.
    private static let capAnchorFloor = 3000
    private static let capNeutralLead = 45
    /// Foundation-audit batch (2026-12-16, fitted on
    /// eval_audit lowfreq/composition + long-jianpin
    /// fit halves; mirror eval_quanpin.py, FITTING.md):
    /// - initials ambiguity: lane score shifts by
    ///   -W*(log2(rows sharing the key) - 6); few rows
    ///   is strong evidence, hundreds is weak. Uniform
    ///   within a buffer: moves exact lane against
    ///   beam/prefix, never reorders the lane.
    /// - beam intercept: evidenceIntercept below.
    /// - two-letter initials keys hold up to ~790
    ///   rows; a banded 3300-4200 page plus reserved
    ///   span-result slots keep that band reachable.
    /// - initials spans of 5-8 letters enter beam as
    ///   edges above a score floor (10072 rows never
    ///   could before).
    /// - final-equivalence typo probe bonus per
    ///   swapped syllable, same admission margin.
    private static let initialsAmbiguityWeight = 80
    private static let interceptEvidenceFloor = 3100
    private static let interceptEvidenceSpan = 800
    private static let interceptMin = 0
    /// One evidence scale for every beam intercept:
    /// s = clamp((E - 3100) / 800), fitted on eval_merge (185/209 held, floor/span sweep) over the best raw
    /// lane evidence E (no multi/pair bonus; fuzzy
    /// and neutral-floor rows excluded). Segmentable/
    /// dangling suppress toward interceptMin as E
    /// grows; jianpin/low-coverage keeps its fitted
    /// direction on the same scale. No E: base stands.
    private static func evidenceIntercept(
        _ base: Int, _ evidence: Int?,
        suppress: Bool
    ) -> Int {
        guard let evidence else { return base }
        if suppress {
            let s = min(interceptEvidenceSpan, max(
                0, evidence - interceptEvidenceFloor))
            return interceptMin + (base - interceptMin)
                * (interceptEvidenceSpan - s)
                / interceptEvidenceSpan
        }
        // Jianpin direction keeps its fitted scale
        // (full intercept once initials evidence is
        // common); same evidence quantity, lane sign.
        let pct = max(25, min(100,
            (evidence - 2800) * 100 / 1200))
        return base * pct / 100
    }

    /// One learning curve, engine score and rerank
    /// L alike: 900 * (1 - exp(-c / 1.5)) (438/663/
    /// 779, cap 900); pinned is a separate boolean.
    static func learnBoost(_ count: Int) -> Int {
        count <= 0 ? 0 : Int((900 * (1 - exp(
            -Double(count) / 1.5))).rounded())
    }

    /// Whole-buffer English admission, both modes:
    /// a repeated unit (uiui) counts only when the
    /// unit is common (okok); whole-list words count.
    static func admittedEnglish(
        _ buffer: String
    ) -> String? {
        guard let hit = EnglishWordList.shared
            .wholeBufferEnglish(buffer)
        else { return nil }
        if EnglishWordList.shared.lookup(
            buffer.lowercased()) != nil
            || EnglishWordList.commonEnglish
                .contains(buffer) {
            return hit
        }
        for unit in 2...4 where buffer.count > unit
            && buffer.count % unit == 0 {
            let head = String(buffer.prefix(unit))
            if String(repeating: head,
                      count: buffer.count / unit)
                == buffer,
               !EnglishWordList.commonEnglish
                   .contains(head) {
                return nil
            }
        }
        return hit
    }
    private static let initialsLowBandLimit = 120
    private static let lowBandReserve = 24
    private static let lowBandReserveMaxScore = 4000
    private static let beamInitialsMaxSpan = 8
    private static let beamInitialsFloor = 4800
    private static let typoFinalBonus = 400
    /// Particle-complement bonus (2026-12-17 device:
    /// gj'de'pc'ld 干得漂亮 behind 干的/橄的/赶得/感的
    /// 漂亮）: medial 得/地 (complement / adverbial
    /// marker) carries grammatical evidence the 的
    /// variant lacks, but 的's unigram frequency plus
    /// 的+tail gram fragments systematically outscore
    /// it in short compositions with no exact entry
    /// (verb+de+2-char complement class: 的 variant
    /// won 10/10 offline, gap 38-337). Normalised
    /// term for short (<=5 syllable) compositions
    /// containing a medial 得/地, fitted offline
    /// (class top1 7->16/19 at 400, possessive guard
    /// 我的朋友 and long 的-noun sentences unchanged;
    /// unrestricted edge bonus broke those). Mirror:
    /// tools/eval_quanpin.py BEAM_PARTICLE.
    private static let beamParticleBonus = 400

    private static func particleBonus(
        text: String, syllables: Int
    ) -> Int {
        guard syllables <= 5, text.count >= 3 else {
            return 0
        }
        let medial = text.dropFirst().dropLast()
        return medial.contains("得")
            || medial.contains("地")
            ? beamParticleBonus : 0
    }

    // MARK: - State

    private let lock = NSLock()
    /// No own SQLite connection: the active dictionary
    /// is the shared DictionaryDB (one handle/mmap/
    /// page cache/statement cache for both modes).
    /// This engine only tracks which file version its
    /// derived caches were built against.
    private var dbStamp: String?
    /// File stat happens on appear (reload) and first use
    /// only, never per query / per key.
    private var dbChecked = false
    private var seenDBGeneration = -1
    private var generationValue = 0
    /// Installed pack's pinyin index carries code/word
    /// (covering, built at import since 1.0.70): the exact
    /// probe then reads index-only instead of joining back
    /// to scattered table pages. Packs imported earlier keep
    /// the old index and the join shape, whose LIMIT bounds
    /// table lookups to surviving rows. Refreshed whenever
    /// the shared connection generation changes, never per
    /// query.
    private var pinyinIndexCovering = false
    /// Log-only: which exact-probe shape the installed
    /// pack uses, so a log can prove the covering pack
    /// imported instead of inferring from timings.
    var indexShapeDebug: String {
        lock.lock(); defer { lock.unlock() }
        return pinyinIndexCovering ? "covering" : "legacy"
    }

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
            Engine.shared.frequencyScore(
                code, word, score)
        }
        var freqIsNeutral: Bool {
            Engine.shared.frequencyScoreIsNeutral(
                code, word, score)
        }
    }
    private struct SpanWord {
        let word: String
        let score: Int
        let syllables: Int
        /// Typed letters matched as full syllables
        /// (exact lane: whole span; mixed: full tokens;
        /// initials/single: 0). Typo admission is by
        /// typed evidence, not syllable count.
        var coverage: Int = 0
        /// Frequency is the addon neutral floor (no
        /// frequency evidence); see capAnchorFloor.
        var lowEvidence: Bool = false
        /// Fuzzy substitutions in this row's reading;
        /// > 0 is not exact evidence (source .fuzzy).
        var subs: Int = 0
        /// Raw frequency evidence, before lane
        /// bonuses/offsets; intercept scale input.
        var evidence: Int = 0
    }

    // Unified memory budget (MEMORY-MANAGEMENT.md):
    // quanpin caches share the shuangpin HalfEvictingCache
    // mechanism with byte quotas -- bare dictionaries with
    // key-count-only caps and removeAll() cliff eviction
    // pinned 3-7MB and churned arena pages (long-session
    // mem 22.8 -> 53.7MB, frag 75). Quotas: query 1.0MB,
    // edge 0.5MB, candidate 0.25MB (pair-bonus memo
    // is GramModel's shared 0.25MB, both modes)
    // (edge/candidate swapped 2026-12-15: spanWords now
    // caches both depths in edge, entries up to 120
    // words; candidate lists are re-derivable from the
    // edge/query caches. Total unchanged.)
    // Struct cache keys, not concatenated strings: the
    // per-key path built a fresh key string for every
    // span/query/pair probe (hundreds per keystroke,
    // beam expansions included) -- nano-allocator churn
    // interleaved with the resident model/tree is what
    // pins arena pages (frag 72 with reliefs running).
    // Same HalfEvictingCache mechanism, Hashable keys.
    private struct QueryKey: Hashable {
        let kind: UInt8
        let arg: String
        let limit: Int
        let syllables: Int
    }
    private struct EdgeKey: Hashable {
        let span: String
        let allowInitials: Bool
        let forBeam: Bool
        let fuzzyKey: String
        let knownSeg: [String]?
        let comp2: Bool
    }
    private struct CorrWordKey: Hashable {
        let variant: String
        let variantSeg: [String]?
        let fuzzyKey: String
    }
    private struct CorrEdgeKey: Hashable {
        let end: Int
        let word: String
        let syllables: Int
    }
    private struct CandidateKey: Hashable {
        let buf: String
        let previousWord: String
        let fullSet: Bool
        let fuzzyKey: String
        let boundaries: [Int]?
    }
    // 512 keys: an initials entry holds ~140 rows, so
    // a 2048-key cap could pin ~280k rows (1.1.38).
    private var queryCache = HalfEvictingCache<QueryKey, [Row]>(
        limit: 512, byteLimit: 1_000_000,
        keyCost: { 24 + $0.arg.utf8.count },
        costOf: { rows in rows.reduce(48) {
            $0 + 56 + $1.word.utf8.count
                + $1.pinyin.utf8.count + $1.code.utf8.count } })
    private var edgeCache = HalfEvictingCache<EdgeKey, [SpanWord]>(
        limit: 512, byteLimit: 500_000,
        keyCost: { 24 + $0.span.utf8.count },
        costOf: { words in words.reduce(48) {
            $0 + 32 + $1.word.utf8.count } })
    private var candidateCache = HalfEvictingCache<CandidateKey, [Candidate]>(
        limit: 128, byteLimit: 250_000,
        keyCost: { 24 + $0.buf.utf8.count
            + $0.previousWord.utf8.count },
        costOf: { cands in cands.reduce(48) {
            $0 + 48 + $1.text.utf8.count } })
    /// Compute attribution counters, accumulated
    /// under the engine lock, flushed per call.
    private var statCounts: [String: Int] = [:]
    private var statMs: [String: Double] = [:]
    private func stat(_ name: String, _ value: Int = 1) {
        statCounts[name, default: 0] += value
    }
    private func flushStatsLocked() {
        PerfLog.recordCounters(
            statCounts.map { ($0.key, $0.value) })
        for (name, ms) in statMs where ms > 0 {
            PerfLog.recordStageMs(name, ms)
        }
        statCounts = [:]
        statMs = [:]
    }

    /// New fragment probes spent this candidates() call.
    private var gramProbesUsed = 0
    private var gramCorrProbesUsed = 0
    /// Pairs whose gram probe was skipped because the
    /// per-call budget was exhausted, memoised for the
    /// rest of the call: without it every repeat of the
    /// same pair re-hashed the shared memo and
    /// re-checked the budget. Cleared with the probe
    /// counters (a new call gets a new budget, so a
    /// stale miss must not survive it); capped so the
    /// memo itself stays bounded.
    private struct GramMissKey: Hashable {
        let last: String
        let word: String
        let corrected: Bool
    }
    private var gramBudgetMiss = Set<GramMissKey>()
    /// Typo/probe lanes bypass cache writes: one-edit
    /// variants are one-off strings, and caching them
    /// flushed the typing working set out of the FIFO
    /// caches (qpCandHit 27/Miss 109, span recomputes
    /// on the next keys) while pinning arena pages with
    /// dead entries. Reads still hit: variant spans
    /// overlap the typing working set (beam edges,
    /// prefix spans, successive buffers' variants), and
    /// bypassing reads recomputed them per variant --
    /// the qp-typo spike cohort (2026-12-16 log
    /// qp-typo max 84ms, compute-qp max 94ms). Lock
    /// held throughout candidates(), plain flag safe.
    private var cacheBypass = false
    /// Fuzzy options for the candidates() call in
    /// flight (lock held throughout); empty = all off,
    /// zero extra queries.
    private var currentFuzzy: Set<String> = []
    /// currentFuzzy as a cache-key fragment, computed
    /// once per candidates() call: spanWords built it
    /// (sorted + joined) on every span probe, beam
    /// included, even with fuzzy all off.
    private var currentFuzzyKey = ""
    /// Single-char frequency for compositionBonus.
    /// byWord already caches the rows, but every call
    /// still built a cache-key string and re-ran the
    /// overlay frequency probe per character per word
    /// (initials/mixed lanes: hundreds per keystroke).
    /// Same HalfEvictingCache mechanism and reclaim
    /// wiring as the other quanpin caches; -1 = no row.
    private var charScoreCache = HalfEvictingCache<Character, Int>(
        limit: 512, byteLimit: 16_000,
        keyCost: { _ in 8 }, costOf: { _ in 16 })
    /// Initials-key row counts for the ambiguity
    /// feature plus windowFloor entries (two bands x
    /// windows per initials key); same cache mechanism.
    /// Quota sized from the 2026-12-21 log: floor hit
    /// rate 41% (65/158) at the old 512/16KB cap while a
    /// miss costs a 300-entry index offset scan on cold
    /// pages (qp-dangle-floor avg 2.50ms); entries are
    /// ~70B accounted, so 2048/160KB holds the working
    /// set of initials keys for ~0.16MB.
    private var initialsCountCache =
        HalfEvictingCache<String, Int>(
            limit: 2048, byteLimit: 160_000,
            keyCost: { 24 + $0.utf8.count },
            costOf: { _ in 16 })
    /// Corrected-edge caches (2026-12-17 log:
    /// compute-sp p95 22.87 with avg 6.53 -- the
    /// tail is segmentable 3-5 syllable buffers
    /// with no exact whole word, where corrected
    /// edges re-prefetched ~100 variant rows and
    /// rebuilt the same edges at every position of
    /// every keystroke; offline ablation puts the
    /// corrected lane at ~70% of tail time).
    /// Variant rows / syllable tops / word edges
    /// are dictionary-static, so they cache across
    /// keys in their own bounded quotas -- writing
    /// them into queryCache flushed the typing
    /// working set, which is why cacheBypass
    /// existed. Same HalfEvictingCache mechanism
    /// and registry reclaim as every other cache;
    /// dictionary swap clears them via the
    /// registry. Values are (word, eff[, syllables])
    /// edge lists, eff precomputed.
    private var corrRowCache =
        HalfEvictingCache<QueryKey, [Row]>(
            limit: 384, byteLimit: 300_000,
            keyCost: { 24 + $0.arg.utf8.count },
            costOf: { rows in rows.reduce(48) {
                $0 + 56 + $1.word.utf8.count
                    + $1.pinyin.utf8.count
                    + $1.code.utf8.count } })
    /// Code-correction results per buffer (empty
    /// included); quota carved from corrRowCache:
    private var codeCorrCache =
        HalfEvictingCache<String, [(String, Int)]>(
            limit: 128, byteLimit: 100_000,
            keyCost: { 24 + $0.utf8.count },
            costOf: { words in words.reduce(48) {
                $0 + 32 + $1.0.utf8.count } })
    private var corrSylCache =
        HalfEvictingCache<String, [(String, Int, Bool)]>(
            limit: 1024, byteLimit: 128_000,
            keyCost: { 24 + $0.utf8.count },
            costOf: { edges in edges.reduce(48) {
                $0 + 32 + $1.0.utf8.count } })
    private var corrWordCache =
        HalfEvictingCache<CorrWordKey,
                          [(String, Int, Int, Bool)]>(
            limit: 1024, byteLimit: 192_000,
            keyCost: { 24 + $0.variant.utf8.count },
            costOf: { edges in edges.reduce(48) {
                $0 + 40 + $1.0.utf8.count } })
    /// Variant lists by span, quota carved from
    /// corrWordCache: beam spans repeat across
    /// positions/keys; regeneration was pure
    /// churn. Key prefixes split the generators.
    private var corrVariantCache =
        HalfEvictingCache<String, [String]>(
            limit: 512, byteLimit: 64_000,
            keyCost: { 24 + $0.utf8.count },
            costOf: { variants in variants.reduce(48) {
                $0 + 32 + $1.utf8.count } })
    /// Corrected-lane scratch: engine-owned,
    /// retained capacity, cleared per use (lock
    /// held, no re-entry; bounded by buffer
    /// length). Per-key alloc/free of these
    /// tables scattered arena buckets.
    private var corrSylJobs: [(Int, String)] = []
    private var corrWordJobs: [(Int, String, [String]?, [[String]])] = []
    private var corrNeeds: [(String, Int)] = []
    private var corrEdgesScratch: [(Int, String, Int, Int, Bool)] = []
    private var corrDeduped: [CorrEdgeKey: (Int, Bool)] = [:]
    private var corrDedupedOrder: [CorrEdgeKey] = []
    private var corrParentGroups: [String: [(Int, BeamState)]] = [:]
    private var corrParentGroupOrder: [String] = []
    private var corrParentsScratch: [(Int, BeamState)] = []
    private var corrSeenVar = Set<String>()
    private var corrCharsByWord: [String: (Int, Bool)] = [:]
    private var corrBonusByLast: [Int?] = []
    private var codeCorrPenalty: [String: Int] = [:]
    private var codeCorrBest: [String: Int] = [:]
    /// Two-letter syllable codes present in the
    /// dictionary (misinput evidence feature);
    /// loaded once per dictionary generation,
    /// registered for reclaim like every cache.
    private var pairCodes: Set<String>?

    /// Every quanpin cache, registered once; clear /
    /// trim / stats / mode-release walk the registry
    /// instead of hand lists (the dictionary-change
    /// list漏清 pairMemo before it moved to GramModel).
    /// Called only under `lock`.
    private lazy var cacheRegistry: CacheRegistry = {
        let registry = CacheRegistry()
        // Only candidate lists carry learning boost;
        // query/edge/char rows are dictionary-only
        // and stay warm across picks.
        registry.register("qpQuery", owner: self,
            \.queryCache)
        registry.register("qpEdge", owner: self,
            \.edgeCache)
        registry.register("qpCand", owner: self,
            \.candidateCache) { event, engine in
            switch event {
            case .learnedKeys(let keys):
                // Only buffers with a learned key as
                // prefix can change; whole clear
                // dropped all 128 per pick.
                engine.candidateCache.removeAll(
                    whereKey: { entry in
                        keys.contains {
                            entry.buf.hasPrefix($0)
                        }
                    })
            case .prune:
                engine.candidateCache.removeAll()
            case .code, .phrase, .context, .bigram:
                break
            }
        }
        registry.register("qpChar", owner: self,
            \.charScoreCache)
        registry.register("qpAmbig", owner: self,
            \.initialsCountCache)
        registry.register("qpCorrRow", owner: self,
            \.corrRowCache)
        registry.register("qpCodeCorr", owner: self,
            \.codeCorrCache)
        registry.register("qpCorrSyl", owner: self,
            \.corrSylCache)
        registry.register("qpCorrWord", owner: self,
            \.corrWordCache)
        registry.register("qpCorrVar", owner: self,
            \.corrVariantCache)
        registry.register("qpPairCodes",
            clear: { [weak self] in
                self?.pairCodes = nil },
            stats: { [weak self] in
                let codes = self?.pairCodes
                return (codes?.count ?? 0,
                        (codes?.count ?? 0) * 24) })
        return registry
    }()

    /// Learned picks, isolated from shuangpin learning:
    /// qp_learning.json in the shared learning directory,
    /// keyed by typed code (and, for mutual jianpin/full
    /// learning, by the word's initials and concatenated
    /// pinyin). Never read or written by Engine.
    private var learning: [String: [String: Int]] = [:]
    private var learningLoaded = false
    private var learningDirty = false
    private let learningScheduler = DebouncedPersist(
        queue: DispatchQueue(
            label: "quanpin.learning", qos: .utility),
        debounce: 2.0)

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
        return DictionaryDB.shared.isOpen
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
        cacheRegistry.clearAll()
    }

    func trimCaches() {
        lock.lock()
        defer { lock.unlock() }
        // True half-trim of what is resident (the old
        // thresholds sat at/above the insert caps, so
        // hide trimmed nothing).
        cacheRegistry.trimAll()
    }

    /// Quanpin cache occupancy for PerfLog, generated
    /// from the same registry reclaim walks, plus the
    /// shared gram pair-bonus memo (both modes).
    func cacheStats() -> String {
        lock.lock()
        defer { lock.unlock() }
        let pair = GramModel.shared.pairBonusStats
        return " " + cacheRegistry.statsLine()
            + " qpPair \(pair.count)/\(pair.cost / 1024)KB"
            + " qpLearn \(learning.count)"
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

    /// Adopt/reopen the shared connection: same
    /// file version adopt; replaced file reopen +
    /// notify shuangpin; no file drop caches.
    private func openDictionaryIfNeededLocked() {
        dbChecked = true
        let url = dictionaryURL()
        let stamp = DictionaryDB.fileStamp(path: url.path)
        let shared = DictionaryDB.shared
        if stamp == dbStamp,
           shared.isOpen == (stamp != nil),
           shared.generation == seenDBGeneration {
            return
        }
        let reopened = stamp != nil
            && !(shared.isOpen
                 && shared.path == url.path
                 && shared.stamp == stamp)
        if reopened {
            // INDEXED BY lanes require the pinyin index;
            // same guarantee Engine's open path makes.
            Engine.ensureWordIndex(atPath: url.path)
            guard shared.open(path: url.path) else {
                dbStamp = nil
                cacheRegistry.clearAll()
                generationValue &+= 1
                seenDBGeneration = shared.generation
                return
            }
            // Shuangpin derived state (overlay, wordFreq,
            // caches) must follow the new file too.
            Engine.shared.noteDictionaryReopenedExternally()
        }
        if stamp == nil, shared.path == url.path {
            shared.close()
            Engine.shared.noteDictionaryReopenedExternally()
        }
        dbStamp = stamp
        seenDBGeneration = shared.generation
        refreshIndexShapeLocked()
        cacheRegistry.clearAll()
        generationValue &+= 1
    }

    private func refreshIndexShapeLocked() {
        let defs: [String] = DictionaryDB.shared.query(
            sql: "SELECT sql FROM sqlite_master"
                + " WHERE type = 'index'"
                + " AND name = 'idx_qp_pinyin'",
            binds: []) { stmt in
            sqlite3_column_text(stmt, 0).map {
                String(cString: $0)
            }
        }
        pinyinIndexCovering = defs.first?
            .contains("code") ?? false
    }

    /// Drop derived caches when the shared connection
    /// was reopened by shuangpin (dictionary swap)
    /// since this engine last looked. One locked
    /// integer read per candidates() call.
    private func syncDictionaryGenerationLocked() {
        let generation = DictionaryDB.shared.generation
        guard generation != seenDBGeneration else { return }
        seenDBGeneration = generation
        dbStamp = DictionaryDB.shared.stamp
        refreshIndexShapeLocked()
        cacheRegistry.clearAll()
        generationValue &+= 1
    }

    // MARK: - Queries (indexed, LIMITed, cached)

    /// One query via shared connection/template;
    /// LIMIT bind appended here. Cache hit first.
    private func query(condition: String,
                       binds: [DictionaryDB.Bind],
                       limit: Int,
                       cacheKey: QueryKey,
                       from: String = "entries") -> [Row] {
        if let cached = queryCache[cacheKey] {
            queryCache.touch(cacheKey)
            stat("qpQueryHit")
            return cached
        }
        // Limit normalisation: same (kind, arg,
        // syllables) fetched at a larger limit is a
        // superset (ORDER BY score DESC), so slice it
        // instead of re-querying -- exactExists
        // limit 1 was re-fetching the pinyin spanWords
        // had just fetched at limit 60, every key.
        for bigger in [4, 8, 12, 20, 24, 32, 48, 60, 120,
                       200, 300, 400, 2000]
        where bigger > limit {
            let key = QueryKey(
                kind: cacheKey.kind, arg: cacheKey.arg,
                limit: bigger,
                syllables: cacheKey.syllables)
            if let cached = queryCache[key] {
                queryCache.touch(key)
                stat("qpQueryHit")
                return Array(cached.prefix(limit))
            }
        }
        stat("qpQueryMiss")
        if !dbChecked { openDictionaryIfNeededLocked() }
        let rows: [Row] = DictionaryDB.shared.query(
            sql: DictionaryDB.entriesSQL(
                columns: "code, pinyin, word, score",
                condition: condition, from: from),
            binds: binds + [.int(limit)]) { stmt in
            guard let cCode = sqlite3_column_text(stmt, 0),
                  let cPinyin = sqlite3_column_text(stmt, 1),
                  let cWord = sqlite3_column_text(stmt, 2)
            else { return nil }
            return Row(
                code: String(cString: cCode),
                pinyin: String(cString: cPinyin),
                word: String(cString: cWord),
                score: Int(sqlite3_column_int(stmt, 3)))
        }
        if !cacheBypass { queryCache[cacheKey] = rows }
        return rows
    }

    /// Syllable-count filter in SQL (spaces in the
    /// stored pinyin): lanes used to fetch 200-320
    /// rows and discard most by syllable count in
    /// Swift, per tokenization per keystroke. Only
    /// rows the lane can use are materialised now;
    /// the (initials/pinyin, score) index still drives
    /// the scan order. Bound, not interpolated, so
    /// statement-cache keys stay few.
    private func syllableCondition(
        _ syllables: Int?,
        initialsKeyLength: Int? = nil
    ) -> (sql: String, binds: [DictionaryDB.Bind]) {
        guard let syllables else { return ("", []) }
        // The initials column is one letter per
        // syllable by construction (build_unified_dict:
        // initials = first letter of each syllable;
        // verified 0 mismatches over the unified
        // dictionary), so on an initials key of the
        // same length the syllable-count filter is
        // true for every row the index returns -- it
        // only cost a length/replace evaluation per
        // scanned row (~40% of initials/mixed query
        // time offline). Prefix lanes keep the filter:
        // there the key is a pinyin prefix, not an
        // initials key.
        if initialsKeyLength == syllables {
            return ("", [])
        }
        return (" AND length(pinyin)"
            + " - length(replace(pinyin, ' ', '')) = ?",
            [.int(syllables - 1)])
    }

    /// Two-page banded fetch for initials/prefix
    /// lanes: daily band first, addon capped at 20
    /// (one score page fills with addon rows and
    /// daily words never fetch). Body false = stop;
    /// mixed lane iterates without concatenating.
    private func forEachBandedRow(
        condition: String, binds: [DictionaryDB.Bind],
        limit: Int, kindDaily: UInt8, kindAddon: UInt8,
        arg: String, keySyllables: Int,
        lowBandLimit: Int = 0, from: String = "entries",
        addonLimit: Int = 20, addonGate: Bool = true,
        _ body: (Row) -> Bool
    ) {
        let ceiling = EngineConstants.dailyScoreCeiling
        for row in query(
            condition: condition
                + " AND score <= \(ceiling)",
            binds: binds, limit: limit,
            cacheKey: QueryKey(
                kind: kindDaily, arg: arg, limit: limit,
                syllables: keySyllables), from: from)
        where !body(row) { return }
        if addonGate {
            for row in query(
                condition: condition
                    + " AND score > \(ceiling)",
                binds: binds, limit: addonLimit,
                cacheKey: QueryKey(
                    kind: kindAddon, arg: arg,
                    limit: addonLimit,
                    syllables: keySyllables), from: from)
            where !body(row) { return }
        }
        // Banded low page (two-letter initials keys):
        // the score-ordered daily page never reaches
        // the 3300-4200 band on a crowded key.
        if lowBandLimit > 0 {
            for row in query(
                condition: condition
                    + " AND score BETWEEN 3300 AND 4200",
                binds: binds, limit: lowBandLimit,
                cacheKey: QueryKey(
                    kind: 8, arg: arg,
                    limit: lowBandLimit,
                    syllables: keySyllables))
            where !body(row) { return }
        }
    }

    /// Rows sharing an initials key at its syllable
    /// count (ambiguity feature), cached; one indexed
    /// count per key, never per candidate.
    private func initialsRowCount(_ initials: String) -> Int {
        if let cached = initialsCountCache[initials] {
            initialsCountCache.touch(initials)
            return cached
        }
        if !dbChecked { openDictionaryIfNeededLocked() }
        let filter = syllableCondition(
            initials.count,
            initialsKeyLength: initials.count)
        let counts: [Int] = DictionaryDB.shared.query(
            sql: "SELECT count(*) FROM entries "
                + "WHERE initials = ?" + filter.sql
                + " LIMIT ?",
            binds: [.text(initials)] + filter.binds
                + [.int(1)]) { stmt in
            Int(sqlite3_column_int(stmt, 0))
        }
        let count = counts.first ?? 0
        if !cacheBypass {
            initialsCountCache[initials] = count
        }
        return count
    }

    /// Score of the last row inside a band window for an
    /// initials bucket (index-only probe), cached in the
    /// initials count cache under a prefixed key. Bucket
    /// smaller than the window: floor 0, whole bucket is
    /// the window.
    /// Score floor of the top-`window` initials rows
    /// in one band; nil when the bucket holds no row
    /// in that band at all. The nil is an exact gate:
    /// an exact-pinyin set under this initials key
    /// cannot return band rows either, so callers
    /// skip that band's probe entirely (addon band
    /// is empty for ~98% of 3+-syllable dangling
    /// spans -- 2133 addon rows in the whole pack --
    /// yet every span paid the 37-probe SQL for it,
    /// 1.0.58 log). Cached as -1 in the same cache.
    private func windowFloor(initials: String, band: String,
                             window: Int) -> Int? {
        let key = "floor:\(window):" + band + initials
        if let cached = initialsCountCache[key] {
            initialsCountCache.touch(key)
            stat("qpFloorHit")
            return cached < 0 ? nil : cached
        }
        stat("qpFloorMiss")
        if !dbChecked { openDictionaryIfNeededLocked() }
        // Offset probe, one row materialised: the
        // LIMIT-window form built a 300-element array
        // per cold initials key to read its last
        // element (offline merged pack, 600 dangling
        // shapes: floor pair avg 0.055 -> 0.036ms,
        // p95 0.129 -> 0.042, floors identical).
        // EXISTS separates empty band (nil gate) from
        // bucket-smaller-than-window (floor 0).
        let probe: [(Int?, Bool)] =
            DictionaryDB.shared.query(
            sql: "SELECT (SELECT score FROM entries"
                + " WHERE initials = ? AND \(band)"
                + " ORDER BY score DESC"
                + " LIMIT 1 OFFSET ?),"
                + " EXISTS(SELECT 1 FROM entries"
                + " WHERE initials = ? AND \(band))",
            binds: [.text(initials), .int(window - 1),
                    .text(initials)]) { stmt in
            (sqlite3_column_type(stmt, 0) == SQLITE_NULL
                ? nil
                : Int(sqlite3_column_int(stmt, 0)),
             sqlite3_column_int(stmt, 1) != 0)
        }
        let floor: Int? = probe.first.flatMap {
            $0.1 ? ($0.0 ?? 0) : nil
        }
        if !cacheBypass {
            initialsCountCache[key] = floor ?? -1
        }
        return floor
    }

    /// UNION ALL branch count class for a chunk:
    /// padding branches each pay an index seek on
    /// the empty key, and the typical chunk is
    /// ~15 keys, so fixed 64 branches wasted ~half
    /// the prefetch (offline: 15 chars, 64 -> 16
    /// branches 0.136 -> 0.072ms). Three statement
    /// shapes keep the statement cache bounded.
    static func unionBranches(
        _ count: Int
    ) -> Int {
        count <= 16 ? 16 : count <= 32 ? 32 : 64
    }

    /// Addon-page cap for an exact fetch: same 20 as
    /// every other banded lane, never more than the
    /// fetch itself asked for (existence probes at
    /// limit 1 must not materialise 20 symbol rows).
    static func exactAddonLimit(_ limit: Int) -> Int {
        min(20, limit)
    }

    /// Exact lane, banded like initials/prefix: the
    /// unbanded score-ordered fetch let symbol-pack
    /// rows (stored 85xx-86xx source priority under
    /// generic names -- fu hao carries 69 symbols)
    /// fill the whole limit, so the name word itself
    /// （符号 5411) never fetched and neutral-scored
    /// symbols headed strip and expand (device
    /// 2026-12-21: fu hao -> © ® ℗ ...). Daily page
    /// first, addon capped; by-name symbol lookup
    /// （箭头 -> ↑↓, 摄氏度 -> ℃) stays reachable
    /// behind the daily words. Addon probe gated on
    /// the initials bucket holding any addon row,
    /// same gate as byPinyinPrefix.
    private func byPinyin(_ pinyin: String, limit: Int) -> [Row] {
        let ceiling = EngineConstants.dailyScoreCeiling
        let initials = String(
            pinyin.split(separator: " ").compactMap(\.first))
        var rows: [Row] = []
        forEachBandedRow(
            condition: "pinyin = ?",
            binds: [.text(pinyin)], limit: limit,
            kindDaily: 9, kindAddon: 10,
            arg: pinyin, keySyllables: 0,
            addonLimit: Self.exactAddonLimit(limit),
            addonGate: windowFloor(
                initials: initials,
                band: "score > \(ceiling)",
                window: 20) != nil) {
            rows.append($0)
            return true
        }
        return rows
    }

    /// Batch-fetch exact rows for (pinyin, limit)
    /// needs in chunked UNION ALL queries, returned
    /// as a local dict (corrected-edge variants:
    /// ~100 one-off exact lookups per cold key, half
    /// of them empty -- the qp-beam spike cohort on
    /// segmentable buffers with no exact whole
    /// word). Local, not query-cache writes:
    /// variant strings are one-off and caching them
    /// flushed the typing working set (cacheBypass
    /// discipline). Cache reads still hit. Same
    /// rows per key as byPinyin (each branch caps
    /// its pinyin at the limit inside SQL, so a
    /// crowded key cannot starve the others).
    /// Fixed 64-key chunks (padded with empty keys)
    /// keep one statement-cache shape and bound
    /// binds/materialised rows (64 x 60).
    private func prefetchByPinyin(
        _ needs: [(String, Int)],
        writeCorrCache: Bool = true
    ) -> [String: [Row]] {
        var want: [String: Int] = [:]
        for (pinyin, limit) in needs
        where (want[pinyin] ?? 0) < limit {
            want[pinyin] = limit
        }
        var out: [String: [Row]] = [:]
        var missing: [(String, Int)] = []
        for (pinyin, limit) in want {
            let key = QueryKey(kind: 0, arg: pinyin,
                               limit: limit, syllables: 0)
            if let cached = queryCache[key] {
                queryCache.touch(key)
                stat("qpCorrHit")
                out[pinyin] = cached
            } else if let cached = corrRowCache[key] {
                corrRowCache.touch(key)
                stat("qpCorrHit")
                out[pinyin] = cached
            } else if let cached = [4, 12, 16, 24, 60]
                .filter({ $0 > limit })
                .lazy.compactMap({ bigger in
                    self.corrRowCache[QueryKey(
                        kind: 0, arg: pinyin, limit: bigger,
                        syllables: 0)]
                        ?? self.queryCache[QueryKey(
                            kind: 0, arg: pinyin,
                            limit: bigger, syllables: 0)]
                }).first {
                stat("qpCorrHit")
                out[pinyin] = Array(cached.prefix(limit))
            } else {
                stat("qpCorrMiss")
                missing.append((pinyin, limit))
            }
        }
        if missing.isEmpty { return out }
        if !dbChecked { openDictionaryIfNeededLocked() }
        // One UNION ALL branch per key, each with
        // its own ORDER BY/LIMIT early exit on the
        // pinyin index: the ROW_NUMBER window form
        // scanned and table-looked-up every row of
        // every group before rn truncated (64 keys
        // cap16 offline 7.17 -> 1.91ms, same rows).
        // Banded per branch like byPinyin: daily page
        // then capped addon page, or symbol-pack rows
        // under a generic name starve the name word
        // out of the correction edges too.
        let ceiling = EngineConstants.dailyScoreCeiling
        let branch = "SELECT * FROM (SELECT code,"
            + " pinyin, word, score FROM entries"
            + " WHERE pinyin = ? AND score <= \(ceiling)"
            + " ORDER BY score DESC LIMIT ?)"
            + " UNION ALL SELECT * FROM (SELECT code,"
            + " pinyin, word, score FROM entries"
            + " WHERE pinyin = ? AND score > \(ceiling)"
            + " ORDER BY score DESC LIMIT ?)"
        func unionSQL(_ branches: Int) -> String {
            Array(repeating: branch, count: branches)
                .joined(separator: " UNION ALL ")
        }
        // Chunk within one limit class: a mixed
        // chunk capped the window at the largest
        // limit (60) and materialised up to 5x rows
        // for the 12-row word-variant keys, every
        // keystroke (2026-12-17 compute tail).
        missing.sort { $0.1 < $1.1 }
        var start = 0
        while start < missing.count {
            var end = start
            while end < missing.count
                && end - start < 64
                && missing[end].1 == missing[start].1 {
                end += 1
            }
            let chunk = Array(missing[start..<end])
            start = end
            let cap = chunk[0].1
            let branches = Self.unionBranches(chunk.count)
            var binds: [DictionaryDB.Bind] = []
            for index in 0..<branches {
                let key = index < chunk.count
                    ? chunk[index].0 : ""
                binds.append(.text(key))
                binds.append(.int(cap))
                binds.append(.text(key))
                binds.append(.int(Self.exactAddonLimit(cap)))
            }
            let rows: [Row] = DictionaryDB.shared.query(
                sql: unionSQL(branches),
                binds: binds) { stmt in
                guard let cCode = sqlite3_column_text(
                        stmt, 0),
                      let cPinyin = sqlite3_column_text(
                        stmt, 1),
                      let cWord = sqlite3_column_text(
                        stmt, 2)
                else { return nil }
                return Row(
                    code: String(cString: cCode),
                    pinyin: String(cString: cPinyin),
                    word: String(cString: cWord),
                    score: Int(sqlite3_column_int(
                        stmt, 3)))
            }
            var grouped: [String: [Row]] = [:]
            for row in rows {
                grouped[row.pinyin, default: []]
                    .append(row)
            }
            for (pinyin, limit) in chunk {
                // Daily page first, addon page after:
                // keep both, as byPinyin returns them.
                let rows = Array(
                    (grouped[pinyin] ?? [])
                        .prefix(limit
                            + Self.exactAddonLimit(limit)))
                out[pinyin] = rows
                // One-off variants: read-only, or
                if writeCorrCache {
                    self.corrRowCache[QueryKey(
                        kind: 0, arg: pinyin,
                        limit: limit,
                        syllables: 0)] = rows
                }
            }
        }
        return out
    }

    private func byInitials(
        _ initials: String, limit: Int,
        syllables: Int? = nil, wordLength: Int? = nil
    ) -> [Row] {
        let keySyllables = syllables
            ?? (wordLength.map { -$0 } ?? 0)
        let filter = syllableCondition(
            syllables,
            initialsKeyLength: initials.count)
        var condition = "initials = ?" + filter.sql
        var binds: [DictionaryDB.Bind] =
            [.text(initials)] + filter.binds
        if let wordLength {
            condition += " AND length(word) = ?"
            binds.append(.int(wordLength))
        }
        var rows: [Row] = []
        forEachBandedRow(
            condition: condition, binds: binds,
            limit: limit, kindDaily: 1, kindAddon: 2,
            arg: initials, keySyllables: keySyllables,
            lowBandLimit: initials.count == 2
                && limit >= 120
                ? Self.initialsLowBandLimit : 0) {
            rows.append($0)
            return true
        }
        return rows
    }

    /// Exact pinyin strings for a token list with one
    /// partial token: enumerate the syllables that
    /// partial can complete to (<= 37, the z family).
    /// The dictionary writes \u{fc} as "ue" after l/n in
    /// some sources where the inventory has lve/nve,
    /// so those two spellings enumerate too.
    private static func exactPinyins(
        _ tokens: [String], partialAt index: Int
    ) -> [String] {
        let partial = tokens[index]
        var out: [String] = []
        for syllable in syllables
        where syllable.hasPrefix(partial) {
            var exact = tokens
            exact[index] = syllable
            out.append(exact.joined(separator: " "))
        }
        for variant in ["lue", "nue"]
        where variant.hasPrefix(partial) {
            var exact = tokens
            exact[index] = variant
            out.append(exact.joined(separator: " "))
        }
        return out
    }

    /// Top rows for an exact-pinyin set, one band.
    /// The inner query is index-only on
    /// idx_qp_pinyin (pinyin, score, rowid) with its
    /// own LIMIT, so table lookups happen only for
    /// the <= limit rows that survive; the pinyin
    /// range form this replaces scanned the whole
    /// prefix range (2-token avg 282 rows, max
    /// 6087) plus length/replace per row and a temp
    /// sort, with LIMIT unable to stop the scan
    /// (span-dangling p95 16.16 in the 1.0.57 log).
    /// The range form was retried in 1.0.62 on a
    /// cold-pages-per-seek theory and falsified on
    /// device (dangle-exact avg 3.25 -> 3.21, range
    /// scans 5841 index rows for shi j vs 221 exact
    /// rows offline, 2.44 vs 0.37ms): scan shape is
    /// not the device cost, cold join pages are.
    /// Fixed 37 placeholders keep one statement
    /// shape per band. Same query cache and keys as
    /// every other lane; limit-boundary ties may
    /// swap an equal-score row, as before.
    private func queryExactPinyins(
        _ exacts: [String], band: String, floor: Int,
        limit: Int, cacheKey: QueryKey
    ) -> [Row] {
        // Two statement shapes only: <= 37 pads to
        // 37, larger sets (codecorr chunks) to 64.
        let target = exacts.count <= 37 ? 37 : 64
        let padded = exacts
            + Array(repeating: "",
                    count: max(0, target - exacts.count))
        let marks = Array(repeating: "?",
                          count: padded.count)
            .joined(separator: ",")
        // Covering pinyin index (packs imported since
        // 1.0.70): direct index-only probe, no rowid join
        // back to scattered table pages (~50 cold touches
        // per probe on device, qpDangleExactRows vs
        // qp-dangle-exact). Old packs keep the join, whose
        // inner LIMIT bounds table lookups to survivors --
        // the direct form there would look up every
        // matching row before the sort truncates. Same
        // rows/score order either way (offline set-equal;
        // limit-boundary ties may swap, as before).
        if pinyinIndexCovering {
            return query(
                condition: "pinyin IN (" + marks + ")"
                    + " AND \(band) AND score >= ?",
                binds: padded.map { .text($0) }
                    + [.int(floor)],
                limit: limit, cacheKey: cacheKey,
                from: "entries INDEXED BY"
                    + " idx_qp_pinyin")
        }
        return query(
            condition: "1 = 1",
            binds: padded.map { .text($0) }
                + [.int(floor), .int(limit)],
            limit: limit, cacheKey: cacheKey,
            from: "entries JOIN (SELECT rowid AS rid,"
                + " score AS s FROM entries INDEXED BY"
                + " idx_qp_pinyin WHERE pinyin IN ("
                + marks + ") AND \(band)"
                + " AND score >= ?"
                + " ORDER BY score DESC LIMIT ?)"
                + " ON entries.rowid = rid")
    }

    private func byPinyinPrefix(
        _ prefix: String, limit: Int, want: Int
    ) -> [Row] {
        // The initials key is known for every prefix
        // token (first letter of each syllable, the
        // dangling tail included: "na ge sh" -> "ngs",
        // "sh" -> "s"). Constraining on it lets the
        // (initials, score) index drive the scan in
        // score order with early LIMIT exit; the bare
        // pinyin range form scans the whole range
        // into a temp B-tree sort per cold key
        // (qp-beam spike cohort: partial-final "sh"/
        // "zh" tails; 1.0.15 log beam p95 31ms, span
        // p95 12.8). Result set is identical:
        // initials is one letter per syllable by
        // construction (verified 0 mismatches), so
        // every row in the pinyin range carries this
        // initials key, and syllableCondition drops
        // the count filter when want == token count.
        let tokens = prefix.split(separator: " ")
        let initials = String(tokens.compactMap(\.first))
        var rows: [Row] = []
        // Multi-token prefixes (the dangling-tail
        // lane) enumerate exact pinyins like
        // mixedWords. A bare
        // single-token prefix keeps the initials drive:
        // its pinyin range is the whole syllable family
        // (sh = 160k rows) and matches are dense in
        // bucket score order.
        if tokens.count >= 2 {
            // Enumerate the tail syllable instead of
            // scanning the prefix range (see
            // queryExactPinyins). No score floor: the
            // old 1200-row floor almost never bound
            // (11 of 526 two-letter buckets reach it)
            // and where it did it dropped rows the
            // initials drive returned (86 of 8867
            // prefixes offline); exact-set probing
            // costs the same without it.
            let exacts = Self.exactPinyins(
                tokens.map(String.init),
                partialAt: tokens.count - 1)
            let ceiling =
                EngineConstants.dailyScoreCeiling
            rows += queryExactPinyins(
                exacts, band: "score <= \(ceiling)",
                floor: 0, limit: limit,
                cacheKey: QueryKey(
                    kind: 3, arg: prefix, limit: limit,
                    syllables: want))
            // Addon probe gated on the initials bucket
            // holding any addon row (windowFloor nil):
            // same exact gate as mixedWords, shared
            // floor cache entry (window 20).
            if windowFloor(
                initials: initials,
                band: "score > \(ceiling)",
                window: 20) != nil {
                rows += queryExactPinyins(
                    exacts, band: "score > \(ceiling)",
                    floor: 0, limit: 20,
                    cacheKey: QueryKey(
                        kind: 4, arg: prefix, limit: 20,
                        syllables: want))
            } else {
                stat("qpExactBandEmpty")
            }
            return rows
        }
        let filter = syllableCondition(
            want, initialsKeyLength: tokens.count)
        forEachBandedRow(
            condition: "initials = ?"
                + " AND pinyin >= ? AND pinyin < ?"
                + filter.sql,
            binds: [.text(initials), .text(prefix),
                    .text(prefix + "\u{FFFD}")]
                + filter.binds,
            limit: limit, kindDaily: 3, kindAddon: 4,
            arg: prefix, keySyllables: want) {
            rows.append($0)
            return true
        }
        return rows
    }

    /// Iterate the two initials pages in byInitials
    /// order without concatenating them (see
    /// forEachBandedRow). Row order is identical to
    /// byInitials, so ranking is unchanged.
    private func forEachInitialsRow(
        _ initials: String, limit: Int, syllables: Int,
        _ body: (Row) -> Bool
    ) {
        let filter = syllableCondition(
            syllables,
            initialsKeyLength: initials.count)
        forEachBandedRow(
            condition: "initials = ?" + filter.sql,
            binds: [.text(initials)] + filter.binds,
            limit: limit, kindDaily: 1, kindAddon: 2,
            arg: initials, keySyllables: syllables,
            lowBandLimit: initials.count == 2
                && limit >= 120
                ? Self.initialsLowBandLimit : 0, body)
    }

    private func byWord(_ word: String) -> [Row] {
        query(condition: "word = ?",
              binds: [.text(word)], limit: 4,
              cacheKey: QueryKey(kind: 5, arg: word,
                                 limit: 4, syllables: 0))
    }

    /// Best single-char score, for composition evidence.
    /// Indexed word lookup through the query cache;
    /// bounded by the same byte quota.
    private func charScore(_ ch: Character) -> Int? {
        // Character key: no String(ch) alloc per char.
        // No touch here: compositionBonus calls this
        // per character per offered row (hundreds per
        // span), recency bookkeeping would cost more
        // than the evictions it prevents at 512 slots.
        if let cached = charScoreCache[ch] {
            return cached < 0 ? nil : cached
        }
        let score = byWord(String(ch)).map(\.freq).max()
        charScoreCache[ch] = score ?? -1
        return score
    }

    /// Batch-fill charScoreCache for every character
    /// in `words` with one chunked UNION ALL query
    /// instead of one byWord SQL per uncached
    /// character.
    /// Cold span stage (2026-12-17 log qp-span avg
    /// 4.14 p95 14.09, compute-sp cold p95 20.96):
    /// the first dangling-tail key's mixed lane
    /// offers ~24 words whose 15-34 distinct
    /// characters were all uncached, so
    /// compositionBonus fired that many single-char
    /// queries inside one span -- at the log's
    /// ~0.55ms/query that is the span tail. Same
    /// rows as byWord (top 4 per word by stored
    /// score, window-capped inside SQL), same freq
    /// max, same cache; only the fetch is batched.
    /// Fixed 64-key chunks keep one statement-cache
    /// shape, same as prefetchByPinyin.
    private func prefetchCharScores(
        forWords words: [String]
    ) {
        var missing: [Character] = []
        var seen = Set<Character>()
        for word in words where word.count >= 2 {
            for ch in word
            where charScoreCache[ch] == nil
                && seen.insert(ch).inserted {
                missing.append(ch)
            }
        }
        if missing.isEmpty { return }
        if !dbChecked { openDictionaryIfNeededLocked() }
        // One UNION ALL branch per character, each
        // with its own ORDER BY/LIMIT early exit on
        // idx_word -- same shape as prefetchByPinyin.
        // The IN + ROW_NUMBER window form scanned
        // every row of every character group before
        // rn truncated; offline on the merged pack
        // (200 random 24-word sets): 0.581 -> 0.430
        // ms/call, row sets identical. Empty-string
        // padding keeps one statement shape without
        // duplicating the first character's rows.
        let branch = "SELECT * FROM (SELECT code,"
            + " pinyin, word, score FROM entries"
            + " WHERE word = ?"
            + " ORDER BY score DESC LIMIT 4)"
        var start = 0
        while start < missing.count {
            let chunk = Array(
                missing[start..<min(
                    start + 64, missing.count)])
            start += chunk.count
            let branches = Self.unionBranches(chunk.count)
            var binds: [DictionaryDB.Bind] = chunk.map {
                .text(String($0))
            }
            while binds.count < branches {
                binds.append(.text(""))
            }
            var best: [Character: Int] = [:]
            let rows: [Row] = DictionaryDB.shared.query(
                sql: Array(
                    repeating: branch, count: branches
                ).joined(separator: " UNION ALL "),
                binds: binds) { stmt in
                guard let cCode = sqlite3_column_text(
                        stmt, 0),
                      let cPinyin = sqlite3_column_text(
                        stmt, 1),
                      let cWord = sqlite3_column_text(
                        stmt, 2)
                else { return nil }
                return Row(
                    code: String(cString: cCode),
                    pinyin: String(cString: cPinyin),
                    word: String(cString: cWord),
                    score: Int(sqlite3_column_int(
                        stmt, 3)))
            }
            for row in rows {
                guard let ch = row.word.first,
                      row.word.count == 1 else { continue }
                if row.freq > (best[ch] ?? Int.min) {
                    best[ch] = row.freq
                }
            }
            for ch in chunk {
                charScoreCache[ch] = best[ch] ?? -1
            }
        }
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

    /// Gated composition bonus for beam exact edges
    /// (see exactCompPercent): every constituent char
    /// ultra-common and the word row far below the
    /// char average, else no bonus.
    private func exactCompBonus(word: String,
                                dailyScore: Int,
                                comp2: Bool = true) -> Int {
        guard word.count >= 2 else { return 0 }
        var total = 0
        var minChar = Int.max
        for ch in word {
            guard let score = charScore(ch)
            else { return 0 }
            total += score
            minChar = min(minChar, score)
        }
        let avg = total / word.count
        let gap = avg - dailyScore
        if minChar >= Self.exactCompMinChar,
           gap >= Self.exactCompGapMin {
            return Self.exactCompPercent * gap / 100
        }
        if comp2, minChar >= Self.exactComp2MinChar,
           gap >= Self.exactComp2GapMin {
            return min(Self.exactComp2Cap,
                       Self.exactComp2Percent * gap / 100)
        }
        return 0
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
                if Self.isSyllable(chars, pos, length) {
                    reach[pos + length] = true
                }
                length += 1
            }
        }
        return reach[chars.count]
    }

    /// Head is an exact dictionary word of at most two
    /// syllables (see partialFinalHeadwordPen).
    private func headIsExactWord(_ head: String) -> Bool {
        segmentations(head).contains {
            $0.count <= 2
                && !byPinyin(
                    $0.joined(separator: " "),
                    limit: 1).isEmpty
        }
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
    /// Other-mode code evidence penalty for beam /
    /// corrected invention (see misinputPenalty).
    /// Zero unless the buffer is long, not jianpin,
    /// not segmentable, coverage at most 3/4, and
    /// at least 3/4 of its two-letter pairs are
    /// syllable codes. One bounded distinct-code
    /// query per dictionary generation, then set
    /// lookups per keystroke.
    private func misinputPenalty(
        _ buf: String, coverage: Int, jianpin: Bool
    ) -> Int {
        let n = buf.count
        guard n >= 6, !jianpin, !isSegmentable(buf),
              coverage * 4 <= n * 3 else { return 0 }
        if pairCodes == nil {
            if !dbChecked {
                openDictionaryIfNeededLocked()
            }
            pairCodes = Set(DictionaryDB.shared.query(
                sql: DictionaryDB.entriesSQL(
                    columns: "DISTINCT code",
                    condition: "length(code) = 2",
                    ordered: false),
                binds: [.int(1024)]) { stmt in
                guard let c = sqlite3_column_text(
                    stmt, 0) else { return nil }
                return String(cString: c)
            })
        }
        guard let pairCodes, !pairCodes.isEmpty
        else { return 0 }
        let chars = Array(buf)
        var pairs = 0
        var hits = 0
        var i = 0
        while i + 1 < n {
            pairs += 1
            if pairCodes.contains(
                String(chars[i...i + 1])) {
                hits += 1
            }
            i += 2
        }
        guard pairs > 0, hits * 4 >= pairs * 3
        else { return 0 }
        return Self.misinputPenalty * hits / pairs
    }

    private func syllableCoverage(_ buf: String) -> Int {
        let chars = Array(buf)
        let n = chars.count
        var best = [Int](repeating: 0, count: n + 1)
        for pos in 0..<n {
            best[pos + 1] = max(best[pos + 1], best[pos])
            let maxLen = min(6, n - pos)
            for length in 1...maxLen
            where Self.isSyllable(chars, pos, length) {
                best[pos + length] = max(
                    best[pos + length], best[pos] + length)
            }
        }
        return best[n]
    }

    /// Positions left uncovered by an optimal syllable
    /// tiling (the illegal segment), expanded by one
    /// letter each side. Empty when segmentable. A
    /// correction that does not touch this span cannot
    /// fix the buffer, so variant/edge generation is
    /// restricted to it (whole-buffer generation was
    /// the qp-typo cost cohort).
    private func uncoveredPositions(
        _ buf: String
    ) -> Set<Int> {
        if isSegmentable(buf) { return [] }
        let chars = Array(buf)
        let n = chars.count
        var best = [Int](repeating: 0, count: n + 1)
        var choice = [Int](repeating: 0, count: n + 1)
        for pos in 0..<n {
            if best[pos] > best[pos + 1] {
                best[pos + 1] = best[pos]
                choice[pos + 1] = 0
            }
            for length in 1...min(6, n - pos)
            where Self.isSyllable(chars, pos, length)
                && best[pos] + length > best[pos + length] {
                best[pos + length] = best[pos] + length
                choice[pos + length] = length
            }
        }
        var covered = [Bool](repeating: false, count: n)
        var pos = n
        while pos > 0 {
            let step = choice[pos]
            if step > 0 {
                for i in (pos - step)..<pos {
                    covered[i] = true
                }
                pos -= step
            } else {
                pos -= 1
            }
        }
        var allowed = Set<Int>()
        for i in 0..<n where !covered[i] {
            for j in [i - 1, i, i + 1] where j >= 0 && j < n {
                allowed.insert(j)
            }
        }
        return allowed
    }

    /// Legal syllables one edit from a typed span:
    /// neighbour/vowel substitution, delete, transpose,
    /// vowel insertion, final-equivalence swap. The
    /// corrected-edge generator; set lookups only,
    /// neighbour table shared with shuangpin.
    private func syllableVariants(
        _ span: String
    ) -> [String] {
        let cacheKey = "s\u{1}" + span
        if let cached = corrVariantCache[cacheKey] {
            corrVariantCache.touch(cacheKey)
            return cached
        }
        let chars = Array(span)
        let n = chars.count
        var out: [String] = []
        var seen = MergeTable<String, Bool>(
            policy: .firstWins)
        func add(_ candidate: [Character]) {
            let text = String(candidate)
            if text != span,
               Self.syllables.contains(text),
               seen.offer(text, true) {
                out.append(text)
            }
        }
        for i in 0..<n {
            for ch in QwertyNeighbours.table[chars[i]] ?? "" {
                var sub = chars
                sub[i] = ch
                add(sub)
            }
            if "aeiou".contains(chars[i]) {
                for ch in "aeiou" where ch != chars[i] {
                    var sub = chars
                    sub[i] = ch
                    add(sub)
                }
            }
            var deleted = chars
            deleted.remove(at: i)
            add(deleted)
            if i + 1 < n {
                var swapped = chars
                swapped.swapAt(i, i + 1)
                add(swapped)
            }
        }
        for i in 0...n {
            for ch in "aeiou" {
                var inserted = chars
                inserted.insert(ch, at: i)
                add(inserted)
            }
        }
        for variant in typoFinalVariants(span)
        where seen.offer(variant, true) {
            out.append(variant)
        }
        corrVariantCache[cacheKey] = out
        return out
    }

    /// Segmentable head + unfinished-syllable tail is
    /// the normal mid-word state, not an illegal
    /// segment. Long buffers suppress correction
    /// outright; word-length buffers suppress when the
    /// completed head already reads as an exact word.
    private func typingInProgress(
        _ buf: String, exactFull: Bool
    ) -> Bool {
        let n = buf.count
        for i in 1..<n {
            let tail = String(buf.suffix(n - i))
            guard Self.syllablePrefixes.contains(tail),
                  !Self.syllables.contains(tail)
            else { continue }
            let head = String(buf.prefix(i))
            guard isSegmentable(head) else { continue }
            if n >= 9 || exactFull
                || segmentations(head).contains(where: {
                    !byPinyin($0.joined(separator: " "),
                              limit: 1).isEmpty
                }) {
                return true
            }
        }
        return false
    }

    /// All ways to split `buf` into legal syllables,
    /// fewest syllables first (xian -> [xian], [xi, an]).
    private func segmentations(_ buf: String,
                               maxSyllables: Int = 8,
                               cap: Int = 32) -> [[String]] {
        let chars = Array(buf)
        // Reachability prune: positions that cannot reach
        // the end by legal syllables produce no complete
        // segmentation, so walking them is pure churn
        // (dead-end buffers re-walked the same branches
        // on every lane). Output set and order are
        // identical; this also makes a large
        // maxSyllables safe for the sidebar/preview.
        var canReachEnd = [Bool](
            repeating: false, count: chars.count + 1)
        canReachEnd[chars.count] = true
        if !chars.isEmpty {
            for pos in stride(from: chars.count - 1,
                              through: 0, by: -1) {
                var length = 1
                while length <= min(6, chars.count - pos) {
                    if canReachEnd[pos + length],
                       Self.isSyllable(chars, pos, length) {
                        canReachEnd[pos] = true
                        break
                    }
                    length += 1
                }
            }
        }
        var out: [[String]] = []
        // acc in place: acc + [x] copied per DP node.
        var acc: [String] = []
        func walk(_ pos: Int) {
            if out.count >= cap * 4 || acc.count > maxSyllables {
                return
            }
            if pos == chars.count {
                if !acc.isEmpty { out.append(acc) }
                return
            }
            var length = min(6, chars.count - pos)
            while length >= 1 {
                if canReachEnd[pos + length],
                   Self.isSyllable(chars, pos, length) {
                    acc.append(String(
                        chars[pos..<(pos + length)]))
                    walk(pos + length)
                    acc.removeLast()
                }
                length -= 1
            }
        }
        walk(0)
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
                               cap: Int = 48) -> [[Token]] {
        let chars = Array(buf)
        var out: [[Token]] = []
        var acc: [Token] = []
        func walk(_ pos: Int) {
            if out.count >= cap * 4 || acc.count > maxTokens {
                return
            }
            if pos == chars.count {
                if !acc.isEmpty { out.append(acc) }
                return
            }
            var length = min(6, chars.count - pos)
            while length >= 1 {
                if Self.isSyllable(chars, pos, length) {
                    acc.append(Token(
                        text: String(
                            chars[pos..<(pos + length)]),
                        isFullSyllable: true))
                    walk(pos + length)
                    acc.removeLast()
                }
                length -= 1
            }
            if Self.isDigraph(chars, pos) {
                acc.append(Token(
                    text: String(chars[pos..<(pos + 2)]),
                    isFullSyllable: false))
                walk(pos + 2)
                acc.removeLast()
            }
            if Self.initialLetters.contains(chars[pos]) {
                acc.append(Token(text: String(chars[pos]),
                                 isFullSyllable: false))
                walk(pos + 1)
                acc.removeLast()
            }
        }
        walk(0)
        // Full count precomputed, not per compare.
        // Sort/truncate in place, one final map.
        var scored: [([Token], Int)] = []
        scored.reserveCapacity(out.count)
        for tokens in out {
            scored.append((tokens,
                tokens.filter(\.isFullSyllable).count))
        }
        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.count < $1.0.count
        }
        if scored.count > cap {
            scored.removeLast(scored.count - cap)
        }
        return scored.map { $0.0 }
    }

    private static func normalized(_ buffer: String) -> String {
        buffer.lowercased()
            .replacingOccurrences(of: "'", with: "")
    }

    /// Composing preview segmentation: syllables separated
    /// by spaces (ni hao). A pure-initials buffer splits
    /// into initial units with zh/ch/sh whole (rsh ->
    /// "r sh", ren-shi; the r|s|h reading stays a
    /// candidate parse, see unitParseKeys). Other
    /// non-segmentable buffers (typos, mixed) stay raw.
    func preview(for buffer: String) -> String {
        let buf = Self.normalized(buffer)
        if let seg = segmentations(
            buf, maxSyllables: 36, cap: 1).first {
            return seg.joined(separator: " ")
        }
        if !buf.contains(where: { "aeiou".contains($0) }) {
            return Self.initialUnits(buf)
                .joined(separator: " ")
        }
        return buffer
    }

    /// Cloud LLM sentence admission (2026-12-17):
    /// a returned sentence was inserted at rank 2
    /// with full coverage and no reading check, so
    /// a sentence that does not read as the typed
    /// buffer could sit over every local candidate
    /// (coverage discipline promotes full rows).
    /// Admit only when every character has a
    /// dictionary reading matching the buffer
    /// syllable at its position (polyphonic chars
    /// match any reading; quanpin buffers match any
    /// segmentation with the sentence's syllable
    /// count; a pure-initials buffer matches
    /// reading initials). Trailing punctuation is
    /// ignored; embedded ASCII rejects. No
    /// dictionary = no evidence, admit (the strip
    /// shows the import prompt anyway). Runs once
    /// per returned sentence, never per key: one
    /// indexed word lookup per character, cached.
    func sentenceAligns(_ sentence: String,
                        buffer: String,
                        boundaries: [Int]? = nil) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let chars = Array(sentence).filter {
            !$0.isWhitespace
        }
        let han = chars.filter { ch in
            ch.unicodeScalars.first.map {
                (0x3400...0x9FFF).contains($0.value)
            } ?? false
        }
        guard !han.isEmpty,
              han.count == chars.count
                  || chars.dropFirst(han.count)
                      .allSatisfy({
                          "。！？，、；：…—".contains($0)
                      }),
              Array(chars.prefix(han.count)) == han
        else { return false }
        if !dbChecked { openDictionaryIfNeededLocked() }
        guard DictionaryDB.shared.isOpen else {
            return true
        }
        var readings: [Set<String>] = []
        for ch in han {
            let rows = query(
                condition: "word = ?",
                binds: [.text(String(ch))], limit: 32,
                cacheKey: QueryKey(
                    kind: 9, arg: String(ch),
                    limit: 32, syllables: 0))
            let set = Set(rows.compactMap { row in
                row.pinyin.split(separator: " ").count == 1
                    ? row.pinyin.replacingOccurrences(
                        of: "ü", with: "v")
                    : nil
            })
            if set.isEmpty { return false }
            readings.append(set)
        }
        func matches(_ syllables: [String]) -> Bool {
            syllables.count == readings.count
                && zip(syllables, readings).allSatisfy {
                    $1.contains($0)
                }
        }
        let buf = Self.normalized(buffer)
        if let boundaries, boundaries.count >= 2 {
            let syllables = zip(boundaries,
                                boundaries.dropFirst())
                .map { String(Array(buf)[$0..<$1]) }
            return matches(syllables)
        }
        let segs = segmentations(
            buf, maxSyllables: han.count, cap: 32)
        if !segs.isEmpty {
            return segs.contains(where: matches)
        }
        // Pure-initials buffer: reading initials
        // (zh/ch/sh collapse to z/c/s in the
        // initials column) must spell the buffer.
        guard buf.count == han.count else {
            return false
        }
        return zip(Array(buf), readings).allSatisfy {
            letter, set in
            set.contains { $0.first == letter }
        }
    }

    private static func isDigraph(
        _ chars: [Character], _ i: Int) -> Bool {
        i + 1 < chars.count && chars[i + 1] == "h"
            && (chars[i] == "z" || chars[i] == "c"
                || chars[i] == "s")
    }

    /// Greedy initial-unit split preferring zh/ch/sh
    /// digraphs: rsh -> [r, sh], zhsh -> [zh, sh],
    /// yhl -> [y, h, l].
    private static func initialUnits(
        _ buf: String
    ) -> [String] {
        let chars = Array(buf)
        var units: [String] = []
        var i = 0
        while i < chars.count {
            if Self.isDigraph(chars, i) {
                units.append(String(chars[i...i + 1]))
                i += 2
            } else {
                units.append(String(chars[i]))
                i += 1
            }
        }
        return units
    }

    /// All initial-unit parses containing a zh/ch/sh
    /// digraph, as initials-column keys (rsh -> ["rs"]):
    /// the dictionary stores one first letter per
    /// syllable, so ren-shi typed r+sh must look up rs.
    /// Without this lane the buffer read as three
    /// initials and beam compositions （入世后） buried
    /// the real words （认识/人数/人说）.
    private func unitParseKeys(_ buf: String) -> [String] {
        let chars = Array(buf)
        var out: [String] = []
        func walk(_ pos: Int, _ key: String,
                  _ digraph: Bool, _ units: Int) {
            if pos == chars.count {
                if digraph, units >= 2 { out.append(key) }
                return
            }
            if Self.isDigraph(chars, pos) {
                walk(pos + 2, key + String(chars[pos]),
                     true, units + 1)
            }
            if Self.initialLetters.contains(chars[pos])
                || "aeo".contains(chars[pos]) {
                walk(pos + 1, key + String(chars[pos]),
                     digraph, units + 1)
            }
        }
        walk(0, "", false, 0)
        return out
    }

    /// Expand-panel sidebar entries: one per syllable of
    /// the best segmentation, with cumulative consumed
    /// letter counts. A single syllable still gets its
    /// entry （全部 + yi, like the shuangpin sidebar's
    /// 全部 + pair label); the old seg.count > 1 guard
    /// left single-syllable buffers with a bare 全部.
    /// Long compositions segment past the candidate
    /// lanes' 8-syllable cap (36 letters max). Empty
    /// only when the buffer does not split at all
    /// (jianpin); the controller then labels per letter
    /// through the same sidebar mechanism.
    func segmentBoundaries(
        for buffer: String
    ) -> [(title: String, consumed: Int)] {
        let buf = Self.normalized(buffer)
        guard let seg = segmentations(
            buf, maxSyllables: 36, cap: 1).first
        else { return [] }
        var out: [(title: String, consumed: Int)] = []
        var consumed = 0
        for syllable in seg {
            consumed += syllable.count
            out.append((syllable, consumed))
        }
        return out
    }

    // MARK: - Fuzzy pinyin （模糊音）

    /// Swap tables shared by the three fuzzy lanes
    /// (each rebuilt its literal per call before).
    private static let fuzzyInitialSwaps:
        [(String, String, String)] = [
        ("zh_z", "zh", "z"), ("ch_c", "ch", "c"),
        ("sh_s", "sh", "s"), ("l_n", "l", "n"),
        ("f_h", "f", "h"), ("r_l", "r", "l"),
    ]
    private static let fuzzyFinalSwaps:
        [(String, String, String)] = [
        ("an_ang", "an", "ang"), ("en_eng", "en", "eng"),
        ("in_ing", "in", "ing"),
    ]
    /// Final-equivalence swaps for the typo probe
    /// (correction intent, not a user fuzzy option):
    /// same swap-table mechanism, wider final set.
    private static let typoFinalSwaps:
        [(String, String, String)] = [
        ("un_uan", "un", "uan"),
        ("ian_iang", "ian", "iang"),
        ("uan_uang", "uan", "uang"),
        ("ong_iong", "ong", "iong"),
        ("an_ang", "an", "ang"), ("en_eng", "en", "eng"),
        ("in_ing", "in", "ing"),
    ]

    /// One fuzzy-swap mechanism for every fuzzy
    /// lane (was three hand copies): one substitution
    /// step, first-wins dedupe, validation passed in.
    private func fuzzySwapVariants(
        _ text: String,
        finalSwaps: [(String, String, String)]? = nil,
        validate: (String) -> Bool
    ) -> [String] {
        // finalSwaps non-nil = typo-probe mode: swaps
        // run regardless of the user's fuzzy options
        // and need a non-empty stem (a bare final
        // syllable swapping whole is not a typo).
        guard finalSwaps != nil || !currentFuzzy.isEmpty,
              !text.isEmpty else {
            return []
        }
        var out: [String] = []
        var seen = MergeTable<String, Bool>(
            policy: .firstWins)
        func add(_ candidate: String) {
            if candidate != text, validate(candidate),
               seen.offer(candidate, true) {
                out.append(candidate)
            }
        }
        for (id, a, b) in Self.fuzzyInitialSwaps
        where finalSwaps == nil
            && currentFuzzy.contains(id) {
            if text.hasPrefix(a) {
                add(b + text.dropFirst(a.count))
            } else if text.hasPrefix(b) {
                add(a + text.dropFirst(b.count))
            }
        }
        for (id, a, b) in finalSwaps ?? Self.fuzzyFinalSwaps
        where finalSwaps != nil
            || currentFuzzy.contains(id) {
            if text.hasSuffix(b),
               finalSwaps == nil || text.count > b.count {
                add(String(text.dropLast(b.count)) + a)
            } else if text.hasSuffix(a),
                      finalSwaps == nil
                          || text.count > a.count {
                add(String(text.dropLast(a.count)) + b)
            }
        }
        return out
    }

    /// Final-equivalence syllables for the typo probe,
    /// legal only, one swap per syllable.
    private func typoFinalVariants(
        _ syllable: String
    ) -> [String] {
        fuzzySwapVariants(
            syllable, finalSwaps: Self.typoFinalSwaps) {
            Self.syllables.contains($0)
        }
    }

    /// Fuzzy-equivalent syllables, legal only.
    /// (Jianpin zh/ch/sh folding is separate.)
    private func fuzzyVariants(_ syllable: String) -> [String] {
        fuzzySwapVariants(syllable) {
            Self.syllables.contains($0)
        }
    }

    /// Fuzzy tail variants: no legality requirement.
    private func fuzzyTailVariants(_ tail: String) -> [String] {
        fuzzySwapVariants(tail) { !$0.isEmpty }
    }

    /// Initials keys under letter fuzzy swaps
    /// (l/n, f/h, r/l), bounded at 8, first-wins.
    private func fuzzyInitialKeys(
        _ initials: String
    ) -> [String] {
        var keys = [initials]
        guard !currentFuzzy.isEmpty else { return keys }
        var seen = MergeTable<String, Bool>(
            policy: .firstWins)
        seen.offer(initials, true)
        for (id, a, b) in Self.fuzzyInitialSwaps.suffix(3)
        where currentFuzzy.contains(id) {
            for key in keys {
                for (index, letter) in key.enumerated()
                where letter == a.first!
                    || letter == b.first! {
                    var chars = Array(key)
                    chars[index] = letter == a.first!
                        ? b.first! : a.first!
                    let variant = String(chars)
                    if seen.offer(variant, true) {
                        keys.append(variant)
                    }
                }
            }
            keys = Array(keys.prefix(8))
        }
        return keys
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
        var seen = MergeTable<[String], Bool>(
            policy: .firstWins)
        return frontier.filter {
            seen.offer($0.seg, true)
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
        if currentFuzzy.isEmpty {
            // Constraint pushdown (1.0.8 qp-span/beam
            // p95 30.7/25.1): full tokens are exact
            // syllables, initial tokens syllable
            // prefixes, so one GLOB over the stored
            // pinyin expresses the whole mixed
            // constraint. The fetch window is unchanged
            // (top 300 daily / 20 addon initials rows --
            // unbounded GLOB recall floods mixed garbage
            // from below the window, audit mixed test
            // top1 58 -> 56); SQLite filters inside the
            // window in C and only matches materialise,
            // where the old path built 320 Row structs
            // and scanned them in Swift per
            // tokenization, dozens per keystroke. Same
            // shared query/template/cache mechanism as
            // every other lane. Audit-identical result
            // set (eval_audit diff empty).
            let pattern = tokens.map {
                $0.isFullSyllable ? $0.text : $0.text + "[^ ]*"
            }.joined(separator: " ")
            // One partial token (the dangling shape is
            // the common case): enumerate its syllable
            // completions and probe exact pinyins with
            // the window's score floor as cap, keeping
            // recall identical (floor ties may add
            // rows, never drop; limit-boundary ties may
            // swap an equal-score row). The pinyin
            // range form scanned the whole prefix
            // range per cold key (see
            // queryExactPinyins); the GLOB window below
            // remains for multi-partial parses.
            let partials = tokens.indices.filter {
                !tokens[$0].isFullSyllable
            }
            let exacts: [String]? =
                tokens.count >= 2 && partials.count == 1
                ? Self.exactPinyins(
                    tokens.map(\.text),
                    partialAt: partials[0])
                : nil
            var out: [SpanWord] = []
            let ceiling = EngineConstants.dailyScoreCeiling
            let filter = syllableCondition(
                tokens.count,
                initialsKeyLength: initials.count)
            // Partial-last is the dangling-tail shape:
            // the tail lane probes the identical exact
            // set later in the same keystroke (kind
            // 3/4, arg = tokens joined, daily limit 48
            // floor 0). Fetch that shared shape here
            // and apply the window floor in Swift --
            // rows passing the floor are a prefix of
            // the score order, so the top-`limit`
            // passing rows sit inside the shared fetch
            // (daily 48 >= limit, addon 24 >= limit)
            // and recall is unchanged; the tail lane
            // then cache-hits instead of re-probing
            // (qp-tail p95 2.48 of pure repeat SQL in
            // the 1.0.58 log). Partial elsewhere keeps
            // the floored probe under its own kinds.
            let sharedTail = partials.count == 1
                && partials[0] == tokens.count - 1
            for (kind, band, window) in [
                (UInt8(6), "score <= \(ceiling)", 300),
                (UInt8(7), "score > \(ceiling)", 20),
            ] {
                if let exacts {
                    // Dangling attribution (1.0.60 log:
                    // avg 7.89 three batches unmoved
                    // while warm offline SQL sums
                    // ~0.5ms): split floor / exact
                    // probe / char prefetch so the
                    // next log shows where device
                    // time actually sits.
                    let floorT0 = CFAbsoluteTimeGetCurrent()
                    let floorOpt = windowFloor(
                        initials: initials,
                        band: band, window: window)
                    statMs["qp-dangle-floor", default: 0]
                        += (CFAbsoluteTimeGetCurrent()
                            - floorT0) * 1000
                    guard let floor = floorOpt
                    else {
                        stat("qpExactBandEmpty")
                        continue
                    }
                    let fetchLimit = sharedTail
                        ? (window == 300
                            ? Self.tailFetchLimit : 24)
                        : limit
                    let exactT0 = CFAbsoluteTimeGetCurrent()
                    let exactRows = queryExactPinyins(
                        exacts, band: band,
                        floor: sharedTail ? 0 : floor,
                        limit: fetchLimit,
                        cacheKey: QueryKey(
                            kind: sharedTail
                                ? (window == 300 ? 3 : 4)
                                : kind,
                            arg: sharedTail
                                ? tokens.map(\.text)
                                    .joined(separator: " ")
                                : pattern,
                            limit: fetchLimit,
                            syllables: tokens.count))
                    statMs["qp-dangle-exact", default: 0]
                        += (CFAbsoluteTimeGetCurrent()
                            - exactT0) * 1000
                    // Rows materialised per probe: with
                    // the stage ms this separates scan
                    // cost from join page touches (the
                    // range form scanned up to 5841
                    // index rows for shi j yet device
                    // avg matched the IN form, so cold
                    // pages, not scan CPU, dominate).
                    stat("qpDangleExactRows",
                         exactRows.count)
                    for row in exactRows
                    where row.score >= floor {
                        out.append(SpanWord(
                            word: row.word, score: row.freq,
                            syllables: tokens.count,
                            lowEvidence: row.freqIsNeutral,
                            evidence: row.freq))
                        if out.count >= limit { return out }
                    }
                    continue
                }
                // Window subquery carries the columns
                // and GLOB filters outside it: the old
                // rowid IN form materialised the window
                // rowids, then re-fetched each row by
                // rowid to test GLOB. Same window, same
                // recall, one scan.
                for row in query(
                    condition: "pinyin GLOB ?",
                    binds: [.text(initials)] + filter.binds
                        + [.int(window), .text(pattern)],
                    limit: limit,
                    cacheKey: QueryKey(
                        kind: kind, arg: pattern,
                        limit: limit,
                        syllables: tokens.count),
                    from: "(SELECT code, pinyin, word, score"
                        + " FROM entries"
                        + " WHERE initials = ? AND \(band)"
                        + filter.sql
                        + " ORDER BY score DESC LIMIT ?)") {
                    out.append(SpanWord(
                        word: row.word, score: row.freq,
                        syllables: tokens.count,
                        lowEvidence: row.freqIsNeutral,
                        evidence: row.freq))
                    if out.count >= limit { return out }
                }
            }
            return out
        }
        // Fuzzy initials (l/n, f/h, r/l) fetch their
        // variant initials keys too, bounded at 8 keys;
        // zh/ch/sh already share the z/c/s initials key.
        let initialsKeys = fuzzyInitialKeys(initials)
        let fetchLimit = initialsKeys.count > 1 ? 150 : 300
        var out: [SpanWord] = []
        // Dedupe only exists for fuzzy variant keys; the
        // single-key path (fuzzy off, the default) cannot
        // see a row twice across the daily/addon pages
        // (score bands are disjoint).
        var seenRows = MergeTable<String, Bool>(
            policy: .firstWins)
        for key in initialsKeys {
            var stop = false
            forEachInitialsRow(key, limit: fetchLimit,
                               syllables: tokens.count) { row in
                if initialsKeys.count > 1,
                   !seenRows.offer(
                       row.word + "\u{1}" + row.pinyin,
                       true) {
                    return true
                }
                // Walk the stored pinyin by spaces: the
                // split() array was allocated per row
                // scanned (hundreds per keystroke).
                // Syllable count is SQL-filtered to
                // tokens.count.
                var subs = 0
                var ok = true
                var rest = row.pinyin[...]
                for token in tokens {
                    let syllable: Substring
                    if let space = rest.firstIndex(of: " ") {
                        syllable = rest[..<space]
                        rest = rest[rest.index(after: space)...]
                    } else {
                        syllable = rest
                    }
                    if token.isFullSyllable {
                        if syllable == token.text[...] {
                            continue
                        } else if !currentFuzzy.isEmpty,
                                  fuzzyVariants(token.text)
                            .contains(String(syllable)) {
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
                        syllables: tokens.count,
                        lowEvidence: row.freqIsNeutral,
                        subs: subs, evidence: row.freq))
                    if out.count >= limit {
                        stop = true
                        return false
                    }
                }
                return true
            }
            if stop { break }
        }
        return out
    }

    /// Dictionary words matching exactly this typed span.
    /// Lanes: exact syllables, jianpin initials, mixed
    /// tokens, single bare initial (beam only, heavily
    /// penalised).
    private func spanWords(_ span: String, forBeam: Bool,
                           allowInitials: Bool,
                           knownSeg: [String]? = nil,
                           comp2: Bool = true)
        -> [SpanWord] {
        // Both depths cache in the same edge cache (mode
        // in the key: limits and result caps differ).
        // The non-beam depth used to recompute on every
        // keystroke -- whole buffer plus up to two
        // longest-prefix spans, whose spans are exactly
        // the previous keystrokes' whole buffers -- so
        // tokenizations/mixed scans ran ~3x per key with
        // no reuse. Same HalfEvictingCache byte quota
        // and trim wiring as beam edges; dictionary
        // swap clears it (openDictionaryIfNeededLocked).
        let cacheKey = EdgeKey(
            span: span, allowInitials: allowInitials,
            forBeam: forBeam, fuzzyKey: currentFuzzyKey,
            knownSeg: knownSeg, comp2: comp2)
        if let cached = edgeCache[cacheKey] {
            edgeCache.touch(cacheKey)
            stat("qpEdgeHit")
            return cached
        }
        stat("qpEdgeMiss")
        let spanT0 = CFAbsoluteTimeGetCurrent()
        let (result, legal) = spanWordsMiss(
            span, forBeam: forBeam,
            allowInitials: allowInitials,
            knownSeg: knownSeg, comp2: comp2,
            cacheKey: cacheKey)
        let spanMs = (CFAbsoluteTimeGetCurrent()
            - spanT0) * 1000
        stat(legal ? "qpSpanLegal" : "qpSpanDangling")
        statMs[legal ? "qp-span-legal"
               : "qp-span-dangling", default: 0] += spanMs
        return result
    }

    /// spanWords miss body; legal = segments
    /// into syllables, dangling = unfinished tail.
    private func spanWordsMiss(
        _ span: String, forBeam: Bool,
        allowInitials: Bool,
        knownSeg: [String]?,
        comp2: Bool,
        cacheKey: EdgeKey
    ) -> ([SpanWord], Bool) {
        var best = MergeTable<String, SpanWord>(
            policy: .maxWins) { $0.score > $1.score }
        best.reserveCapacity(forBeam ? 48 : 128)
        func offer(_ word: String, _ score: Int,
                   _ syllables: Int, _ coverage: Int = 0,
                   _ lowEvidence: Bool = false,
                   _ subs: Int = 0, _ evidence: Int = 0) {
            best.offer(word, SpanWord(
                word: word, score: score,
                syllables: syllables, coverage: coverage,
                lowEvidence: lowEvidence, subs: subs,
                evidence: evidence))
        }
        let limit = forBeam ? 12 : 60
        var fuzzyQueries = 0
        // Known syllable boundaries (decoded
        // shuangpin / nine-grid): the segmentation is
        // evidence, not a search problem -- only that
        // parse runs, no alternate splits and no
        // initials/mixed guesses over full syllables
        // (a dangling initial tail keeps its mixed
        // lane below).
        let spanSegs: [[String]]
        if let knownSeg {
            spanSegs = knownSeg.allSatisfy {
                Self.syllables.contains($0)
            } ? [knownSeg] : []
        } else {
            spanSegs = segmentations(
                span, maxSyllables: forBeam ? 3 : 8,
                cap: forBeam ? 8 : 32)
        }
        // No initials/mixed/single lane without
        // allowInitials, and no exact lane without a
        // segmentation: the result is empty by
        // construction. Cache the empty result so
        // repeat probes stay one hash lookup.
        if !allowInitials, spanSegs.isEmpty {
            if !cacheBypass { edgeCache[cacheKey] = [] }
            return ([], false)
        }
        // Collect exact rows first so exactCompBonus
        // char scores batch-prefetch (see
        // prefetchCharScores); offer order and scores
        // otherwise unchanged.
        var exactRows: [(Row, Int, Int)] = []
        for seg in spanSegs {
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
                    exactRows.append((row, seg.count, subs))
                }
            }
        }
        if forBeam {
            prefetchCharScores(
                forWords: exactRows.map { $0.0.word })
        }
        for (row, segCount, subs) in exactRows {
            // freq is an overlay binary search per
            // access; compute once per row (was 3x
            // plus the neutral probe).
            let freq = row.freq
            var bonus = (segCount >= 2 && !forBeam)
                ? Self.exactMultiBonus : 0
            if forBeam, segCount >= 2, subs == 0 {
                bonus += exactCompBonus(
                    word: row.word, dailyScore: freq,
                    comp2: comp2)
            }
            offer(row.word,
                  freq + bonus
                      + Self.offFuzzy * subs,
                  segCount, span.count,
                  row.freqIsNeutral, subs, freq)
        }
        let initialsMaxSpan = forBeam
            ? Self.beamInitialsMaxSpan : 10
        if allowInitials, knownSeg == nil,
           span.count >= 2, span.count <= initialsMaxSpan {
            let ambiguity: Int
            // Whole-buffer exact lane only: beam
            // composition edges must not be taxed
            // for a crowded sub-span key.
            if Self.initialsAmbiguityWeight != 0,
               !forBeam {
                let count = max(
                    1, initialsRowCount(span))
                ambiguity = -Int(
                    Double(Self.initialsAmbiguityWeight)
                        * (log2(Double(count)) - 6))
            } else {
                ambiguity = 0
            }
            // Fetch depth 48 (was 120): rows past ~48
            // by score never survived the result cap
            // after composition bonus. Audit fit mixed
            // top16 195 -> 200, lowfreq +1, short-
            // jianpin/composition identical; test mixed
            // top16 210 -> 217, others identical
            // (2026-12-16 qp compute batch; the two-
            // letter low-band page keyed on limit>=120
            // no longer fires here, sweep included it).
            // Collect first so compositionBonus char
            // scores batch-prefetch (see
            // prefetchCharScores); offer order and
            // scores unchanged.
            var initialsRows: [Row] = []
            forEachInitialsRow(span, limit: 48,
                               syllables: span.count) { row in
                initialsRows.append(row)
                return true
            }
            prefetchCharScores(
                forWords: initialsRows.map(\.word))
            for row in initialsRows {
                let freq = row.freq
                if forBeam, span.count >= 5,
                   freq < Self.beamInitialsFloor {
                    continue
                }
                offer(row.word, freq
                      + compositionBonus(
                          word: row.word,
                          dailyScore: freq,
                          percent: Self.charBlendInitials)
                      + Self.offInitials + ambiguity,
                      span.count, 0, row.freqIsNeutral,
                      0, freq)
            }
        }
        if allowInitials, span.count <= (forBeam ? 16 : 20) {
            var seen = Set<[String]>()
            let tokenParses: [[Token]] = knownSeg.map {
                [$0.map {
                    Token(text: $0,
                          isFullSyllable:
                            Self.syllables.contains($0))
                }]
            } ?? tokenizations(
                span, maxTokens: forBeam ? 4 : 6)
            // Collect across parses first so char
            // scores batch-prefetch once per span
            // (quanpin tokenizations offer the same
            // characters parse after parse).
            var mixedOffers: [(SpanWord, Int, Int)] = []
            for tokens in tokenParses {
                guard tokens.count >= 2 else { continue }
                let full = tokens.filter(\.isFullSyllable).count
                // Pure lanes handled above.
                guard full > 0, full < tokens.count else { continue }
                guard seen.insert(tokens.map(\.text)).inserted
                else { continue }
                let fullLetters = tokens
                    .filter(\.isFullSyllable)
                    .reduce(0) { $0 + $1.text.count }
                // A span that splits cleanly into
                // syllables is full-pinyin intent; the
                // bare-initial reading (shuozhe ->
                // s+huo+zhe 生活着 over exact 说着） is
                // a weaker guess per initial token.
                let guessCount = tokens
                    .filter { !$0.isFullSyllable }.count
                let guessPenalty: Int
                if !spanSegs.isEmpty {
                    guessPenalty = Self.guessSegPenalty
                        * guessCount
                } else if fullLetters >= 2 {
                    guessPenalty = Self.guessNonsegPenalty
                        * guessCount
                } else {
                    guessPenalty = 0
                }
                // Mixed fetch cap 24 (was lane limit
                // 60 whole-word): same sweep as the
                // initials fetch depth above.
                for word in mixedWords(
                    tokens, limit: min(limit, 24)) {
                    mixedOffers.append(
                        (word, fullLetters, guessPenalty))
                }
            }
            let charT0 = CFAbsoluteTimeGetCurrent()
            prefetchCharScores(
                forWords: mixedOffers.map { $0.0.word })
            statMs["qp-dangle-char", default: 0]
                += (CFAbsoluteTimeGetCurrent()
                    - charT0) * 1000
            for (word, fullLetters, guessPenalty)
                in mixedOffers {
                offer(word.word, word.score
                      + compositionBonus(
                          word: word.word,
                          dailyScore: word.score,
                          percent: Self.charBlendMixed)
                      + Self.offMixed - guessPenalty,
                      word.syllables, fullLetters,
                      word.lowEvidence, word.subs,
                      word.evidence)
            }
        }
        if forBeam, allowInitials, span.count == 1,
           let letter = span.first,
           Self.initialLetters.contains(letter) {
            // Top chars by frequency across BOTH pages:
            // fetch order is daily page then addon page,
            // and the commonest chars （的 7886, 是 7497,
            // 我 7470, 一 7547) sit in the addon page --
            // taking the first 6 fetched excluded them
            // from every jianpin beam composition
            // (wmd could not compose 我们的 at all).
            var chars = MergeTable<
                String, (String, Int, Bool)>(
                policy: .maxWins) { $0.1 > $1.1 }
            for row in byInitials(span, limit: 200,
                                  wordLength: 1) {
                chars.offer(row.word,
                            (row.word, row.freq,
                             row.freqIsNeutral))
            }
            var charRows = chars.values
            charRows.sort { $0.1 > $1.1 }
            for (word, freq, low) in charRows.prefix(6) {
                offer(word, freq + Self.offSingleInitial,
                      1, 0, low, 0, freq)
            }
        }
        var result = best.values
        result.sort { $0.score > $1.score }
        let resultCap = forBeam ? 24 : 120
        if Self.lowBandReserve > 0, !forBeam,
           result.count > resultCap {
            // Reserved slots for the low band: fetched
            // band rows still sat below the result cap
            // on crowded two-letter keys.
            let head = Array(result.prefix(
                resultCap - Self.lowBandReserve))
            let tail = Array(result.dropFirst(
                resultCap - Self.lowBandReserve))
            var chosen = Array(tail.filter {
                $0.score <= Self.lowBandReserveMaxScore
            }.prefix(Self.lowBandReserve))
            if chosen.count < Self.lowBandReserve {
                let chosenWords = Set(chosen.map(\.word))
                chosen += tail.filter {
                    !chosenWords.contains($0.word)
                }.prefix(
                    Self.lowBandReserve - chosen.count)
            }
            result = head + chosen
        } else if forBeam, result.count > resultCap {
            // Exact-char reserve beyond the score cap
            // (see beamEdgeCharReserve).
            let head = Array(result.prefix(resultCap))
            let have = Set(head.map(\.word))
            // True +8 beyond the cap: filter out chars
            // already in the head BEFORE taking 8 (taking
            // the top 8 exact chars first reserved only
            // the ones the cap had already kept).
            let reserve = result.filter {
                $0.syllables == 1 && $0.word.count == 1
                    && $0.coverage >= span.count
                    && !have.contains($0.word)
            }.prefix(Self.beamEdgeCharReserve)
            result = head + reserve
        } else {
            result = Array(result.prefix(resultCap))
        }
        if !cacheBypass { edgeCache[cacheKey] = result }
        return (result, !spanSegs.isEmpty)
    }

    /// Gram collocation bonus for appending `word` after
    /// `last`: whole joined pair (3/4 chars) plus
    /// half-weight last-char suffix pair for boundary
    /// straddles, max not stacked -- same shape as the
    /// shuangpin beam. Nil fragment (gram not installed)
    /// means no evidence either way: bonus 0, behaviour
    /// unchanged. Probe budget: shared pair-memo hits
    /// and GramModel fragment-cache hits are free; only
    /// pairs that would probe the mmap count, capped
    /// per candidates() call (13PM).
    private func pairBonus(
        last: String, word: String,
        corrected: Bool = false
    ) -> Int {
        guard !last.isEmpty, !word.isEmpty else { return 0 }
        // Corrected paths pay no unattested penalty:
        // the fragment table is sparse and absence is
        // weak evidence against a correction that
        // already pays the intercept penalty. The
        // shaper is part of the shared memo key, so
        // clean and corrected bonuses stay separate.
        let shaper = GramPairShaper(
            threshold: Self.gramThreshold,
            weight: Self.gramWeight, cap: Self.gramCap,
            penalty: corrected ? 0 : Self.gramPenalty,
            suffixHalf: true)
        let missKey = GramMissKey(
            last: last, word: word, corrected: corrected)
        if gramBudgetMiss.contains(missKey) { return 0 }
        // Shared shaped-pair memo (GramModel, both
        // modes): hits are free against the budget.
        if let memo = GramModel.shared.cachedPairBonus(
            shaper, last: last, word: word) {
            return memo
        }
        if corrected {
            guard gramCorrProbesUsed
                < Self.gramCorrProbeBudget else {
                if gramBudgetMiss.count < 4096 {
                    gramBudgetMiss.insert(missKey)
                }
                return 0
            }
            gramCorrProbesUsed += 1
        } else {
            guard gramProbesUsed
                < Self.gramProbeBudget else {
                if gramBudgetMiss.count < 4096 {
                    gramBudgetMiss.insert(missKey)
                }
                return 0
            }
            gramProbesUsed += 1
        }
        // Nil = gram unavailable: do not memoize the 0,
        // or pairs probed before install stay 0 after
        // it lands (GramModel.pairBonus discipline).
        return GramModel.shared.pairBonus(
            shaper, last: last, word: word) ?? 0
    }

    // MARK: - Beam sentence composition

    private struct BeamState {
        let total: Int
        let words: Int
        let syllables: Int
        let last: String
        let bonusTaken: Int
        /// Normalised score, computed once at creation:
        /// the prune sort used to recompute it per
        /// comparison (bucket ~576 states, sort ~9
        /// comparisons each, per (pos, end) pair).
        let norm: Int
        /// Parent-pointer text: expansions used to
        /// concatenate the whole sentence text per state
        /// (~576 states x 14 ends x n positions of
        /// growing strings per keystroke -- the beam's
        /// share of arena churn). Text is reconstructed
        /// only for kept states (prune dedupe + output);
        /// parent positions are final before expansion
        /// from them, so indices stay valid.
        let parentPos: Int
        let parentIdx: Int
        let word: String
        /// Weakest-component evidence flag: any
        /// neutral-floor edge taints the composition.
        let lowEvidence: Bool
        let textCount: Int
        let prefix2: String
        /// FNV-1a over composed text, continued from
        /// parent (boundaries not mixed: same text via
        /// any segmentation hashes alike). Prune dedupe
        /// used to join full text per passing state.
        let textHash: UInt64
        /// Corrected path (one corrected edge taken),
        /// as in the shuangpin beam state.
        let corrected: Bool
        /// Typed letters matched as full syllables
        /// along the path; corrected admission floor.
        let evidence: Int
    }

    private static func beamTextHash(
        _ parent: UInt64, _ word: String) -> UInt64 {
        var hash = parent
        for byte in word.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return hash
    }

    private static func beamNormalised(
        total: Int, words: Int, syllables: Int,
        bonusTaken: Int
    ) -> Int {
        // Syllable-count prior: for the same typed string,
        // jin-tian beats jin-ti-an; without it
        // high-frequency single chars win every split.
        // Gram evidence counted again outside the
        // per-syllable average (inside it an attested
        // collocation was worth ~167 in a 3-syllable
        // composition). 1/4 originally; stage 2 joint
        // refit to 1/20 on the merged sentence head:
        // at 1/4 gram-saturated variants filled the
        // head and the intended sentence fell out of
        // the top 5 (tools/FITTING.md).
        (total - Self.beamWordPenalty * (words - 1))
            / max(1, syllables) - 350 * syllables
            + bonusTaken / 20
    }

    /// DP over buffer positions; edges are spanWords.
    /// Returns full-coverage and prefix candidates as
    /// (text, score, consumed, lowEvidence). Score
    /// is per-syllable
    /// average minus boundary/syllable penalties, so it
    /// ranks on the same scale as whole-word scores.
    private func beam(
        _ buf: String, previous: String = "",
        allowInitials knownAllowInitials: Bool? = nil,
        corrected: Bool = false,
        boundaries: [Int]? = nil
    ) -> (full: [(String, Int, Int, Bool)],
          prefix: [(String, Int, Int, Bool)],
          corrFull: [(String, Int, Int, Bool)],
          coherentNorm: Int?) {
        let chars = Array(buf)
        let n = chars.count
        // A buffer that splits cleanly into syllables is
        // full pinyin: bare-initial edges inside it only
        // manufacture garbage splits (wo -> w + o). Jianpin
        // edges are for buffers that do not split (nssmn,
        // nizs), where they are the only way through.
        // The caller already segmented the buffer for
        // its own lanes; pass that verdict in instead of
        // segmenting again here.
        let allowInitials = boundaries == nil
            && (knownAllowInitials
                ?? segmentations(buf).isEmpty)
        // Known syllable boundaries: DP states live
        // only at boundary offsets, edges span whole
        // syllables. Without this a decoded shuangpin
        // buffer (~2.5x the code length in letters)
        // paid full letter-position enumeration --
        // every sub-syllable span probed spanWords --
        // for splits the decoder already ruled out
        // (1.0.13 device compute-sp p95 52ms vs the
        // old shuangpin engine's ~7.7).
        let knownSeg: [String]? = boundaries.map {
            zip($0, $0.dropFirst()).map {
                String(chars[$0..<$1])
            }
        }
        // Position-indexed array, not a dictionary: the
        // DP touches every position and the dictionary
        // hashed an Int key per access.
        var states: [[BeamState]] = Array(
            repeating: [], count: n + 1)
        states[0] = [BeamState(
            total: 0, words: 0, syllables: 0,
            last: previous, bonusTaken: 0,
            norm: Self.beamNormalised(
                total: 0, words: 0, syllables: 0,
                bonusTaken: 0),
            parentPos: 0, parentIdx: 0, word: "",
            lowEvidence: false,
            textCount: 0, prefix2: "",
            textHash: 14_695_981_039_346_656_037,
            corrected: false, evidence: 0)]
        func text(of state: BeamState) -> String {
            var parts: [String] = []
            var current = state
            while current.words > 0 {
                parts.append(current.word)
                current = states[current.parentPos][current.parentIdx]
            }
            return parts.reversed().joined()
        }
        // Prune scratch reused at every (pos, end):
        // three fresh hash tables per bucket was
        // alloc/free churn on every keystroke.
        var seen = Set<UInt64>()
        var perGroup: [Int: Int] = [:]
        var perPrefix: [String: Int] = [:]
        // Corrected edges (shuangpin mechanism: one DP,
        // state carries the corrected flag) only where
        // correction intent is established by the
        // caller, touching the illegal region.
        let corrRegion = corrected || allowInitials
            ? uncoveredPositions(buf) : []
        var prefReach = [Bool](repeating: false,
                               count: n + 1)
        prefReach[0] = true
        for pos in 0..<n where prefReach[pos] {
            for length in 1...min(6, n - pos)
            where Self.isSyllable(chars, pos, length) {
                prefReach[pos + length] = true
            }
        }
        var suffReach = [Bool](repeating: false,
                               count: n + 1)
        suffReach[n] = true
        if n > 0 {
            for pos in stride(from: n - 1, through: 0,
                              by: -1) {
                for length in 1...min(6, n - pos)
                where suffReach[pos + length]
                    && Self.isSyllable(chars, pos, length) {
                    suffReach[pos] = true
                    break
                }
            }
        }
        // Span tileability table for the
        // allowInitials=false beam: a span that does
        // not tile into syllables has no exact edge
        // and no initials/mixed lane, so spanWords
        // would return empty after a segmentation
        // walk + cache-key hash. One DP table per
        // beam call replaces that per (pos, end).
        var tileable: [[Bool]] = []
        if !allowInitials, boundaries == nil {
            tileable = Array(
                repeating: [Bool](
                    repeating: false, count: n + 1),
                count: n + 1)
            if n > 0 {
                for pos in stride(from: n - 1, through: 0,
                                  by: -1) {
                    for end in (pos + 1)...min(n, pos + 14) {
                        var mid = pos + 1
                        // First syllable is at most 6
                        // letters; probing longer first
                        // spans only fed packSyllable
                        // lengths it cannot pack.
                        while mid <= min(end, pos + 6) {
                            if Self.isSyllable(
                                chars, pos, mid - pos),
                               mid == end
                                   || tileable[mid][end] {
                                tileable[pos][end] = true
                                break
                            }
                            mid += 1
                        }
                    }
                }
            }
        }
        // One prune mechanism for every bucket:
        // mid buckets prune per feeder, the final
        // bucket accumulates all feeders and prunes
        // once (caps + MMR), and a bucket left
        // unpruned by corrected appends with no main
        // edge prunes lazily before it expands.
        func pruneBucket(
            _ bucket: [BeamState], end: Int,
            finalMMR: Bool
        ) -> [BeamState] {
            // Prune by final normalised score, not raw
            // total (raw total always favours more
            // single-char edges). Diversity caps per
            // (words, syllables) and per 2-char prefix
            // keep near-identical variants from flooding
            // out the word-edge path.
            // Sort indices (state swaps copy 3
            // strings); (norm, index) = stable order.
            var order = Array(bucket.indices)
            order.sort {
                bucket[$0].norm != bucket[$1].norm
                    ? bucket[$0].norm > bucket[$1].norm
                    : $0 < $1
            }
            seen.removeAll(keepingCapacity: true)
            perGroup.removeAll(keepingCapacity: true)
            perPrefix.removeAll(keepingCapacity: true)
            var kept: [BeamState] = []
            // Packed Int group key and Substring
            // prefix: the prune built a "\(words)-
            // \(syllables)" string and a 2-char String
            // per bucket state per (pos, end).
            let groupCap = end == n ? 48 : 24
            // Mid keep 16 (was 32, before that 48):
            // audit-identical on typo/sentences
            // offline, beam expansions drop ~15%
            // (2026-12-24 audit timing).
            let keepCap = end == n ? 96 : 16
            // Corrected states keep their own pool
            // (shuangpin 32 clean + 8 corrected
            // shape), never displacing clean paths.
            let corrKeepCap = end == n ? 32 : 16
            kept.reserveCapacity(keepCap + corrKeepCap)
            var keptClean = 0
            var keptCorr = 0
            // Last-word reserve (mid positions):
            // best state per (last word, lane)
            // within the window survives caps (see
            // beamEdgeCharReserve note).
            var reserved = Set<Int>()
            if end != n, !order.isEmpty {
                // Window anchors at each lane's own
                // top norm (same rule as the final
                // MMR reserve): anchored at the global
                // (clean) top, corrected states were
                // windowed against a score their lane
                // never reaches and the corrected
                // reserve starved whenever clean ran
                // hot. The scan still breaks once
                // below both lanes' windows.
                var cleanTopNorm: Int?
                var corrTopNorm: Int?
                for index in order {
                    let state = bucket[index]
                    if state.corrected {
                        if corrTopNorm == nil {
                            corrTopNorm = state.norm
                        }
                    } else if cleanTopNorm == nil {
                        cleanTopNorm = state.norm
                    }
                    if cleanTopNorm != nil,
                       corrTopNorm != nil {
                        break
                    }
                }
                let floorNorm = min(
                    cleanTopNorm ?? Int.max,
                    corrTopNorm ?? Int.max)
                    - Self.beamLastReserveWindow
                var seenLast = Set<String>()
                // Hard cap per lane, best norm first (order
                // is norm-descending): the reserve bypasses
                // keep/group/prefix caps, so without its
                // own cap it fed itself bucket to bucket.
                var reservedClean = 0
                var reservedCorr = 0
                for index in order {
                    let state = bucket[index]
                    if state.norm < floorNorm {
                        break
                    }
                    let laneTopNorm = state.corrected
                        ? corrTopNorm : cleanTopNorm
                    if let laneTopNorm,
                       state.norm < laneTopNorm
                           - Self.beamLastReserveWindow {
                        continue
                    }
                    let key = state.last
                        + (state.corrected
                           ? "\u{1}" : "")
                    guard seenLast.insert(key).inserted
                    else { continue }
                    if state.corrected {
                        if reservedCorr
                            < Self.beamLastReserveCorrCap {
                            reservedCorr += 1
                            reserved.insert(index)
                        }
                    } else if reservedClean
                        < Self.beamLastReserveCleanCap {
                        reservedClean += 1
                        reserved.insert(index)
                    }
                }
            }
            // Final-bucket skeleton counts, keyed
            // prefix2 + suffix2 + lane.
            var perSkel: [String: Int] = [:]
            func suffix2(of state: BeamState)
                -> String {
                if state.last.count >= 2 {
                    return String(state.last.suffix(2))
                }
                guard state.words >= 2 else {
                    return state.last
                }
                guard state.parentPos >= 0,
                    state.parentIdx >= 0,
                    state.parentPos < states.count,
                    state.parentIdx
                        < states[state.parentPos].count
                else {
                    return state.last
                }
                let parent = states[state.parentPos][state.parentIdx]
                return String(parent.last.suffix(1))
                    + state.last
            }
            for index in order {
                let state = bucket[index]
                let group = state.words << 8
                    | state.syllables
                    | (state.corrected ? 1 << 16 : 0)
                let isReserved = reserved.contains(index)
                if !isReserved,
                   (perGroup[group] ?? 0) >= groupCap {
                    continue
                }
                let prefix = state.corrected
                    ? state.prefix2 + "\u{1}"
                    : state.prefix2
                // Final bucket keeps 6 same-prefix
                // variants, intermediate 5 (stage 2
                // refit from 3: same-prefix sentence
                // paths were pruned mid-buffer and
                // never reached the head).
                if !isReserved,
                   (perPrefix[prefix] ?? 0)
                    >= (end == n ? 6 : 5) { continue }
                var skel = ""
                if end == n {
                    skel = state.prefix2
                        + suffix2(of: state)
                        + (state.corrected
                           ? "\u{1}" : "")
                    if (perSkel[skel] ?? 0)
                        >= Self.beamFinalSkelCap {
                        continue
                    }
                }
                // Dedupe after the caps: a duplicate
                // of a kept state shares its group
                // and prefix, so cap-first ordering
                // keeps/rejects identically.
                let seenKey = state.corrected
                    ? state.textHash ^ 0x9E37_79B9_7F4A_7C15
                    : state.textHash
                if seen.contains(seenKey) { continue }
                if state.corrected {
                    if keptCorr >= corrKeepCap,
                       !isReserved {
                        continue
                    }
                    keptCorr += 1
                } else {
                    if keptClean >= keepCap,
                       !isReserved { continue }
                    keptClean += 1
                }
                perGroup[group, default: 0] += 1
                perPrefix[prefix, default: 0] += 1
                if end == n {
                    perSkel[skel, default: 0] += 1
                }
                seen.insert(seenKey)
                kept.append(state)
            }
            // Final-bucket MMR reserve per lane:
            // score caps keep hundreds of
            // near-identical variants ahead of a
            // diverse reading ~480 norm below the
            // top. Greedily add states within the
            // window penalised by shared
            // prefix/suffix with the kept head and
            // already-reserved states of the lane.
            // Runs once, after every feeder into the
            // final bucket (see beamFinalPruneThreshold
            // for the early-prune safety valve), not
            // once per feeder. Window anchors at the
            // lane's own top norm: anchored at the
            // global (clean) top, the corrected pool
            // was windowed against a score it never
            // reaches. Corrected extras must pass the
            // same typed-evidence admission as the
            // kept corrected head, or the slots fill
            // with states downstream discards.
            if end == n, finalMMR, !order.isEmpty {
                for (laneCorr, extra) in [
                    (false,
                     Self.beamFinalMMRExtraClean),
                    (true,
                     Self.beamFinalMMRExtraCorr),
                ] {
                    guard let laneTop = order.first(
                        where: {
                            bucket[$0].corrected == laneCorr
                        }) else { continue }
                    let laneTopNorm = bucket[laneTop].norm
                    // Integer keys for prefix/suffix
                    // counts: the greedy scan is
                    // extras x pool, and string-concat
                    // keys made every step hash two
                    // fresh strings.
                    var preIndex: [String: Int] = [:]
                    var sufIndex: [String: Int] = [:]
                    var preCount: [Int] = []
                    var sufCount: [Int] = []
                    func preIdx(_ key: String) -> Int {
                        if let idx = preIndex[key] {
                            return idx
                        }
                        preIndex[key] = preCount.count
                        preCount.append(0)
                        return preCount.count - 1
                    }
                    func sufIdx(_ key: String) -> Int {
                        if let idx = sufIndex[key] {
                            return idx
                        }
                        sufIndex[key] = sufCount.count
                        sufCount.append(0)
                        return sufCount.count - 1
                    }
                    for state in kept.filter({
                        $0.corrected == laneCorr
                    }).prefix(12) {
                        preCount[preIdx(state.prefix2)] += 1
                        sufCount[sufIdx(
                            suffix2(of: state))] += 1
                    }
                    var pool: [(index: Int, pre: Int,
                                suf: Int, norm: Int)] = []
                    for index in order {
                        let state = bucket[index]
                        if state.norm < laneTopNorm
                            - Self.beamFinalMMRWindow {
                            break
                        }
                        guard state.corrected == laneCorr
                        else { continue }
                        if laneCorr,
                           state.evidence < n - 2 {
                            continue
                        }
                        let seenKey = state.corrected
                            ? state.textHash
                                ^ 0x9E37_79B9_7F4A_7C15
                            : state.textHash
                        if seen.contains(seenKey) {
                            continue
                        }
                        pool.append((
                            index: index,
                            pre: preIdx(state.prefix2),
                            suf: sufIdx(suffix2(of: state)),
                            norm: state.norm))
                    }
                    // Mark-and-skip instead of
                    // pool.remove(at:): removal shifted
                    // the tail every pick.
                    var alive = [Bool](
                        repeating: true, count: pool.count)
                    var remaining = pool.count
                    for _ in 0..<extra {
                        if remaining == 0 { break }
                        var bestAt = -1
                        var bestValue = Int.min
                        for at in pool.indices
                        where alive[at] {
                            let item = pool[at]
                            let shared = preCount[item.pre]
                                + sufCount[item.suf]
                            let value = item.norm - min(
                                Self.beamFinalMMRCap,
                                Self.beamFinalMMRPenalty
                                    * max(0, shared - 1))
                            if value > bestValue {
                                bestValue = value
                                bestAt = at
                            }
                        }
                        alive[bestAt] = false
                        remaining -= 1
                        let chosen = pool[bestAt]
                        let state = bucket[chosen.index]
                        kept.append(state)
                        seen.insert(state.corrected
                            ? state.textHash
                                ^ 0x9E37_79B9_7F4A_7C15
                            : state.textHash)
                        preCount[chosen.pre] += 1
                        sufCount[chosen.suf] += 1
                    }
                }
            }
            return kept
        }
        var finalPrunedAtCount = -1
        let positions = boundaries.map {
            Array($0.dropLast())
        } ?? Array(0..<n)
        for pos in positions {
            // Corrected appends land in states[end]
            // before the main edges prune that bucket;
            // an end with no main edge (or whose last
            // feeder added only corrected states) was
            // never pruned, so corrected states
            // accumulated unbounded and expanded as
            // parents at full size. Prune lazily here,
            // once every feeder into pos has run, when
            // either lane exceeds its keep+reserve
            // bound.
            if pos > 0, !states[pos].isEmpty {
                var cleanCount = 0
                var corrCount = 0
                for state in states[pos] {
                    if state.corrected {
                        corrCount += 1
                    } else {
                        cleanCount += 1
                    }
                }
                if cleanCount > 32
                    + Self.beamLastReserveCleanCap
                    || corrCount > 16
                        + Self.beamLastReserveCorrCap {
                    states[pos] = pruneBucket(
                        states[pos], end: pos,
                        finalMMR: false)
                }
            }
            let current = states[pos]
            if current.isEmpty { continue }
            let posIdx = boundaries?.firstIndex(of: pos)
            // Distinct lasts depend only on this
            // position's states, not on the edge end:
            // compute once per pos, not per (pos, end).
            // First-appearance order keeps gram-probe
            // budget consumption identical.
            var lastIndex: [String: Int] = [:]
            var lasts: [String] = []
            // Which lanes hold each last word: the gram
            // penalty is per state lane (corrected paths
            // pay no unattested penalty), so a last word
            // shared by a clean and a corrected state
            // needs both shaped bonuses. The old
            // lastCorrOnly flag charged the corrected
            // sibling the clean penalty whenever a clean
            // sibling existed (python mirror keys its
            // pair memo by (last, word, corrected)).
            var lastHasClean: [Bool] = []
            var lastHasCorr: [Bool] = []
            var stateLast: [Int] = []
            stateLast.reserveCapacity(current.count)
            for state in current {
                if let index = lastIndex[state.last] {
                    stateLast.append(index)
                    if state.corrected {
                        lastHasCorr[index] = true
                    } else {
                        lastHasClean[index] = true
                    }
                } else {
                    lastIndex[state.last] = lasts.count
                    stateLast.append(lasts.count)
                    lasts.append(state.last)
                    lastHasClean.append(!state.corrected)
                    lastHasCorr.append(state.corrected)
                }
            }
            if corrected,
               current.contains(where: { !$0.corrected }) {
                // Corrected syllable edges: typed span
                // within one edit of a legal syllable,
                // touching the illegal region
                // (segmentable probe buffers have no
                // region: any span). Variant queries
                // bypass cache writes (one-off strings).
                func appendCorr(
                    _ end: Int, _ word: String,
                    _ eff: Int, _ syllables: Int,
                    _ lowEvidence: Bool,
                    parents: [(Int, BeamState)]
                ) {
                    // Raw bonus depends only on
                    // (last, word): states sharing a last
                    // (the lasts table above) share one
                    // probe/memo lookup per edge instead
                    // of one per state.
                    corrBonusByLast.removeAll(
                        keepingCapacity: true)
                    corrBonusByLast.append(contentsOf:
                        [Int?](repeating: nil,
                               count: lasts.count))
                    for (parentIdx, state) in parents {
                        let lastIdx = stateLast[parentIdx]
                        let rawBonus: Int
                        if let memo =
                            corrBonusByLast[lastIdx] {
                            rawBonus = memo
                        } else {
                            rawBonus = pairBonus(
                                last: state.last,
                                word: word,
                                corrected: true)
                            corrBonusByLast[lastIdx] =
                                rawBonus
                        }
                        let bonus = min(
                            rawBonus,
                            max(0, Self.gramSentenceCap
                                - state.bonusTaken))
                        let total = state.total + eff + bonus
                        let words = state.words + 1
                        let syl = state.syllables + syllables
                        let bonusTaken = state.bonusTaken
                            + bonus
                        let prefix2: String
                        if state.textCount >= 2 {
                            prefix2 = state.prefix2
                        } else if state.textCount == 1 {
                            prefix2 = state.prefix2
                                + word.prefix(1)
                        } else {
                            prefix2 = String(word.prefix(2))
                        }
                        states[end].append(BeamState(
                            total: total, words: words,
                            syllables: syl, last: word,
                            bonusTaken: bonusTaken,
                            norm: Self.beamNormalised(
                                total: total, words: words,
                                syllables: syl,
                                bonusTaken: bonusTaken),
                            parentPos: pos,
                            parentIdx: parentIdx,
                            word: word,
                            lowEvidence: state.lowEvidence
                                || lowEvidence,
                            textCount: state.textCount
                                + word.count,
                            prefix2: prefix2,
                            textHash: Self.beamTextHash(
                                state.textHash, word),
                            corrected: true,
                            evidence: state.evidence
                                + (end - pos)))
                    }
                }
                func touchesRegion(
                    _ end: Int
                ) -> Bool {
                    corrRegion.isEmpty
                        || (pos..<end).contains {
                            corrRegion.contains($0)
                        }
                }
                cacheBypass = true
                // Enumerate both corrected lanes first,
                // batch-prefetch their exact rows, then
                // consume: per-variant byPinyin was
                // ~100 SQL executions per cold key
                // (half empty), the qp-beam spike.
                corrSylJobs.removeAll(
                    keepingCapacity: true)
                let corrEnds: [Int]
                if let boundaries, let posIdx {
                    corrEnds = [boundaries[posIdx + 1]]
                } else {
                    corrEnds = Array(
                        (pos + 1)...min(n, pos + 7))
                }
                for end in corrEnds
                where touchesRegion(end) {
                    let span = String(chars[pos..<end])
                    // Known boundaries: a wrong code key
                    // yields a legal but wrong syllable,
                    // so variant edges run on legal spans
                    // too (one syllable span only).
                    if boundaries == nil,
                       Self.syllables.contains(span) {
                        continue
                    }
                    for syl in syllableVariants(span) {
                        corrSylJobs.append((end, syl))
                    }
                }
                corrWordJobs.removeAll(
                    keepingCapacity: true)
                // Corrected word edges: a multi-syllable
                // word whose pinyin is one edit from the
                // typed span, at syllable boundaries or
                // the illegal region, full typed
                // evidence rows only.
                if pos + 4 <= n, prefReach[pos]
                    || corrRegion.contains(pos)
                    || corrRegion.contains(pos - 1) {
                    let wordEnds: [Int]
                    if let boundaries, let posIdx {
                        wordEnds = boundaries[
                            (posIdx + 2)..<min(
                                boundaries.count,
                                posIdx + 4)
                        ].filter { $0 - pos <= 14 }
                    } else {
                        wordEnds = Array(
                            (pos + 4)...min(n, pos + 14))
                    }
                    for end in wordEnds
                    where end > pos + 3
                        && touchesRegion(end)
                        && (suffReach[end]
                            || corrRegion.contains(end)
                            || corrRegion.contains(end - 1)) {
                        let span = String(chars[pos..<end])
                        if boundaries == nil,
                           isSegmentable(span) { continue }
                        let spanSyl = posIdx.map {
                            boundaries!.firstIndex(of: end)!
                                - $0
                        }
                        corrSeenVar.removeAll(
                            keepingCapacity: true)
                        for variant in typoVariants(span)
                        where corrSeenVar.insert(variant)
                            .inserted
                            && (boundaries != nil
                                || isSegmentable(variant)) {
                            // One wrong code key is a
                            // same-length substitution
                            // keeping every syllable
                            // boundary; delete/insert
                            // variants and alternate
                            // parses are letter-space
                            // guesses the decoder ruled
                            // out. Split at the known
                            // offsets instead of
                            // enumerating segmentations
                            // per variant (beam spike
                            // cohort on garbage buffers).
                            var variantSeg: [String]? = nil
                            if let boundaries, let posIdx,
                               let spanSyl {
                                guard variant.count
                                    == span.count
                                else { continue }
                                let vchars = Array(variant)
                                let cuts = boundaries[
                                    posIdx...(posIdx
                                        + spanSyl)
                                ].map { $0 - pos }
                                let seg = zip(
                                    cuts, cuts.dropFirst()
                                ).map {
                                    String(
                                        vchars[$0..<$1])
                                }
                                guard seg.allSatisfy({
                                    Self.syllables
                                        .contains($0)
                                }) else { continue }
                                variantSeg = seg
                            }
                            // Segmentations computed
                            // once, shared by the
                            // prefetch needs and the
                            // exact-lane consume below;
                            // fuzzy keeps spanWords, so
                            // no prefetch needs there.
                            let segs: [[String]] =
                                currentFuzzy.isEmpty
                                ? (variantSeg.map { [$0] }
                                    ?? segmentations(
                                        variant,
                                        maxSyllables: 3,
                                        cap: 8))
                                : []
                            corrWordJobs.append(
                                (end, variant,
                                 variantSeg, segs))
                        }
                    }
                }
                // Built corrected edges cache across
                // keys (corrSylCache/corrWordCache):
                // prefetch only the misses.
                func corrWordKey(
                    _ variant: String,
                    _ variantSeg: [String]?
                ) -> CorrWordKey {
                    CorrWordKey(
                        variant: variant,
                        variantSeg: variantSeg,
                        fuzzyKey: currentFuzzyKey)
                }
                // Syllable jobs only keep the top 3
                // single chars; offline on the merged
                // pack the 3rd char ranks <= 4th in its
                // pinyin group, so 16 is headroom, not
                // the old 60-row materialisation per
                // variant.
                corrNeeds.removeAll(
                    keepingCapacity: true)
                corrNeeds += corrSylJobs
                    .filter { corrSylCache[$0.1] == nil }
                    .map { ($0.1, 16) }
                for (_, variant, variantSeg, segs)
                    in corrWordJobs
                where corrWordCache[corrWordKey(
                    variant, variantSeg)] == nil {
                    corrNeeds += segs.map {
                        ($0.joined(separator: " "), 12)
                    }
                }
                let exact = prefetchByPinyin(corrNeeds)
                corrEdgesScratch.removeAll(
                    keepingCapacity: true)
                for (end, syl) in corrSylJobs {
                    let top: [(String, Int, Bool)]
                    if let cached = corrSylCache[syl] {
                        corrSylCache.touch(syl)
                        top = cached
                    } else {
                        corrCharsByWord.removeAll(
                            keepingCapacity: true)
                        for row in exact[syl] ?? []
                        where row.word.count == 1 {
                            if row.freq
                                > (corrCharsByWord[
                                    row.word]?.0 ?? -1) {
                                corrCharsByWord[row.word] =
                                    (row.freq,
                                     row.freqIsNeutral)
                            }
                        }
                        // Top 3 chars per variant (was 6):
                        // corrected expansion is states x
                        // edges, and audit typo metrics are
                        // unchanged at 3 while beam time
                        // drops ~20-30% offline.
                        top = corrCharsByWord
                            .sorted { $0.value.0 > $1.value.0 }
                            .prefix(3)
                            .map { entry in
                                (entry.key, Self
                                    .singleCharScoreAnchor
                                    + (min(entry.value.0, Self
                                        .singleCharScoreCap)
                                       - Self
                                        .singleCharScoreAnchor)
                                    / 4, entry.value.1)
                            }
                        corrSylCache[syl] = top
                    }
                    for (word, eff, low) in top {
                        corrEdgesScratch.append(
                            (end, word, eff, 1, low))
                    }
                }
                for (end, variant, variantSeg, segs)
                in corrWordJobs {
                    let wordKey = corrWordKey(
                        variant, variantSeg)
                    if let cached = corrWordCache[wordKey] {
                        corrWordCache.touch(wordKey)
                        for (word, eff, syl, low) in cached {
                            corrEdgesScratch.append(
                                (end, word, eff, syl, low))
                        }
                        continue
                    }
                    var built: [(String, Int, Int, Bool)] = []
                    // Exact lane only (allowInitials
                    // false), served from the batch
                    // prefetch; fuzzy variants keep the
                    // spanWords path.
                    let edges: [SpanWord]
                    if currentFuzzy.isEmpty {
                        var best = MergeTable<
                            String, SpanWord>(
                            policy: .maxWins) {
                            $0.score > $1.score
                        }
                        for seg in segs {
                            for row in (exact[
                                seg.joined(
                                    separator: " ")]
                                ?? []).prefix(12) {
                                best.offer(
                                    row.word,
                                    SpanWord(
                                        word: row.word,
                                        score: row.freq,
                                        syllables:
                                            seg.count,
                                        coverage:
                                            variant.count,
                                        lowEvidence:
                                            row.freqIsNeutral))
                            }
                        }
                        edges = Array(
                            best.values.sorted {
                                $0.score > $1.score
                            }.prefix(24))
                    } else {
                        edges = spanWords(
                            variant, forBeam: true,
                            allowInitials: false,
                            knownSeg: variantSeg)
                    }
                    for edge in edges.prefix(12)
                    where edge.syllables >= 2
                        && edge.coverage
                            >= variant.count {
                        let capped = edge.score
                            <= Self.beamEdgeCap
                            ? edge.score
                            : Self.beamEdgeCap
                                + (edge.score - Self
                                    .beamEdgeCap)
                                / Self.beamEdgeSoftDiv
                        let eff = capped + 1800
                            * (edge.syllables - 1)
                        built.append(
                            (edge.word, eff,
                             edge.syllables,
                             edge.lowEvidence))
                        corrEdgesScratch.append(
                            (end, edge.word, eff,
                             edge.syllables,
                             edge.lowEvidence))
                    }
                    corrWordCache[wordKey] = built
                }
                // Dedupe dominated edges: the same
                // (end, word, syllables) arrives from
                // many variants; only the best eff can
                // survive pruning from any parent, the
                // rest were pure expansion churn.
                corrDeduped.removeAll(
                    keepingCapacity: true)
                corrDedupedOrder.removeAll(
                    keepingCapacity: true)
                for (end, word, eff, syl, low)
                in corrEdgesScratch {
                    let key = CorrEdgeKey(
                        end: end, word: word,
                        syllables: syl)
                    if corrDeduped[key] == nil {
                        corrDedupedOrder.append(key)
                    }
                    if eff > (corrDeduped[key]?.0
                        ?? Int.min) {
                        corrDeduped[key] = (eff, low)
                    }
                }
                // Parent dominance: clean parents
                // sharing (last, words, syllables)
                // differ only in total/bonusTaken/
                // prefix; corrected expansion from
                // all ~32 parents was the tail's
                // largest term. Top 2 per group keeps
                // the diversity the prune caps use
                // (offline: typo/typo-long/composition
                // audit identical or better, beam
                // p95 -17%; a flat top-8 parent cap
                // broke typo-long and was rejected).
                corrParentGroups.removeAll(
                    keepingCapacity: true)
                corrParentGroupOrder.removeAll(
                    keepingCapacity: true)
                for (index, state)
                    in current.enumerated()
                where !state.corrected {
                    let group = state.last
                        + "\u{1}\(state.words)"
                        + "\u{1}\(state.syllables)"
                    if corrParentGroups[group] == nil {
                        corrParentGroupOrder
                            .append(group)
                    }
                    corrParentGroups[group, default: []]
                        .append((index, state))
                }
                corrParentsScratch.removeAll(
                    keepingCapacity: true)
                for groupKey in corrParentGroupOrder {
                    corrParentsScratch +=
                        (corrParentGroups[groupKey] ?? [])
                        .sorted { $0.1.total > $1.1.total }
                        .prefix(2)
                }
                for key in corrDedupedOrder {
                    let (eff, low) =
                        corrDeduped[key] ?? (0, false)
                    appendCorr(
                        key.end, key.word, eff,
                        key.syllables, low,
                        parents: corrParentsScratch)
                }
                // Release contents, keep capacity:
                // retained strings would pin arena
                // pages between keys.
                corrSylJobs.removeAll(keepingCapacity: true)
                corrWordJobs.removeAll(keepingCapacity: true)
                corrNeeds.removeAll(keepingCapacity: true)
                corrEdgesScratch.removeAll(keepingCapacity: true)
                corrDeduped.removeAll(keepingCapacity: true)
                corrDedupedOrder.removeAll(keepingCapacity: true)
                corrParentGroups.removeAll(keepingCapacity: true)
                corrParentGroupOrder.removeAll(keepingCapacity: true)
                corrParentsScratch.removeAll(keepingCapacity: true)
                corrSeenVar.removeAll(keepingCapacity: true)
                corrCharsByWord.removeAll(keepingCapacity: true)
                corrBonusByLast.removeAll(keepingCapacity: true)
                cacheBypass = false
            }
            let mainEnds: [(Int, [String]?)]
            if let boundaries, let posIdx,
               let knownSeg {
                mainEnds = boundaries[
                    (posIdx + 1)..<min(
                        boundaries.count, posIdx + 5)
                ].enumerated().compactMap { k, end in
                    end - pos <= 14
                        ? (end, Array(
                            knownSeg[posIdx...(posIdx + k)]))
                        : nil
                }
            } else {
                let maxEnd = min(n, pos + 14)
                guard maxEnd > pos else { continue }
                mainEnds = ((pos + 1)...maxEnd).map {
                    ($0, nil)
                }
            }
            for (end, seg) in mainEnds {
                if boundaries == nil, !allowInitials,
                   !tileable[pos][end] {
                    continue
                }
                let span = String(chars[pos..<end])
                let edges = spanWords(
                    span, forBeam: true,
                    allowInitials: seg != nil
                        || (allowInitials && corrRegion
                            .contains { pos <= $0
                                && $0 < end }),
                    knownSeg: seg,
                    // Weak composition tier only on a
                    // cleanly segmentable buffer: on an
                    // illegal segment (typo-long) it
                    // boosted as-typed stitchings over
                    // the corrected intended reading
                    // (top1 fit 31->29, test 30->25;
                    // gated, both restored).
                    comp2: !allowInitials)
                if edges.isEmpty { continue }
                // Exact-char reserve beyond the score
                // keep (see beamEdgeCharReserve): the
                // span result already carries reserved
                // chars past its cap; keep them here too.
                var beamEdges = Array(edges.prefix(12))
                let haveEdge = Set(beamEdges.map(\.word))
                beamEdges += edges.filter {
                    $0.syllables == 1 && $0.word.count == 1
                        && $0.coverage >= span.count
                        && !haveEdge.contains($0.word)
                }.prefix(Self.beamEdgeCharReserve)
                // Edge eff is state-independent: once
                // per (pos, end), not per expansion.
                var effs: [Int] = []
                effs.reserveCapacity(beamEdges.count)
                for edge in beamEdges {
                    if edge.syllables >= 2 {
                        let capped = edge.score <= Self.beamEdgeCap
                            ? edge.score
                            : Self.beamEdgeCap + (edge.score
                                - Self.beamEdgeCap)
                                / Self.beamEdgeSoftDiv
                        effs.append(capped
                            + 1800 * (edge.syllables - 1))
                        continue
                    }
                    // Compress, don't cap: common chars
                    // must still outrank rare ones or
                    // tie-variants flood beam.
                    var value = Self.singleCharScoreAnchor
                        + (min(edge.score,
                               Self.singleCharScoreCap)
                           - Self.singleCharScoreAnchor) / 4
                    if pos > 0, let first = span.first,
                       first == "a" || first == "e" || first == "o",
                       Self.syllables.contains(span) {
                        // Zero-initial syllable mid-buffer
                        // is almost always a mis-split.
                        value += Self.beamZeroInitialPenalty
                    }
                    effs.append(value)
                }
                // Pair bonus per distinct (last, lane),
                // flat lasts x 2 lanes x edges buffer
                // (was an array of per-last arrays per
                // (pos, end)); lanes absent at this
                // position stay 0 and spend no probes.
                var bonuses: [Int] = []
                bonuses.reserveCapacity(
                    lasts.count * 2 * beamEdges.count)
                for (lastIdx, last) in lasts.enumerated() {
                    for laneCorr in [false, true] {
                        let present = laneCorr
                            ? lastHasCorr[lastIdx]
                            : lastHasClean[lastIdx]
                        for edge in beamEdges {
                            bonuses.append(present
                                ? pairBonus(
                                    last: last,
                                    word: edge.word,
                                    corrected: laneCorr)
                                : 0)
                        }
                    }
                }
                var bucket = states[end]
                bucket.reserveCapacity(bucket.count
                    + current.count * beamEdges.count)
                for (parentIdx, state) in current.enumerated() {
                    for (edgeIdx, edge)
                        in beamEdges.enumerated() {
                        let eff = effs[edgeIdx]
                        // Gram pair bonus with sentence-wide
                        // cap (overlapping pairs must not
                        // double-count), as shuangpin.
                        let bonus = min(
                            bonuses[(stateLast[parentIdx] * 2
                                + (state.corrected ? 1 : 0))
                                * beamEdges.count + edgeIdx],
                            max(0, Self.gramSentenceCap
                                - state.bonusTaken))
                        let total = state.total + eff + bonus
                        let words = state.words + 1
                        let syllables = state.syllables
                            + edge.syllables
                        let bonusTaken = state.bonusTaken
                            + bonus
                        let prefix2: String
                        if state.textCount >= 2 {
                            prefix2 = state.prefix2
                        } else if state.textCount == 1 {
                            prefix2 = state.prefix2
                                + edge.word.prefix(1)
                        } else {
                            prefix2 = String(
                                edge.word.prefix(2))
                        }
                        bucket.append(BeamState(
                            total: total,
                            words: words,
                            syllables: syllables,
                            last: edge.word,
                            bonusTaken: bonusTaken,
                            norm: Self.beamNormalised(
                                total: total, words: words,
                                syllables: syllables,
                                bonusTaken: bonusTaken),
                            parentPos: pos,
                            parentIdx: parentIdx,
                            word: edge.word,
                            lowEvidence: state.lowEvidence
                                || edge.lowEvidence,
                            textCount: state.textCount
                                + edge.word.count,
                            prefix2: prefix2,
                            textHash: Self.beamTextHash(
                                state.textHash, edge.word),
                            corrected: state.corrected,
                            evidence: state.evidence
                                + edge.coverage))
                    }
                }
                if end == n {
                    // Defer: every feeder appends raw
                    // expansions; caps + MMR run once
                    // after the last feeder instead of
                    // re-sorting and re-running the
                    // greedy MMR per feeder (quadratic
                    // in feeder count). Early prune
                    // only as a memory safety valve.
                    states[end] = bucket
                    if bucket.count
                        > Self.beamFinalPruneThreshold {
                        states[end] = pruneBucket(
                            bucket, end: end,
                            finalMMR: true)
                        finalPrunedAtCount =
                            states[end].count
                    }
                } else {
                    states[end] = pruneBucket(
                        bucket, end: end,
                        finalMMR: false)
                }
            }
        }
        // Final bucket: one prune after all feeders
        // (skipped only when the safety-valve prune
        // already ran on exactly this bucket --
        // re-pruning would let the keep caps eat the
        // MMR extras it just reserved).
        if !states[n].isEmpty,
           states[n].count != finalPrunedAtCount {
            states[n] = pruneBucket(
                states[n], end: n, finalMMR: true)
        }
        var full: [(String, Int, Int, Bool)] = []
        var corrFull: [(String, Int, Int, Bool)] = []
        var coherentNorm: Int?
        for state in states[n] where state.words >= 2 {
            // 1-word paths are the exact lane.
            if state.corrected {
                // Typed-evidence admission: initials
                // garbage paths cover too few letters
                // as full syllables to be a correction.
                if state.evidence >= n - 2 {
                    let composed = text(of: state)
                    corrFull.append((
                        composed,
                        state.norm + Self.particleBonus(
                            text: composed,
                            syllables: state.syllables),
                        n, state.lowEvidence))
                }
            } else {
                let composed = text(of: state)
                let norm = state.norm
                    + Self.particleBonus(
                        text: composed,
                        syllables: state.syllables)
                full.append((composed, norm, n,
                             state.lowEvidence))
                // Coherent clean composition shape
                // (see corrSegBoostIntercept): two
                // word edges, 3-5 syllables, one char
                // per syllable.
                if state.words == 2,
                   (3...5).contains(state.syllables),
                   state.textCount == state.syllables {
                    coherentNorm = max(
                        coherentNorm ?? norm, norm)
                }
            }
        }
        var prefix: [(String, Int, Int, Bool)] = []
        if n > 2 {
            for pos in boundaries.map({
                Array($0.dropFirst().dropLast())
            }) ?? Array(2..<n) {
                for state in states[pos].filter({
                    $0.textCount > 0 && !$0.corrected
                }).prefix(3) {
                    let composed = text(of: state)
                    prefix.append((
                        composed,
                        state.norm + Self.offPrefix
                            + Self.particleBonus(
                                text: composed,
                                syllables: state.syllables),
                        pos, state.lowEvidence))
                }
            }
        }
        // Partial final syllable: the composition being
        // typed ends mid-syllable, so no span edge can
        // finish it; head states plus a char whose
        // reading starts with the typed tail are the
        // honest full-coverage reading (prefix-curve
        // audit: syl-mid positions collapsed without
        // it). Longest valid tail only, top chars and
        // states bounded (13PM per-key budget).
        for tailLength in [4, 3, 2, 1] where tailLength < n {
            let pos = n - tailLength
            if let boundaries,
               pos != boundaries[boundaries.count - 2] {
                continue
            }
            let tail = String(chars.suffix(tailLength))
            guard Self.syllablePrefixes.contains(tail),
                  isSegmentable(String(chars.prefix(pos))),
                  !Self.syllables.contains(tail)
                    || isSegmentable(buf)
            else { continue }
            var charFreq: [String: (Int, Bool)] = [:]
            for row in byPinyinPrefix(tail, limit: 120,
                                      want: 1)
            where row.word.count == 1
                && row.pinyin != tail {
                if row.freq > (charFreq[row.word]?.0 ?? -1) {
                    charFreq[row.word] =
                        (row.freq, row.freqIsNeutral)
                }
            }
            let topChars = charFreq.sorted {
                $0.value.0 > $1.value.0
            }.prefix(4)
            let completePen = Self.syllables
                .contains(tail) && tailLength <= 2
                && !Self.particleSyllables.contains(tail)
                && headIsExactWord(
                    String(chars.prefix(pos)))
                ? Self.partialFinalHeadwordPen
                : Self.partialFinalCompletePen
            for state in states[pos].filter({
                !$0.corrected && $0.textCount > 0
            }).prefix(8) {
                for (word, freqLow) in topChars {
                    let (freq, charLow) = freqLow
                    var eff = 4000
                        + (min(freq, 7500) - 4000) / 4
                    if Self.syllables.contains(tail) {
                        eff -= completePen
                    }
                    let bonus = min(
                        pairBonus(last: state.last,
                                  word: word),
                        max(0, 2000 - state.bonusTaken))
                    let total = state.total + eff + bonus
                    let composed = text(of: state) + word
                    full.append((
                        composed,
                        Self.beamNormalised(
                            total: total,
                            words: state.words + 1,
                            syllables: state.syllables + 1,
                            bonusTaken: state.bonusTaken
                                + bonus)
                            + Self.particleBonus(
                                text: composed,
                                syllables:
                                    state.syllables + 1),
                        n, state.lowEvidence || charLow))
                }
            }
            break
        }
        return (full, prefix, corrFull, coherentNorm)
    }

    // MARK: - Tail completion (niha -> ni hao)

    private func tailWords(
        _ buf: String, knownSeg: [String]? = nil
    ) -> [(String, Int, Bool)] {
        var out: [(String, Int, Bool)] = []
        let chars = Array(buf)
        let maxTail = min(5, chars.count)
        guard maxTail >= 1 else { return out }
        var fuzzyQueries = 0
        // Known boundaries (decoded shuangpin): the
        // head segmentation and tail are facts, not
        // guesses -- one path instead of tailLength
        // 1...5 x headSegs prefix-8 expansion (up to
        // 80 banded queries on dangling keys,
        // qp-tail p95 8.98 / max 48 in the 1.0.44
        // log). Same discipline spanWords already
        // applies; tail was the missed same class.
        let paths: [([String], String)]
        if let knownSeg, let tail = knownSeg.last {
            paths = [(Array(knownSeg.dropLast()), tail)]
        } else {
            paths = (1...maxTail).flatMap { tailLength in
                let head = String(
                    chars.dropLast(tailLength))
                let tail = String(
                    chars.suffix(tailLength))
                guard Self.syllablePrefixes.contains(tail)
                        || Self.syllables.contains(tail)
                else { return [([String], String)]() }
                let headSegs = head.isEmpty
                    ? [[]] : segmentations(head)
                return headSegs.prefix(8).map {
                    ($0, tail)
                }
            }
        }
        for (seg, tail) in paths {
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
                    for row in byPinyinPrefix(
                        prefix, limit: Self.tailFetchLimit,
                        want: want) {
                        out.append((row.word,
                                    row.freq + Self.offTail
                                        + Self.offFuzzy * subs,
                                    row.freqIsNeutral))
                    }
                }
        }
        return out
    }

    /// One-edit variants: QWERTY-adjacent substitution,
    /// transpose, delete -- plus the phonetic class:
    /// vowel-for-vowel substitution and vowel
    /// insertion. Vowel typos are not keyboard-adjacent
    /// (quanping typed qunping: missing a; moshixia
    /// typed moshaxia: a for i), so the adjacent-only
    /// generator could never reach the intended reading
    /// (vowel audit recovery was 0/240).
    private func typoVariants(_ buf: String) -> [String] {
        let cacheKey = "t\u{1}" + buf
        if let cached = corrVariantCache[cacheKey] {
            corrVariantCache.touch(cacheKey)
            return cached
        }
        let chars = Array(buf)
        let n = chars.count
        var variants: [String] = []
        var seen = MergeTable<String, Bool>(
            policy: .firstWins)
        func add(_ v: String) {
            if seen.offer(v, true) { variants.append(v) }
        }
        // Region restriction: edits only at positions
        // touching the illegal segment (segmentable
        // probe buffers have no region: all positions).
        let allowed = uncoveredPositions(buf)
        func touches(_ i: Int) -> Bool {
            allowed.isEmpty || allowed.contains(i)
        }
        for i in 0..<n where touches(i) {
            for ch in QwertyNeighbours.table[chars[i]] ?? "" {
                var sub = chars
                sub[i] = ch
                add(String(sub))
            }
            if "aeiou".contains(chars[i]) {
                for ch in "aeiou" where ch != chars[i] {
                    var sub = chars
                    sub[i] = ch
                    add(String(sub))
                }
            }
        }
        for i in 0..<n where touches(i) || touches(i + 1) {
            if i + 1 < n {
                var swapped = chars
                swapped.swapAt(i, i + 1)
                add(String(swapped))
            }
            if touches(i) {
                var deleted = chars
                deleted.remove(at: i)
                add(String(deleted))
            }
        }
        // Missing-key insertion: any letter, not
        // vowels only -- a missed initial/final
        // consonant (quanping typed quanpin) was
        // unreachable (2026-12-24: typo audit top1
        // 171 -> 186/300 fit, 172 -> 186 test,
        // clean classes unchanged; region
        // restriction bounds the variant count).
        for i in 0...n where touches(i) || touches(i - 1) {
            for ch in "abcdefghijklmnopqrstuvwxyz" {
                var inserted = chars
                inserted.insert(ch, at: i)
                add(String(inserted))
            }
        }
        corrVariantCache[cacheKey] = variants
        return variants
    }

    // MARK: - Candidates

    /// Code-space correction (shuangpin): the real
    /// error is one wrong KEY = a whole initial or
    /// final replaced, which is 2-4 letter edits in
    /// decoded pinyin space -- the pinyin one-edit
    /// generator structurally cannot reach it
    /// (gkkt->感觉, tlma->代码 device cases).
    /// Even buffers: one-key replacements (QWERTY
    /// neighbours + initial confusion pairs), the
    /// systematic double replacement (same key ->
    /// same replacement twice, finger shifted one
    /// column) and adjacent-key transposition.
    /// Odd buffers are a missing or extra key (the
    /// intended code is always even): delete-one
    /// (extra key typed) and insert-one (key
    /// missed, any letter -- the missed key is
    /// unknown, syllable validity prunes). The
    /// 2026-12-24 injection audit (390 common
    /// words) had the three new classes at top5
    /// 18/1/6% with no generator; with them
    /// 75/96/92%, clean top1 unchanged. Variants
    /// must decode to >= 2 syllables: a one-
    /// syllable delete variant is a single char
    /// whose raw frequency outranks every word
    /// correction (漏键 top5 70 -> 75 offline).
    /// Decode each variant, take exact whole
    /// words, priced by edit type. Caller gates
    /// on weak clean evidence.
    func codeCorrectionWords(
        codeBuffer: String
    ) -> [(String, Int)] {
        lock.lock()
        defer { lock.unlock() }
        let stageT0 = CFAbsoluteTimeGetCurrent()
        defer {
            PerfLog.recordStage("qp-codecorr", stageT0)
            flushStatsLocked()
        }
        let chars = Array(codeBuffer)
        guard chars.count >= 3, chars.count <= 13,
              chars.allSatisfy({ $0.isLetter })
        else { return [] }
        if let cached = codeCorrCache[codeBuffer] {
            codeCorrCache.touch(codeBuffer)
            PerfLog.recordCounter("codeCorrCacheHit")
            return cached
        }
        let confusion: [Character: String] = [
            "t": "d", "d": "t", "b": "p", "p": "b",
            "g": "k", "k": "g", "v": "z", "z": "v",
            "i": "c", "c": "i", "u": "s", "s": "u",
            "l": "n", "n": "l", "f": "h", "h": "f",
        ]
        // Decode pair by pair, first illegal syllable
        // exits: no variant string, no pinyin/
        // boundaries substrings materialised (odd
        // insert variants die at the touched pair).
        // Space-joined syllables match the pinyin
        // column; concatenated was a dead lane.
        func spacedPinyin(_ code: [Character]) -> String? {
            guard code.count >= 4, code.count % 2 == 0
            else { return nil }
            var syllables: [String] = []
            syllables.reserveCapacity(code.count / 2)
            var index = 0
            while index < code.count {
                var syllable = PinyinDisplay.decodePair(
                    code[index], code[index + 1])
                if syllable.contains("\u{fc}") {
                    syllable = syllable
                        .replacingOccurrences(
                            of: "\u{fc}", with: "v")
                }
                guard Self.syllables.contains(syllable)
                else { return nil }
                syllables.append(syllable)
                index += 2
            }
            return syllables.joined(separator: " ")
        }
        let typedPinyin = spacedPinyin(chars)
        codeCorrPenalty.removeAll(
            keepingCapacity: true)
        func addVariant(_ v: [Character], _ penalty: Int) {
            guard let pinyin = spacedPinyin(v),
                  pinyin != typedPinyin
            else { return }
            if penalty
                < (codeCorrPenalty[pinyin] ?? Int.max) {
                codeCorrPenalty[pinyin] = penalty
            }
        }
        if chars.count % 2 == 0 {
            for i in chars.indices {
                let neighbours =
                    QwertyNeighbours.table[chars[i]] ?? ""
                let confused = confusion[chars[i]] ?? ""
                for replacement in neighbours + confused
                where replacement != chars[i] {
                    var v = chars
                    v[i] = replacement
                    addVariant(
                        v, confused.contains(replacement)
                            ? 900 : 1100)
                    // Systematic shift: same
                    // replacement at every other
                    // occurrence of the same key.
                    let others = chars.indices.filter {
                        $0 != i && chars[$0] == chars[i]
                    }
                    if !others.isEmpty {
                        var w = v
                        for j in others {
                            w[j] = replacement
                        }
                        addVariant(w, 1300)
                    }
                }
                // Adjacent transposition: both keys
                // hit, order swapped (one edit, the
                // cheapest even-buffer class offline).
                if i + 1 < chars.count,
                   chars[i] != chars[i + 1] {
                    var v = chars
                    v.swapAt(i, i + 1)
                    addVariant(v, 900)
                }
            }
        } else {
            // Extra key typed: delete one. Priced
            // over insert: delete variants are one
            // syllable shorter and their words
            // compete with the missing-key reading.
            for i in chars.indices {
                var v = chars
                v.remove(at: i)
                addVariant(v, 1100)
            }
            // Key missed: insert any letter at any
            // slot; spacedPinyin syllable validity
            // prunes most of the 26 x (n+1) set.
            for i in 0...chars.count {
                for replacement in "abcdefghijklmnopqrstuvwxyz" {
                    var v = chars
                    v.insert(replacement, at: i)
                    addVariant(v, 900)
                }
            }
        }
        // One IN probe per 64 variant pinyins, daily
        // band only, global top 60 by score: the old
        // per-variant prefetch paid two UNION branches
        // (daily+addon) per variant -- odd buffers
        // reach ~80-200 variants, qpCorrMiss 8185 and
        // qp-codecorr p95 7.46ms in the 2026-12-25 log
        // -- for a top-5 result the global page already
        // contains (penalties span only 400 points;
        // offline injection recovery identical, fetch
        // ~20x cheaper). Addon rows are source
        // priority, not correction evidence. Read-only:
        // one-off variants never enter a cache.
        codeCorrBest.removeAll(keepingCapacity: true)
        let pinyins = Array(codeCorrPenalty.keys)
        // Reuse the exact-set probe (covering index
        // direct, legacy join); cacheBypass keeps the
        // one-off variant page out of queryCache.
        cacheBypass = true
        for start in stride(from: 0, to: pinyins.count,
                            by: 64) {
            let chunk = Array(
                pinyins[start..<min(start + 64,
                                    pinyins.count)])
            for row in queryExactPinyins(
                chunk,
                band: "score <= "
                    + "\(EngineConstants.dailyScoreCeiling)",
                floor: 0, limit: 60,
                cacheKey: QueryKey(
                    kind: 11, arg: codeBuffer, limit: 60,
                    syllables: start)) {
                guard let penalty =
                    codeCorrPenalty[row.pinyin]
                else { continue }
                // Same price as the exact lane: a
                // multi-syllable whole word carries
                // exactMultiBonus there; correction
                // variants decode to >= 2 syllables
                // by construction, so the term rides
                // here too instead of a merge-time
                // lane window compensating for its
                // absence (2026-12-25 root step).
                let score = row.freq
                    + Self.exactMultiBonus - penalty
                if score > (codeCorrBest[row.word]
                    ?? Int.min) {
                    codeCorrBest[row.word] = score
                }
            }
        }
        cacheBypass = false
        PerfLog.recordCounter(
            "codeCorrGenerated",
            by: codeCorrBest.count)
        let result = codeCorrBest
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map { ($0.key, $0.value) }
        codeCorrCache[codeBuffer] = result
        codeCorrPenalty.removeAll(keepingCapacity: true)
        codeCorrBest.removeAll(keepingCapacity: true)
        PerfLog.recordAllocStep("codeCorr")
        return result
    }

    func candidates(for buffer: String,
                    previousWord: String = "",
                    boundaries: [Int]? = nil)
        -> [Candidate] {
        // Spike attribution (1.0.61 compute max
        // 107.76 single): lock wait vs in-engine
        // stages, so the next log separates queueing
        // behind full-set/learning work from cold
        // pages inside the compute itself.
        let lockT0 = CFAbsoluteTimeGetCurrent()
        lock.lock()
        PerfLog.recordStage("qp-lockwait", lockT0)
        defer { lock.unlock() }
        return candidatesLocked(for: buffer, fullSet: false,
                                previousWord: previousWord,
                                boundaries: boundaries)
    }

    /// Full candidate set for the expanded panel: same
    /// order, wider tail (single syllable reaches every
    /// character, yi -> 乙 included).
    func fullCandidates(for buffer: String,
                        previousWord: String = "",
                        boundaries: [Int]? = nil)
        -> [Candidate] {
        lock.lock()
        defer { lock.unlock() }
        return candidatesLocked(for: buffer, fullSet: true,
                                previousWord: previousWord,
                                boundaries: boundaries)
    }

    private func candidatesLocked(for buffer: String,
                                  fullSet: Bool,
                                  previousWord: String = "",
                                  boundaries: [Int]? = nil)
        -> [Candidate] {
        syncDictionaryGenerationLocked()
        let buf = Self.normalized(buffer)
        guard !buf.isEmpty,
              buf.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return [] }
        currentFuzzy = Settings.fuzzyPinyin
        currentFuzzyKey = currentFuzzy.sorted()
            .joined(separator: ",")
        let cacheKey = CandidateKey(
            buf: buf, previousWord: previousWord,
            fullSet: fullSet, fuzzyKey: currentFuzzyKey,
            boundaries: boundaries)
        if let cached = candidateCache[cacheKey] {
            candidateCache.touch(cacheKey)
            PerfLog.recordCounter("qpCandHit")
            return cached
        }
        PerfLog.recordCounter("qpCandMiss")
        loadLearningIfNeededLocked()
        gramProbesUsed = 0
        gramCorrProbesUsed = 0
        gramBudgetMiss.removeAll()
        let n = buf.count
        // Known syllable boundaries (decoded
        // shuangpin): segmentation/coverage/jianpin
        // verdicts are known; lanes that guess them
        // are skipped.
        let knownSeg: [String]? = boundaries.flatMap {
            bounds -> [String]? in
            let chars = Array(buf)
            guard bounds.first == 0, bounds.last == n
            else { return nil }
            return zip(bounds, bounds.dropFirst()).map {
                String(chars[$0..<$1])
            }
        }
        // Buffer-class features computed once and shared
        // by the lanes below (jianpin verdict, typo
        // gate, prefix cap): each used to re-run its own
        // segmentation/coverage DP over the same buffer.
        var segmentable = false
        var coverage = 0
        // text+consumed -> (score, lane). Lane tags feed
        // the shared model rerank: beam compositions are
        // .beamClean, tail completions .fuzzy (a guess at
        // the unfinished syllable, lane-isolated from
        // exact like shuangpin correction guesses),
        // everything else .exact.
        struct BestKey: Hashable {
            let text: String
            let consumed: Int
        }
        // (score, source, lowEvidence, learnInScore,
        // learnPinned): learning identity rides the
        // winning row, priced only where a lane
        // actually adds it (boost loop / learned
        // phrase below); every other offer is 0.
        var best = MergeTable<
            BestKey,
            (Int, Candidate.Source, Bool, Int, Bool)>(
            policy: .maxWins) { $0.0 > $1.0 }
        best.reserveCapacity(128)
        func offer(_ text: String, _ score: Int, _ consumed: Int,
                   _ source: Candidate.Source = .exact,
                   _ lowEvidence: Bool = false,
                   learn: Int = 0, pinned: Bool = false) {
            best.offer(
                BestKey(text: text, consumed: consumed),
                (score, source, lowEvidence,
                 learn, pinned))
        }
        // A word matched as full syllables over the
        // whole buffer (exact lane), tracked from
        // spanWords coverage: mixed/initials guesses
        // also carry .exact source and used to count
        // as exact-full, blocking typo correction of
        // the buffer that produced them (haowjd).
        var fullExactCoverage = false
        var bestExactEvidence: Int?
        var bestInitialsEvidence: Int?
        var corrRows: [(String, Int, Int, Bool)] = []
        var beamTopNorm: Int?
        var beamCoherentNorm: Int?
        var misinputPen = 0

        // Stage attribution (qp- prefix): this engine had
        // zero stage samples while compute counted every
        // key, so a mixed-mode log's compute p95 had no
        // lane attribution at all (1.0.5: compute n=465,
        // shuangpin stages n=6-13). One clock read + one
        // capped-array append per lane, same cost class
        // as the shuangpin stages.
        var stageT0 = CFAbsoluteTimeGetCurrent()
        if n == 1 {
            // Single letter must produce common characters:
            // exact syllable (a/e/o) plus top chars by
            // initial. Jianpin starts here.
            if Self.syllables.contains(buf) {
                for row in byPinyin(buf,
                                    limit: fullSet ? 1200 : 60) {
                    offer(row.word, row.freq, 1,
                          .exact, row.freqIsNeutral)
                }
            }
            for row in byInitials(
                buf, limit: fullSet ? 2000 : 300,
                wordLength: 1) {
                offer(row.word, row.freq, 1,
                      .exact, row.freqIsNeutral)
            }
            PerfLog.recordStage("qp-single", stageT0)
            stageT0 = CFAbsoluteTimeGetCurrent()
        } else {
            for (rank, word) in spanWords(
                buf, forBeam: false,
                allowInitials: true,
                knownSeg: knownSeg).enumerated() {
                if word.coverage >= n, word.subs == 0 {
                    fullExactCoverage = true
                }
                // Raw evidence only: word.evidence is
                // the row frequency before multi/pair
                // bonuses and lane offsets; fuzzy and
                // neutral-floor rows carry none.
                if word.subs == 0, !word.lowEvidence {
                    if word.coverage >= n {
                        if bestExactEvidence == nil
                            || word.evidence
                                > bestExactEvidence! {
                            bestExactEvidence =
                                word.evidence
                        }
                    } else if word.coverage == 0,
                              word.syllables == n,
                              bestInitialsEvidence == nil
                                || word.evidence
                                    > bestInitialsEvidence! {
                        bestInitialsEvidence =
                            word.evidence
                    }
                }
                // Pair bonus only for the head:
                // spanWords returns up to 120 sorted
                // words and every one probed the gram
                // mmap (qp-span spike cohort, 1.0.8 log
                // p95 30.74); below rank 32 the bonus
                // cannot reach the visible head.
                offer(word.word,
                      word.score + (rank < 32
                          ? pairBonus(last: previousWord,
                                      word: word.word)
                          : 0),
                      n, word.subs > 0
                          ? .fuzzy : .exact,
                      word.lowEvidence)
            }
            PerfLog.recordStage("qp-span", stageT0)
            stageT0 = CFAbsoluteTimeGetCurrent()
            // Buffer-type feature: no syllable segmentation
            // + exact initials hits = jianpin buffer, tail
            // completions get the extra prior (see
            // offTailJianpin).
            let segs: [[String]]
            let jianpin: Bool
            if let knownSeg {
                segs = knownSeg.allSatisfy {
                    Self.syllables.contains($0)
                } ? [knownSeg] : []
                segmentable = !segs.isEmpty
                coverage = knownSeg.filter {
                    Self.syllables.contains($0)
                }.reduce(0) { $0 + $1.count }
                jianpin = false
            } else {
                segs = segmentations(buf)
                segmentable = isSegmentable(buf)
                coverage = syllableCoverage(buf)
                jianpin = segs.isEmpty
                    && !byInitials(buf, limit: 20,
                                   syllables: n).isEmpty
            }
            let exactExists = segs.contains {
                !byPinyin($0.joined(separator: " "),
                          limit: 1).isEmpty
            }
            PerfLog.recordStage("qp-features", stageT0)
            stageT0 = CFAbsoluteTimeGetCurrent()
            // Initial-unit parse lane (rsh = r|sh): real
            // words under the digraph parse, consumed
            // whole. Audit jianpin-units top1 0 -> 34/21
            // fit/test; short-jianpin unchanged.
            if jianpin || (segs.isEmpty
                           && coverage * 2 <= n) {
                for key in unitParseKeys(buf) {
                    for word in spanWords(
                        key, forBeam: false,
                        allowInitials: true).prefix(20)
                    where word.syllables == key.count {
                        offer(word.word, word.score, n,
                              word.subs > 0
                                  ? .fuzzy : .exact,
                              word.lowEvidence)
                    }
                }
            }
            for (word, score, low) in (
                knownSeg == nil
                    || !Self.syllables.contains(
                        knownSeg!.last ?? "")
                    ? tailWords(buf, knownSeg: knownSeg) : []) {
                offer(word, score
                      + (jianpin ? Self.offTailJianpin : 0)
                      - (exactExists ? Self.tailExactExtra : 0),
                      n, .fuzzy, low)
            }
            PerfLog.recordStage("qp-tail", stageT0)
            stageT0 = CFAbsoluteTimeGetCurrent()
            if (boundaries != nil
                    && (2...20).contains(knownSeg?.count ?? 0))
                || (n <= 36 && (n >= 4 || (jianpin && n >= 2)
                || (n >= 3 && segs.isEmpty
                    && coverage * 2 <= n))) {
                // Segmentable probe runs clean-first:
                // strong coherent clean discards
                // corrected rows anyway, so corrected
                // edges run only when that verdict
                // fails (single pass paid them on
                // nearly every beam key). Rerun
                // identity: gram memo + budget-miss
                // set persist, corrected budget is
                // separate; only divergence is the
                // final 8192 early prune (clean-only
                // bucket may stay under it, keeping
                // clean states -- eval-verified).
                let segProbe = !segs.isEmpty
                    && !fullExactCoverage
                    && (knownSeg.map { $0.count <= 6 }
                        ?? (n <= Self.typoSegMaxLetters))
                let corrIntent = CandidatePipeline
                    .correctionIntent(
                        n: n, segsEmpty: segs.isEmpty,
                        coverage: coverage,
                        fullExactCoverage:
                            fullExactCoverage,
                        typingInProgress: {
                            typingInProgress(
                                buf,
                                exactFull:
                                    fullExactCoverage)
                        },
                        segProbe: segProbe)
                if corrIntent {
                    stat("qpCorrIntent")
                }
                let beamCleanT0 =
                    CFAbsoluteTimeGetCurrent()
                var beamResult = beam(
                    buf, previous: previousWord,
                    allowInitials: segs.isEmpty,
                    corrected: corrIntent && !segProbe,
                    boundaries: boundaries)
                if corrIntent, segProbe {
                    let cleanTopNorm =
                        beamResult.0.map(\.1).max()
                        ?? Int.min
                    let cleanCoherent =
                        beamResult.3.map {
                            $0 >= cleanTopNorm
                                - Self
                                    .corrSegCoherentWindow
                        } ?? false
                    if cleanCoherent,
                       cleanTopNorm
                           > Self.corrSegCleanMax {
                        stat("qpCorrCoherentDiscard")
                    } else {
                        stat("qpCorrRerun")
                        beamResult = beam(
                            buf,
                            previous: previousWord,
                            allowInitials: false,
                            corrected: true,
                            boundaries: boundaries)
                    }
                }
                PerfLog.recordStage(
                    "qp-beam-clean", beamCleanT0)
                let (full, prefix, corr,
                     coherentNorm) = beamResult
                corrRows = corr
                beamTopNorm = full.map(\.1).max()
                beamCoherentNorm = coherentNorm
                var intercept: Int
                if jianpin || (segs.isEmpty
                               && coverage * 2 <= n) {
                    // Jianpin / low-coverage initials
                    // intent at any length: one length-
                    // scaled intercept (see interceptBase),
                    // evidence-scaled on the shared scale
                    // (strong initials evidence keeps it,
                    // weak suppresses beam invention; a
                    // half-syllable buffer haowjd first
                    // scales by its uncovered share).
                    let base = Self.interceptBase
                        + Self.interceptPerLetter * n
                    intercept = Self.evidenceIntercept(
                        jianpin
                            ? base
                            : base * (n - coverage) / n,
                        bestInitialsEvidence
                            ?? bestExactEvidence,
                        suppress: false)
                } else if segs.isEmpty && !jianpin
                    && coverage >= n - 2
                    && typingInProgress(
                        buf, exactFull: fullExactCoverage) {
                    // Dangling tail (xu qiu wen + d):
                    // composition intent, intercept
                    // scaled by coverage and exact
                    // evidence instead of the 3400
                    // cliff at the last key.
                    intercept = Self.evidenceIntercept(
                        Self.segBeamIntercept
                            * coverage / n,
                        bestExactEvidence,
                        suppress: true)
                } else if !segs.isEmpty {
                    // Segmentable: composition intent
                    // onto the word scale, suppressed
                    // continuously by exact evidence
                    // (weak exact word: near-full
                    // intercept; common exact word:
                    // interceptMin floor). Headword
                    // taper applies to the base first.
                    var base = Self.segBeamIntercept
                    let chars = Array(buf)
                    for cut in [n - 1, n - 2]
                    where cut >= 2
                        && !Self.particleSyllables
                            .contains(
                                String(chars[cut...]))
                        && headIsExactWord(
                            String(chars[..<cut])) {
                        base -= Self.segHeadwordTaper
                        break
                    }
                    intercept = Self.evidenceIntercept(
                        base, bestExactEvidence,
                        suppress: true)
                } else {
                    intercept = 0
                }
                let uncovPenalty = segs.isEmpty && !jianpin
                    && !(coverage >= n - 2
                         && intercept != 0)
                    ? Self.beamUncovWeight * (n - coverage)
                    : 0
                // Known boundaries are decoder evidence:
                // the buffer is not other-mode code
                // typed into quanpin, so the misinput
                // feature does not apply (and its
                // cold pair-code load stays out of the
                // decoded path's first keys).
                misinputPen = boundaries == nil
                    ? misinputPenalty(
                        buf, coverage: coverage,
                        jianpin: jianpin)
                    : 0
                for (text, score, consumed, low) in full {
                    offer(text, score + intercept
                          - uncovPenalty - misinputPen,
                          consumed, .beamClean, low)
                }
                for (text, score, consumed, low)
                in prefix {
                    offer(text, score, consumed,
                          .beamClean, low)
                }
            }
            PerfLog.recordStage("qp-beam", stageT0)
            stageT0 = CFAbsoluteTimeGetCurrent()
            // Longest-prefix word lane: segment commit must
            // always be reachable (nihaoma -> 你好 first,
            // nssmn -> 你说什么）.
            var hits = 0
            var prefixLengths: [(Int, [String]?)] = []
            if let boundaries, let knownSeg {
                for (index, bound) in boundaries
                    .dropFirst().dropLast().enumerated()
                    .reversed().prefix(3) {
                    prefixLengths.append(
                        (bound,
                         Array(knownSeg[...index])))
                }
            } else {
                var length = n - 1
                while length >= max(2, n - 6) {
                    prefixLengths.append((length, nil))
                    length -= 1
                }
            }
            for (length, seg) in prefixLengths
            where hits < 2 {
                let words = spanWords(
                    String(buf.prefix(length)),
                    forBeam: false, allowInitials: true,
                    knownSeg: seg)
                if !words.isEmpty {
                    hits += 1
                    // Head set keeps the top 6 prefix
                    // words per length; the expand full
                    // set must not truncate the single
                    // characters among them (ba chang
                    // showed only the first 6 ba chars
                    // of 31). Multi-char prefix words
                    // keep the head cap in both depths.
                    for (index, word)
                        in words.enumerated()
                    where index < 6
                        || (fullSet
                            && word.word.count == 1) {
                        offer(word.word,
                              word.score + Self.offPrefix
                                  - (n - length) * 60,
                              length, word.subs > 0
                                  ? .fuzzy : .exact,
                              word.lowEvidence)
                    }
                }
            }
            if fullSet,
               let first = knownSeg?.first
                   ?? segs.first?.first,
               Self.syllables.contains(first) {
                // The prefix lane above reads spanWords,
                // whose exact fetch caps at 60 rows, so
                // a crowded first syllable (yi 135
                // chars, shi 79) still lost its tail
                // in the expand grid and the 单字 tab,
                // which filters this same set by the
                // first unit. Fetch the first syllable's
                // exact singles whole (yi reaches 875
                // with the rare-char pack; 1200 leaves
                // headroom) -- expand
                // only, async, never per keystroke.
                let consumed = first.count
                for row in byPinyin(first, limit: 1200)
                where row.word.count == 1 {
                    offer(row.word,
                          row.freq + (consumed < n
                              ? Self.offPrefix
                                  - (n - consumed) * 60
                              : 0),
                          consumed, .exact,
                          row.freqIsNeutral)
                }
            }
            PerfLog.recordStage("qp-prefix", stageT0)
            stageT0 = CFAbsoluteTimeGetCurrent()
        }

        // Typo correction lane: a long buffer with no
        // full-coverage candidate (hiuxuanci for
        // houxuanci, i/o QWERTY neighbours) used to fall
        // through to one fallback char -- candidate-empty
        // class. One-edit variants (adjacent-key and
        // vowel substitution/insertion, delete,
        // transpose) contribute exact words at a
        // correction penalty, tail completions, or beam
        // compositions when no exact word exists; .fuzzy
        // lane-isolated in rerank. Bounded by variant
        // budgets below; the unbounded lane was the
        // compute p95/max cohort (2026-12-15 logs:
        // qp-typo max 84ms, compute-qp<=8 p95 30-36).
        let fullNow = best.entries.compactMap { key, value -> Int? in
            key.consumed == n ? value.0 : nil
        }
        // Dead end = no full coverage, or (non-segmentable
        // buffer only) best full coverage is beam garbage
        // below the credibility floor. A segmentable long
        // sentence legitimately scores low normalised and
        // must not trigger correction variants.
        let deadEnd = fullNow.isEmpty
            || (!segmentable
                && (fullNow.max() ?? 0) < Self.fullCredibleFloor)
        // Typo intent is a near-segmentable buffer
        // (coverage at least half the letters). Pure
        // initials strings are jianpin intent: running
        // one-edit variants x spanWords plus beams on
        // every keystroke was both the compute spike
        // cohort and the fuzzy-garbage source on
        // long-jianpin buffers.
        // Illegal-segment rule: a near-segmentable
        // buffer that does not segment contains an
        // illegal syllable segment (fian in
        // yongfianxin); correction intent is established
        // and the lane must run unless a word matched
        // as full syllables already covers the buffer
        // as typed (mixed xgei; jianpin is low-coverage
        // and excluded above). Beam garbage above the
        // credibility floor （用典型 1201) used to block
        // correction entirely.
        var typoRun = deadEnd
            || (!segmentable && !fullExactCoverage)
        if typoRun, n >= 5,
           typingInProgress(buf,
                            exactFull: fullExactCoverage) {
            typoRun = false
        }
        if n >= 5, typoRun, coverage * 2 >= n {
            stat(deadEnd ? "qpTypoDeadEnd"
                 : "qpTypoIllegalSeg")
            // Exact-word correction via the probe
            // mechanism (segmentable region variants,
            // indexed byPinyin, scored sort) plus the
            // corrected compositions from the main beam
            // pass. Replaces variant span/tail probes
            // and up to 8 variant beams per keystroke
            // (qp-typo p95 44.85ms device cohort).
            cacheBypass = true
            var scored: [(best: Int,
                          rows: [(String, Int, Bool)])] = []
            let variants = typoVariants(buf)
            for variant in variants
            where isSegmentable(variant) {
                var rows: [(String, Int, Bool)] = []
                for seg in segmentations(variant) {
                    for row in byPinyin(
                        seg.joined(separator: " "),
                        limit: 4) {
                        rows.append((row.word, row.freq
                            + (seg.count >= 2
                               ? Self.exactMultiBonus : 0),
                            row.freqIsNeutral))
                    }
                }
                if let bestRow = rows.map(\.1).max() {
                    scored.append((bestRow, rows))
                }
            }
            scored.sort { $0.best > $1.best }
            for entry in scored.prefix(6) {
                for (word, score, low) in entry.rows
                    .sorted(by: { $0.1 > $1.1 })
                    .prefix(3) {
                    offer(word, score - Self.typoExactPenalty, n, .fuzzy,
                          low)
                }
            }
            // Mixed span words + tail completions of
            // the best-coverage variants: the intended
            // word may match a corrected variant as
            // full syllables plus initials, or sit one
            // tail guess past a variant that itself
            // does not segment. The old variant lane
            // carried both classes; bounded to the
            // top 6 variants by syllable coverage.
            let tailVariants = variants
                .map { ($0, syllableCoverage($0)) }
                .sorted { $0.1 > $1.1 }
                .prefix(6)
            for (variant, _) in tailVariants {
                for word in spanWords(
                    variant, forBeam: false,
                    allowInitials: true
                ).prefix(12)
                where word.coverage * 2 >= variant.count {
                    offer(word.word, word.score - Self.typoExactPenalty, n,
                          .fuzzy, word.lowEvidence)
                }
                for (word, score, low) in
                    tailWords(variant).prefix(3) {
                    offer(word, score - Self.typoExactPenalty, n, .fuzzy,
                          low)
                }
            }
            cacheBypass = false
            let uncovPenalty = Self.corrUncovWeight
                * max(0, n - coverage - 2)
            stat("qpCorrRowsOffer", min(
                Self.beamCorrOfferCap, corrRows.count))
            for (text, score, _, low)
            in corrRows.prefix(Self.beamCorrOfferCap) {
                offer(text,
                      score + Self.typoBeamIntercept
                          - uncovPenalty - misinputPen,
                      n, .corrected, low)
            }
        } else if segmentable, !fullExactCoverage,
                  knownSeg.map({ (2...6).contains($0.count) })
                      ?? (n >= 5
                          && n <= Self.typoSegMaxLetters) {
            // Segmentable-buffer typo probe: a vowel typo
            // that stays segmentable (qunping for
            // quanping) reads as beam garbage （群平） and
            // the illegal-segment gate never fires --
            // the whole class recovered 0/240 offline.
            // Cheap probe: one-edit variants that segment
            // cleanly, exact words only, plus beam top
            // for the best variants (quanping -> 全拼
            // composition; 全拼 is not a dictionary
            // word). Admission margin keeps sentence
            // compositions （好玩的） untouched.
            cacheBypass = true
            var scored: [(best: Int, variant: String,
                          rows: [(String, Int, Bool)],
                          penalty: Int)] = []
            // Known boundaries: corrected beam edges
            // already carry whole-word correction at
            // syllable spans; the letter-variant probe
            // would re-probe ~5 variants per letter
            // for the same rows. Keep only the cheap
            // final-equivalence probe below.
            for variant in boundaries == nil
                ? typoVariants(buf) : []
            where isSegmentable(variant) {
                var rows: [(String, Int, Bool)] = []
                for seg in segmentations(variant) {
                    // Top 4 per segmentation: only the
                    // best row (admission) and top 3
                    // offers are used; 12 materialised
                    // rows per variant per key was probe
                    // churn (audit-identical at 4).
                    for row in byPinyin(
                        seg.joined(separator: " "),
                        limit: 4) {
                        rows.append((row.word, row.freq
                            + (seg.count >= 2
                               ? Self.exactMultiBonus : 0),
                            row.freqIsNeutral))
                    }
                }
                if let bestRow = rows.map(\.1).max() {
                    scored.append((bestRow, variant, rows,
                                   0))
                }
            }
            do {
                // Final-equivalence variants of the
                // as-typed segmentation, one swapped
                // syllable each; same admission margin
                // and beam budget as the probe above.
                var seenVariants = Set(
                    scored.map(\.variant))
                for seg in knownSeg.map({ [$0] })
                    ?? segmentations(buf) {
                    for index in seg.indices {
                        for swapped in typoFinalVariants(
                            seg[index]) {
                            var variantSeg = seg
                            variantSeg[index] = swapped
                            let variant = variantSeg.joined()
                            guard seenVariants.insert(
                                variant).inserted
                            else { continue }
                            var rows: [(String, Int, Bool)]
                                = []
                            for row in byPinyin(
                                variantSeg.joined(
                                    separator: " "),
                                limit: 4) {
                                rows.append((
                                    row.word, row.freq
                                        + (seg.count >= 2
                                           ? Self
                                               .exactMultiBonus
                                           : 0),
                                    row.freqIsNeutral))
                            }
                            if let bestRow = rows.map(\.1)
                                .max() {
                                scored.append((
                                    bestRow, variant, rows,
                                    -Self.typoFinalBonus))
                            }
                        }
                    }
                }
            }
            scored.sort {
                $0.best - $0.penalty
                    > $1.best - $1.penalty
            }
            let bestFull = fullNow.max() ?? 0
            if let top = scored.first,
               top.best - top.penalty
                   >= bestFull - Self.typoSegMargin {
                for entry in scored.prefix(6) {
                    for (word, score, low) in entry.rows
                        .sorted(by: { $0.1 > $1.1 })
                        .prefix(3) {
                        offer(word,
                              score - entry.penalty,
                              n, .fuzzy, low)
                    }
                }
            }
            // Corrected compositions are admitted
            // whether or not an exact whole-word
            // variant exists (a composition typo has
            // none); the coherence margin decides the
            // intercept (see corrSegMargin).
            // Continuous evidence feature (root cure
            // R2/R3): margin, clean weakness and
            // coherence scale the intercept between
            // base and boost; no three-step jump.
            var corrIntercept = Self.typoSegBeamIntercept
            var corrBoosted = false
            if let corrTop = corrRows.map(\.1).max(),
               let beamTopNorm {
                let margin = corrTop - beamTopNorm
                let ramp = { (x: Int) in
                    min(1.0, max(0.0, Double(x) / 100))
                }
                let strength = ramp(margin - 100)
                    * ramp(Self.corrSegMarginMax - margin)
                    * min(1.0, max(0.0,
                        Double(700 - beamTopNorm) / 400))
                let coherent = beamCoherentNorm.map {
                    min(1.0, max(0.0,
                        Double($0 - beamTopNorm
                            + Self.corrSegCoherentWindow)
                            / Double(
                                Self.corrSegCoherentWindow)))
                } ?? 0
                let boost = Double(
                    Self.corrSegBoostIntercept)
                    - coherent * Double(
                        Self.corrSegBoostIntercept
                        - Self
                            .corrSegBoostCoherentIntercept)
                corrIntercept = Int(
                    Double(Self.typoSegBeamIntercept)
                    + strength * (boost - Double(
                        Self.typoSegBeamIntercept)))
                corrBoosted = strength > 0.5
            }
            let corrOfferCap = corrBoosted
                ? Self.beamCorrOfferCap
                : Self.beamCorrOfferCapSegBase
            stat("qpCorrRowsOffer", min(
                corrOfferCap, corrRows.count))
            for (text, score, _, low)
            in corrRows.prefix(corrOfferCap) {
                offer(text,
                      score + corrIntercept
                          - misinputPen,
                      n, .corrected, low)
            }
            cacheBypass = false
        }

        PerfLog.recordStage("qp-typo", stageT0)
        stageT0 = CFAbsoluteTimeGetCurrent()
        if best.isEmpty {
            // Candidate list is never empty: fall back to
            // the commonest character for the first letter,
            // consuming one letter, so typing can proceed.
            // First letter may not be an initial at
            // all (other-mode code buffers): scan to
            // the first position that can produce a
            // character instead of raw letters.
            for (pos, ch) in buf.enumerated() {
                if let row = byInitials(
                    String(ch), limit: 300,
                    wordLength: 1).first {
                    offer(row.word,
                          row.freq + Self.offPrefix,
                          pos + 1, .exact,
                          row.freqIsNeutral)
                    break
                }
            }
        }
        if best.isEmpty {
            // Dictionary not installed yet (delivery is a
            // later step): raw letters, so the keyboard
            // still functions and nothing crashes.
            offer(buf, 0, n, .exact, true)
        }

        // Learned phrases for the exact typed code merge in
        // even when the dictionary has no such word (a
        // hand-assembled name stays selectable). Their
        // offer already carries learnBoost; the boost
        // loop below skips them (no double count).
        var learnedPhraseTexts = Set<String>()
        if let learned = learning[buf] {
            // Coverage discipline: a learned text
            // shorter than the buffer's syllable count
            // is a partial-coverage pick (or legacy
            // row), not a full-code phrase -- offering
            // it at consumed=n made a single char
            // cap-exempt and rerank-grouped as full
            // coverage. It still ranks through its
            // prefix lane with the learning boost.
            let syllableCount = knownSeg?.count
                ?? segmentations(buf).first?.count
                ?? 1
            for (word, count) in learned
            where (word.count >= syllableCount
                // Symbol picks （摄氏度 -> ℃) are one
                // glyph under a multi-syllable name:
                // full-coverage by construction, not a
                // partial-coverage single char.
                || Self.isSymbolText(word))
                && best[BestKey(text: word, consumed: n)]
                    == nil {
                learnedPhraseTexts.insert(word)
                offer(word,
                      3000 + Self.learnBoost(count), n,
                      learn: Self.learnBoost(count),
                      pinned: count >= 3)
            }
        }

        // Learning boost enters BEFORE the prefix cap.
        // Boost is keyed by the consumed prefix code, so
        // a habitually picked single char （是 under shi,
        // 吗 under ma) otherwise breaks the cap invariant
        // and outranks the whole word covering the
        // buffer (shiwo: 是 over 是我； mao: 吗 e=6079 =
        // capped 5329 + 750 boost, over 毛）. Inside the
        // cap, prefix candidates stay below the best
        // boosted full-coverage score.
        // Prefix codes once per consumed length.
        let prefixCodes = (0...n).map { String(buf.prefix($0)) }
        for (key, value) in best.entries {
            let consumed = key.consumed
            let text = key.text
            let count = learning[prefixCodes[consumed]]?[text] ?? 0
            if count > 0,
               !(consumed == n
                 && learnedPhraseTexts.contains(text)) {
                // Keyed by the candidate's own
                // consumed code; identity priced here,
                // pin from the same count.
                best[key] = (value.0
                    + Self.learnBoost(count),
                    value.1, value.2,
                    Self.learnBoost(count),
                    count >= 3)
            }
        }

        // Prefix cap, two-tier anchor (see
        // capAnchorFloor): single-char prefix candidates
        // never outrank the best full-coverage score;
        // multi-char prefix words cap only under a
        // credible evidence anchor, and sit a small
        // fitted lead over a neutral-floor best reading
        // (common word first, addon name reachable).
        // One pass for the three full-coverage
        // maxima (was three entries snapshots +
        // three compactMap arrays + repeated max()).
        var allFullMax: Int?
        var evidenceFullMax: Int?
        var neutralFullMax: Int?
        // Other-mode code evidence: beam/corrected
        // invention is not a credible cap anchor, but
        // an exact/fuzzy full reading is (a typo
        // buffer hitting the same evidence keeps its
        // corrected exact word above prefix commit).
        var misinputAnchorMax: Int?
        for (key, value) in best.entries
        where key.consumed == n {
            if allFullMax == nil || value.0 > allFullMax! {
                allFullMax = value.0
            }
            if value.2 {
                if neutralFullMax == nil
                    || value.0 > neutralFullMax! {
                    neutralFullMax = value.0
                }
            } else if evidenceFullMax == nil
                || value.0 > evidenceFullMax! {
                evidenceFullMax = value.0
            }
            if value.1 != .beamClean,
               value.1 != .corrected,
               misinputAnchorMax == nil
                   || value.0 > misinputAnchorMax! {
                misinputAnchorMax = value.0
            }
        }
        let neutralAnchor = neutralFullMax != nil
            && (evidenceFullMax == nil
                || neutralFullMax! > evidenceFullMax!)
        if neutralAnchor,
           evidenceFullMax == nil
               || evidenceFullMax! < Self.capAnchorFloor,
           let anchor = neutralFullMax {
            let words = best.entries.filter {
                $0.key.consumed < n && $0.key.text.count >= 2
            }
            var topScore: Int?
            for word in words {
                if topScore == nil
                    || word.value.0 > topScore! {
                    topScore = word.value.0
                }
            }
            if let top = topScore {
                for (key, value) in words {
                    let capped = anchor + Self.capNeutralLead
                        - (top - value.0) / 4
                        - (n - key.consumed) * 10
                    if value.0 > capped {
                        best[key] = (capped, value.1,
                            value.2,
                            CandidatePipeline
                                .learnNetAfterCap(
                                    learn: value.3,
                                    preCap: value.0,
                                    postCap: capped),
                            value.4)
                    }
                }
            }
        }
        for (key, value) in best.entries {
            let consumed = key.consumed
            guard consumed < n else { continue }
            var anchor: Int?
            if key.text.count >= 2, neutralAnchor {
                anchor = evidenceFullMax
                if anchor == nil
                    || anchor! < Self.capAnchorFloor {
                    continue
                }
            } else {
                anchor = allFullMax
            }
            guard var anchor,
                  segmentable
                      || anchor >= Self.fullCredibleFloor
            else { continue }
            if misinputPen > 0, !segmentable {
                guard let misinputAnchorMax else {
                    continue
                }
                anchor = misinputAnchorMax
            }
            let cap = anchor - 150
            guard value.0 > cap else { continue }
            // Soft cap: hard cap flattened every prefix
            // candidate to one score (anjm 安检/安静/
            // 按键 all 3013, order by text sort).
            // Preserve the spread, compressed 4:1.
            let cappedScore = cap
                - (n - consumed) * 10 - 200
                + min(190, (value.0 - cap) / 4)
            best[key] = (cappedScore, value.1, value.2,
                CandidatePipeline.learnNetAfterCap(
                    learn: value.3, preCap: value.0,
                    postCap: cappedScore),
                value.4)
        }

        var ranked: [Candidate] = []
        ranked.reserveCapacity(best.count)
        for (key, value) in best.entries {
            // Learning boost already applied above,
            // before the prefix cap.
            ranked.append(Candidate(
                text: key.text, consumed: key.consumed,
                score: value.0, source: value.1,
                lowEvidence: value.2,
                learnInScore: value.3,
                learnPinned: value.4))
        }
        // One row per text: the same word via exact
        // (full consumed) and prefix lanes is one
        // candidate; keep its best score (device expand
        // panel showed duplicate rows).
        var byText = MergeTable<String, Candidate>(
            policy: .maxWins) {
            ($0.score, $0.consumed) > ($1.score, $1.consumed)
        }
        byText.reserveCapacity(ranked.count)
        for candidate in ranked {
            byText.offer(candidate.text, candidate)
        }
        ranked = byText.values
        ranked.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.consumed != $1.consumed {
                return $0.consumed > $1.consumed
            }
            return $0.text < $1.text
        }
        if let bestScore = ranked.first?.score {
            // Correction rows do not raise the admission
            // floor: a typo exact word (wuanan -> 晚安
            // 4221) evicted the legitimate beam
            // composition from the full set. Reference
            // is the best non-correction full-coverage
            // score.
            var reference = bestScore
            var foundReference = false
            for cand in ranked
            where cand.source != .fuzzy
                && cand.source != .corrected
                && cand.consumed == n {
                if !foundReference
                    || cand.score > reference {
                    reference = cand.score
                    foundReference = true
                }
            }
            let floor = reference - Self.admissionWindow
            var keptRanked = 0
            for index in ranked.indices {
                let cand = ranked[index]
                guard cand.source != .beamClean
                    || cand.score >= floor
                    || index < Self.admissionKeep
                else { continue }
                ranked[keptRanked] = cand
                keptRanked += 1
            }
            ranked.removeLast(ranked.count - keptRanked)
        }
        if ranked.count > 2 {
            let head = Array(ranked.prefix(Self.diversityHead))
            let tail = Array(ranked.dropFirst(Self.diversityHead))
            var placed: [Candidate] = []
            placed.reserveCapacity(ranked.count)
            var rest = head
            // Pre/suf keys once: greedy scan rebuilt
            // both per candidate per placement.
            var restPre: [String?] = head.map {
                $0.text.count >= 2 ? String($0.text.prefix(2)) : nil
            }
            var restSuf: [String?] = head.map {
                $0.text.count >= 2 ? String($0.text.suffix(2)) : nil
            }
            var preCount: [String: Int] = [:]
            var sufCount: [String: Int] = [:]
            while !rest.isEmpty {
                var bestIndex = 0
                var bestKey = Int.min
                var bestConsumed = Int.min
                for (index, cand) in rest.enumerated() {
                    var shared = 0
                    if let pre = restPre[index],
                       let suf = restSuf[index] {
                        shared = (preCount[pre] ?? 0)
                            + (sufCount[suf] ?? 0)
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
                let chosenPre = restPre.remove(at: bestIndex)
                let chosenSuf = restSuf.remove(at: bestIndex)
                placed.append(chosen)
                if let chosenPre, let chosenSuf {
                    preCount[chosenPre, default: 0] += 1
                    sufCount[chosenSuf, default: 0] += 1
                }
            }
            placed.append(contentsOf: tail)
            ranked = placed
        }
        // English/mixed by score (root cure R4):
        // raw English 3500 lowEvidence, mixed the
        // Chinese prefix score; insert where the
        // score lands, no index claim.
        if boundaries == nil {
            var texts = Set(ranked.map(\.text))
            let english = Self.admittedEnglish(buf)
            var extra: [Candidate] = []
            if (english != nil || ranked.isEmpty),
               !texts.contains(english ?? buf) {
                extra.append(Candidate(
                    text: english ?? buf,
                    consumed: n, score: 3500,
                    lowEvidence: true))
                texts.insert(english ?? buf)
            }
            extra += mixedCandidates(
                buf, wholeEnglish: english != nil
            ).filter { !texts.contains($0.text) }
            for cand in extra {
                let at = ranked.firstIndex {
                    $0.score < cand.score
                } ?? ranked.count
                ranked.insert(cand, at: at)
            }
        }
        // Full-set cap must clear the whole first-
        // syllable single-char set (875 max with
        // the rare-char pack) on top
        // of the span/beam lanes, or rare singles
        // truncate off the tail on long buffers.
        // Expand-only and lazy-materialised; the
        // candidate cache byte quota still bounds it.
        ranked = Array(ranked.prefix(fullSet ? 1600 : 80))
        candidateCache[cacheKey] = ranked
        PerfLog.recordStage("qp-finish", stageT0)
        flushStatsLocked()
        return ranked
    }

    /// Chinese exact-word prefix (1-3 syllables of
    /// full pinyin) + exact English word-list tail
    /// (>= 3 letters, no completion: hennic gives
    /// nothing). At most 2, best prefix score first;
    /// the word list is checked before any dictionary
    /// query, as in Engine.mixedCandidates. Whole-
    /// buffer evidence beats a split guess: a whole-
    /// buffer English word or an exact Chinese word
    /// suppresses the mixed lane.
    private func mixedCandidates(
        _ buf: String, wholeEnglish: Bool
    ) -> [Candidate] {
        let chars = Array(buf)
        guard chars.count >= 5, !wholeEnglish
        else { return [] }
        for seg in segmentations(buf)
        where !byPinyin(seg.joined(separator: " "),
                        limit: 1).isEmpty {
            return []
        }
        var found: [Candidate] = []
        for split in 2...(chars.count - 3) {
            guard let english = EnglishWordList.shared
                .lookup(String(chars[split...]))
            else { continue }
            var best: (String, Int)?
            for seg in segmentations(
                String(chars[..<split]))
            where seg.count <= 3 {
                for row in byPinyin(
                    seg.joined(separator: " "), limit: 8) {
                    if best == nil
                        || row.freq > best!.1 {
                        best = (row.word, row.freq)
                    }
                }
            }
            if let best {
                found.append(Candidate(
                    text: best.0 + english,
                    consumed: chars.count,
                    score: best.1))
            }
        }
        found.sort { $0.score > $1.score }
        return Array(found.prefix(2))
    }

    // MARK: - Learning (isolated from shuangpin)

    private func learningURL() -> URL {
        SharedContainer.learningDirectory()
            .appendingPathComponent("qp_learning.json")
    }

    private func loadLearningIfNeededLocked() {
        guard !learningLoaded else { return }
        learningLoaded = true
        // Unified store, same file/format as before;
        // guarded load preserves a corrupt file as
        // .bak instead of letting the next save
        // overwrite the user's only copy.
        learning = LearningStore.loadGuarded(
            [String: [String: Int]].self,
            url: learningURL()) ?? [:]
    }

    /// Record a pick. Stored under the typed code and,
    /// when the word is in the dictionary, under its
    /// initials and concatenated pinyin too, so jianpin
    /// and full pinyin teach each other. The boost cap in
    /// candidatesLocked keeps this from polluting exact
    /// readings (nabian stays 那边）.
    /// A symbol-pack candidate: no Han glyphs, so its
    /// dictionary row's pinyin is the symbol's NAME
    /// （摄氏度 for ℃), longer than the glyph count.
    static func isSymbolText(_ word: String) -> Bool {
        !word.isEmpty && !word.unicodeScalars.contains {
            (0x3400...0x9FFF).contains($0.value)
        }
    }

    func learn(code: String, word: String) {
        guard !code.isEmpty, !word.isEmpty else { return }
        lock.lock()
        loadLearningIfNeededLocked()
        var keys: Set<String> = [code]
        for row in byWord(word) {
            let syllables = row.pinyin.split(separator: " ")
            if syllables.count == word.count
                || Self.isSymbolText(word) {
                keys.insert(syllables.joined())
                keys.insert(String(syllables.map { $0.first! }))
            }
        }
        for key in keys {
            learning[key, default: [:]][word, default: 0] += 1
        }
        // Leaf cap as well as key cap, via the unified
        // store prune both modes share.
        let pruned = LearningStore.pruneNested(
            &learning, leafCap: 12000,
            keyCap: Self.learningKeyCap,
            keepKeys: 3000)
        learningDirty = true
        // Pruning dropped other keys' boosts too:
        // bulk event; otherwise targeted by key.
        cacheRegistry.invalidate(
            pruned ? .prune : .learnedKeys(keys))
        scheduleLearningSaveLocked()
        lock.unlock()
    }

    /// Long-press 重置词频 in quanpin mode: drop the word
    /// from every learned key.
    func resetFrequency(_ word: String) {
        lock.lock()
        loadLearningIfNeededLocked()
        LearningStore.removeWord(word, from: &learning)
        learningDirty = true
        cacheRegistry.invalidate(.prune)
        scheduleLearningSaveLocked()
        lock.unlock()
    }

    /// First unsaved pick: 2s debounce capped at 10s
    /// total defer, shared DebouncedPersist mechanism.
    private func scheduleLearningSaveLocked() {
        learningScheduler.schedule { [weak self] in
            self?.flushLearning()
        }
    }

    /// Serialises flush writes in snapshot order: two
    /// concurrent flushes (debounce queue + disappear)
    /// could land the older snapshot last and resurrect
    /// stale learning. Generation is taken under
    /// `lock`; the write lock is held across the file
    /// write so writes land in generation order.
    private let learningWriteLock = NSLock()
    private var learningGeneration = 0
    private var learningWrittenGeneration = 0

    func flushLearning() {
        lock.lock()
        guard learningDirty else {
            lock.unlock()
            return
        }
        learningDirty = false
        learningGeneration &+= 1
        let generation = learningGeneration
        let snapshot = learning
        let url = learningURL()
        lock.unlock()
        learningWriteLock.lock()
        let alreadyNewer = generation
            < learningWrittenGeneration
        let written = alreadyNewer
            || LearningStore.write(snapshot, url: url)
        if written, generation > learningWrittenGeneration {
            learningWrittenGeneration = generation
        }
        learningWriteLock.unlock()
        if !written {
            lock.lock()
            learningDirty = true
            lock.unlock()
        }
    }
}
