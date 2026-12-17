# Quanpin scoring model fitting

Model (one explainable weighted sum, no case patches):

    score = freq(row)                     # dictionary score;
                                          # addon overlay rows use
                                          # shadow base score or
                                          # neutral 3500 (Engine
                                          # frequencyScore), never
                                          # the 8100-9200 source
                                          # priority band
          + lanePrior                     # exact 0 / initials -450 /
                                          # mixed -250 / tail -800 /
                                          # tail-on-jianpin-buffer
                                          # extra -1800 / single
                                          # initial -2200 / prefix
                                          # -1300
          + exactMultiBonus (600)         # whole-word multi-syllable
          + gramPairBonus                 # min(fragment,2)*250,
                                          # unattested -100, pair cap
                                          # 1000, sentence cap 2000
          + learningBoost                 # capped, per typed code /
                                          # initials / pinyin keys
    beam edge = eff(freq) + 1800*(syllables-1) + gramPairBonus
                - beamWordPenalty (4800)  # per word boundary

Eval sets (tools/eval_quanpin.py): 20 lane cases, 33 whole
sentences, 31 initials, 10 exact whole words = 94 cases.
Objective: top1 + 0.5*top3 summed over initials/exact/
sentences, lane set must stay 20/20. Grid: tools/
fit_quanpin.py (initials offset, beam penalty, single-
initial offset) plus 1-D sweeps for gram weight/penalty.

Fitted: gram 250/100 (sweep 600/200 -> 16/21 sentences
top1/top3, 400/100 -> 19/24, 300/100 -> 21/25,
250/100 -> 22/25 plateau); beamWordPenalty 4800
(2400 -> 18/22, 3000 -> 22/25, 3800 -> 22/27,
4800 -> 25/27, 5200-7200 plateau 24/26-27).
Initials/single-initial offsets insensitive on the set,
kept at -450/-2200. Gram probe budget 500 new pairs per
keystroke (incremental-typing simulation: 300 -> 21/23,
500 -> 22/25, 700/unbounded same hits, avg ~101 probes/
key at 500).

Results, base dictionary: lane 20/20; sentences
11/16 (gram off, penalty 2400) -> 25/27 top1/top3;
initials 18/26; exact 10/10.
Merged dictionary (all 5 dual-key addons): lane 19/20
(zssm), initials 17/23, exact 10/10, sentences 23/27.
Before the shadow-frequency discipline the merged
initials set collapsed to top1 5/31 (addon band filled
the LIMIT page and overwrote daily scores).

Known misses: nh (你好 rank 4), wmd/nssmn/jtdq long
initials beam, js (就是 over 结束). No case rules added;
these need better features (context/learning), not ifs.

## 2026-12-15 yhl device case (beam intercept)

Device: yhl wanted 也好了, got 氧化铝 first, 也好了
nowhere. Two causes, both scale/gate, no case rule:
1. Beam only ran for n >= 4; 3-letter jianpin never
   composed. Jianpin buffers (no syllable split, exact
   initials hits) now beam from n = 2.
2. beamNormalised (~1248 for 也好了) vs exact initials
   raw scores （氧化铝 4367-450=3917): different units.
   Fitted jianpin-only beam intercept 3000 (sweep
   2600/2800/3000/3050/3100/3200/3400/3600/3800):
   3000 is the knee -- initials top1/top3 18/26 base,
   17/23 merged, exact 10/10, sentences unchanged;
   3100+ buries exact initials words under beam
   garbage (zssm 这是什么 rank 15, sjh 手机号 rank 51
   at 3400).
Also fixed: single-initial beam edges took the first
6 fetched single chars (daily page only); the
commonest chars （的 7886, 是 7497, 我 7470, 一 7547)
live in the >7000 page and were excluded from every
jianpin composition (wmd could not compose 我们的).
Edges now take top 6 by frequency across both pages.
Result base dict: yhl top5 一回来/有合理/用户来/
也回来/也好了 (4248), 氧化铝 off the top; wmd
我们的 rank 999 -> 4; nh 你好 still rank 4.
Merged.db eval shows 也好了 rank 5 behind 渔获量/
氧化硫/姚翰林 (addon daily-band scores 5371-5444):
that is an eval-mirror gap -- on device
Engine.frequencyScore maps overlay rows to shadow/
neutral 3500 regardless of stored band, so those
rows score 3050 in the initials lane and 也好了
ranks as on the base dictionary. Eval daily() has
no overlay provenance offline.

## 2026-12-15 device batch 2 (czg/houxuanci/typo/anjm)

Log evidence mapped to mechanisms, one model:
- Beam score saturation: czg compositions clustered
  ~4200 (edge cap + single-char compression + gram
  diluted /syl). Gram evidence now counted again at
  1/4 outside the average; unattested penalty
  100 -> 400. Sweep: gram extra 0/25/50/100 x penalty
  100/300/400 -- 25+400 is the knee (sentences
  25/27 -> 26/28 top1/top3, initials top1 18 kept,
  top3 26 -> 25; 50+ starts costing sentences).
- Final-bucket per-prefix diversity cap 3 -> 6
  (intermediate stays 3): houxuanci 候选词 was the
  4th 候选X variant and never reached the list or
  rerank head; now rank 3. 候选词/候选次 are absent
  from the dictionary (rime-ice weight 215 < 1000
  threshold; lowering it adds ~99k 3-syllable rows),
  so composition + rerank visibility is the fix, not
  dictionary growth.
- Prefix soft cap (4:1 spread below cap): anjm prefix
  candidates were all flattened to 3013 by the hard
  cap, order by text sort; now spread preserved.
- exactMultiBonus 600 -> 300 (taiqian 台前 over 太强
  class; lane set unchanged, xian guard holds).
- Typo dead-end lane: buffer >= 5 with no
  full-coverage candidate (hiuxuanci -> only 或）
  now tries one-edit variants (QWERTY-adjacent
  substitution / delete / transpose), exact at -1200,
  tail, or beam compositions, .fuzzy lane-isolated.
  hiuxuanci 候选词 rank 3; hiuxuanc full-coverage
  candidates in top 5. Bounded: dead-end only,
  beam calls <= 8.
- Intercept-for-all-buffers and syllable-penalty
  removal were swept and rejected: full-pinyin beam
  garbage （太前/按节目） buried exact/tail lanes
  (sentences 25 -> 17-22). Long-buffer beam scores
  staying low is the correct prior against exact
  words; rerank blend already weights per lane.
Merged-dict eval mirror gaps unchanged (czg/yhl
addon daily-band rows; device shadow mapping ranks
as base). Guards added to eval main for all four.

## 2026-12-15 device batch 3 (xgei/flattening/dead-end)

Mechanism, not case rules. Three saturation/gate
points in one model:
- Guessed lanes (initials/mixed) scored written-corpus
  word score + flat prior only; abbreviation typing
  signals a spoken productive phrase, and no
  composition evidence entered the lane, so formal
  lexicalised words buried them (xgei 先给 rank 5
  behind 献给/写给; same class xshuo/xchi/ngei/jgei
  ranks 5-13). Beam composition could not compete:
  single-initial edges keep top-6 chars （先 not among
  them) and the beam intercept is jianpin-only.
  Feature: constituent-char average above word score
  added back at a fitted share (mixed 80%, initials
  30%; sweep mixed 30/50/80/100 x initials 0/20/30:
  80/30 is the knee -- initials top1/top3 18/25 ->
  20/26, mixed set 4/6 -> 7/12, xgei 先给 rank 1,
  献给/写给 off the top; 100 breaks lane cases).
- Hard caps flattened whole rows to one score (beam
  edge cap 5200: kjkj/guandog top4 all tied, order by
  text). Edge cap is now soft: above-cap spread
  survives compressed /3 (sweep 2/3/4/8/16: /3 keeps
  yhl/czg guards; sentences top1 26 -> 25, top3 28
  kept, overall objective up via initials/mixed).
- Dead-end gate only fired with zero full coverage;
  long garbage buffers got full-coverage beam debris
  (score < 0) that capped prefix segment-commit
  candidates underneath and never ran correction.
  Credibility floor 1000 on non-segmentable buffers
  only (segmentable sentences legitimately score low
  normalised; segmentation check is a boolean DP --
  segmentations() caps at 8 syllables and misclassifies
  9-syllable sentences): below floor, prefix cap does
  not apply and the typo lane runs (guandog -> 管道工
  rank 0, guabdibgzhu/guandogzhu segment-commit
  first). kckjvvvkkjcxxk stays prefix segment-commit
  （看出/开车/课程， spread by soft cap).

## 2026-12-15 long-jianpin batch (kshju/cshyxchshj/grn)

User diagnosis verified: the fitting sets had initials
cases of length 1-5 only (31 cases, max nssmn). Long
initials strings (whole sentence as initials, 6-12
letters) were never fitted or measured. New set:
tools/eval_long_jianpin.py -- real-corpus segments
(corpus_samples.jsonl: Tatoeba/UD GSDSimp/zhwiki,
see tools/eval/CORPUS.md) mapped to initials strings,
strata 6-12, deterministic fit/test split 140/140.
Device cases are signal checks only, not in either
half.

