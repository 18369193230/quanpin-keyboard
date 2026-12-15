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
