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