Baseline (old constants): fit top1/top3/top5/top16
1/1/1/2, test 0/0/0/3. Whole-string compositions
scored ~0 to -1650 (beamNormalised, no intercept --
the jianpin intercept required an exact initials
word for the whole buffer) against 3000-4500
partial-word candidates, so they never reached the
rerank head; the typo lane then ran ~50 one-edit
variants x spanWords + up to 8 beams per keystroke
on initials buffers and admitted initials-matched
garbage （成熟性-class) at exact-word scores.

Mechanisms, all fitted/swept, no case rules:
- Buffer-class feature syllableCoverage (max letters
  coverable by legal syllables): typo intent is
  near-segmentable (guandog 5/7, hiuxuanci 6/9),
  initials intent covers ~0 (cshyxchshj 0/10). Typo
  lane gated to coverage >= n/2; typo words admitted
  only if syllables cover >= half the variant
  letters （管道工 3/6 passes, 成熟性 3/9 does not);
  typo beam only for near-segmentable variants and
  pays the same -1200 as exact typo words (it paid
  0 before).
- Long initials intercept 1500 + 130/letter for
  n>=6 low-coverage buffers. Sweep A/B: 1200+100
  compositions top5 85/140 fit; 1500+130 top5
  140/140, top1-full 104/140, partial segment
  candidates still in head 85/140; 2600+220 buried
  partials (16/140). Exact-target top16 stays low
  (fit 2->4, test 3->3): initials-only sentence
  reconstruction is generation-limited (target in
  beam-96 only 5/140; wider beam/edges did not
  help -- target words often outside the initials
  edge table, e.g. 犯错 rank 23 for fc, gram
  喜欢犯错 = 0). The intercept's job is getting
  whole-string compositions into the rerank head
  where the local model scores them; offline
  exact-hit is not the whole story and is reported
  as-is.
- Gram bonus convex shaping: fragment scores are
  bimodal (weak band ~1.05-1.3 cross-boundary
  trigrams, 开数据 1.19 > 看数据 1.17; strong band
  2.0 clamp for real collocations). Linear *250
  paid weak ~290 vs strong 500. Shaped
  max(0, frag-0.8)*500: weak ~175, strong 600.
  Sweep T/W: sentences top3 28->29, long top16 up.
- Tail exact-evidence extra 600: tail completions
  guess a longer final syllable (pin->ping); when
  an exact word covers the buffer as typed the
  guess pays extra (jianpin 建平 tail 3848 over
  exact 简拼 3686 -> 简拼 first; niha has no exact
  word, unaffected). Global tail/fuzzy penalty
  increases broke niha/xin and were rejected.
- Diversity rerank (MMR, head 48, penalty 45 per
  shared prefix2/suffix2 beyond the first, cap
  480): audit top-8 max same-family count kshju
  5->4, changjianpin 7->4, cshyxchshj 6->3;
  guards 候选词/存在感 ranks unchanged (60+
  buried 候选词, rejected).
- Beam admission window 2600 below best (exact/
  fuzzy exempt, keep >=24): negative-score beam
  tail no longer fills the expand grid.

Results: lane 20/20, sentences 25/29 top1/top3
(was 25/28), initials 20/26, mixed 7/12, exact
10/10, all device guards pass. Long-jianpin fit
2/3/4/4, test 2/3/3/3 (top1/3/5/16). Signal
checks: kshju 看数据/开数据/开收据/快说句/可数据
（数据 family 5 of top8 -> 4, 宽松环境 up);
changjianpin 常见 family 7 of top8 -> 4, 长简拼
still absent (not a dictionary word; composition
长+简拼 loses to 常见+X on unigram evidence --
generation limit, not patched per-case);
jianpin 简拼 first; cshy 从事行业 first, X还有
family thinned; grn unchanged offline (device
beam row came from merged-dict initials hit +
intercept; diversity applies there too).

## 2026-12-15 evening batch (mkm/mao/shiwo/fianxin/shuozhe)

Foundation audit, not case patches. Five wrong
assumptions, each verified against device arithmetic
or the new audit sets (tools/eval_audit.py: short
jianpin 560 = dict 2/3-syllable initials + corpus 4/5
segments; mixed 480; exact-vs-prefix 240 + learned-
char simulation; typo 600 one-edit common words,
first/mid/last substitution + delete + transpose;
all fit/test split, device cases signal-only):

1. Learning boost was added AFTER the prefix cap.
   Boost is keyed by the consumed prefix code, so a
   habitually picked single char broke the cap
   invariant and outranked the whole word (mao: capped
   吗 5329 + 750 = device e=6079 over 毛 5671; shiwo:
   是 over 是我）. Boost now enters before the cap;
   prefix stays below best boosted full coverage.
2. Typo admission used syllable count
   (syllables*2 >= letters): every long-syllable word
   was rejected （点心 2 syl/7 letters) and only the
   tail-guess path admitted it at -800 extra.
   Admission is now typed evidence: letters matched
   as full syllables >= half the variant （点心 7/7,
   管道工 4/6 mixed, initials garbage 成熟性 0/9).
3. Typo trigger required a dead end: beam garbage
   above the 1000 floor （用典型 1201 on yongfianxin)
   blocked correction for an illegal syllable
   segment (fian). Rule now: near-segmentable +
   non-segmentable + no exact-lane full word =>
   correction runs (mixed xgei has an exact-lane
   word, jianpin is low-coverage; both excluded).
   Variants are prioritised segmentable-first (the
   8 beam calls were spent left-to-right before the
   f->d variant), and typo beam compositions pay
   200 not 1200 (normalised scale ~1300 vs raw
   dictionary ~5500; sweep 400/200: typo audit
   unchanged, yongfianxin 用点心 rank 11 -> 1).
4. Mixed lane had no intent prior: on a segmentable
   span the bare-initial reading rode the 80%
   composition blend over the exact word (shuozhe:
   s+huo+zhe 生活着 vs shuo+zhe 说着）. Penalty 600
   per initial token on segmentable spans (sweep
   0/300/600/900: exact top1 87->88/90/91 fit,
   mixed top16 199->198, short unchanged at 600).
5. Beam intercept was flat 3000 for jianpin with an
   exact initials word, 1500+130n for long strings,
   and 0 for 4-5 letter initials strings without an
   exact word. Unified 2600+100n for jianpin /
   low-coverage buffers at any length (beam from
   n=3 low-coverage). Sweep: 2100+200 scored higher
   on the short-jianpin audit (dict3 top3 54 vs 45
   fit) but broke the yhl/czg composition guards
   （也好了 rank 4->9, 存在感 4->6); 2600+100 keeps
   n=3 near the fitted 3000 (2900), lifts 4-5
   letter strings from 0, and keeps long-string
   partial segment candidates in the head
   (34/140 fit vs 10/140 at 2250+250). mkm exact 木卡姆 stays rank 7 (beam row
   still flattened above it; in rerank head, not
   solved -- intercept level trades dict-word intent
   against composition intent and gram-extra sweeps
   50+ cost sentences/short audit).

Audit results (fit/test top1/top3/top5/top16):
short-jianpin 36/54/67/102 -> 39/63/75/104 fit,
26/55/75/97 -> 28/63/81/100 test;
mixed 44/84/114/199 -> 44/84/114/198 fit,
59/114/136/210 -> 59/113/135/210 test (guess
penalty cost, reported); exact-vs-prefix top1
87->90 fit, 104->105 test, learned-char simulation
now identical to unlearned (was the mao mechanism);
typo 78/82/84/99 -> 107/122/128/146 fit,
105/108/110/117 -> 133/150/159/165 test.
dict2 stratum is collision-bound: target median
frequency rank 48 among initials collisions, oracle
top16 29/160 vs engine 31/160 -- not an engine
defect. corpus4/5 and long-jianpin remain
generation-bound (target often outside beam edges;
SINGLE_KEEP 8/10 and EDGE_KEEP 16 swept, no gain).
Lane 20/20, sentences 25/30, initials 20/26,
mixed19 7/12, exact 10/10, long-jianpin fit
2/2/3/4 test 2/2/3/3: unchanged. Signals: fianxin
点心 rank1, yongfianxin 用点心 rank1, shuozhe 说着
first, mao/shiwo learned-char whole word first,
maomao 毛毛 over 猫猫 is dictionary frequency
(4730 vs 4548), not a scale bug.

## 2026-12-15 1.0.6 device-log batch (compute p95, vowel typo,
## haowjd, phrase admission, rerank exact slope)

Diagnosis (incremental typing simulation, 6 sentences): the typo
lane fired on every mid-syllable keystroke (segmentable head +
unfinished tail: zheshiyigeh/haowand/xiaomaon) -- 9 beam calls,
600-2200 span_words, 50-150 tail_words per key. That cohort is
qp-tail/qp-beam/qp-span p95, the qp-typo max, thermal fair, and
the arena churn pinning frag at 72 despite reliefs. Fixes, all
swept on eval_audit fit with test reported:

- Typing-in-progress guard: head segmentable + tail a syllable
  prefix (not a syllable) suppresses typo when n>=9, an exact
  full-coverage word exists, or the head reads as an exact word.
  Full suppression cost typo fit top1 189->159; credible-head
  185 but long-buffer work stayed; n>=9 form 174 with work down
  ~4x on typing keys (span/key <=8 letters 62->22.5, tail/key
  15.2->1.0, beam/key 1.98->1.04; >8 letters span 430.7->140.8,
  tail 67.3->1.5, beam 3.99->1.49; mirror ms/key 21.1->7.8 and
  83.1->22.3). guandog (no typing split) still corrects.
- Segmentable-buffer typo probe: vowel typos that stay
  segmentable (qunping for quanping) never tripped the
  illegal-segment gate; new typo-vowel audit layer (240 cases,
  typed still segmentable) recovered 0/240. Probe: one-edit
  variants that segment cleanly, exact words at penalty 1200
  (swept 1200/1800/2400), top-6 variants x3 words + beam top for
  top-2 variants (quanping -> 全拼 composition; 全拼 is not a
  dictionary word), admission margin 500 vs best full-coverage
  (sentence compositions untouched), n 5..12, no exact-full word.
- Variant generator gains the phonetic class: vowel-for-vowel
  substitution + vowel insertion (a->i is not QWERTY-adjacent;
  qunping is a missing a). Both typo lanes share it.
- Typo budgets: variant cap 16 / tail cap 8 (cap RAISED typo
  fit top1 171->189: tail variants only flood garbage), sort
  keys precomputed, typo/probe lanes bypass all caches (one-off
  variant strings were flushing the typing working set:
  qpCandHit 27/Miss 109).
- exactFull redefined: full-syllable exact coverage only
  (spanWords coverage>=n). Mixed guesses carried .exact source
  and blocked correction of their own buffer (haowjd).
- Intercept coverage scaling: non-jianpin low-coverage buffers
  scale intercept by (n-coverage)/n (haowjd 好望角 4406->~2806,
  sinks; audit-neutral). Non-segmentable mixed guess penalty
  150/bare initial when fullLetters>=2 (swept 0/150/200/300;
  150 knee: mixed fit top3 +2, typo top1 +3; 300 cost mixed
  test top5 -4).
- Admission floor reference = best non-fuzzy full-coverage
  score (typo exact 晚安 4221 evicted the legitimate beam
  composition from the full set, wuanan).
- Per-key allocation: SQL syllable/word-length filters (tail
  fetch 200->48, initials/mixed fetch only usable rows; index
  still drives order, EXPLAIN-checked), tokenizations cap
  96->48, beam mid keep 48->32 (edge keep 12: 8 cost short
  top1 -2), beam parent-pointer text (no per-expansion sentence
  concatenation; dedupe after caps, equivalent), struct cache
  keys (HalfEvictingCache generalised to Hashable keys; String
  sites byte-identical cost), best-dict struct keys, mixedWords
  pinyin space-walk instead of split().
- Phrase association: selection capped 8 before the caller's
  dictionary gate, so clause fragments （色的感觉/性的东西/
  质的恶魔/运快乐 -- none in the dictionary) filled every slot
  and real words never reached the bar. Gate pool at the same
  >=4000 floor inside phrasesLocked, then select; association
  still always runs.
- Rerank exact slope: dictionary score = 1000*log10(weight+1)
  = 434 points/nat; blend weighed model logp at 200, so
  single-char exact gaps （诺 5307/挪 4664, 见 6539/键 5708)
  needed 3.2-4.2 nats to overturn. Exact/cloudDict slots get
  +234*(logp - group exact mean): exact-vs-exact at the derived
  slope, lane-vs-lane level unchanged on average. No device
  replay data exists to fit against; derivation, not tuning.
- query ledger: quanpin SQL now counts (was shuangpin-only
  cumulative since process start -- identical across quanpin
  logs); label query(cum sp+qp). loadMs small splits per
  function (score_b16_t8_p32/prefix_t32) for attribution; the
  9.6s is ANE specialization of two MLModels on the vimeml
  queue, off the typing path.
- PerfLog head gains mode=quanpin / mode=shuangpin/<scheme>.

Audit (gram-on, fit/test top1/top3/top5/top16), before -> after:
short 39/63/75/104, 28/63/81/100 unchanged; mixed
44/84/114/198 -> 44/86/114/195 fit, 59/113/135/210 ->
58/113/134/210 test (top1 -1, top5 -1, reported); exact
90/116/118/120, 105/116/119/120 (test top3 +1); typo
104/119/126/147 -> 174/190/194/216 fit,
133/148/157/165 -> 193/207/212/222 test; typo-vowel (new)
0/0/0/0 -> 79/85/88/95 fit, 80/87/87/88 test. Long-jianpin
2/2/3/4, 2/2/3/3 unchanged. eval_quanpin no FAIL; sentences
25/33, 30/33; signals qunping 全屏 first （全拼 composition
behind), haowjd 好望角 sunk, haowande 好玩的 first,
zheshiyige 这是一个 first. Shuangpin eval_rank 175/238 top1,
219/238 top5, named cases unchanged.

## 2026-12-15 rsh short-jianpin / initial-unit segmentation

Device: rsh expand head was beam compositions （入世后/人说话/
人士或） with real words 人数/认识/人说 buried; sidebar titles
r/s/h, preview/code label unsegmented "rsh". Root: zh/ch/sh
typed as a whole initial unit (ren-shi = r+sh) had no parse --
the buffer read as three initials (r|s|h) only, and the
dictionary initials column stores one first letter per
syllable (ren shi -> rs), so the real words were reachable
only as consumed-2 prefix rows capped under the compositions.

Fix: initial-unit parse lane -- all parses of a jianpin /
low-coverage buffer into initial units (zh/ch/sh digraph or
single initial) containing a digraph contribute their
initials-key words consumed whole (rsh -> rs: 人生/人士/人是/
人数/认识/人说 head). New audit class jianpin-units (dict
2/3-syllable words with zh/ch/sh in a non-first syllable,
typed unit-expanded, 160 fit/160 test): top1/top3/top5/top16
0/0/0/1 -> 34/60/64/84 fit, 0/0/0/0 -> 21/51/68/88 test
(unit2 top1 collision-bound like dict2). Short-jianpin
39/63/75/104, 28/63/81/100 unchanged; mixed/long unchanged;
yhl 也好了 rank4 / czg 存在感 rank4 unchanged (intercept
taper at n=3 swept: short +1/+4/+5 fit but yhl rank 27 /
czg rank 22 -- rejected, composition intent at n=3 is real
when no digraph parse exists).

Segmentation display: preview splits pure-initials buffers
into initial units (r sh, zh sh, y h l); expand code label
reuses preview segmentation (r'sh); sidebar fallback titles
are cumulative typed prefixes (r/rs/rsh) so each title is
its filter scope and both parse boundaries (r|sh, r|s|h)
have entries.

## 2026-12-15 foundation review (zheshisha / nikande / memory / reuse)

User verdict on per-case patching: 打地鼠. Premises listed and
verified; the wrong one is lane-score commensurability. Exact
words carry raw dictionary scores (~5500), tail guesses word
score - 800, beam compositions a per-syllable normalised
~1300-1700 (long buffers ~500), typo corrections exact - 1200.
Per-symptom offsets trade input classes against each other.
Symptoms: zheshisha 这世上 (tail lane sha -> shang prefix guess,
4442 - 800 = 3642) over 这是啥 (beam 1629); nikande 念得 (typo
probe niande exact - 1200 = 2666) over 你看的 (beam 1447);
womenshuangpin 我们双频 over 我们双拼 (dictionary scores
3998 > 3905, beam discrimination ~24 points at that length;
device learning pin is the honest fix, not offline tuning).

Experiments rejected (do not re-add without a new evidence
feature such as LM plausibility): joint linear calibration over
candidate features (lane/coverage/guessed/complete-tail/context/
gram) with pairwise perceptron -- unregularised collapsed the
score weight (typo top1 174 -> 33); frozen-score additive
version traded tail-complete +26 top1 for typo -43 /
typo-vowel -33; intent-posterior mixing failed because
typo-probe fuzzy evidence exists in as-typed buffers too.
Audit class balance is not the real prior: synthetic typo
classes guarantee a typo, real segmentable buffers are usually
intended as typed.

Adopted unified features (mirror eval_quanpin.py defaults,
Swift QuanpinEngine.tailCompleteExtra / segBeamIntercept):
- TAIL_COMPLETE_EXTRA=2400: tail lane guessing untyped letters
  when the typed tail is already a complete syllable
  (sha -> shang), only when the head has >= 2 syllables
  (TAIL_COMPLETE_HEAD1=0 keeps niha -> 你好 completion).
- SEG_BEAM_INT=2000: cleanly segmentable buffer, no exact
  whole word -> beam compositions get an intercept onto the
  word scale. Knee: 2400+ starts burying typo corrections
  (qunping 群平 over 全屏 at 2200).

New audit class tail-complete (400 cases: 2-syllable dict word
+ particle 啥/呢/吧/吗/啊 composition and 4-char corpus full
pinyin, no exact whole entry, fit/test 200/200, device cases
excluded). Gram-on before -> after (top1/top3/top5/top16):
fit 77/93/99/139 -> 84/105/116/151, test 89/112/117/156 ->
97/126/135/166. All other classes unchanged except typo test
top1 193 -> 191 (top3/5/16 unchanged). Guards: eval_quanpin
20/20, sentences top1 25/33 top3 30/33, yhl rank4, czg rank4,
fianxin 点心 rank1, yongdianxin 用点心 rank0, guandog 管道工
rank0, mkm 木卡姆 rank7 (known unresolved). Signals:
zheshisha 这是啥 3629 first （这世上 3459 second, via beam path
bypassing the tail penalty), nikande 你看的 3447 first,
qunping 全屏 3477 still first, niha unchanged. Shuangpin
eval_rank (gram-bin) top1 182/238, top5 220/238 unchanged;
qp-cache-zero mode-isolation path untouched (releaseIfResident
now also finalizes cached statements via closeDBLocked).

Memory premise check (1.0.7 logs): frag = allocated - inUse is
malloc virtual arena high-water, not resident. Shuangpin log
footprint 43.5 / inUse 28.7 / allocated 104.1 / reliefs 36:
physical pages were returned, relief cannot shrink the virtual
reservation while scattered live objects (phrase pool ~7MB,
iosurface glass tree ~12MB, engine cache buckets, expand pool)
pin pages. panelClose settled 74.8 ~ peak 75 is a +0.6s
transient sample, footprint afterwards 43.5 -- not a close
leak. vc=2 negates VC accumulation. No unbounded cross-open
mechanism found; static caches now all bounded (below).

Reuse conversions (quanpin parallel implementations deleted,
moved onto shuangpin mechanisms; candidate results unchanged
except noted): stmtCache for SQL prepare (closeDBLocked
finalizes before close on swap/mode-release), @autoclosure SQL
text (cache hits build no SQL), base-27 packed syllable probes,
in-place DP acc, static fuzzy swap / typo neighbour tables,
forEachInitialsRow in spanWords, Character-keyed charScoreCache,
beam eff once per (pos,end), pairBonus per distinct last
(first-appearance order keeps gram-probe budget order identical),
index-sort prune, incremental FNV text hash for prune dedupe
(64-bit collision inside one bucket is the only theoretical
result-change point), finish prefix codes once per consumed
length, diversity pre/suf keys precomputed, learning targeted
candidate-cache invalidation (full clear only when pruning
dropped other keys) + 10s-capped save debounce. VC
llm/llmSentence/stripWidth/cloudTitle, GramModel fragmentCache
and FallingLeaves imageCache bare dictionaries -> HalfEvictingCache
(llm cache no longer cliff-clears, incl. deleting its
just-inserted entry; association freshness only). PerfLog
recordStage in place (was COW copy of up to 600 doubles per
record); seg sample gate 8 -> 6 letters (nikande/qunping fell
under it). Net Swift lines +164 (+456/-292, incl. candidate
feature constants/comments): precomputation/reuse
mechanism costs more lines than the parallel code it replaced
(VC/Gram side -39); merging learning storage or pairBonus
would be the net-negative move and both are semantic-risk
(key semantics / separately fitted constants), not done.

Compute (code-path counts, not measured; no Swift compiler on
this host, device log decides): beam expansions n=16 upper
bound 86k/key; pairBonus probes 86k -> ~32k (-62%), eff
86k -> 2688, prune full-text joins ~7168 -> 0, DP probe string
allocations -> 0, SQL hit builds no text, miss no prepare.
qp-beam p95 20.65 / qp-span 13.55 should fall; p95 <= 18 not
claimed until a device log shows it. Remaining heads:
spanWords miss tokenizations x mixedWords row scans, beam
expansion itself, typo lane, model load score=3459ms +
prefix=1605ms (attributed, not fixed).

## 2026-12-16 addon-name vs common word + typo spike

Premise checked: "addon name score 3400 > common word 3210"
is not a same-lane frequency comparison. The name is exact
full-coverage at the neutral floor (3500 + exactMulti 300 -
gram 400); the common word is a prefix/mixed guess
(consumed 4/7) whose uncapped score (~4540 mirror) was
dragged under the name by the prefix cap, whose anchor was
the neutral-floor score. Neutral floor = no frequency
evidence, yet it anchored the cap with the full margin.
Intermediate zhuyon reproduced exactly (name tail-fuzzy
2700, common guess capped 2520).

New audit classes (merged dictionary, device case excluded,
fit/test split): addon-vs-common (buffer = addon-only exact
pinyin with no daily exact reading, sharing first syllable
+ second initial with a >=5500 daily word; intended common
word as prefix guess, full + intermediate strata) and
addon-exact (same buffers, intended addon word; guard).
Baseline fit: common top1/top3/top5 4/39/76 (n=239), addon
142/156/160. Test: common 0/40/75, addon 128/143/145.

Rejected: anchor exclusion alone (beam-garbage anchor takes
over, common top3 39 -> 34); uncapped multi-char prefix
words under a low evidence anchor (common 11/53/90 but
addon top5 160 -> 124, -36 for +7 top1; also floods
tail-complete prefix words, top1 90 -> 40, unless gated on
the neutral candidate being the best full reading);
lowering the neutral floor (shared shuangpin constant;
common top1 unchanged under the cap, addon top5 falls).

Shipped feature: two-tier prefix-cap anchor. Single-char
prefix candidates cap under the best full score as before.
Multi-char prefix words cap only under a credible evidence
anchor (>= 3000, swept 2000-4000); when the neutral-floor
candidate is the best full reading and no credible evidence
anchor exists, they sit a fitted gap (30, swept 10/30/60/
120; 10 and 30 tie, 60+ loses top5) under it, spread
preserved compressed. Exact typed reading stays first;
context rerank closes a 30-point gap. Result fit: common
4/47/85, addon 142/156/160 (unchanged); test: common
0/43/79, addon 128/143/145 (unchanged). Signal zhuyong:
name 3800, common guess 3740 (was 3610 mirror / 3210
device); zhuyon: 2700 vs 2650 (was 2520). All pre-existing
audit classes identical fit+test; eval_quanpin guards same
as baseline (zssm/yhl/czg pre-existing gram-on failures);
shuangpin eval_rank 175/238 top1, 219/238 top5 = baseline.

Typo spike (qp-typo max 84ms, compute-qp max 94ms):
mechanism is cache bypass on reads, not variant count --
one-edit variants (~14n) each recomputed spanWords/
tailWords/byPinyin SQL even when the span/query was already
in the typing working set (beam edges, prefix spans,
successive buffers). Fix: bypass writes only, reads hit
(query + edge caches; results unchanged by construction,
working set not polluted). Segmentable probe byPinyin
limit 12 -> 4 (only best row + top-3 offers used;
typo-vowel audit identical fit+test). Device log decides
the ms; not claimed until measured.

## 2026-12-16 addon names demoted (user decision)

User overruled the keep-exact-first tradeoff above:
addon names need not rank that high, common words
first. The neutral-gap feature flips sign: multi-char
prefix words now sit a fitted lead over the neutral
exact reading (capNeutralLead / QP_CAP_NEUTRAL_LEAD,
was capNeutralGap 30 under). Swept as negative gap
10..400 on addon-vs-common / addon-exact fit+test
(merged dictionary reconstructed locally: unified +
people addon dual-keyed by char-reading reverse
lookup; signal scores reproduce zhuyong 3800/3740
exactly, class n=240/241 vs 239/241 previously --
other addon packs absent, numbers not directly
comparable to the batch above).

Lead 45 chosen: common top1 reaches its plateau
(fit 3 -> 39, test 2 -> 29; top3 81 -> 84 / 66 ->
69, top5 112 -> 115 / 101 -> 102) while addon
reachability barely moves (top5 fit 141 -> 137,
test 150 -> 149; top16 174 -> 172 / 176 -> 176).
Addon top1 collapses by design (129 -> 14 fit):
typing a name in full now ranks the common-word
guess first, name second-ish, still top5. Lead 60+
buys no more common top1 and erodes addon top5
(133/145 at 60, 97/96 at 120). Signal: zhuyong
common guess 3815 first, name 3800 second; zhuyon
2725 vs 2700. All pre-existing audit classes
identical fit+test; eval_quanpin guards identical
(3 pre-existing FAILs); shuangpin eval_rank
175/238 top1, 219/238 top5 = baseline (change is
QuanpinEngine-only, Engine untouched, so shuangpin
name behaviour cannot move).

## 2026-12-16 octagram collocation length (both modes)

User lifted the shuangpin freeze and asked for a
researched tuning rule set. Sources consulted:
- RIME octagram / wanxiang (RIME-LMDG): grammar is
  penalty-shaped collocation evidence,
  collocation_max_length 6-8, min_length 2,
  collocation_penalty -10..-16,
  non_collocation_penalty -6..-20,
  weak_collocation_penalty -24..-100,
  rear_penalty -12..-20, max_homophones 5-8.
- libime (fcitx): score = dictionary log10 prob +
  KenLM n-gram + history bigram (bigram weight 0.8,
  three decay pools, unknown penalty) + fuzzy
  penalty -log10(0.5) per fuzzy match + distance
  penalty for partial matches.
- libpinyin: candidate frequency interpolates
  lambda*bigram + (1-lambda)*unigram.
- rime-ice / rime-frost: by_weight dictionaries,
  corpus recount of frequencies, dead-entry removal
  (freq-1 unsegmentable, non-words). Dictionary
  itself ships from the server, not this repo, so
  no recount was landed here.
- Tiered candidate order (learned > complete exact
  > complete correction > incomplete exact >
  incomplete correction): already the shape of the
  prefix cap / lane priors; constant sweeps around
  OFF_FUZZY/OFF_PREFIX/OFF_INITIALS/OFF_MIXED/
  EXACT_MULTI found no gain (guards broke first).

Gap found: the distilled gram table carries fragment
lengths 3/4/6/7 and rerank gramScore probes all of
them, but the beam pair bonus (both modes, shared
GramPairShaper) probed only joined 3/4 -- collocation
evidence at octagram length never entered decoding.
Adopted, one shared mechanism: probe joined and
boundary-suffix fragments landing on 3/4/6/7 (suffix
half weight, max not stacked); long fragments are
bonus-only (unattested 6/7 is sparse evidence, the
non-collocation penalty still comes only from an
unattested 3/4 joined pair with no attested probe).
Shuangpin constants retuned on the W x P grid
(300-500 x 200-600): weight 600 -> 400, penalty
200 -> 400 is the plateau centre. Quanpin constants
unchanged (penalty 600 screened +1 sentence but
cost tail-complete fit top3/top5 105/116 ->
102/110, rejected).

Numbers (unified dictionary + gram table):
- Shuangpin eval_rank top1 182 -> 186/238, top5
  220 -> 220/238; named nihk/ne/dmha/jibuvu/
  diyipirf unchanged. Inject (shipped gates)
  recovery 91 -> 95/129, clean top5 219 -> 219,
  corr_in_top5 38 -> 45/238 (disclosed trade).
- Quanpin eval_audit fit+test identical to baseline
  in every class (diff is timing only);
  eval_quanpin sentences 25/33 top1, 30/33 top3
  unchanged, guards pass, gram probes +0.25%.
Device verification still owed: long-sentence
first-choice in both modes, compute p95 (extra
fragment probes are fragment-cache hits after first
touch), corr pollution feel in shuangpin.

## Foundation audit batch (2026-12-16)

Root cause: every audit class sampled at score >= 4200,
so the dictionary's 3300-4200 body (158780 of 268503
rows) was never fitted; fixed beam intercepts fitted on
common words systematically buried low-frequency exact
readings. New audit classes (dictionary rows only,
deterministic, fit/test split by the same rule):
lowfreq (3300-4200 band: init2/3, exact2/3, mixed),
composition (two-word segmentable buffers, no exact
whole entry), typo-vowel final-swap stratum (one
syllable's final swapped to its confusable partner).
A random-pairing jianpin-composition class was tried
and dropped: random word pairs carry no collocation
signal and are unrecoverable by construction (0/200);
the corpus strata of short-jianpin cover real-phrase
jianpin composition.

Features/constants fitted on fit halves only, Python
mirror and Swift in lockstep:
- Beam intercept scales continuously with best exact
  evidence: pct = clamp(25, (bestExact-2800)*100/1200,
  100). interceptBase 2600 -> 2200.
- Initials ambiguity: whole-buffer exact lane shifts
  by -80*(log2(rows sharing the key) - 6); beam edges
  exempt (composition sub-spans must not be taxed).
- Two-letter initials keys: banded 3300-4200 page
  (limit 120) + 24 reserved span-result slots. Top16
  unchanged by construction (hundreds of same-key
  higher rows outrank any band word); the band top is
  now reachable in expansion instead of absent.
- Beam initials spans 5-8 letters admitted above
  score floor 4800 (10072 rows); measured no audit
  change, kept for reachability. Beam mid groupCap
  12 -> 24 (composition +1); perPrefix/keep caps
  re-swept, unchanged.
- Final-equivalence typo probe (swap table through
  the fuzzyVariants mechanism, correction intent):
  penalty 600/syllable, same admission margin;
  typoSegPenalty 1200 -> 900 jointly.
- segBeamIntercept 2000 -> 2600 (knee; 3200+ buries
  typo corrections). Diversity 45 -> 25; beam
  last-edge multi-syllable term fitted to 0.
- Probe beam penalty mirror fixed: Swift paid 200,
  the fitted mirror pays 1200.

Audit fit/test top1/top5/top16, baseline -> after:
short-jianpin 39/75/104 -> 43/81/106,
28/81/100 -> 33/88/105; mixed unchanged 44/114/195,
58/134/210; exact-vs-prefix unchanged; typo
174/194/216 -> 170/195/215, 191/212/222 ->
188/214/222 (top1 -3/-4 traded for typo-vowel and
tail/composition gains); typo-vowel (n=240 with the
new stratum) fit 125/139/152 -> 158/177/190, test
118/128/136 -> 150/168/176, final-swap stratum test
38/41/48 -> 72/78/85; jianpin-units 34/64/84 ->
32/67/86, 21/68/88 -> 21/68/91; tail-complete
84/116/151 -> 85/133/164, 96/135/166 -> 97/146/171;
lowfreq fit 90/126/186 -> 100/153/229, test
88/118/181 -> 94/140/223; composition fit
88/170/204 -> 89/178/209, test 97/164/196 ->
97/175/216; long-jianpin fit 2/3/4, test 2/3/3
unchanged (initials-only long composition ambiguity
is not moved by any feature here). Shuangpin
eval_rank 186/238 top1, 220/238 top5 held.
eval_quanpin sentences 25/33, 30/33 held; one named
guard regressed (3-letter jianpin composition rank
4 -> 16): ambiguity + intercept scale move exact
intent up at composition intent's expense; restoring
it (interceptBase 2600, ambiguity 0) costs lowfreq
fit top1 100 -> 93 and top16 229 -> 189, rejected.
Cost (1040 audit buffers, Python): rows fetched
207 -> 323/case (low page, cached per key on
device), gram probes +0.7%, ms/case unchanged
within noise. Device verification owed: candidate
feel, compute p95, model prewarm loadMs, diagnose
footprint attribution.

## 2026-12-16 correction-unification batch

Foundation assumptions found wrong:
- The typo audit only contained dictionary words, so
  corrected compositions (not dictionary entries) were
  never fitted: they rode a normalised beam score
  (~800) minus penalty against prefix exact words on
  the raw scale (~4000), with the prefix cap exempted
  below the credibility floor. Intended corrections
  ranked 12-19, outside the rerank head.
- Quanpin correction was a parallel lane (~150
  variants x span/tail probes + up to 8 variant beams
  per key; device qp-typo p95 44.85ms) while shuangpin
  already had corrected edges inside one DP. Swift and
  the mirror also paid swapped penalties per lane.
- Gram fragment absence was treated as evidence
  against corrected paths, and corrected probes spent
  the clean beam's gram budget (tail-complete fit
  top1 85 -> 78 until pools were separated).
- Shuangpin dedupe keyed by (text, consumed), so one
  character rode two lanes at different consumed
  lengths and showed twice; and no partial-word lane
  existed for whole-syllable + next-initial buffers.

New audit class typo-long: 3-5 char corpus
compositions with no exact entry, full pinyin + one
edit (sub/delete/insert/transpose), fit/test 160
each. Baseline fit top1/top5/top16 3/8/59, test
4/8/56. After: fit 38/63/75, test 35/56/68.

Mechanism (mirror + Swift lockstep):
- Corrected syllable/word edges inside the quanpin
  beam (shuangpin shape: state flag + typed evidence,
  own prune pool 16/32, region-restricted to the
  illegal segment). Corrected composition intercept
  1400 (= segBeamIntercept 2600 - correction 1200;
  swept 600/1400/2200, knee 1400), segmentable probe
  intercept 200. Uncovered-letter evidence:
  corrected compositions -300/letter beyond two,
  as-typed beam -400/uncovered (jianpin exempt).
  Hard uncovered gate and budget caps were swept and
  rejected (top5 63 -> 42-48).
- Exact-word correction via the probe mechanism
  (region variants ~42 vs ~150, indexed byPinyin)
  plus mixed-span/tail probes on the top 6 variants
  by coverage (both classes the old lane carried).
- Corrected gram probes: own pool (1500) and no
  unattested penalty (sparse table absence is weak
  evidence against a correction already paying the
  intercept penalty).
- Shuangpin: text-only first-wins dedupe; partial
  word completion lane (code one letter longer,
  nested head 1 + completion top 8; odd-partial
  audit fit top5/top8/top16 168/225/238 of 300,
  test 159/218/234); beam pool diversity MMR 200
  (same mechanism as quanpin, raw-score scale;
  eval_rank top1 185/238 held, top5 221 -> 222).
  Homophone composition rescue remains with the
  rerank model: gram fragments for the competing
  combinations are all unattested offline.

Audit after (fit/test top1/top5/top16): typo
168/192/213, 185/208/216 (baseline 170/195/215,
188/214/222); typo-vowel unchanged 158/177/190,
150/168/176; short-jianpin, mixed, exact-vs-prefix,
jianpin-units, tail-complete, composition unchanged;
lowfreq test top16 223 -> 222. eval_quanpin guards:
sentences 25/33 -> 24/33 (one homophone sentence
rank 0 -> 1, gram cache state), segment-commit
guards now see corrected compositions first instead
of prefix rows. Python typo-long fit 91.7s -> 23.1s;
device qp-typo p95 and compute p95 <= 18 owed on
device, not claimed here.

## Shuangpin-code misinput batch (2026-12-16)

Foundation assumption wrong: every non-segmentable
buffer was read as typo or jianpin intent. A natural
-code buffer typed in quanpin mode has mid-zone
syllable coverage (mean 0.40), no initials word, and
parses as two-letter syllable-code pairs; the
corrected/beam lanes invented a sentence from
initials edges and the prefix cap anchored honest
prefix commit under the invention, so garbage
occupied the head. Uncovered-letter penalties alone
could not separate it from typo-long (coverage 0.88)
without the hard gate already rejected above.

New audit class sp-misinput (dictionary words by
their own code column + corpus segments encoded per
character, fit/test 240 each; intended reading
unreachable by construction, measured failure is
garbage head = full-consumed 3+ char composition no
exact/initials/mixed lane produced, vs honest head
vs raw-buffer fallback).

Feature (evidence, not a hard gate): n >= 6, not
jianpin, not segmentable, coverage <= 3/4, at
least 3/4 of two-letter pairs are syllable codes
present in the dictionary code column. Hit rate
0.90 misinput vs 0.03 typo-long, 0.09 typo, 0.00
mixed / short-jianpin / composition / lowfreq /
tail-complete. Beam/corrected invention pays
900 * pair-parse ratio (swept 300/600/900/1200;
cap-anchor change carries most of the effect, 900
knee), and invention no longer anchors the prefix
cap: anchor excludes beam/corrected rows, so an
exact/fuzzy full reading (typo correction) still
caps prefix commit, but garbage does not. Full
cap exemption was swept and rejected: typo top1
168 -> 150 fit (raw-frequency prefix burying the
corrected exact word). Fallback scans to the first
position that can produce a character instead of
raw letters when the first letter is not an
initial.

Audit (gram on, unified_dict.db): sp-misinput
garbage fit 65 -> 10, test 71 -> 14, raw 0 both
halves after fallback (26/24 before). All other
classes unchanged vs QP_MISINPUT_PEN=0 baseline
except typo-long fit top1/top5 38/63 -> 36/60,
test top1 unchanged, top5 55 -> 56 (recorded
tradeoff). Shuangpin eval_rank untouched by this
batch (no Engine.swift change); merged.db run:
clean top5 186/238 at shipped gates, odd-partial
fit top8 230/300 test 210/300. Device owed:
misinput head feel, qp compute (one distinct-code
query per dictionary generation, then set
lookups).

## Prefix-curve / partial-continuation batch (2026-12-16)

Foundation assumption wrong: candidate quality was
fitted at word-boundary buffers, but long-sentence
typing passes through every letter position. New
tools/eval_prefix_curve.py types corpus sentences in
full pinyin and measures honest-head rate (candidate
text is a target-sentence prefix) at every prefix
position 1..36, fit/test 60 sentences each. Collapse
class: syl-mid positions (2nd+ letter of a syllable)
top1/top5 16.9/34.1% fit, 16.4/33.8% test, vs
syl-first-letter 47.3/78.8, boundary 42.8/61.6.
New audit class partial-continuation (complete word
+ next syllable 1-2 letters; continuation word /
composition / commit strata, fit/test ~856/860):
baseline top1/top5/top16 fit 224/391/451, test
242/416/501; composition stratum was 0 (no beam
edge could finish a mid-syllable composition) and
cont3-2 top16 only 66/109.

Mechanism (mirror + Swift lockstep): tail-complete
extra refitted 2400 -> 0 (it buried continuation
words whenever the typed prefix was itself a
complete syllable; tail-complete guard held), plus
a beam partial-final edge: head states + top chars
whose reading starts with the typed tail, longest
valid tail only, complete-tail guesses pay 1000
(swept 0/300/600/1000 against tail-complete;
complete tail on a non-segmentable buffer is typo
territory and excluded, typo-long top5 restored).

After: partial-continuation fit 240/413/482, test
250/432/530; cont3-2 top1 59->75 fit, 58->67 test.
Curve syl-mid fit 17.6/34.8/59.9, test
17.9/35.9/58.2; boundary and first-letter held.
Other classes fit: tail-complete 74/131 top1/top5
(held, top16 165->162), typo 169/192, typo-vowel
158/177, typo-long 32/60 -- all at baseline.
Syl-mid remains the weakest position class; the
remaining gap is re-segmentation competition the
rerank head must arbitrate. Device owed.
## Merged-engine stage 2: beam head top5 + English mixed (2026-12-16)

Stage 1 parity (eval_merge, gram on, unified_dict.db):
merged path top1 182/228 top5 204/228 vs shuangpin
179/211. Diagnosis: gram-saturated variants filled
the head (gram extra 25% of taken, up to ~500, on
top of gram already in the per-syllable average),
same-prefix sentence paths were pruned mid-buffer
(prefix cap 3), and long compositions sat below
the word scale at intercept 2600. A suffix cap in
beam pruning was swept and rejected (top1 -1, no
top5 gain); length-scaled intercept was swept and
rejected (top5 209 max: short sentences need the
raise too).

Joint refit (merge head + audit fit halves, test
reported): segBeamIntercept 2600 -> 3400 only
together with correction lanes moving by the same
scale -- typoBeamIntercept 1400 -> 2200,
typoSegBeamIntercept 200 -> 1000, probe penalty
900 -> 0, final-equivalence 600 penalty -> 400
bonus, probe margin 500 -> 1300 -- plus gram
extra 25 -> 5 and beam mid prefix cap 3 -> 5.
Flat intercept alone: typo fit top1 168 -> 136.
Exact-correction penalty and diversity stay at
1200/25: moving either regressed mixed/lowfreq
fit top1 by 4/2 or the sentence head. Result:
merge top1/top5 180/211 (target >= 179/211).
Audit top5 (fit/test) no class regresses:
short-jianpin 81->82/88, mixed 114/135 held,
exact-vs-prefix held, typo 192->197/208 held,
typo-vowel 177->182/168->169, jianpin-units held,
tail-complete 133->140/146->157, lowfreq held,
composition 178->185/176->181, typo-long
59->63/56->59, sp-misinput garbage 10/14 held.
Small top1 costs: short-jianpin test 33 -> 32,
tail-complete fit 85 -> 84; typo top16 -2/-1,
mixed test top16 -1. eval_quanpin sentences
24/33 -> 26/33 top1 (base db; czg/guandogzhu
guards fail before and after on this db).

English mixed input retained as a lane, not a
beam feature: common-English raw letters second,
Chinese exact-word prefix + exact English
word-list tail second (Engine position rules,
shared EnglishWordList.commonEnglish + lookup;
whole-buffer common/exact evidence suppresses
the split guess). Merged path runs these lanes
on the raw code buffer before decoding, so
hfnice -> 很nice is unchanged; quanpin buffer
hennice -> 很nice is the same lane on pinyin.
New audit class en-mixed (common-whole / mixed
1-2 syllable prefix / noise / incomplete-tail,
fit/test split): pass 261/262 fit, 263/263 test;
QP_ENGLISH=0 control passes 140/140 (noise +
incomplete only). Preview shares the English
logic in both modes; association after an English
commit is the existing shared lane (no entry, no
suggestions). Device owed: English position feel
in quanpin mode, qp compute (mixed lane word-list
probes are binary search; dictionary query only
on a tail hit).

### Stage 2 x prefix-curve joint resolution

Merged on top of the prefix-curve batch: both
mechanisms kept (partial-final beam edge +
complete-tail pen 1000, English mixed lane, stage 2
joint intercept refit). tailCompleteExtra stays 0
(prefix-curve refit; stage 2 had fitted 2400
against the pre-curve baseline).

Joint retest (gram on, unified_dict.db): naive
union merge 179/211 but partial-continuation
top5 fit/test 399/426 vs prefix batch 413/432 --
the 3400 intercept boosts beam re-segmentation
over honest continuation/commit at exact-word
head + 1-2 letter tail buffers. One unified
feature fitted on partial-continuation fit,
checked on test + tail-complete + merge: exact
<=2-syllable word head + non-particle tail
(a/ba/ma/ne/sha are finished-reading evidence)
tapers the seg intercept by 400 and drops the
partial-final complete-tail pen 1000 -> 600
there. Result: merge 179/211 held,
partial-continuation fit 234/414 test 252/442
(top1/top5, both above the prefix batch),
en-mixed 261/262 + 263/263 held, all other
audit classes at stage 2 numbers; tail-complete
fit/test top5 138/155 vs stage 2 140/156 is the
recorded cost (corpus4 alternate-parse heads).
Swept and rejected: flat pen 150/300 (merge top1
178), flat intercept 3000/3200 (merge top5 209),
gram extra 10/15, mid prefix 4, typo intercepts
down -- each broke a held class.

Known-boundary engine input (2026-12-16, 1.0.13
device compute-sp p95 52.46 vs old shuangpin
~7.7): decoded shuangpin fed the quanpin engine
as a bare letter string, so beam enumerated every
letter position and spanWords probed every
sub-syllable span, plus initials/mixed/tail/typo
lanes guessing a segmentation the decoder already
knew. candidates()/beam()/spanWords() now take
known syllable boundaries (generic evidence, nine-
grid same shape): DP states/edges only at syllable
edges (<=4-syllable edges), exact lane only the
known parse, initials/mixed only for a dangling
initial tail, tail lane only then, typo probe
keeps final-equivalence only (corrected beam edges
carry whole-word correction at syllable spans,
variant parses must keep the syllable count).
Beam gate by syllable count (<=20) not letters
(<=36 cut long decoded sentences off from beam).
Offline keystroke replay (eval_merge corpus,
2-syllable prefixes): 8.9 -> 2.2 ms/key Python,
span calls 10.8 -> 3.4/key, initials queries
2.6 -> 0; 4-syllable prefixes 82 -> 25 ms/key.
Merge parity gram-on: top1 179 -> 180/228, top5
211 -> 210/228 (one multi-pronunciation artifact
sentence leaves top5; alternate-parse readings
the decoder ruled out no longer compete).

Segmentable composition correction (2026-12-17
device gj'dr'pc'ld gan-duan-piao-liang: expand
grid all incoherent 1+1+2 stitchings, first
candidate the as-typed beam top; green is the
rank-0 colour, and the cloud sentence, if any,
read exactly as typed, so reading validation
alone cannot fix this buffer). Attribution
offline, gram on: clean beam top normalised 146
(edges single+single+word, gram pair -400 on the
word junction, the single+single junction has no
table length to probe), corrected beam top 695,
but corrected rows were offered only when the
exact-word probe found a whole-buffer variant --
a 4-syllable composition typo never has one.
New audit class comp4-typo (corpus 4-char
phrases, known boundaries, one final/vowel swap
staying legal; clean4 guard stratum): baseline
typo recovery top5 0/160 fit+test. Fix: corrected
rows always admitted in the segmentable lane at
typoSegBeamIntercept 1000; coherence boost to
3100 when corrTop - cleanTop >= 250 and cleanTop
<= 400 (swept margin 100-400 plateau at
cleanMax 400, boost 2800/3100/3400: 3100 knee,
3400 floods clean4). Fit: clean4 top1/top5/top16
30/46/48 -> 31/44/46, typo4-vowel top5 0 -> 23,
typo4-final top5 0 -> 1 (final-swap intended
chars often outside corrected char keep).
Test: clean4 37/48/54 -> 35/47/52, typo top5
0 -> 20, top16 1 -> 28. Parity gram-on:
typo, typo-vowel, composition identical
fit+test; tail-complete top5 -1 fit, -1 test.
Cloud LLM sentence admission now also checks
reading alignment (sentenceAligns) at every
insertion site; the device sentence aligned, so
that guard is for non-aligning returns only.

## 2026-12-17 shiweiqiangjie device case (productive function-char composition)

Device: context 杀人， ui wz qd kx = shi wei qiang jie,
wanted 是为抢劫； expand grid 是位/视为/示威/市委/实为/
侍卫/十位/屎味/式微抢劫， 是为抢劫 rank 10 offline
(3934 vs 是位 4338, exact reproduction). Mechanism:
the 是为 row scores 3724 (written-corpus rarity) vs
是位 5615/视为 5606, while its chars 是 7497/为 6863
are ultra-common; the spoken productive path
是+为+抢劫 pays an extra 4800 boundary penalty and
single-char eff is compressed /4, so it loses too.
Gram fragments 是为抢/为抢劫/是位抢/位抢劫 all
unattested (-400 each, no discrimination); previous
杀人->是 +189 only reaches the char path. Cloud LLM
green 是位抢劫 mirrored the engine top, not a
separate压位. Fix: gated composition bonus on beam
exact edges -- every constituent char >= 6800 AND
word row >= 3000 below char average (2000/2500 swept: audit tail-complete/composition small regressions, 3000 near-identical), add 60% of the
gap. Ungated blend (mixed-lane 80%) regressed
sentences 28 -> 23 (garbage homophones 的点/他说/要是）;
min-char/gap gates separate them （他说 gap 1463,
要是 1533, 的点 min-char 6599). Sweep pct 50 rank 2,
60/80 rank 0; sentences 28/33 top1, 31/33 top3 intact;
function-combo sweep (39 cases: 是要去/是能去/是因为/
就是因为/为了什么...) top1 27 -> 28, top3 34 -> 35.
shiwei alone unchanged （是位 first; standalone 是为 is
not the productive reading). No case rules.

## 2026-12-17 baishiwanzi + zhengjuchu device cases (correction/homophone overreach)

Device: bl'ui'wj'zi = bai shi wan zi, wanted 百十万字,
expand grid 还是丸子/该是丸子/还是万字/宝石丸子/百事文字
(user: 纠错有点重）; vg'ju'iu = zheng ju chu, wanted
整句出， got 证据出/证据处/证据楚/政局出. Offline
(merged.db + gram): baishiwanzi 百十万字 rank 0 (gram
on) / 2 (off), corrected rows rank 96+ at base
intercept -- the device flood is the corrSegBoost
path (clean norm weak on device dict generation,
margin inside [250,550], boost 3100 puts corrected
norm ~819 at ~3919 over the clean composition
~3775). zhengjuchu reproduces exactly: 整句出 rank
21 behind 政局出/证据 stitchings -- 整句 row 3634 vs
chars 整5959/句5405 (min-char 5405, gap 2048), under
the shiweiqiangjie strong tier (6800/3000), so the
productive reading got no composition bonus while
lexicalised homophones 证据 (8402 addon) / 政局 (4915)
won. Same mechanism class: low written-corpus row
for a spoken productive composition.

Fix, two parts, no case rules:
1. Second composition-bonus tier on beam exact
   edges: chars >= 5400 AND gap >= 2000 earn 50%
   of the gap (strong tier unchanged). Sweep
   30/40/50/60/80: 整句出 rank 12/10/6/5/1, 整句来
   4/2/2/2/1, 是为抢劫 rank 0 throughout,
   百十万字/百十万个 rank 0. Sentences (gram on,
   merged.db) top1 11 -> 17/33, top3 12 -> 22/33
   at 50 ungated. The weak tier is gated to
   cleanly segmentable buffers (beam main edges
   only): ungated it boosted as-typed stitchings
   over corrected readings on illegal segments
   (typo-long top1 fit 31 -> 29, test 30 -> 25;
   gated, both restored to baseline, typo
   identical 171/172). Gated sentences top1
   11 -> 16/33, top3 12 -> 17/33. comp4-typo
   clean4: fit top1 17 -> 16, test 22 -> 25,
   total test 24 -> 26; typo4 recovery unchanged
   (~1/80 top1 either way offline). Single-tier
   widening to 5400/2000/80 was rejected: clean4
   test top1 22 -> 19.
2. corrSegBoostIntercept 3100 -> 2900: boosted
   corrected norm ~819 lands ~3719, under a
   coherent clean composition, while the
   gj'dr'pc'ld recovery (clean 146, corr 695)
   still heads: 3595 > 3546.
Number/measure sweep （三六九/十几万/两百万/十万个/
一句话/两句话） all rank 0 before and after.

## 2026-12-17 CI replay failures (gjdrpcld / womldmnk)

1.0.30 CI ReplayTests failed two cases. Root causes
separated by env ablation on the fixture dict (CI
dict is the fixture subset, no gram -- offline
merged.db numbers do not transfer):
1. gjdrpcld 干点漂亮 out of top5 = corrSegBoost
   flat 2900, not the weak tier (comp2=0 identical
   top). Corrected 3557 under clean stitching
   感断漂亮 3666; the earlier 3595 > 3546 claim used
   the wrong clean top. Flat 3100 fixes it (rank 0
   fixture, 4 merged) but floods device
   baishiwanzi. No single intercept separates:
   fixture gj needs >=3010, device baishi <=2956.
   Clean path shape does: baishiwanzi clean top is
   a coherent two-word composition （百十+万字）,
   gjdrpcld clean top is single-char stitching
   （感+断+漂亮）. Boost split: coherent clean path
   (words==2, 3-5 syllables, char==syllable) within
   150 of clean top norm -> 2900, else 3100.
   beam() returns coherentNorm alongside full.
2. womldmnk 我卖电脑 over 我买电脑 = weak tier
   uncapped: 我卖 row 3887, chars 7470/5482, gap
   2589, bonus +1294 inverts over 我买 row 4652
   (gap bonus is anti-frequency among same-pinyin
   productive words). Weak-tier bonus capped at
   650 (percent cut to 25 rejected: passed 13/20
   vs cap 14/20, sentences lower). Cap sweep
   500/650/700/750/800: womai fixture rank
   0/0/0/0/1, zhengjuchu merged rank 13/12/11/10/9
   (no-comp2 baseline 21, uncapped 6).
Numbers after fix (fixture / merged): gjdrpcld
干点漂亮 rank 0 / 4, womldmnk 我买电脑 rank 0 / 0,
zhengjuchu 整句出 - / 12, baishiwanzi 百十万字
- / 2 (corrected rows not in top). eval_quanpin
merged gram-off: passed 14/20, sentences top1
8/33 top3 10/33 (uncapped+flat2900: 14/20, 9/11 --
one sentence traded for the replay case).
eval_audit merged full: typo/typo-vowel/typo-long
identical to baseline; comp4-typo fit top1
16 -> 17, test 26 -> 27 (top5 46 -> 49);
composition fit 84 -> 98, test 80 -> 94;
partialAboveFull 0 everywhere.

## 2026-12-17 long-composition diversity reserves (gouxiongbaibangzi)

Device: gbxsblbhzi wanted 狗熊掰棒子， expand head was
构想白帮子/狗熊白帮子 variants, wanted absent. No whole
word / 掰棒子 / 狗熊掰 row; path 狗熊4309+掰4038+棒子4502,
gram pairs unattested (clean pays -400/pair, corrected
pays none -- asymmetry noted, penalty sweep 400->0 did
not rescue: pruning, not score, was the blocker).
Path pruned at three layers: (1) quanpin bai span beam
edges crowded by initials/mixed guesses, exact 掰 span
rank 17 > edge keep 12; (2) mid-beam prefix cap filled
by 狗熊白/百/败/摆/拜， 狗熊掰 bucket rank 73; (3) final
bucket rank 203, group/prefix/keep caps filled by
homophone variants. Widening any single cap did not
rescue (swept edge 32, mid prefix 12, mid keep 64,
final prefix 16, final keep 288/group 144/prefix 18).
Mechanism (no case special-casing): exact single-char
edge reserve 8 (span cap + beam keep); mid-beam best
state per (last word, lane) within norm window 600
survives caps; final skeleton cap 3 per
(first-2,last-2,lane); final MMR reserve per lane
(clean 48 / corrected 16, window 600, penalty
25*max(0,shared-1) cap 480, counts seeded from kept
head 12). Lane split was decisive: a shared pool let
corrected variants fill every extra slot.
Numbers (merged+gram): 狗熊掰棒子 shuangpin-boundary
absent -> rank 38, quanpin absent -> 27; 一去二三里 0,
百十万字 0, 整句出 12, 是为抢劫 0 (unchanged);
eval_quanpin FAIL 20 = baseline 20, sentences
top1 13/33 top3 14/33 unchanged; eval_audit typo
fit/test TOTAL identical to baseline (171/197/203/205,
172/191/201/209); fixture 干点漂亮/我买电脑 rank 0/0.
Expand grid also re-headed with strip order: the full
set is engine-only and dropped rerank+learning order
(device rerank a1 狗熊拜棒子， grid showed engine order).
Swift mirrors the reserves; final MMR window uses
state.norm (python prune_key omits bonus/20, close).
Not device-verified; beam pool growth compute cost
to watch on 13PM (python eval ~10-30% slower).

## 2026-12-17 diversity-reserve review fixes (bounds + once-only final MMR)

Review of the reserves above found the bounds were
not bounds. Fixes, one mechanism each, Swift+python
mirrored (local only, not pushed/packaged,
not device-verified, no local Swift toolchain):

1. Mid last-word reserve set had no cap and bypassed
   keep/group/prefix caps: reserved set reached 100
   states (kept bucket 166) on a 27-letter sentence,
   each surplus bucket seeding the next reserve.
   Hard cap per lane, best norm first: clean 24 /
   corrected 12. Mid bucket bound is now keep+reserve
   per lane (56/28); observed reserved max 36.
2. Final-bucket prune+MMR re-ran per feeder (2-7x,
   re-sorting the accumulated bucket each time).
   Final bucket now accumulates raw expansions and
   prunes once after the last feeder (early prune
   only past 8192 raw states, amortised); observed
   final raw bucket max 2889 (was 25386 in one feeder
   pre-cap) and exactly one final prune per buffer.
   MMR inner scan uses integer prefix/suffix keys and
   mark-and-skip instead of string-concat keys +
   pool.remove(at:)/pop(i).
3. Corrected MMR extras were a dead pool: kept head
   32 + extras 16 appended behind it, downstream
   offered corrRows.prefix(24). Offer cap is now 48
   (=32+16) at both sites. MMR window anchors at the
   lane's own top norm (was global clean top), counts
   seed from the lane's kept head 12, and corrected
   extras must pass typed-evidence admission
   (evidence >= n-2) before taking a slot.
4. Gram penalty per state lane: Swift lastCorrOnly
   charged a corrected state the clean unattested
   penalty whenever a clean sibling shared its last
   word; bonuses are now per (last, lane), matching
   the python pair memo key (last, word, corrected).
   Budget-exhausted gram misses are memoised for the
   rest of the call (Swift per candidates() call,
   python until beam() resets the budget; both
   capped, cleared with the budget so no stale miss
   survives into a fresh budget).
5. Exact-char edge reserve was "top 8 exact chars,
   minus those already kept", not +8 beyond the cap:
   head chars are excluded before taking 8, at both
   the span-result cap (24+8) and the beam edge keep
   (12+8).
6. Corrected states appended to a bucket with no
   main edge were never pruned and expanded as
   parents at full size. Buckets prune lazily before
   expanding when either lane exceeds keep+reserve;
   a corrected-only final bucket goes through the
   same final prune.

Numbers (merged.db + gram, before -> after):
eval_quanpin FAIL 20 -> 20, 15/20 passed, sentences
top1 13/33 top3 14/33 unchanged; only line diff is
already-failing fuzzy rengzhen rank 67 -> 70 (corr
rows now offered). eval_audit typo fit/test TOTAL
identical (171/197/203/205, 172/191/201/209),
typo-vowel identical; typo-long top16 -1 fit / -1
test and top3 -1 test, comp4-typo fit top16 -1;
partialAboveFull 0 everywhere. Audit wall time down
(typo-vowel fit 10.4s -> 6.1s, typo-long fit
21.7s -> 18.3s). Device cases: 狗熊掰棒子 quanpin
rank 27 -> 27, shuangpin-boundary 38 -> 47 (ablation:
corr offer 24->48 costs ~6 grid ranks as corrected
rows become reachable, reserve cap ~3; total list
143 -> 191), 百十万字 0, 整句出 12, 是为抢劫 0
unchanged. Long buffers (python, warm median):
womenjintiandehuiyikaishile 797ms -> 263ms,
yongfianxindegushihenchanghenchang 307ms -> 145ms,
wmjtdhykshlwmjtdhykshl 198ms -> 102ms; buffers past
the n<=36 beam gate unchanged. Mirror divergences
kept: python prune_key omits bonus/20, python MMR
counts only >=2-char prefix/suffix, gram budget
window is per beam() in python vs per candidates()
in Swift. Swift compile/device unverified.

## 2026-12-17 review round 2 (compile fix + corr offer tier + mid reserve anchor)

Local only, not pushed/packaged, not device-verified,
no local Swift toolchain (compile still unverified):

1. Compile error: suffix2 bound the non-optional
   array subscript states[parentPos][parentIdx] with
   guard let. Bounds guard kept, plain let after it.
   Whole-file scan: the other 50 guard/if-let
   bindings are all optional sources (dictionary
   subscripts, .first/.max()/firstIndex, optional
   vars/params, Int?/String? returns, sqlite column
   pointers); suffix2 was the only one of its class.
2. Corr offer tiered by admission: dead-end/typo
   lane 48; segmentable lane 48 when the corrSegBoost
   admission holds, 24 (kept head only) at the base
   intercept. New constant beamCorrOfferCapSegBase /
   CORR_OFFER_CAP_SEG_BASE.
3. Mid last-word reserve window anchors at each
   lane's own top norm (was the global clean top),
   same rule as the final MMR reserve; scan breaks
   below both lanes' windows.
4. ReplayTests: association cases assert on the
   strip's first 8 slots; ReplayCases count floors
   (shuangpin 17 / quanpin 3 / english 2 /
   association 2) so an empty file cannot pass
   vacuously; expectBefore now fails when the later
   text is absent (was a silent pass).

Numbers (merged.db + gram, before -> after):
eval_quanpin line-identical to the previous round
(FAIL 20, sentences top1 13/33 top3 14/33, gram
probes 30374). eval_audit typo-long identical:
fit top1/top3/top5/top16 37/52/59/70, test
32/48/57/69, partialAboveFull 0. Full audit tail
(en-mixed, comp4-typo) identical. Device cases:
我买电脑 rank 0, 我买点奶 0, 百十万字 0 unchanged;
干点漂亮 merged+gram rank 121 -> 125 (base
intercept there, corr offered 48 -> 24, all behind
it; the move is the mid-anchor pool change), total
174 -> 154. Fixture (gram off, CI caliber):
干点漂亮 0 (boosted, 32 corr offered), 我买电脑 0,
我买点奶 3, 百十万字 3, 狗熊掰棒子 25.

Target miss, premise conflict: 狗熊掰棒子 shuangpin
rank stays 47 (total 191 -> 167), not ~41. The
buffer is corrSegBoost-admitted (incoherent boost
3100; ablating QP_CORR_SEG_BOOST_INT moves the corr
head, QP_TYPO_SEG_BEAM_INT does not), so under the
tier rule it keeps the full 48 offer. The ~41
estimate assumed base intercept. Forcing the
segmentable offer to 24 (QP_CORR_OFFER_CAP=24)
gives rank 39; that variant was not taken -- it
contradicts the tier rule as specified. Needs a
decision: accept 47, or re-tier boosted buffers
whose clean reading is coherent/long.
