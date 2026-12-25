#!/usr/bin/env python3
"""Offline eval for the quanpin (full pinyin) engine.

Mirrors Keyboard/QuanpinEngine.swift lane for lane against
the unified dictionary (build it first:
tools/build_unified_dict.py).
The Swift engine additionally merges learned-word boosts;
everything else -- syllable table, segmentation, lanes,
score offsets, beam -- is the same logic and constants, so
a case passing here is the engine's ranking, not a mock.

Usage: eval_quanpin.py [path/to/unified_dict.db]
Exit code 0 only when every case passes.
"""
import math
import os
import sqlite3
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_DB = os.path.join(ROOT, "Keyboard", "unified_dict.db")

# Complete legal syllable table (412 syllables; the same
# inventory the rime-ice 8105 single-char set uses).
SYLLABLES = set(
    "a ai an ang ao ba bai ban bang bao bei ben beng bi bian biao bie bin "
    "bing bo bu ca cai can cang cao ce cen ceng cha chai chan chang chao "
    "che chen cheng chi chong chou chu chua chuai chuan chuang chui chun "
    "chuo ci cong cou cu cuan cui cun cuo da dai dan dang dao de dei den "
    "deng di dia dian diao die ding diu dong dou du duan dui dun duo e ei "
    "en eng er fa fan fang fei fen feng fiao fo fou fu ga gai gan gang "
    "gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo ha "
    "hai han hang hao he hei hen heng hong hou hu hua huai huan huang "
    "hui hun huo ji jia jian jiang jiao jie jin jing jiong jiu ju juan "
    "jue jun ka kai kan kang kao ke kei ken keng kong kou ku kua kuai "
    "kuan kuang kui kun kuo la lai lan lang lao le lei leng li lia lian "
    "liang liao lie lin ling liu lo long lou lu luan lun luo lv lve ma "
    "mai man mang mao me mei men meng mi mian miao mie min ming miu mo "
    "mou mu na nai nan nang nao ne nei nen neng ni nian niang niao nie "
    "nin ning niu nong nou nu nuan nuo nv nve o ou pa pai pan pang pao "
    "pei pen peng pi pian piao pie pin ping po pou pu qi qia qian qiang "
    "qiao qie qin qing qiong qiu qu quan que qun ran rang rao re ren "
    "reng ri rong rou ru rua ruan rui run ruo sa sai san sang sao se sen "
    "seng sha shai shan shang shao she shei shen sheng shi shou shu shua "
    "shuai shuan shuang shui shun shuo si song sou su suan sui sun suo "
    "ta tai tan tang tao te tei teng ti tian tiao tie ting tong tou tu "
    "tuan tui tun tuo wa wai wan wang wei wen weng wo wu xi xia xian "
    "xiang xiao xie xin xing xiong xiu xu xuan xue xun ya yan yang yao ye "
    "yi yin ying yo yong you yu yuan yue yun za zai zan zang zao ze zei "
    "zen zeng zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong "
    "zhou zhu zhua zhuai zhuan zhuang zhui zhun zhuo zi zong zou zu zuan "
    "zui zun zuo".split()
)
# Letters that can stand alone as a syllable initial in
# jianpin / mixed input (zh/ch/sh collapse to z/c/s).
INITIAL_LETTERS = set("bcdfghjklmnpqrstwxyz")
# Every proper prefix of a syllable, for the unfinished-tail lane.
SYLLABLE_PREFIXES = {
    s[:i] for s in SYLLABLES for i in range(1, len(s))
}

# Lane score offsets (same constants as QuanpinEngine.swift).
def _param(name, default):
    return int(os.environ.get(name, str(default)))


# Unified scoring model weights (fitted offline, see
# tools/FITTING.md): candidate score = dictionary score
# + lane prior + gram pair bonus + learning boost
# - segment/boundary penalties. Lane priors below are
# the fitted feature weights, not per-case patches.
OFF_INITIALS = _param("QP_OFF_INITIALS", -450)
OFF_MIXED = _param("QP_OFF_MIXED", -250)
CHAR_BLEND = _param("QP_CHAR_BLEND", 80)  # percent, mixed lane
CHAR_BLEND_INIT = _param("QP_CHAR_BLEND_INIT", 30)
# Productive function-char composition in beam exact
# edges (2026-12-17 device: shi wei qiang jie wanted
# 是为抢劫, got 是位/视为/示威抢劫 -- the 是为 row
# scores 3724, a written-corpus rarity, while its
# chars 是7497/为6863 are ultra-common; the spoken
# productive reading 是+为+抢劫 lost to lexicalised
# homophone words). Same composition evidence as the
# guessed lanes, but gated hard: ungated char-average
# blend boosted garbage homophones （的点/他说/要是）
# and sentences fell 28 -> 23-26. Only when every
# constituent char is ultra-common (>=6800) AND the
# word row sits >=2000 below the char average -- the
# row is then not measuring the spoken phrase -- a
# fitted 60% of the gap is added back. Sweep:
# pct50 rank2, 60/80 rank0, sentences 28/31 intact,
# function-combo sweep top1 27 -> 28/39.
EXACT_COMP = _param("QP_EXACT_COMP", 60)
EXACT_COMP_MINCHAR = _param("QP_EXACT_COMP_MINCHAR", 6800)
EXACT_COMP_GAPMIN = _param("QP_EXACT_COMP_GAPMIN", 3000)
# Second, weaker tier (2026-12-17 device zhengjuchu:
# wanted 整句出， got 证据出/政局出 -- 整句 row 3634 vs
# chars 整5959/句5405, min-char 5405 and gap 2048 both
# under the strong tier, so the productive reading got
# no bonus while lexicalised homophones 证据/政局 won).
# Same evidence at lower confidence: chars >= 5400 and
# gap >= 2000 earn a smaller share. Bonus capped
# (2026-12-17 CI replay womldmnk: uncapped, 我卖
# row 3887 chars 7470/5482 earned +1294 and
# inverted over commoner 我买 4652 -- gap bonus is
# anti-frequency among same-pinyin productive
# words). Cap 650: 我买电脑 top on fixture+merged,
# 整句出 rank 21 -> 12 (uncapped 6), passed 14/20
# (percent cut to 25: 13/20, sentences lower).
EXACT_COMP2 = _param("QP_EXACT_COMP2", 50)
EXACT_COMP2_CAP = _param("QP_EXACT_COMP2_CAP", 650)
EXACT_COMP2_MINCHAR = _param("QP_EXACT_COMP2_MINCHAR", 5400)
EXACT_COMP2_GAPMIN = _param("QP_EXACT_COMP2_GAPMIN", 2000)
OFF_TAIL = _param("QP_OFF_TAIL", -800)
OFF_TAIL_JIANPIN = _param("QP_OFF_TAIL_JIANPIN", -2600)
OFF_SINGLE_INITIAL = _param("QP_OFF_SINGLE_INITIAL", -2200)
OFF_PREFIX = _param("QP_OFF_PREFIX", -1300)
BEAM_WORD_PENALTY = _param("QP_BEAM_WORD_PENALTY", 4800)
# Single-char dictionary scores run far hotter than word
# scores (8105 weights); uncapped, beam prefers splitting
# every syllable into common characters (ni hao -> ni ha o).
# Cap per-edge score and penalise single-char edges so
# real words win; zero-initial syllables (a/o/e) mid-buffer
# are almost always a mis-split, penalised further.
BEAM_EDGE_CAP = 5200
BEAM_EDGE_SOFT = _param("QP_BEAM_EDGE_SOFT", 3)  # divisor above cap, 0=hard
BEAM_SINGLE_PENALTY = 0
BEAM_ZERO_INITIAL_PENALTY = -1000
# A multi-syllable exact reading (xi an = 西安) must stay
# visible next to the single-syllable reading (xian = 先)
# without burying it: 600 since the wordfreq rescore
# spread word scores out (1200 put 西安 over 先).
EXACT_MULTI_BONUS = _param("QP_EXACT_MULTI_BONUS", 300)
OFF_FUZZY = _param("QP_OFF_FUZZY", -650)  # per fuzzy substitution
# Beam lane intercept: beamNormalised is a per-syllable
# average minus boundary penalties (~1000-1300 for short
# jianpin compositions) while exact/initials lanes carry
# raw dictionary scores (~3900-5400); without a fitted
# intercept a composition like yhl -> 也好了 can never
# compete with an exact initials word （氧化铝）, and short
# jianpin buffers never reached the beam at all (n >= 4
# gate). Intercept + jianpin beam from n=2 fitted below.
BEAM_INTERCEPT = _param("QP_BEAM_INTERCEPT", 3000)
BEAM_INTERCEPT_JIANPIN_ONLY = os.environ.get(
    "QP_BEAM_INTERCEPT_SCOPE", "jianpin") == "jianpin"
# 2026-12-15 device batch (czg/houxuanci/shsng/anjm):
# beam score saturation + scale collapse. Features:
# - gram evidence counted again outside the per-syllable
#   average (it was diluted /syl: attested collocation
#   worth ~167 in a 3-syllable composition, noise next
#   to saturated edge scores);
# - syllable-count term in the final score (was 350/syl,
#   collapsing long-buffer beam scores to ~900 while
#   short jianpin compositions sat at ~4200 -- one scale
#   for rerank blend);
# - final-bucket per-prefix diversity cap (was 3: the
#   4th same-prefix variant, e.g. 候选词 behind
#   候选此/次/刺, never reached the candidate list or
#   the rerank head);
# - beam-internal lane offsets for initials/mixed edges
#   (a guessed span inside a composition is weaker
#   evidence than the same span typed whole).
BEAM_GRAM_EXTRA = _param("QP_BEAM_GRAM_EXTRA", 5)
BEAM_SYL_PENALTY = _param("QP_BEAM_SYL_PENALTY", 350)
BEAM_FINAL_PREFIX_CAP = _param("QP_BEAM_FINAL_PREFIX_CAP", 6)
BEAM_INITIALS_EXTRA = _param("QP_BEAM_INITIALS_EXTRA", 0)
BEAM_MIXED_EXTRA = _param("QP_BEAM_MIXED_EXTRA", 0)
# Prefix-lane soft cap divisor: hard cap flattened every
# prefix candidate to one score (anjm: 安检/安静/按键 all
# 3013, order decided by text sort). Soft cap keeps the
# spread, compressed.
PREFIX_SOFT_CAP_DIV = _param("QP_PREFIX_SOFT_CAP_DIV", 4)
# Prefix-cap anchor evidence (2026-12-16 addon-name
# batch): a full-coverage candidate whose frequency is
# the addon neutral floor carries no frequency
# evidence; anchoring the prefix cap on it buries
# high-frequency prefix/mixed guesses under any addon
# name (zhuyong: common-word guess capped below the
# name's neutral score). 1 = neutral-floor candidates
# do not anchor the cap. CAP_NEUTRAL_LEAD: prefix
# words sit this far over the neutral exact reading
# (user 2026-12-16: names need not rank that high;
# swept 10..400 as negative gap, 45 = common top1
# plateau with addon top5 near-intact).
CAP_ANCHOR_EVIDENCE = _param("QP_CAP_ANCHOR_EVIDENCE", 1)
CAP_ANCHOR_FLOOR = _param("QP_CAP_ANCHOR_FLOOR", 3000)
CAP_NEUTRAL_LEAD = _param("QP_CAP_NEUTRAL_LEAD", 45)
NEUTRAL_FREQ = _param("QP_NEUTRAL_FREQ", 3500)
FULL_CREDIBLE_FLOOR = _param("QP_FULL_FLOOR", 1000)
BEAM_MIN_JIANPIN = _param("QP_BEAM_MIN_JIANPIN", 2)
# Gram collocation (wanxiang RIME-LMDG distilled table, same
# file GramModel.swift mmaps): adjacent-word fragment
# evidence enters beam decoding, octagram shape as in the
# shuangpin Engine -- attested 3/4-char joined pair pays
# min(fragment * 250, 1000), unattested pays -100
# (swept offline: 600/200, the shuangpin constants, gave
# 16/33 top1 here; 200-250/50-100 plateau at 22/33 -- the
# quanpin beam normalises per syllable, so the same bonus
# weighs more). Set
# QP_GRAM=0 for the pre-gram baseline; QP_GRAM_FILE points
# at wanxiang-gram-v1.bin (default /tmp).
GRAM_WEIGHT = int(os.environ.get("QP_GRAM_W", "250"))
GRAM_PENALTY = int(os.environ.get("QP_GRAM_P", "400"))
GRAM_CAP = 1000
# 2026-12-15 long-jianpin batch (swept, see FITTING.md):
# gram fragment scores are bimodal -- a weak band ~1.05-1.3
# (cross-boundary char trigrams: 开数据 inside 打开数据)
# and a strong band at the 2.0 clamp (real collocations).
# Linear frag*250 paid the weak band ~290 vs strong 500,
# so pseudo-phrases kept most of the collocation bonus.
# Convex shaping: only evidence above the weak band pays,
# at GRAM_WEIGHT2 per unit (percent-scaled threshold).
GRAM_THRESHOLD = _param("QP_GRAM_T", 80) / 100.0
GRAM_WEIGHT2 = _param("QP_GRAM_W2", 750)
# Octagram collocation length (2026-12-16 sweep):
# probe joined/suffix fragments of length 6/7 too
# (table lengths 3/4/6/7; 5 was dropped at distill).
# Long probes are bonus-only: an unattested long
# fragment is sparse evidence, not a non-collocation.
GRAM_LONG = _param("QP_GRAM_LONG", 1)
# Long initials buffers (>=5 letters, no exact initials
# word, not segmentable) never got the jianpin beam
# intercept, so whole-string compositions scored ~0 to
# -1650 against 3000-4500 partial-word candidates and
# never reached the rerank head (long-jianpin eval
# top5 1/280 before). Intercept is length-scaled: the
# longer the initials string, the stronger the
# whole-string intent and the lower beamNormalised
# sits (syllable penalty accumulates).
LONG_INTERCEPT_A = _param("QP_LONG_A", 1500)
LONG_INTERCEPT_B = _param("QP_LONG_B", 130)
LONG_MIN = _param("QP_LONG_MIN", 6)
# Final-list diversity (MMR): a candidate sharing its
# first two or last two characters with a higher-ranked
# candidate pays per shared neighbour, capped. Breaks
# X数据/常见X/X还有 variant strings without touching
# scores inside the model.
DIVERSITY_PENALTY = _param("QP_DIVERSITY", 25)
DIVERSITY_CAP = _param("QP_DIVERSITY_CAP", 480)
DIVERSITY_FREE = _param("QP_DIVERSITY_FREE", 1)
DIVERSITY_HEAD = _param("QP_DIVERSITY_HEAD", 48)
# Beam admission window: beam compositions further than
# this below the best candidate are not admitted to the
# list at all (they filled the expand grid with
# negative-score garbage and materialised hundreds of
# buttons). Exact/fuzzy/learned lanes are exempt;
# at least ADMISSION_KEEP candidates always stay.
ADMISSION_WINDOW = _param("QP_ADMISSION", 2600)
ADMISSION_KEEP = _param("QP_ADMISSION_KEEP", 24)
# Typo lane admission: one-edit variants contribute
# exact-segmentation words only (the lane's design),
# not initials/mixed matches to the variant; beam
# compositions from a variant pay the same correction
# penalty as exact words.
TYPO_EXACT_ONLY = os.environ.get("QP_TYPO_EXACT", "1") == "1"
BEAM_EDGE_KEEP = _param("QP_BEAM_EDGE_KEEP", 12)
# Exact single-char edge reserve (2026-12-17 device
# gouxiongbaibangzi, wanted 狗熊掰棒子）: the bai span's
# beam edges are crowded by initials/mixed guesses
# （不爱/被爱/把爱...), so exact char 掰 (4038, rank 17
# of the span) fell outside BEAM_EDGE_KEEP=12 and the
# composition path never existed. Exact-coverage
# single chars are the only way a rare-but-right verb
# char enters a long composition; reserve the top
# few beyond the score-ordered keep.
BEAM_EDGE_CHAR_RESERVE = _param("QP_BEAM_EDGE_CHAR_RESERVE", 8)
SINGLE_KEEP = _param("QP_SINGLE_KEEP", 6)
BEAM_MID_KEEP = _param("QP_BEAM_MID_KEEP", 16)
# Corrected states keep their own pool (shuangpin
# 32 clean + 8 corrected shape): sharing the keep cap
# let corrected variants displace clean paths and
# tail-complete fit top1 fell 85 -> 78.
CORR_KEEP_MID = _param("QP_CORR_KEEP_MID", 16)
CORR_DEDUPE = _param("QP_CORR_DEDUPE", 1)
CORR_PARENT_DOM = _param("QP_CORR_PARENT_DOM", 2)
CORR_KEEP_FINAL = _param("QP_CORR_KEEP_FINAL", 32)
BEAM_MID_GROUP = _param("QP_BEAM_MID_GROUP", 24)
BEAM_MID_PREFIX = _param("QP_BEAM_MID_PREFIX", 5)
# Beam diversity by last word / skeleton (2026-12-17
# device gouxiongbaibangzi): prefix+group caps let
# homophone variants （狗熊白/百/败/摆/拜...) fill every
# slot and the 狗熊掰 state was pruned mid-beam; at
# the final bucket 狗熊x帮子 variants filled the
# (3-word,5-syl) group cap. Future gram evidence
# depends on the last word, so distinct last words
# are distinct hypotheses: reserve the best clean
# and corrected state per last word at mid positions.
# Final bucket: cap per (first-2,last-2) skeleton so
# one skeleton's variants cannot flood the group.
BEAM_LAST_RESERVE = _param("QP_BEAM_LAST_RESERVE", 1)
BEAM_LAST_RESERVE_WINDOW = _param(
    "QP_BEAM_LAST_RESERVE_WINDOW", 600)
# Hard caps on the reserve set itself (per lane, best
# norm first): uncapped it bypassed every keep cap and
# fed itself bucket to bucket (reserved set reached
# 100, kept bucket 166 offline). Mid bucket bound is
# keep+reserve per lane (32+24 clean, 16+12 corr).
BEAM_LAST_RESERVE_CLEAN_CAP = _param(
    "QP_BEAM_LAST_RESERVE_CLEAN_CAP", 24)
BEAM_LAST_RESERVE_CORR_CAP = _param(
    "QP_BEAM_LAST_RESERVE_CORR_CAP", 12)
BEAM_FINAL_SKEL_CAP = _param("QP_BEAM_FINAL_SKEL_CAP", 3)
BEAM_FINAL_GROUP = _param("QP_BEAM_FINAL_GROUP", 48)
BEAM_FINAL_KEEP = _param("QP_BEAM_FINAL_KEEP", 96)
BEAM_FINAL_MMR_EXTRA = _param("QP_BEAM_FINAL_MMR_EXTRA", 48)
BEAM_FINAL_MMR_PENALTY = _param(
    "QP_BEAM_FINAL_MMR_PENALTY", 25)
BEAM_FINAL_MMR_CAP = _param("QP_BEAM_FINAL_MMR_CAP", 480)
BEAM_FINAL_MMR_WINDOW = _param(
    "QP_BEAM_FINAL_MMR_WINDOW", 600)
BEAM_FINAL_MMR_EXTRA_CORR = _param(
    "QP_BEAM_FINAL_MMR_EXTRA_CORR", 16)
# Corrected rows offered downstream: final corr keep
# (32) + corr MMR extras (16); offering 24 made the
# extras a dead pool behind the kept head. Tiered by
# admission (2026-12-17 review round 2): dead-end/typo
# lane and corrSegBoost-admitted segmentable buffers
# offer the full 48; a segmentable buffer at the base
# intercept offers only the kept head 24 -- the clean
# reading is coherent there and base-intercept extras
# only flood the expand grid ahead of it. (Boosted
# buffers keep 48 even when the clean reading is the
# intent: gouxiongbaibangzi is boost-admitted, rank
# unchanged at 47.)
CORR_OFFER_CAP = _param("QP_CORR_OFFER_CAP", 48)
CORR_OFFER_CAP_SEG_BASE = _param(
    "QP_CORR_OFFER_CAP_SEG_BASE", 24)
# Final bucket accumulates raw expansions from every
# feeder and prunes (caps + MMR) once after the last
# feeder; past this size it prunes early as a memory
# safety valve (amortised by appends).
BEAM_FINAL_PRUNE_THRESHOLD = _param(
    "QP_BEAM_FINAL_PRUNE_THRESHOLD", 8192)
TAIL_EXACT_EXTRA = _param("QP_TAIL_EXACT_EXTRA", 600)
# 2026-12-15 short-jianpin/typo/learning batch knobs
# (swept on tools/eval_audit.py fit halves; see
# FITTING.md). BOOST_BEFORE_CAP: learning boost applied
# before the prefix cap so the cap invariant (prefix
# never outranks best full coverage) survives learning
# (device mao: capped 吗 5329 + 750 boost = 6079 over
# 毛； shiwo: 是 over 是我）. TYPO_GATE=new: illegal
# segment (near-segmentable, not segmentable) with no
# exact-lane full word runs correction regardless of
# beam-garbage score. INT_A/INT_B: unified beam
# intercept A + B*n for jianpin/low-coverage buffers.
BOOST_BEFORE_CAP = os.environ.get(
    "QP_BOOST_BEFORE_CAP", "1") == "1"
TYPO_GATE_NEW = os.environ.get("QP_TYPO_GATE", "new") == "new"
TYPO_TAIL = os.environ.get("QP_TYPO_TAIL", "1") == "1"
INT_A = os.environ.get("QP_INT_A", "2200")
INT_B = os.environ.get("QP_INT_B", "100")
BEAM_MIN_LOWCOV = _param("QP_BEAM_MIN_LOWCOV", 3)
# Guessed-lane penalty on segmentable spans: a buffer
# that splits cleanly into syllables (shuozhe = shuo
# zhe) is full-pinyin intent; the mixed reading with a
# bare initial (s + huo + zhe = 生活着） is a weaker
# guess per initial token and must not ride the
# composition blend over the exact word. Non-
# segmentable mixed buffers (xgei) are unaffected.
GUESS_SEG_PENALTY = _param("QP_GUESS_SEG_PENALTY", 600)
# 2026-12-15 evening log batch knobs (swept, FITTING.md):
# typo typing-in-progress guard, segmentable-buffer typo
# probe, typo variant budget, intercept coverage scale,
# non-segmentable guess penalty, tail fetch limit,
# tokenization cap.
TYPO_TYPING_GUARD = _param("QP_TYPO_TYPING_GUARD", 1)
TYPO_GUARD_TAIL_MIN = _param("QP_TYPO_GUARD_TAIL_MIN", 2000)
TYPO_SEG_MARGIN = _param("QP_TYPO_SEG_MARGIN", 1300)
TYPO_SEG_PROBE = _param("QP_TYPO_SEG_PROBE", 1)
TYPO_SEG_PENALTY = _param("QP_TYPO_SEG_PENALTY", 0)
TYPO_SEG_MAXN = _param("QP_TYPO_SEG_MAXN", 12)
TYPO_SEG_ROW_LIMIT = _param("QP_TYPO_SEG_ROW_LIMIT", 4)
INT_COV_SCALE = _param("QP_INT_COV_SCALE", 1)
GUESS_NONSEG = _param("QP_GUESS_NONSEG", 150)
TAIL_LIMIT = _param("QP_TAIL_LIMIT", 48)
TOKEN_CAP = _param("QP_TOKEN_CAP", 48)
# Short-jianpin (rsh device): 3-letter initials buffer,
# beam compositions （入世后 4424) buried real prefix words
# （人数/认识 consumed 2, capped ~4258). Knobs: prefix-lane
# bonus under jianpin intent, intercept taper at n=3/4.
PREFIX_JIANPIN = _param("QP_PREFIX_JIANPIN", 0)
INT_SHORT3 = _param("QP_INT_SHORT3", 100)
INT_SHORT4 = _param("QP_INT_SHORT4", 100)
UNIT_PARSE_OFF = _param("QP_UNIT_PARSE_OFF", 0)
# Foundation review (2026-12-15, zheshisha/nikande):
# lane scores are not commensurable -- exact words
# carry raw dictionary scores (~5500), tail guesses
# word score - 800, beam compositions a per-syllable
# normalised ~1300-1700. Two unified features, fitted
# jointly on eval_audit (tail-complete vs typo /
# typo-vowel fit+test, device cases excluded):
# - TAIL_COMPLETE_EXTRA: tail lane guessing untyped
#   letters (sha -> shang) when the typed tail is
#   already a complete syllable contradicts the
#   as-typed reading; penalised.
# - SEG_BEAM_INT: a cleanly segmentable buffer with
#   no exact whole word is a composition intent;
#   beam compositions get an intercept onto the word
#   scale. Knee at 2000: tail-complete fit top1
#   77->84 test 89->97, typo classes unchanged;
#   2400+ starts burying typo corrections.
# Refitted to 0 on the prefix-curve +
# partial-continuation audit (2026-12-16): the
# 2400 penalty buried continuation words at every
# mid-syllable position whose typed prefix is
# itself a complete syllable, while the
# tail-complete guard class held without it.
TAIL_COMPLETE_EXTRA = _param("QP_TAIL_COMPLETE_EXTRA", 0)
# Merged-engine stage 2 joint refit (eval_merge
# sentence head + eval_audit fit halves): intercept
# 2600 -> 3400 only together with the correction
# lanes moving by the same scale (TYPO_BEAM_INT
# 1400 -> 2200, TYPO_SEG_BEAM_INT 200 -> 1000,
# TYPO_SEG_PENALTY
# 900 -> 0, TYPO_FINAL_PENALTY 600 -> -400, probe
# margin 500 -> 1300), gram extra 25 -> 5,
# beam mid prefix cap 3 -> 5. (Exact-correction
# penalty and diversity stay: moving either
# regressed mixed/lowfreq or the sentence head.)
# Flat intercept alone: typo fit top1 168 -> 136;
# joint: merge top1/top5 182/204 -> 180/211,
# audit top5 no class regresses fit or test.
# Head-length scaling: niha (1-syllable head) is the
# normal mid-word state, ha -> hao completion must
# stay; zheshisha (2-syllable head) reads finished.
TAIL_COMPLETE_HEAD1 = _param("QP_TAIL_COMPLETE_HEAD1", 0)
SEG_BEAM_INT = _param("QP_SEG_BEAM_INT", 3400)
# 2026-12-16 foundation audit batch (fitted on the
# lowfreq/composition audit classes + long-jianpin
# fit; tools/FITTING.md). Exact-evidence features:
# - INIT_AMBIG_W: initials-lane score shifts by
#   -W*(log2(rows sharing the initials key) - 6); a
#   key with few rows is strong evidence for its
#   words, a key with hundreds is weak. Uniform
#   within one buffer, so it moves the exact lane
#   against beam/prefix, never reorders the lane.
# - INT_EXACT_*: beam intercept scales continuously
#   with the best exact-evidence score instead of a
#   binary jianpin gate: scale pct =
#   clamp(MIN, (bestExact - FLOOR)*100/SPAN, 100).
#   A low-frequency exact reading is no longer
#   buried under a full-strength composition
#   intercept fitted on common words.
# - INIT_LOW_LIMIT / LOW_RESERVE: two-letter
#   initials keys hold up to ~790 rows; the score-
#   ordered fetch page never reaches the 3300-4200
#   band. A banded low page plus reserved result
#   slots keep those rows reachable.
# - BEAM_INIT_MAXLEN/FLOOR: initials spans of 5-8
#   letters (10072 dictionary rows) never entered
#   beam as edges; admitted above a score floor.
# - TYPO_FINAL_PENALTY: final-equivalence probe
#   (un/uan, in/ing class) per swapped syllable,
#   same admission margin as the segmentable probe.
# - BEAM_LAST_MULTI: beam normalised-score term
#   when the final edge is a multi-syllable word
#   (single-char endings were over/under-valued).
INIT_AMBIG_W = _param("QP_INIT_AMBIG_W", 80)
INT_EXACT_FLOOR = _param("QP_INT_EXACT_FLOOR", 2800)
INT_EXACT_SPAN = _param("QP_INT_EXACT_SPAN", 1200)
INT_EXACT_MIN = _param("QP_INT_EXACT_MIN", 25)
INIT_LOW_LIMIT = _param("QP_INIT_LOW_LIMIT", 120)
LOW_RESERVE = _param("QP_LOW_RESERVE", 24)
LOW_RESERVE_MAX = _param("QP_LOW_RESERVE_MAX", 4000)
BEAM_INIT_MAXLEN = _param("QP_BEAM_INIT_MAXLEN", 8)
BEAM_INIT_FLOOR = _param("QP_BEAM_INIT_FLOOR", 4800)
# Fetch-depth knobs (2026-12-16 qp compute batch):
# spanWords lanes fetched far past the result cap
# (initials 120+20 rows for a 24/120 cap, mixed 60
# per tokenization); swept on audit fit.
INIT_FETCH = _param("QP_INIT_FETCH", 48)
MIXED_LIMIT = _param("QP_MIXED_LIMIT", 24)
TYPO_FINAL_PENALTY = _param("QP_TYPO_FINAL_PENALTY", -400)
BEAM_LAST_MULTI = _param("QP_BEAM_LAST_MULTI", 0)
# Particle-complement bonus (2026-12-17 device:
# gj'de'pc'ld 干得漂亮 behind 干的/橄的/赶得/感的漂亮):
# medial 得/地 (complement / adverbial marker)
# carries grammatical evidence the 的 variant lacks,
# but 的's unigram frequency (7886, commonest char)
# plus 的+tail gram fragments systematically
# outscore it in short compositions with no exact
# entry (verb+de+2-char complement class: 的
# variant won 10/10 offline, gap 38-337 normalised).
# Normalised-score term for short (<=5 syllable)
# compositions containing a medial 得/地. Long
# sentences excluded: an unrestricted edge bonus
# stacked per 得-final edge and broke 的-noun
# sentences （我妈妈做的饭 -> 做得烦）. Possessive
# guard （我的朋友） has no medial 得/地 variant
# with de reading （我得 is dei), untouched.
BEAM_PARTICLE = _param("QP_BEAM_PARTICLE", 400)
# Clean-composition coherence (2026-12-17 device
# ye'ban'chu'qin: clean 夜班出勤 4th under one-edit
# 一般出勤/一半出勤/也难出勤; offline clean already
# 1st, so the device gap is corrected/rerank-side --
# as-typed multi-word compositions must not lose to
# correction guesses). Short clean beam compositions
# (2+ words, 3-5 syllables, one char per syllable)
# get a coherence bonus; corrected rows do not.
BEAM_CLEAN_COMP = _param("QP_BEAM_CLEAN_COMP", 0)
# Long-composition typo batch (2026-12-16): corrected
# compositions were scored on the beam normalised
# scale (~800) against prefix exact words on the raw
# dictionary scale (~4000), and the prefix cap was
# exempt below the credibility floor, so a corrected
# sentence never reached the rerank head. The typo
# audit class only had dictionary words (exact path,
# raw scale) -- composition typo was never measured.
# TYPO_BEAM_INT / TYPO_SEG_BEAM_INT: intercept added
# to a corrected composition, the segBeamIntercept
# analogue minus a correction penalty (one formula
# both lanes; Swift had the two lanes' penalties
# swapped vs this mirror). TYPO_BEAM_CAP: beam calls
# per keystroke in the illegal-segment lane (was 8,
# the qp-typo p95 cohort). TYPO_REGION: one-edit
# variants only at positions touching the uncovered
# (illegal) span of a non-segmentable buffer -- a
# correction that does not touch the illegal segment
# cannot fix it, so whole-buffer variant generation
# was ~5x wasted work.
TYPO_BEAM_INT = _param("QP_TYPO_BEAM_INT", 2200)
TYPO_SEG_BEAM_INT = _param("QP_TYPO_SEG_BEAM_INT", 1000)
# One-edit exact-word correction penalty (fuzzy lane):
# fitted jointly with the segmentable beam intercept
# -- raising the intercept without moving this buries
# corrections under as-typed beam compositions.
TYPO_EXACT_PENALTY = _param("QP_TYPO_EXACT_PENALTY", 1200)
TYPO_REGION = _param("QP_TYPO_REGION", 1)
# Missing-key insertion alphabet: vowels only (0) or
# every letter (1, consonant漏键 -- missing initial/
# final consonant). Region restriction bounds cost.
TYPO_INS_ALL = _param("QP_TYPO_INS_ALL", 1)
# Beam garbage admission on non-segmentable buffers:
# a shuangpin code typed in quanpin mode still beams
# a composition out of bare-initial / vowel edges,
# prefix segment-commit capped under it. Uncovered
# letters
# are evidence against the as-typed beam reading;
# penalise per uncovered letter (jianpin buffers
# exempt: initials intent, intercept already fitted;
# typo corrections ride variant beams, unaffected).
BEAM_UNCOV_W = _param("QP_BEAM_UNCOV_W", 400)
# Corrected-edge beam (shuangpin mechanism: one DP,
# state carries a corrected flag, adjacent-key edges
# inside the beam) replacing the quanpin parallel
# lane of ~150 variants x span/tail probes + up to 8
# variant beams per keystroke (qp-typo p95 44.85ms
# device). CORR_EDGE_PENALTY is paid in the corrected
# edge's eff total; the offer intercept above puts
# the composition on the word scale.
CORR_BEAM = _param("QP_CORR_BEAM", 1)
# Segmentable composition correction (2026-12-17
# device gj'dr'pc'ld): corrected compositions were
# offered only when the exact-word probe found a
# whole-buffer variant, which a 4-syllable
# composition typo never has (comp4-typo audit
# recovery 0/160 fit+test), so the expand grid was
# all incoherent as-typed stitchings. Corrected
# rows are now always admitted in the segmentable
# lane at TYPO_SEG_BEAM_INT; when the best
# corrected normalised score beats the best clean
# beam normalised score by CORR_SEG_MARGIN (the
# as-typed composition is incoherent relative to a
# one-edit alternative -- clean top 146 vs corr
# top 695 on the device buffer, coherent corpus
# phrases sit at margin <= ~0), they are offered
# at CORR_SEG_BOOST_INT instead, the composition
# intercept minus a correction penalty. Fitted on
# comp4-typo fit (typo recovery vs clean4 guard),
# verified on test; see FITTING.md.
CORR_SEG_MARGIN = _param("QP_CORR_SEG_MARGIN", 250)
# Margin ceiling (2026-12-17 womldmnl): a huge
# margin means the corrected reading is a common
# phrase one syllable away from an exact clean
# composition -- the overreach trap （我买电脑 over
# 我买点奶, margin ~650) vs composition typo
# （干点漂亮 margin ~391). Above the ceiling the
# base intercept applies and clean stays top.
CORR_SEG_MARGIN_MAX = _param("QP_CORR_SEG_MARGIN_MAX", 550)
# Boost split by clean coherence (2026-12-17 CI
# replay: flat 2900 dropped gjdrpcld 干点漂亮 out
# of top5 -- corrected 3557 under clean stitching
# 3666 on the fixture dict; flat 3100 floods the
# device baishiwanzi clean 百十万字 composition).
# No single intercept separates them; the clean
# path shape does: baishiwanzi clean top is a
# coherent two-word composition （百十+万字）, the
# gjdrpcld clean top is single-char stitching
# （感+断+漂亮）. Coherent clean (two-word path
# within the window of the clean top norm) gets
# the lower boost, incoherent clean the full one.
CORR_SEG_BOOST_INT = _param("QP_CORR_SEG_BOOST_INT", 3100)
CORR_SEG_BOOST_COH_INT = _param(
    "QP_CORR_SEG_BOOST_COH_INT", 2900)
CORR_SEG_COH_WINDOW = _param("QP_CORR_SEG_COH_WINDOW", 150)
# Boost only when the clean composition is also
# weak in absolute terms; a strong clean reading
# (norm > 400) is a coherent phrase whose corrected
# neighbours must not flood it (clean4 guard).
CORR_SEG_CLEAN_MAX = _param("QP_CORR_SEG_CLEAN_MAX", 400)
CORR_EDGE_PENALTY = _param("QP_CORR_EDGE_PENALTY", 0)
CORR_CHAR_KEEP = _param("QP_CORR_CHAR_KEEP", 3)
CORR_EVID_MINUS = _param("QP_CORR_EVID_MINUS", 2)
CORR_WORD_EDGES = _param("QP_CORR_WORD_EDGES", 1)
CORR_UNCOV_W = _param("QP_CORR_UNCOV_W", 300)
# Other-mode code evidence: buffer parses as
# two-letter code pairs (natural-code syllable
# codes from the dictionary's own code column)
# while quanpin coverage is mid-zone and no
# initials word matches -- measured hit rate
# 0.90 misinput vs 0.03 typo-long / 0.00 mixed,
# short-jianpin, composition. Beam/corrected
# invention pays per pair-parse ratio; honest
# prefix/single/exact lanes untouched.
MISINPUT_PEN = _param("QP_MISINPUT_PEN", 900)
# Beam partial-final char guessing a longer
# syllable than a complete typed tail pays this
# (prefix-curve audit, fitted against the
# tail-complete guard class).
PARTIAL_FINAL_COMPLETE_PEN = _param(
    "QP_PARTIAL_FINAL_COMPLETE_PEN", 1000)
# Joint stage2 x prefix-curve refit: the complete-tail
# penalty guards finished readings (tail-complete /
# sentence head), but when the head before the tail is
# itself an exact dictionary word the user is typing
# the next word (partial-continuation comp/cont
# strata) and the guess is the honest reading; the
# penalty there is the smaller head-word value.
PARTIAL_FINAL_HEADWORD_PEN = _param(
    "QP_PARTIAL_FINAL_HEADWORD_PEN", 600)
# Exact-word head + 1-2 letter tail = typing the next
# word; beam re-segmentation intercept tapers there
# (partial-continuation vs sentence head joint fit).
SEG_HEADWORD_TAPER = _param(
    "QP_SEG_HEADWORD_TAPER", 400)
# English mixed input (merged-engine stage 2, Engine
# baseline): a common-English buffer offers the raw
# letters second (space still commits the Chinese
# first candidate); a Chinese exact-word prefix plus
# an exact English word-list tail offers the mixed
# candidate second. Same position rules and word
# list (Keyboard/en_words.txt) as Engine; in the
# merged path these lanes run on the raw buffer
# before code decoding, and on the pinyin buffer
# here. QP_ENGLISH=0 disables for guard comparison.
ENGLISH = os.environ.get("QP_ENGLISH", "1") == "1"
COMMON_ENGLISH = set(
    "ok hi ai id ip tv pc app web wifi hello world "
    "iphone android google apple yes no thanks thank "
    "please sorry good great love happy time today "
    "tomorrow name user data code test work home life "
    "day night morning email phone video music photo "
    "file link text word book food coffee money price "
    "free new hot cool fun play game team city china "
    "english chinese online update download upload "
    "login password account message chat group friend "
    "family school company project system design "
    "market health".split())
_EN_WORDS = None


def en_lookup(word):
    global _EN_WORDS
    if _EN_WORDS is None:
        _EN_WORDS = {}
        path = os.path.join(ROOT, "Keyboard", "en_words.txt")
        try:
            with open(path) as f:
                for line in f:
                    line = line.strip()
                    if line:
                        _EN_WORDS.setdefault(line.lower(), line)
        except OSError:
            pass
    return _EN_WORDS.get(word)


def whole_buffer_english(buf):
    """Mirror of EnglishWordList.wholeBufferEnglish:
    list spelling when the word list holds the buffer,
    the buffer itself for common words the list lacks,
    else None."""
    return en_lookup(buf) or (
        buf if buf in COMMON_ENGLISH else None)


class Gram:
    """Mirror of GramModel.fragmentScore: FNV-1a + splitmix
    hash probe into the distilled slot table, baseline
    adjusted and clamped to [0, 2]."""

    def __init__(self, path):
        self.data = None
        self.cache = {}
        self.probes = 0
        self.budget = None
        # Corrected edges probe from their own pool:
        # sharing the clean budget starved the clean
        # beam of gram evidence (tail-complete fit
        # top1 85 -> 78; budget 5000 restored 85).
        self.corr_probes = 0
        self.corr_budget = None
        # Fragments skipped because the probe budget
        # was exhausted, memoised until the budget
        # resets (beam() clears it with the reset):
        # repeats otherwise re-check the budget per
        # pair. Capped so the memo stays bounded.
        self.budget_miss = set()
        if os.environ.get("QP_GRAM", "1") == "0":
            return
        try:
            with open(path, "rb") as f:
                data = f.read()
        except OSError:
            return
        if len(data) <= 64 or data[:8] != b"SPGRAM01":
            return
        slots = int.from_bytes(data[16:24], "little")
        if slots <= 0 or slots != (len(data) - 64) // 4:
            return
        self.data = data
        self.slots = slots

    def fragment_score(self, fragment, corr=False):
        length = len(fragment)
        lengths = (3, 4, 6, 7) if GRAM_LONG else (3, 4)
        if self.data is None or length not in lengths:
            return None
        if fragment in self.cache:
            return self.cache[fragment]
        if (fragment, corr) in self.budget_miss:
            return None
        if corr:
            if self.corr_budget is not None and \
                    self.corr_probes >= self.corr_budget:
                if len(self.budget_miss) < 8192:
                    self.budget_miss.add((fragment, corr))
                return None
            self.corr_probes += 1
        else:
            if self.budget is not None and \
                    self.probes >= self.budget:
                if len(self.budget_miss) < 8192:
                    self.budget_miss.add((fragment, corr))
                return None
            self.probes += 1
        h = 14695981039346656037
        for byte in fragment.encode("utf-8"):
            h ^= byte
            h = (h * 1099511628211) & 0xFFFFFFFFFFFFFFFF
        h ^= h >> 30
        h = (h * 0xBF58476D1CE4E5B9) & 0xFFFFFFFFFFFFFFFF
        h ^= h >> 27
        h = (h * 0x94D049BB133111EB) & 0xFFFFFFFFFFFFFFFF
        h ^= h >> 31
        fingerprint = h >> 44 or 1
        index = h % self.slots
        value = None
        for _ in range(min(self.slots, 1024)):
            off = 64 + index * 4
            slot = int.from_bytes(self.data[off:off + 4], "little")
            if slot == 0:
                break
            if slot >> 12 == fingerprint:
                value = (slot & 0xFFF) / 100.0
                break
            index = (index + 1) % self.slots
        baseline = {3: 12.5, 4: 16.0, 6: 17.5,
                    7: 20.0}[length]
        score = min(max((value or baseline) - baseline, 0), 2)
        if len(self.cache) >= 8192:
            self.cache.clear()
        self.cache[fragment] = score
        return score

    def pair_bonus(self, last, word, corr=False):
        """Collocation bonus for appending word after last:
        whole joined pair, plus half-weight last-char suffix
        pair (boundary straddle), max not stacked -- same
        shape as the shuangpin beam."""
        if not last or not word:
            return 0
        def shaped(gram):
            if gram <= 0:
                # Corrected paths pay no unattested
                # penalty: the fragment table is sparse
                # and absence is weak evidence against a
                # correction hypothesis that already
                # pays the intercept penalty. (Probing
                # the corr pool at all otherwise demoted
                # intended corrections below prefix rows
                # the rerank head cannot rescue.)
                return 0 if corr else -GRAM_PENALTY
            if GRAM_THRESHOLD > 0:
                return min(int(max(0.0, gram - GRAM_THRESHOLD)
                               * GRAM_WEIGHT2), GRAM_CAP)
            return min(int(gram * GRAM_WEIGHT), GRAM_CAP)

        best = None
        joined = last + word
        lengths = (3, 4, 6, 7) if GRAM_LONG else (3, 4)
        if len(joined) in lengths:
            gram = self.fragment_score(joined, corr)
            if gram is not None:
                if gram > 0 or len(joined) in (3, 4):
                    best = shaped(gram)
        # Boundary suffixes landing on a table length:
        # last-char suffix (existing, half weight) plus,
        # with GRAM_LONG, longer suffixes reaching 6/7.
        for k in range(1, len(last) + 1):
            suffix = last[-k:] + word
            if len(suffix) not in lengths:
                continue
            if k == 1 and len(last) < 2:
                continue
            if suffix == joined:
                continue
            gram = self.fragment_score(suffix, corr)
            if gram is not None and gram > 0:
                bonus = shaped(gram) // 2
                best = bonus if best is None else max(best, bonus)
        return best or 0


def coverage_discipline(ranked, n):
    """Mirror of CoverageDiscipline.disciplined: the
    invariant is coverage alone -- every row with
    consumed == n (any source: exact, beam, fuzzy,
    corrected, cloud, raw) ahead of every partial row,
    stable inside tiers. ranked rows are
    (text, score, consumed, source)."""
    full = [r for r in ranked if r[2] == n]
    partial = [r for r in ranked if r[2] != n]
    return full + partial


def learn_boost(count):
    # Swift QuanpinEngine.learnBoost, one curve:
    # 900 * (1 - exp(-c / 1.5)), rounded.
    return int(round(900 * (1 - math.exp(
        -count / 1.5)))) if count > 0 else 0


class QuanpinEngine:
    def __init__(self, db_path, fuzzy=frozenset()):
        self.fuzzy = set(fuzzy)
        self.db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        self.query_cache = {}
        self.edge_cache = {}
        self.corr_row_cache = {}
        self.corr_syl_cache = {}
        self.corr_word_cache = {}
        self.gram = Gram(os.environ.get(
            "QP_GRAM_FILE", os.path.join(ROOT, ".eval",
                                         "wanxiang-gram-v1.bin")))
        self.pair_memo = {}
        self._pair_codes = None
        # Learned picks mirror (Swift qp_learning.json):
        # {code: {word: count}}; empty in fitting sets,
        # the audit sets it to measure the boost/cap
        # interaction.
        self.learning = {}
        # Shadow frequencies: base-dict score per word,
        # simulating Engine's overlay shadow map. On
        # device QuanpinEngine asks Engine.frequencyScore
        # (code+word -> shadow or neutral 3500).
        base_path = os.path.join(ROOT, "Keyboard",
                                 "unified_dict.db")
        self.shadow = {}
        if os.path.exists(base_path):
            bdb = sqlite3.connect(base_path)
            for word, score in bdb.execute(
                    "SELECT word, max(score) FROM entries "
                    "GROUP BY word"):
                self.shadow[word] = score

    def char_avg(self, word):
        if not hasattr(self, "_char_scores"):
            self._char_scores = {}
            for w, s in self.db.execute(
                    "SELECT word, max(score) FROM entries "
                    "WHERE length(word) = 1 GROUP BY word"):
                self._char_scores[w] = s
        vals = [self._char_scores.get(ch) for ch in word]
        if any(v is None for v in vals) or not vals:
            return None
        return sum(vals) / len(vals)

    def composition_bonus(self, word, daily_score, pct=None):
        if pct is None:
            pct = CHAR_BLEND
        # Guessed lanes (initials/mixed): abbreviation typing
        # signals a spoken productive phrase; written-corpus
        # word score alone buries those under lexicalised
        # formal words. Constituent-char evidence adds back.
        if not pct or len(word) < 2:
            return 0
        avg = self.char_avg(word)
        if avg is None or avg <= daily_score:
            return 0
        return int(pct * (avg - daily_score) / 100)

    def freq(self, score, word):
        # Symbol-pack rows (Engine.symbolFrequency):
        # no-Han word over the daily ceiling flattens
        # to the neutral floor plus a capped priority
        # offset, whatever the code length.
        if score > 7000 and not any(
                0x3400 <= ord(c) <= 0x9FFF for c in word):
            return NEUTRAL_FREQ + min(
                120, max(0, (score - 8500) // 2))
        if score > 7000 and len(word) > 1:
            shadow = self.shadow.get(word, NEUTRAL_FREQ)
            return shadow if shadow <= 7000 else NEUTRAL_FREQ
        return score

    def freq_is_neutral(self, score, word):
        # Frequency is the addon neutral floor: stored
        # source-priority score with no displaced base
        # row to shadow. No frequency evidence.
        if score > 7000 and not any(
                0x3400 <= ord(c) <= 0x9FFF for c in word):
            return True
        return (score > 7000 and len(word) > 1
                and self.shadow.get(word, 99999) > 7000)

    # ---- dictionary queries (all indexed, all LIMITed) ----

    def by_pinyin(self, pinyin, limit):
        if len(self.query_cache) > 2048:
            self.query_cache.clear()
        key = ("p", pinyin, limit)
        if key not in self.query_cache:
            self.query_cache[key] = self.db.execute(
                "SELECT pinyin, word, score FROM entries "
                "WHERE pinyin = ? ORDER BY score DESC LIMIT ?",
                (pinyin, limit),
            ).fetchall()
        return self.query_cache[key]

    def prefetch_by_pinyin(self, needs):
        """Batch-fetch exact rows for [(pinyin, limit)]
        needs in chunked IN queries, returned as a
        local {pinyin: rows} dict (corrected-edge
        variants: ~100 one-off exact lookups per cold
        key, half of them empty -- the qp-beam spike
        cohort on segmentable buffers with no exact
        whole word). Local, not query-cache writes:
        variant strings are one-off and caching them
        flushed the typing working set (Swift
        cacheBypass discipline). Cache reads still
        hit. Same rows per key as by_pinyin (window
        row_number caps each pinyin at its limit
        inside SQL, so a crowded key cannot starve
        the others); chunking bounds binds and
        materialised rows (64 keys x 60 rows)."""
        want = {}
        for pinyin, limit in needs:
            if want.get(pinyin, 0) < limit:
                want[pinyin] = limit
        out = {}
        missing = []
        for pinyin, limit in want.items():
            cached = self.query_cache.get(
                ("p", pinyin, limit))
            if cached is None:
                cached = self.corr_row_cache.get(
                    (pinyin, limit))
            if cached is not None:
                out[pinyin] = cached
            else:
                missing.append((pinyin, limit))
        # Chunk within one limit class: a mixed chunk
        # capped the window at the largest limit (60)
        # and materialised up to 5x rows for the
        # 12-row word-variant keys, every keystroke.
        missing.sort(key=lambda item: item[1])
        chunks = []
        for item in missing:
            if chunks and chunks[-1][0][1] == item[1] \
                    and len(chunks[-1]) < 64:
                chunks[-1].append(item)
            else:
                chunks.append([item])
        for chunk in chunks:
            cap = chunk[0][1]
            marks = ",".join("?" * len(chunk))
            rows = self.db.execute(
                "SELECT pinyin, word, score FROM ("
                "SELECT pinyin, word, score, "
                "ROW_NUMBER() OVER (PARTITION BY pinyin "
                "ORDER BY score DESC) rn FROM entries "
                f"WHERE pinyin IN ({marks})) "
                "WHERE rn <= ? ORDER BY score DESC",
                [p for p, _l in chunk] + [cap],
            ).fetchall()
            grouped = {}
            for row in rows:
                grouped.setdefault(row[0], []).append(row)
            for pinyin, limit in chunk:
                rows = grouped.get(pinyin, [])[:limit]
                out[pinyin] = rows
                # Dedicated bounded cache for corrected
                # variant rows: the same variants recur
                # every keystroke as the buffer grows,
                # but writing them into query_cache
                # flushed the typing working set. Own
                # quota, dictionary-static rows.
                if len(self.corr_row_cache) > 4096:
                    self.corr_row_cache.clear()
                self.corr_row_cache[(pinyin, limit)] = rows
        return out

    def by_initials(self, initials, limit, syllables=None,
                    word_len=None):
        # Two pages: daily band first, addon band
        # (8100-9200 stored scores) capped at 20 rows --
        # a single ORDER BY score page is filled entirely
        # by addon rows and daily words never get fetched
        # (merged-dict initials top1 18 -> 5). Same
        # dailyScoreCeiling discipline as shuangpin.
        # Syllable-count / word-length filters run in
        # SQL (spaces in pinyin), so only rows the lane
        # can use are materialised: the unfiltered fetch
        # returned 320 rows per mixed tokenization and
        # Swift filtered them per keystroke.
        filt = ""
        # Initials column is one letter per syllable
        # by construction, so the syllable filter is
        # redundant when the key length equals the
        # syllable count (Swift mirror, 2026-12-16
        # qp compute batch).
        if syllables is not None and syllables != len(initials):
            filt += (" AND length(pinyin)"
                     " - length(replace(pinyin, ' ', ''))"
                     f" = {syllables - 1}")
        if word_len is not None:
            filt += f" AND length(word) = {word_len}"
        key = ("i", initials, limit, syllables, word_len)
        if key not in self.query_cache:
            daily = self.db.execute(
                "SELECT pinyin, word, score FROM entries "
                "WHERE initials = ? AND score <= 7000"
                + filt +
                " ORDER BY score DESC LIMIT ?",
                (initials, limit),
            ).fetchall()
            addon = self.db.execute(
                "SELECT pinyin, word, score FROM entries "
                "WHERE initials = ? AND score > 7000"
                + filt +
                " ORDER BY score DESC LIMIT 20",
                (initials,),
            ).fetchall()
            rows = daily + addon
            if INIT_LOW_LIMIT and len(initials) == 2 \
                    and limit >= 120:
                # Banded low page: the daily page is
                # score-ordered and a two-letter key's
                # 3300-4200 band sits below it.
                rows += self.db.execute(
                    "SELECT pinyin, word, score FROM entries "
                    "WHERE initials = ? "
                    "AND score BETWEEN 3300 AND 4200"
                    + filt +
                    " ORDER BY score DESC LIMIT ?",
                    (initials, INIT_LOW_LIMIT),
                ).fetchall()
            self.query_cache[key] = rows
        return self.query_cache[key]

    def initials_row_count(self, initials):
        key = ("c", initials)
        if key not in self.query_cache:
            self.query_cache[key] = self.db.execute(
                "SELECT count(*) FROM entries "
                "WHERE initials = ?",
                (initials,),
            ).fetchone()[0]
        return self.query_cache[key]

    def by_pinyin_prefix(self, prefix, limit, want=None):
        # The initials key is known for every prefix
        # token (first letter of each syllable, the
        # dangling tail included: "na ge sh" -> "ngs",
        # "sh" -> "s"). Constraining on it lets the
        # (initials, score) index drive the scan in
        # score order with early LIMIT exit; the bare
        # pinyin range form scans the whole range
        # into a temp B-tree sort per cold key
        # (qp-beam spike cohort: partial-final "sh"/
        # "zh" tails, 1.0.15 log beam p95 31ms).
        # Result set is identical: initials is one
        # letter per syllable by construction
        # (verified 0 mismatches), so every row in
        # the pinyin range carries this initials key,
        # and the syllable-count filter is redundant
        # when want == token count.
        tokens = prefix.split()
        initials = "".join(tok[0] for tok in tokens)
        filt = ""
        if want is not None and want != len(tokens):
            filt = (" AND length(pinyin)"
                    " - length(replace(pinyin, ' ', ''))"
                    f" = {want - 1}")
        key = ("x", prefix, limit, want)
        if key not in self.query_cache:
            daily = self.db.execute(
                "SELECT pinyin, word, score FROM entries "
                "WHERE initials = ? "
                "AND pinyin >= ? AND pinyin < ? "
                "AND score <= 7000" + filt +
                " ORDER BY score DESC LIMIT ?",
                (initials, prefix, prefix + "\ufffd",
                 limit),
            ).fetchall()
            addon = self.db.execute(
                "SELECT pinyin, word, score FROM entries "
                "WHERE initials = ? "
                "AND pinyin >= ? AND pinyin < ? "
                "AND score > 7000" + filt +
                " ORDER BY score DESC LIMIT 20",
                (initials, prefix, prefix + "\ufffd"),
            ).fetchall()
            self.query_cache[key] = daily + addon
        return self.query_cache[key]

    # ---- segmentation ----

    def segmentations(self, buf, max_syllables=8, cap=32):
        """All ways to split buf into legal syllables,
        fewest syllables first (xian -> [xian], [xi, an])."""
        out = []

        def walk(pos, acc):
            if len(out) >= cap * 4 or len(acc) > max_syllables:
                return
            if pos == len(buf):
                if acc:
                    out.append(list(acc))
                return
            for length in range(min(6, len(buf) - pos), 0, -1):
                syl = buf[pos:pos + length]
                if syl in SYLLABLES:
                    acc.append(syl)
                    walk(pos + length, acc)
                    acc.pop()

        walk(0, [])
        out.sort(key=lambda s: (len(s), [-len(x) for x in s]))
        return out[:cap]

    def is_segmentable(self, buf):
        # Boolean DP, no syllable cap: segmentations()
        # caps at 8 syllables, so a 9-syllable sentence
        # looks non-segmentable to it.
        reach = [False] * (len(buf) + 1)
        reach[0] = True
        for pos in range(len(buf)):
            if not reach[pos]:
                continue
            for length in range(1, min(6, len(buf) - pos) + 1):
                if buf[pos:pos + length] in SYLLABLES:
                    reach[pos + length] = True
        return reach[len(buf)]

    def syllable_coverage(self, buf):
        # Max letters coverable by legal syllables (DP,
        # gaps allowed). A full-pinyin buffer with one
        # typo stays near-fully covered (guandog 6/7,
        # hiuxuanci 7/9); a pure initials string covers
        # almost nothing (cshyxchshj 0/10). This is the
        # buffer-class feature that separates typo
        # intent from long-jianpin intent.
        n = len(buf)
        best = [0] * (n + 1)
        for pos in range(n):
            best[pos + 1] = max(best[pos + 1], best[pos])
            for length in range(1, min(6, n - pos) + 1):
                if buf[pos:pos + length] in SYLLABLES:
                    best[pos + length] = max(
                        best[pos + length], best[pos] + length)
        return best[n]

    def tokenizations(self, buf, max_tokens=6, cap=None):
        if cap is None:
            cap = TOKEN_CAP
        """Splits into tokens, each a full syllable or a bare
        initial (1 letter, or zh/ch/sh). Returns
        [(token, is_full_syllable), ...] lists, most
        full-syllable-heavy first."""
        out = []

        def walk(pos, acc):
            if len(out) >= cap * 4 or len(acc) > max_tokens:
                return
            if pos == len(buf):
                if acc:
                    out.append(list(acc))
                return
            for length in range(min(6, len(buf) - pos), 0, -1):
                tok = buf[pos:pos + length]
                if tok in SYLLABLES:
                    acc.append((tok, True))
                    walk(pos + length, acc)
                    acc.pop()
            if buf[pos:pos + 2] in ("zh", "ch", "sh"):
                acc.append((buf[pos:pos + 2], False))
                walk(pos + 2, acc)
                acc.pop()
            if buf[pos] in INITIAL_LETTERS:
                acc.append((buf[pos], False))
                walk(pos + 1, acc)
                acc.pop()

        walk(0, [])
        out.sort(key=lambda t: (
            -sum(1 for _, full in t if full), len(t)))
        return out[:cap]


    # ---- fuzzy pinyin (mirror QuanpinEngine) ----

    def fuzzy_variants(self, syllable):
        if not self.fuzzy:
            return []
        out = []
        def add(cand):
            if cand != syllable and cand in SYLLABLES \
                    and cand not in out:
                out.append(cand)
        for fid, a, b in (("zh_z", "zh", "z"), ("ch_c", "ch", "c"),
                          ("sh_s", "sh", "s"), ("l_n", "l", "n"),
                          ("f_h", "f", "h"), ("r_l", "r", "l")):
            if fid in self.fuzzy:
                if syllable.startswith(a):
                    add(b + syllable[len(a):])
                elif syllable.startswith(b):
                    add(a + syllable[len(b):])
        for fid, a, b in (("an_ang", "an", "ang"),
                          ("en_eng", "en", "eng"),
                          ("in_ing", "in", "ing")):
            if fid in self.fuzzy:
                if syllable.endswith(b):
                    add(syllable[:-len(b)] + a)
                elif syllable.endswith(a):
                    add(syllable[:-len(a)] + b)
        return out

    def fuzzy_segmentations(self, seg, cap):
        out = [(list(seg), 0)]
        if not self.fuzzy:
            return out
        frontier = out
        for i in range(len(seg)):
            nxt = list(frontier)
            for cur, subs in frontier:
                for var in self.fuzzy_variants(seg[i]):
                    copy = list(cur)
                    copy[i] = var
                    nxt.append((copy, subs + 1))
                    if len(nxt) >= cap:
                        break
                if len(nxt) >= cap:
                    break
            frontier = nxt[:cap]
            if len(frontier) >= cap:
                break
        seen, deduped = set(), []
        for cur, subs in frontier:
            key = " ".join(cur)
            if key not in seen:
                seen.add(key)
                deduped.append((cur, subs))
        return deduped

    def fuzzy_tail_variants(self, tail):
        if not self.fuzzy or not tail:
            return []
        out = []
        def add(cand):
            if cand and cand != tail and cand not in out:
                out.append(cand)
        for fid, a, b in (("zh_z", "zh", "z"), ("ch_c", "ch", "c"),
                          ("sh_s", "sh", "s"), ("l_n", "l", "n"),
                          ("f_h", "f", "h"), ("r_l", "r", "l")):
            if fid in self.fuzzy:
                if tail.startswith(a):
                    add(b + tail[len(a):])
                elif tail.startswith(b):
                    add(a + tail[len(b):])
        for fid, a, b in (("an_ang", "an", "ang"),
                          ("en_eng", "en", "eng"),
                          ("in_ing", "in", "ing")):
            if fid in self.fuzzy:
                if tail.endswith(b):
                    add(tail[:-len(b)] + a)
                elif tail.endswith(a):
                    add(tail[:-len(a)] + b)
        return out

    # ---- word matching for one typed span ----

    def mixed_words(self, tokens, limit):
        """Words whose syllables match a mixed token list:
        full tokens equal the syllable, initial tokens match
        its first letter(s). Fetched by the initials key,
        filtered per syllable -- no transcoding anywhere."""
        initials = "".join(tok[0] for tok, _ in tokens)
        initials_keys = [initials]
        if self.fuzzy:
            for fid, a, b in (("l_n", "l", "n"), ("f_h", "f", "h"),
                              ("r_l", "r", "l")):
                if fid not in self.fuzzy:
                    continue
                for key in list(initials_keys):
                    for i, letter in enumerate(key):
                        if letter in (a, b):
                            variant = key[:i] + \
                                (b if letter == a else a) + key[i+1:]
                            if variant not in initials_keys:
                                initials_keys.append(variant)
                initials_keys = initials_keys[:8]
        if not self.fuzzy:
            # Constraint pushdown (2026-12-15 span/beam
            # spike): full tokens are exact syllables,
            # initial tokens are syllable prefixes, so
            # one GLOB over the stored pinyin expresses
            # the whole mixed constraint. SQLite filters
            # in C under the initials index and LIMIT
            # applies to matches; the old path fetched
            # the top 300 initials rows and filtered in
            # Swift/Python per tokenization (dozens per
            # keystroke), losing matches below row 300.
            pattern = " ".join(
                tok if full else tok + "[^ ]*"
                for tok, full in tokens)
            # Same fetch window as the old scan (top 300
            # daily / 20 addon initials rows): unbounded
            # GLOB recall floods mixed garbage from below
            # the window (audit mixed test top1 58 -> 56,
            # top16 210 -> 204). The subquery keeps the
            # window, GLOB filters inside it in C, and
            # only matches materialise.
            rows = []
            for band, window in (("score <= 7000", 300),
                                 ("score > 7000", 20)):
                rows += self.db.execute(
                    "SELECT pinyin, word, score FROM "
                    "(SELECT pinyin, word, score FROM entries "
                    f"WHERE initials = ? AND {band} "
                    "ORDER BY score DESC LIMIT ?) "
                    "WHERE pinyin GLOB ? "
                    "ORDER BY score DESC LIMIT ?",
                    (initials, window,
                     pattern, limit)).fetchall()
            return [(word, score, len(tokens))
                    for _p, word, score in rows[:limit]]
        fetch = 150 if len(initials_keys) > 1 else 300
        rows, seen_rows = [], set()
        for key in initials_keys:
            for row in self.by_initials(key, fetch,
                                        syllables=len(tokens)):
                if (row[1], row[0]) not in seen_rows:
                    seen_rows.add((row[1], row[0]))
                    rows.append(row)
        out = []
        for pinyin, word, score in rows:
            syllables = pinyin.split()
            if len(syllables) != len(tokens):
                continue
            ok, subs = True, 0
            for (tok, full), syl in zip(tokens, syllables):
                if full:
                    if syl == tok:
                        continue
                    elif syl in self.fuzzy_variants(tok):
                        subs += 1
                    else:
                        ok = False
                        break
                elif not syl.startswith(tok):
                    ok = False
                    break
            if ok:
                out.append((word, score + OFF_FUZZY * subs,
                            len(syllables)))
                if len(out) >= limit:
                    break
        return out

    def span_words(self, span, for_beam=False, allow_initials=True,
                   known_seg=None, comp2=True):
        """Dictionary words matching exactly this typed span,
        as (word, adjusted_score, syllable_count). Lanes:
        exact syllables, jianpin initials, mixed tokens,
        single bare initial (beam only, heavily penalised).
        known_seg: caller-known syllable boundaries for
        this span (decoded shuangpin / nine-grid): the
        segmentation is evidence, not a search problem,
        so only that parse runs -- no alternate splits,
        no initials/mixed guesses over full syllables
        (a dangling initial tail keeps its mixed lane)."""
        cache_key = (span, allow_initials, comp2,
                     tuple(sorted(self.fuzzy)),
                     tuple(known_seg) if known_seg else None)
        if for_beam and cache_key in self.edge_cache:
            return self.edge_cache[cache_key]
        best = {}

        def daily(score, word):
            # Addon overlay rows carry stored scores
            # 8100-9200 (source priority, not frequency)
            # and overwrite daily words too (我们 8451).
            # Frequency lanes use the displaced base
            # score (shadow) or the neutral floor 3500,
            # exactly Engine.frequencyScore in shuangpin.
            if score > 7000 and len(word) > 1:
                shadow = self.shadow.get(word, NEUTRAL_FREQ)
                return shadow if shadow <= 7000 else NEUTRAL_FREQ
            return score

        def offer(word, score, syllables, coverage=0,
                  low_evidence=False):
            # coverage = typed letters matched as full
            # syllables (exact lane: whole span; mixed:
            # full tokens; initials/single: 0). The typo
            # lane admits by typed evidence, not syllable
            # count: 点心 (2 syl / 7 letters, exact) was
            # rejected by syllables*2 >= len while
            # initials-matched garbage passed.
            if word not in best or best[word][0] < score:
                best[word] = (score, syllables, coverage,
                              low_evidence)

        limit = 12 if for_beam else 60
        fuzzy_queries = 0
        if known_seg is not None:
            span_segs = ([known_seg] if all(
                s in SYLLABLES for s in known_seg) else [])
        else:
            span_segs = self.segmentations(
                span, max_syllables=3 if for_beam else 8,
                cap=8 if for_beam else 32)
        if not allow_initials and not span_segs:
            if for_beam:
                self.edge_cache[cache_key] = []
            return []
        for seg in span_segs:
            for variant, subs in self.fuzzy_segmentations(
                    seg, cap=4 if for_beam else 8):
                if subs:
                    fuzzy_queries += 1
                    if fuzzy_queries > 64:
                        break
                for _, word, score in self.by_pinyin(
                        " ".join(variant), limit):
                    bonus = EXACT_MULTI_BONUS if (len(seg) >= 2
                                                  and not for_beam) else 0
                    if for_beam and EXACT_COMP \
                            and len(seg) >= 2 and subs == 0:
                        avg = self.char_avg(word)
                        d = daily(score, word)
                        minchar = min(
                            (self._char_scores.get(ch, 0)
                             for ch in word), default=0) \
                            if avg is not None else 0
                        if avg is not None \
                                and minchar >= EXACT_COMP_MINCHAR \
                                and avg - d >= EXACT_COMP_GAPMIN:
                            bonus += int(EXACT_COMP
                                         * (avg - d) / 100)
                        elif avg is not None and EXACT_COMP2 and comp2 \
                                and minchar >= EXACT_COMP2_MINCHAR \
                                and avg - d >= EXACT_COMP2_GAPMIN:
                            bonus += min(
                                EXACT_COMP2_CAP,
                                int(EXACT_COMP2
                                    * (avg - d) / 100))
                    offer(word, daily(score, word) + bonus
                          + OFF_FUZZY * subs, len(seg),
                          len(span),
                          self.freq_is_neutral(score, word))
        init_max = BEAM_INIT_MAXLEN if for_beam else 10
        if allow_initials and known_seg is None \
                and 2 <= len(span) <= init_max:
            ambig = 0
            if INIT_AMBIG_W and not for_beam:
                import math
                count = max(1, self.initials_row_count(span))
                ambig = -int(INIT_AMBIG_W
                             * (math.log2(count) - 6))
            for pinyin, word, score in self.by_initials(
                    span, INIT_FETCH, syllables=len(span)):
                if len(pinyin.split()) != len(span):
                    continue
                if for_beam and len(span) >= 5 \
                        and daily(score, word) \
                        < BEAM_INIT_FLOOR:
                    continue
                offer(word, daily(score, word)
                      + self.composition_bonus(word, daily(score, word), CHAR_BLEND_INIT)
                      + OFF_INITIALS + ambig
                      + (BEAM_INITIALS_EXTRA if for_beam else 0), len(span))
        if allow_initials and len(span) <= (16 if for_beam else 20):
            seen = set()
            token_parses = (
                [[(s, s in SYLLABLES) for s in known_seg]]
                if known_seg is not None else
                self.tokenizations(
                    span, max_tokens=4 if for_beam else 6))
            for tokens in token_parses:
                if len(tokens) < 2:
                    continue
                full = sum(1 for _, f in tokens if f)
                if full == 0 or full == len(tokens):
                    continue  # pure lanes handled above
                key = tuple(tok for tok, _ in tokens)
                if key in seen:
                    continue
                seen.add(key)
                full_letters = sum(len(tok) for tok, f
                                   in tokens if f)
                n_guess = sum(1 for _t, f in tokens if not f)
                if span_segs:
                    guess_penalty = GUESS_SEG_PENALTY * n_guess
                elif GUESS_NONSEG and full_letters >= 2:
                    guess_penalty = GUESS_NONSEG * n_guess
                else:
                    guess_penalty = 0
                for word, score, syl in self.mixed_words(
                        tokens,
                        MIXED_LIMIT or limit):
                    offer(word, daily(score, word)
                          + self.composition_bonus(word, daily(score, word))
                          + OFF_MIXED - guess_penalty
                          + (BEAM_MIXED_EXTRA if for_beam else 0), syl,
                          full_letters)
        if (for_beam and allow_initials and len(span) == 1
                and span in INITIAL_LETTERS):
            # Top chars by frequency across BOTH pages:
            # fetch order is daily page then addon page,
            # and the commonest chars （的 7886, 是 7497,
            # 我 7470, 一 7547) sit in the >7000 page --
            # taking the first 6 fetched excluded them
            # from every jianpin beam composition
            # (wmd could not compose 我们的 at all).
            chars = {}
            for pinyin, word, score in self.by_initials(
                    span, 200, word_len=1):
                if len(word) == 1:
                    freq = daily(score, word)
                    if freq > chars.get(word, -1):
                        chars[word] = freq
            for word, freq in sorted(
                    chars.items(), key=lambda kv: -kv[1])[:SINGLE_KEEP]:
                offer(word, freq + OFF_SINGLE_INITIAL, 1)
        result = [(w, s, n, cov, low)
                  for w, (s, n, cov, low) in best.items()]
        result.sort(key=lambda r: -r[1])
        cap = 24 if for_beam else 120
        if LOW_RESERVE and not for_beam \
                and len(result) > cap:
            head = result[:cap - LOW_RESERVE]
            tail = result[cap - LOW_RESERVE:]
            low = [r for r in tail
                   if r[1] <= LOW_RESERVE_MAX]
            chosen = low[:LOW_RESERVE]
            if len(chosen) < LOW_RESERVE:
                chosen += [r for r in tail
                           if r not in chosen][
                               :LOW_RESERVE - len(chosen)]
            result = head + chosen
        elif for_beam and BEAM_EDGE_CHAR_RESERVE \
                and len(result) > cap:
            head = result[:cap]
            have = {r[0] for r in head}
            # True +8 beyond the cap: exclude head
            # chars before taking 8.
            exact_chars = [r for r in result
                           if r[2] == 1 and len(r[0]) == 1
                           and r[3] >= len(span)
                           and r[0] not in have]
            reserve = exact_chars[:BEAM_EDGE_CHAR_RESERVE]
            result = head + reserve
        else:
            result = result[:cap]
        if for_beam:
            if len(self.edge_cache) > 1024:
                self.edge_cache.clear()
            self.edge_cache[cache_key] = result
        return result

    def uncovered_positions(self, buf):
        """Positions left uncovered by an optimal
        syllable tiling (the illegal segment), expanded
        by one letter each side. Empty when segmentable."""
        n = len(buf)
        if self.is_segmentable(buf):
            return set()
        best = [0] * (n + 1)
        choice = [0] * (n + 1)
        for pos in range(n):
            if best[pos] > best[pos + 1]:
                best[pos + 1] = best[pos]
                choice[pos + 1] = 0
            for length in range(1, min(6, n - pos) + 1):
                if buf[pos:pos + length] in SYLLABLES \
                        and best[pos] + length \
                        > best[pos + length]:
                    best[pos + length] = best[pos] + length
                    choice[pos + length] = length
        covered = [False] * n
        pos = n
        while pos > 0:
            step = choice[pos]
            if step:
                for i in range(pos - step, pos):
                    covered[i] = True
                pos -= step
            else:
                pos -= 1
        allowed = set()
        for i in range(n):
            if not covered[i]:
                allowed.update(j for j in (i - 1, i, i + 1)
                               if 0 <= j < n)
        return allowed

    def syllable_variants(self, span):
        """Legal syllables one edit from a typed span:
        neighbour/vowel substitution, delete, transpose,
        vowel insertion, final-equivalence swap. The
        corrected-edge generator; set lookups only."""
        neighbours = {
            "q": "wa", "w": "qeas", "e": "wrds",
            "r": "etdf", "t": "ryfg", "y": "tugh",
            "u": "yijh", "i": "uokj", "o": "iplk",
            "p": "ol", "a": "qwsz", "s": "awedxz",
            "d": "serfcx", "f": "drtgcv", "g": "ftyhvb",
            "h": "gyujnb", "j": "huiknm", "k": "jiolm",
            "l": "kop", "z": "asx", "x": "zsdc",
            "c": "xdfv", "v": "cfgb", "b": "vghn",
            "n": "bhjm", "m": "njk",
        }
        out = set()
        n = len(span)
        for i in range(n):
            for ch in neighbours.get(span[i], ""):
                out.add(span[:i] + ch + span[i + 1:])
            if span[i] in "aeiou":
                for ch in "aeiou":
                    out.add(span[:i] + ch + span[i + 1:])
            out.add(span[:i] + span[i + 1:])
            if i + 1 < n:
                out.add(span[:i] + span[i + 1]
                        + span[i] + span[i + 2:])
        for i in range(n + 1):
            for ch in "aeiou":
                out.add(span[:i] + ch + span[i:])
        finals = [("uan", "un"), ("un", "uan"),
                  ("iang", "ian"), ("ian", "iang"),
                  ("uang", "uan"), ("uan", "uang"),
                  ("iong", "ong"), ("ong", "iong"),
                  ("ang", "an"), ("an", "ang"),
                  ("eng", "en"), ("en", "eng"),
                  ("ing", "in"), ("in", "ing")]
        for src, dst in finals:
            if span.endswith(src) and len(span) > len(src):
                out.add(span[:-len(src)] + dst)
        return [s for s in out
                if s in SYLLABLES and s != span]

    def typing_in_progress(self, buf, exact_full):
        """Segmentable head + unfinished-syllable tail
        is the normal mid-word state, not an illegal
        segment. Long buffers suppress outright;
        word-length buffers suppress when the completed
        head already reads as an exact word."""
        n = len(buf)
        for i in range(1, n):
            tail = buf[i:]
            if tail not in SYLLABLE_PREFIXES \
                    or tail in SYLLABLES:
                continue
            head = buf[:i]
            if not self.is_segmentable(head):
                continue
            if n >= 9 or exact_full or any(
                    self.by_pinyin(" ".join(seg), 1)
                    for seg in self.segmentations(head)):
                return True
        return False

    # ---- beam sentence composition ----

    def beam(self, buf, previous="", corrected=False,
             boundaries=None):
        """DP over buffer positions; edges are span_words.
        Returns (full_candidates, prefix_candidates), each
        (text, score, consumed). Score is per-syllable
        average minus a per-word boundary penalty, so it
        ranks on the same scale as whole-word scores."""
        n = len(buf)
        # A buffer that splits cleanly into syllables is
        # full pinyin: bare-initial edges inside it only
        # manufacture garbage splits (wo -> w + o). Jianpin
        # edges are for buffers that do not split (nssmn,
        # nizs), where they are the only way through.
        allow_initials = (boundaries is None
                          and not self.segmentations(buf))
        # Known syllable boundaries: DP states live only
        # at boundary offsets and edges span whole
        # syllables. Without this a decoded shuangpin
        # buffer (2.5x the code length in letters) paid
        # full letter-position enumeration -- every
        # sub-syllable span probed span_words -- for
        # splits the decoder already ruled out
        # (1.0.13 device compute-sp p95 52ms).
        known_seg = None
        if boundaries is not None:
            known_seg = [buf[a:b] for a, b in
                         zip(boundaries, boundaries[1:])]
        # Per-keystroke new-probe budget (13PM): cached
        # fragments are free, cold mmap probes are not.
        # Past the budget pair bonuses degrade to 0.
        self.gram.budget = self.gram.probes + int(
            os.environ.get("QP_GRAM_BUDGET", "500"))
        self.gram.corr_budget = self.gram.corr_probes + int(
            os.environ.get("QP_CORR_GRAM_BUDGET", "1500"))
        self.gram.budget_miss.clear()
        # states[pos] = [(total, text, words, syllables,
        # last_word, gram_bonus_taken, last_syl,
        # corrected)] -- corrected flag as in the
        # shuangpin beam: clean and corrected paths share
        # one DP, prune groups keep them apart.
        states = {0: [(0, "", 0, 0, previous, 0, 0, 0, 0)]}
        corr_region = (self.uncovered_positions(buf)
                       if corrected else set())
        # Syllable-boundary positions for corrected word
        # edges: prefix/suffix segmentable, or touching
        # the illegal region.
        pref_reach = [False] * (n + 1)
        pref_reach[0] = True
        for pos in range(n):
            if pref_reach[pos]:
                for ln in range(1, min(6, n - pos) + 1):
                    if buf[pos:pos + ln] in SYLLABLES:
                        pref_reach[pos + ln] = True
        suff_reach = [False] * (n + 1)
        suff_reach[n] = True
        for pos in range(n - 1, -1, -1):
            for ln in range(1, min(6, n - pos) + 1):
                if suff_reach[pos + ln] and \
                        buf[pos:pos + ln] in SYLLABLES:
                    suff_reach[pos] = True
                    break
        # One prune mechanism for every bucket: mid
        # buckets prune per feeder, the final bucket
        # accumulates all feeders and prunes once
        # (caps + MMR), and a bucket left unpruned by
        # corrected appends with no main edge prunes
        # lazily before it expands.
        def prune_bucket(bucket, end, final_mmr):
            # Keep the bucket bounded: best 10 distinct.
            # Prune by the final normalised score, not
            # raw total: raw total always favours more
            # single-char edges (more terms).
            bucket.sort(key=lambda s: -(
                (s[0] - BEAM_WORD_PENALTY * (s[2] - 1))
                / max(1, s[3]) - 350 * s[3]
                + (BEAM_LAST_MULTI if s[6] >= 2 else 0)))
            def prune_key(s):
                return ((s[0] - BEAM_WORD_PENALTY
                         * (s[2] - 1))
                        / max(1, s[3]) - 350 * s[3]
                        + (BEAM_LAST_MULTI
                           if s[6] >= 2 else 0))
            # Diversity cap per (words, syllables):
            # near-identical single-char variants must
            # not flood out the word-edge path that
            # only wins at the end of the buffer.
            seen, kept, per_group, per_prefix = set(), [], {}, {}
            per_skel = {}
            kept_clean = kept_corr = 0
            # Last-word reserve (mid positions only):
            # best state per (last word, corrected)
            # survives caps -- see BEAM_LAST_RESERVE.
            reserved = set()
            if BEAM_LAST_RESERVE and end != n and bucket:
                # Window anchors at each lane's own
                # top (same rule as the final MMR
                # reserve): anchored at the global
                # clean top, corrected states were
                # windowed against a score their lane
                # never reaches. Scan breaks once
                # below both lanes' windows.
                lane_top = {}
                for state in bucket:
                    lane_top.setdefault(
                        state[7], prune_key(state))
                    if len(lane_top) == 2:
                        break
                floor_key = min(lane_top.values()) \
                    - BEAM_LAST_RESERVE_WINDOW
                seen_last = set()
                # Hard cap per lane, best norm first
                # (bucket is norm-sorted).
                reserved_clean = reserved_corr = 0
                for state in bucket:
                    norm_key = prune_key(state)
                    if norm_key < floor_key:
                        break
                    if norm_key < lane_top[state[7]] \
                            - BEAM_LAST_RESERVE_WINDOW:
                        continue
                    key = (state[4], state[7])
                    if key in seen_last:
                        continue
                    seen_last.add(key)
                    if state[7]:
                        if reserved_corr \
                                < BEAM_LAST_RESERVE_CORR_CAP:
                            reserved_corr += 1
                            reserved.add(id(state))
                    elif reserved_clean \
                            < BEAM_LAST_RESERVE_CLEAN_CAP:
                        reserved_clean += 1
                        reserved.add(id(state))
            for state in bucket:
                if (state[1], state[7]) in seen:
                    continue
                group = (state[2], state[3], state[7])
                prefix = (state[1][:2], state[7])
                skel = (state[1][:2], state[1][-2:],
                        state[7])
                if id(state) not in reserved:
                    if per_group.get(group, 0) >= (BEAM_FINAL_GROUP if end == n else BEAM_MID_GROUP):
                        continue
                    if per_prefix.get(prefix, 0) >= (BEAM_FINAL_PREFIX_CAP if end == n else BEAM_MID_PREFIX):
                        continue
                    if end == n and BEAM_FINAL_SKEL_CAP \
                            and per_skel.get(skel, 0) \
                            >= BEAM_FINAL_SKEL_CAP:
                        continue
                per_group[group] = per_group.get(group, 0) + 1
                per_prefix[prefix] = per_prefix.get(prefix, 0) + 1
                per_skel[skel] = per_skel.get(skel, 0) + 1
                if state[7]:
                    if kept_corr >= (CORR_KEEP_FINAL
                                     if end == n
                                     else CORR_KEEP_MID) \
                            and id(state) not in reserved:
                        continue
                    kept_corr += 1
                else:
                    if kept_clean >= (BEAM_FINAL_KEEP if end == n
                                      else BEAM_MID_KEEP) \
                            and id(state) not in reserved:
                        continue
                    kept_clean += 1
                seen.add((state[1], state[7]))
                kept.append(state)
            # Final-bucket MMR reserve: score caps keep
            # hundreds of near-identical variants ahead
            # of a diverse reading only ~130 norm below
            # the top (gouxiongbaibangzi bucket rank
            # 203). Greedily add states within the
            # window penalised by shared prefix/suffix
            # with already-kept states of the same lane.
            # Runs once after every feeder into the
            # final bucket, not per feeder. Window
            # anchors at the lane's own top (anchored
            # at the global clean top, the corrected
            # pool was windowed against a score it
            # never reaches); corrected extras must
            # pass the typed-evidence admission or the
            # slots fill with states downstream drops.
            if end == n and final_mmr \
                    and BEAM_FINAL_MMR_EXTRA and bucket:
                kept_ids = {id(s) for s in kept}
                for lane, extra in (
                        (0, BEAM_FINAL_MMR_EXTRA),
                        (1, BEAM_FINAL_MMR_EXTRA_CORR)):
                    lane_top = next(
                        (prune_key(s) for s in bucket
                         if s[7] == lane), None)
                    if lane_top is None:
                        continue
                    # Integer prefix/suffix keys: the
                    # greedy scan is extras x pool and
                    # tuple-of-strings keys hashed per
                    # step. Index 0 is the no-count
                    # dummy for <2-char texts.
                    pre_index, suf_index = {}, {}
                    pre_count, suf_count = [0], [0]
                    def pre_idx(key):
                        idx = pre_index.get(key)
                        if idx is None:
                            idx = len(pre_count)
                            pre_index[key] = idx
                            pre_count.append(0)
                        return idx
                    def suf_idx(key):
                        idx = suf_index.get(key)
                        if idx is None:
                            idx = len(suf_count)
                            suf_index[key] = idx
                            suf_count.append(0)
                        return idx
                    seeded = 0
                    for st in kept:
                        if st[7] != lane or seeded >= 12:
                            continue
                        seeded += 1
                        if len(st[1]) >= 2:
                            pre_count[pre_idx(
                                st[1][:2])] += 1
                            suf_count[suf_idx(
                                st[1][-2:])] += 1
                    pool = []
                    for st in bucket:
                        key_v = prune_key(st)
                        if key_v < lane_top \
                                - BEAM_FINAL_MMR_WINDOW:
                            break
                        if st[7] != lane:
                            continue
                        if lane and st[8] \
                                < n - CORR_EVID_MINUS:
                            continue
                        if id(st) in kept_ids or \
                                (st[1], st[7]) in seen:
                            continue
                        pool.append((
                            key_v,
                            pre_idx(st[1][:2])
                            if len(st[1]) >= 2 else 0,
                            suf_idx(st[1][-2:])
                            if len(st[1]) >= 2 else 0,
                            st))
                    # Mark-and-skip, not pool.pop(i):
                    # removal shifted the tail per pick.
                    alive = [True] * len(pool)
                    remaining = len(pool)
                    for _ in range(extra):
                        if not remaining:
                            break
                        best_i, best_v = -1, None
                        for idx, (key_v, pre, suf, _st) \
                                in enumerate(pool):
                            if not alive[idx]:
                                continue
                            shared = pre_count[pre] \
                                + suf_count[suf]
                            v = key_v - min(
                                BEAM_FINAL_MMR_CAP,
                                BEAM_FINAL_MMR_PENALTY
                                * max(0, shared - 1))
                            if best_v is None or v > best_v:
                                best_i, best_v = idx, v
                        alive[best_i] = False
                        remaining -= 1
                        _kv, pre, suf, chosen = \
                            pool[best_i]
                        kept.append(chosen)
                        seen.add((chosen[1], chosen[7]))
                        if pre:
                            pre_count[pre] += 1
                        if suf:
                            suf_count[suf] += 1
            return kept
        final_pruned_at = -1
        positions = (boundaries[:-1] if boundaries
                     else range(n))
        for pos in positions:
            # Corrected appends land in states[end]
            # before main edges prune that bucket; an
            # end with no main edge was never pruned,
            # so corrected states accumulated unbounded
            # and expanded as parents at full size.
            # Prune lazily once every feeder into pos
            # has run, when either lane exceeds its
            # keep+reserve bound.
            if pos > 0 and states.get(pos):
                clean_n = sum(1 for st in states[pos]
                              if not st[7])
                corr_n = len(states[pos]) - clean_n
                if clean_n > BEAM_MID_KEEP \
                        + BEAM_LAST_RESERVE_CLEAN_CAP \
                        or corr_n > CORR_KEEP_MID \
                        + BEAM_LAST_RESERVE_CORR_CAP:
                    states[pos] = prune_bucket(
                        states[pos], pos, False)
            current = states.get(pos)
            if not current:
                continue
            pos_idx = (boundaries.index(pos)
                       if boundaries else None)
            if corrected and any(not s[7] for s in current):
                # Corrected syllable edges: typed span
                # within one edit of a legal syllable,
                # touching the illegal region (segmentable
                # probe buffers have no region: any span).
                # Enumerate both corrected lanes first,
                # batch-prefetch their exact rows, then
                # consume: per-variant by_pinyin was
                # ~100 SQL executions per cold key
                # (half empty), the qp-beam spike.
                syl_jobs = []
                corr_ends = ([boundaries[pos_idx + 1]]
                             if boundaries else
                             range(pos + 1,
                                   min(n, pos + 7) + 1))
                for end in corr_ends:
                    if corr_region and not any(
                            i in corr_region
                            for i in range(pos, end)):
                        continue
                    span = buf[pos:end]
                    if span in SYLLABLES \
                            and boundaries is None:
                        continue
                    for syl in self.syllable_variants(span):
                        syl_jobs.append((end, syl))
                word_jobs = []
                # Corrected word edges: a multi-syllable
                # word whose pinyin is one edit from the
                # typed span (word-edge collocation must
                # not be lost to single-char corrected
                # edges). Spans start/end at syllable
                # boundaries or the illegal region;
                # segmentable variants only, full typed
                # evidence rows only.
                if CORR_WORD_EDGES and (
                        pref_reach[pos]
                        or pos in corr_region
                        or pos - 1 in corr_region):
                    word_ends = (
                        [e for e in boundaries[pos_idx + 2:
                                               pos_idx + 4]
                         if e - pos <= 14]
                        if boundaries else
                        range(pos + 4,
                              min(n, pos + 14) + 1))
                    for end in word_ends:
                        if not (suff_reach[end]
                                or end in corr_region
                                or end - 1 in corr_region):
                            continue
                        if corr_region and not any(
                                i in corr_region
                                for i in range(pos, end)):
                            continue
                        span = buf[pos:end]
                        if boundaries is None and \
                                self.is_segmentable(span):
                            continue
                        seen_var = set()
                        span_syl = (
                            boundaries.index(end) - pos_idx
                            if boundaries else None)
                        for variant in self.typo_variants(
                                span):
                            if variant in seen_var or (
                                    boundaries is None
                                    and not self
                                    .is_segmentable(
                                        variant)):
                                continue
                            variant_seg = None
                            if boundaries is not None:
                                # One wrong code key is a
                                # same-length substitution
                                # keeping every syllable
                                # boundary; delete/insert
                                # variants and alternate
                                # parses are letter-space
                                # guesses the decoder ruled
                                # out. Split at the known
                                # offsets instead of
                                # enumerating segmentations
                                # per variant (beam spike
                                # cohort on garbage buffers).
                                if len(variant) != len(span):
                                    continue
                                cuts = [b - pos for b in
                                        boundaries[
                                            pos_idx:
                                            pos_idx
                                            + span_syl + 1]]
                                variant_seg = [
                                    variant[a:b] for a, b
                                    in zip(cuts, cuts[1:])]
                                if not all(
                                        s in SYLLABLES
                                        for s in variant_seg):
                                    continue
                            seen_var.add(variant)
                            segs = ([] if self.fuzzy else
                                    ([variant_seg]
                                     if variant_seg else
                                     self.segmentations(
                                         variant,
                                         max_syllables=3,
                                         cap=8)))
                            word_jobs.append(
                                (end, variant,
                                 variant_seg, segs))
                # Corrected edges are dictionary-static
                # per variant: cache the built edges
                # (own bounded quota) instead of
                # re-prefetching and rebuilding them at
                # every position of every keystroke.
                def word_key(variant, variant_seg):
                    return (variant,
                            tuple(variant_seg)
                            if variant_seg else None,
                            tuple(sorted(self.fuzzy)))
                needs = [(syl, 60) for _e, syl in syl_jobs
                         if syl not in self.corr_syl_cache]
                for _e, variant, variant_seg, segs in word_jobs:
                    if word_key(variant, variant_seg) \
                            in self.corr_word_cache:
                        continue
                    needs += [(" ".join(seg), 12)
                              for seg in segs]
                exact = self.prefetch_by_pinyin(needs)
                corr_edges = []
                for end, syl in syl_jobs:
                    top = self.corr_syl_cache.get(syl)
                    if top is None:
                        rows = exact.get(syl, [])
                        chars = {}
                        for _p, word, score in rows:
                            if len(word) == 1:
                                freq = self.freq(score, word)
                                if freq > chars.get(word, -1):
                                    chars[word] = freq
                        top = []
                        for word, freq in sorted(
                                chars.items(),
                                key=lambda kv: -kv[1]
                        )[:CORR_CHAR_KEEP]:
                            eff = int(
                                4000 + (min(freq, 7500)
                                        - 4000) / 4)
                            eff += BEAM_SINGLE_PENALTY
                            eff -= CORR_EDGE_PENALTY
                            top.append((word, eff))
                        if len(self.corr_syl_cache) > 2048:
                            self.corr_syl_cache.clear()
                        self.corr_syl_cache[syl] = top
                    for word, eff in top:
                        corr_edges.append(
                            (end, word, eff, 1))
                for end, variant, variant_seg, segs in word_jobs:
                    cached_edges = self.corr_word_cache.get(
                        word_key(variant, variant_seg))
                    if cached_edges is not None:
                        for word, eff, wsyl in cached_edges:
                            corr_edges.append(
                                (end, word, eff, wsyl))
                        continue
                    built = []
                    # Exact lane only (allow_initials
                    # false), served from the batch
                    # prefetch; fuzzy variants keep the
                    # span_words path.
                    if self.fuzzy:
                        edges = self.span_words(
                            variant, for_beam=True,
                            allow_initials=False,
                            known_seg=variant_seg)
                    else:
                        best = {}
                        for seg in segs:
                            for _p, word, score in \
                                    exact.get(
                                        " ".join(seg),
                                        [])[:12]:
                                daily = self.freq(
                                    score, word)
                                if word not in best or \
                                        best[word][0] < daily:
                                    best[word] = (
                                        daily, len(seg),
                                        len(variant),
                                        self.freq_is_neutral(
                                            score, word))
                        edges = [(w, s, ns, cov, low)
                                 for w, (s, ns, cov, low)
                                 in best.items()]
                        edges.sort(key=lambda r: -r[1])
                        edges = edges[:24]
                    for word, score, wsyl, cov, \
                            _low in edges[:BEAM_EDGE_KEEP]:
                        if wsyl < 2 or cov < \
                                len(variant):
                            continue
                        capped = min(
                            score, BEAM_EDGE_CAP)
                        if BEAM_EDGE_SOFT and \
                                score > BEAM_EDGE_CAP:
                            capped += (
                                score
                                - BEAM_EDGE_CAP) \
                                // BEAM_EDGE_SOFT
                        eff = capped + 1800 * (
                            wsyl - 1) \
                            - CORR_EDGE_PENALTY
                        built.append((word, eff, wsyl))
                        corr_edges.append(
                            (end, word, eff, wsyl))
                    if len(self.corr_word_cache) > 2048:
                        self.corr_word_cache.clear()
                    self.corr_word_cache[
                        word_key(variant, variant_seg)] = built
                # One corrected-edge list per position,
                # expanded once (was two parallel
                # expansion loops). Capping edges per
                # end by eff was measured slower: kept
                # word edges survive pruning and expand
                # downstream, dropped char edges were
                # pruned cheaply. Not capped.
                if CORR_DEDUPE:
                    dedup = {}
                    for end, word, eff, wsyl in corr_edges:
                        k = (end, word, wsyl)
                        if k not in dedup or dedup[k] < eff:
                            dedup[k] = eff
                    corr_edges = [(e, w, f, s) for (e, w, s), f
                                  in dedup.items()]
                corr_parents = current
                if CORR_PARENT_DOM:
                    groups = {}
                    for st in current:
                        if st[7]:
                            continue
                        groups.setdefault(
                            (st[4], st[2], st[3]),
                            []).append(st)
                    corr_parents = []
                    for group in groups.values():
                        group.sort(key=lambda st: -st[0])
                        corr_parents += group[
                            :CORR_PARENT_DOM]
                for end, word, eff, wsyl in corr_edges:
                    bucket = states.setdefault(end, [])
                    for total, text, words, syln, last, \
                            taken, _lw, corr, evid in corr_parents:
                        if corr:
                            continue
                        key = (last, word, True)
                        if key not in self.pair_memo:
                            if len(self.pair_memo) > 8192:
                                self.pair_memo.clear()
                            self.pair_memo[key] = \
                                self.gram.pair_bonus(
                                    last, word, corr=True)
                        bonus = min(
                            self.pair_memo[key],
                            max(0, 2000 - taken))
                        bucket.append((
                            total + eff + bonus,
                            text + word, words + 1,
                            syln + wsyl, word,
                            taken + bonus, wsyl, 1,
                            evid + (end - pos)))
            main_ends = (
                [(e, known_seg[pos_idx:
                                pos_idx + k + 1])
                 for k, e in enumerate(
                     boundaries[pos_idx + 1:
                                pos_idx + 5])
                 if e - pos <= 14]
                if boundaries else
                [(e, None) for e in range(
                    pos + 1, min(n, pos + 14) + 1)])
            for end, seg in main_ends:
                span = buf[pos:end]
                # A span that is neither segmentable nor
                # plausible jianpin/mixed cannot be a word.
                edges = self.span_words(
                    span, for_beam=True,
                    allow_initials=allow_initials
                    or seg is not None,
                    known_seg=seg,
                    # Weak tier only on a cleanly
                    # segmentable buffer: on an illegal
                    # segment (typo-long) it boosted
                    # as-typed stitchings over the
                    # corrected intended reading
                    # (top1 fit 31->29, test 30->25).
                    comp2=not allow_initials)
                if not edges:
                    continue
                # Exact-char reserve beyond the score keep
                # (see BEAM_EDGE_CHAR_RESERVE).
                keep_edges = edges[:BEAM_EDGE_KEEP]
                if BEAM_EDGE_CHAR_RESERVE:
                    have = {e[0] for e in keep_edges}
                    exact_chars = [e for e in edges
                                   if e[2] == 1
                                   and len(e[0]) == 1
                                   and e[3] >= len(span)
                                   and e[0] not in have]
                    keep_edges = keep_edges + \
                        exact_chars[:BEAM_EDGE_CHAR_RESERVE]
                bucket = states.setdefault(end, [])
                for total, text, words, syl, last, taken, _lw, corr, evid in current:
                    for word, score, wsyl, _cov, _low in keep_edges:
                        if wsyl >= 2:
                            capped = min(score, BEAM_EDGE_CAP)
                            if BEAM_EDGE_SOFT and score > BEAM_EDGE_CAP:
                                capped += (score - BEAM_EDGE_CAP) // BEAM_EDGE_SOFT
                            eff = capped + 1800 * (wsyl - 1)
                        else:
                            # Compress, don't cap: common
                            # chars must still outrank rare
                            # ones or tie-variants flood beam.
                            eff = int(4000 + (min(score, 7500)
                                              - 4000) / 4)
                            eff += BEAM_SINGLE_PENALTY
                            if pos > 0 and span[0] in "aeo" \
                                    and span in SYLLABLES:
                                eff += BEAM_ZERO_INITIAL_PENALTY
                        key = (last, word, bool(corr))
                        if key not in self.pair_memo:
                            if len(self.pair_memo) > 8192:
                                self.pair_memo.clear()
                            self.pair_memo[key] = \
                                self.gram.pair_bonus(
                                    last, word,
                                    corr=bool(corr))
                        # Sentence-wide cap, as shuangpin:
                        # overlapping pairs must not
                        # double-count past 2000.
                        bonus = min(self.pair_memo[key],
                                    max(0, 2000 - taken))
                        bucket.append((
                            total + eff + bonus, text + word,
                            words + 1, syl + wsyl, word,
                            taken + bonus, wsyl, corr,
                            evid + _cov))
                if end == n:
                    # Defer: feeders append raw
                    # expansions; caps + MMR run once
                    # after the last feeder instead of
                    # re-sorting + re-running greedy
                    # MMR per feeder. Early prune only
                    # as a memory safety valve.
                    if len(bucket) \
                            > BEAM_FINAL_PRUNE_THRESHOLD:
                        states[end] = prune_bucket(
                            bucket, end, True)
                        final_pruned_at = \
                            len(states[end])
                else:
                    states[end] = prune_bucket(
                        bucket, end, False)

        # Final bucket: one prune after all feeders
        # (skipped only when the safety-valve prune
        # already ran on exactly this bucket --
        # re-pruning would let keep caps eat the MMR
        # extras it just reserved).
        if states.get(n) and \
                len(states[n]) != final_pruned_at:
            states[n] = prune_bucket(states[n], n, True)

        def normalised(state):
            total, _, words, syl = state[:4]
            # Syllable-count prior: for the same typed
            # string, jin-tian beats jin-ti-an; without it
            # high-frequency single chars win every split.
            taken = state[5]
            text = state[1]
            particle = BEAM_PARTICLE if (
                syl <= 5 and len(text) >= 3 and any(
                    ch in "得地" for ch in text[1:-1])
            ) else 0
            clean_comp = BEAM_CLEAN_COMP if (
                not state[7] and words == 2
                and 3 <= syl <= 5 and len(text) == syl
            ) else 0
            return int((total - BEAM_WORD_PENALTY * (words - 1))
                       / max(1, syl)) - BEAM_SYL_PENALTY * syl \
                + int(BEAM_GRAM_EXTRA * taken / 100) \
                + (BEAM_LAST_MULTI if state[6] >= 2 else 0) \
                + particle + clean_comp

        full = []
        corr_full = []
        coherent_norm = None
        for state in states.get(n, []):
            if state[2] >= 2:  # 1-word paths are the exact lane
                row = (state[1], normalised(state), n)
                if state[7]:
                    if state[8] >= n - CORR_EVID_MINUS:
                        corr_full.append(row)
                else:
                    full.append(row)
                    if state[2] == 2 and 3 <= state[3] <= 5 \
                            and len(state[1]) == state[3]:
                        coherent_norm = row[1] \
                            if coherent_norm is None \
                            else max(coherent_norm, row[1])
        prefix = []
        for pos in (boundaries[1:-1] if boundaries
                    else range(2, n)):
            for state in states.get(pos, [])[:3]:
                if state[1] and not state[7]:
                    prefix.append((state[1],
                                   normalised(state) + OFF_PREFIX,
                                   pos))
        # Partial final syllable: the composition being
        # typed ends mid-syllable, so no span edge can
        # finish it; head states plus a char whose
        # reading starts with the typed tail are the
        # honest full-coverage reading (prefix-curve
        # audit: syl-mid positions collapsed without
        # it). Longest valid tail only, top chars and
        # states bounded (13PM per-key budget).
        for tail_len in (4, 3, 2, 1):
            if tail_len >= n:
                continue
            pos = n - tail_len
            if boundaries and pos != boundaries[-2]:
                continue
            tail = buf[pos:]
            if tail not in SYLLABLE_PREFIXES \
                    or not self.is_segmentable(buf[:pos]) \
                    or (tail in SYLLABLES
                        and not self.is_segmentable(buf)):
                continue
            chars = {}
            for _p, word, score in \
                    self.by_pinyin_prefix(tail, 120, 1):
                if len(word) == 1 and _p != tail:
                    freq = self.freq(score, word)
                    if freq > chars.get(word, -1):
                        chars[word] = freq
            top_chars = sorted(
                chars.items(),
                key=lambda kv: -kv[1])[:4]
            complete_pen = PARTIAL_FINAL_COMPLETE_PEN
            if tail in SYLLABLES and tail_len <= 2 \
                    and tail not in ("a", "ba", "ma",
                                     "ne", "sha") \
                    and any(
                    self.by_pinyin(" ".join(seg), 1)
                    for seg in self.segmentations(
                        buf[:pos])
                    if len(seg) <= 2):
                complete_pen = \
                    PARTIAL_FINAL_HEADWORD_PEN
            for state in states.get(pos, [])[:8]:
                if state[7] or not state[1]:
                    continue
                for word, freq in top_chars:
                    eff = int(4000 + (min(freq, 7500)
                                      - 4000) / 4)
                    eff += BEAM_SINGLE_PENALTY \
                        - (complete_pen
                           if tail in SYLLABLES else 0)
                    key = (state[4], word, False)
                    if key not in self.pair_memo:
                        if len(self.pair_memo) > 8192:
                            self.pair_memo.clear()
                        self.pair_memo[key] = \
                            self.gram.pair_bonus(
                                state[4], word)
                    bonus = min(
                        self.pair_memo[key],
                        max(0, 2000 - state[5]))
                    new = (state[0] + eff + bonus,
                           state[1] + word,
                           state[2] + 1, state[3] + 1,
                           word, state[5] + bonus,
                           1, 0, state[8] + tail_len)
                    full.append((new[1],
                                 normalised(new), n))
            break
        return full, prefix, corr_full, coherent_norm

    # ---- tail completion (niha -> ni hao) ----

    def tail_words(self, buf):
        out = []
        fuzzy_queries = 0
        # Split: complete syllables + unfinished last syllable.
        for tail_len in range(1, min(5, len(buf)) + 1):
            head, tail = buf[:-tail_len], buf[-tail_len:]
            if tail not in SYLLABLE_PREFIXES and tail not in SYLLABLES:
                continue
            head_segs = self.segmentations(head) if head else [[]]
            for seg in head_segs[:8]:
                prefixes = [(" ".join(seg + [tail]), 0)]
                if self.fuzzy:
                    for variant, subs in self.fuzzy_segmentations(
                            seg, cap=4):
                        if subs:
                            prefixes.append(
                                (" ".join(variant + [tail]), subs))
                    for tail_var in self.fuzzy_tail_variants(tail):
                        prefixes.append(
                            (" ".join(seg + [tail_var]), 1))
                want = len(seg) + 1
                for prefix, subs in prefixes:
                    if subs:
                        fuzzy_queries += 1
                        if fuzzy_queries > 32:
                            break
                    for pinyin, word, score in \
                            self.by_pinyin_prefix(prefix, TAIL_LIMIT, want):
                        parts = pinyin.split()
                        if len(parts) == want:
                            guessed = (
                                tail in SYLLABLES
                                and parts[-1] != tail)
                            out.append((word,
                                        self.freq(score, word)
                                        + OFF_TAIL
                                        + OFF_FUZZY * subs
                                        - ((TAIL_COMPLETE_EXTRA
                                            if len(seg) >= 2
                                            else
                                            TAIL_COMPLETE_HEAD1)
                                           if guessed else 0),
                                        self.freq_is_neutral(
                                            score, word)))
        return out

    def typo_variants(self, buf):
        # One-edit variants: QWERTY-adjacent substitution,
        # transpose, delete -- plus the phonetic class:
        # vowel-for-vowel substitution and vowel
        # insertion. Vowel typos are not keyboard-adjacent
        # (quanping typed qunping: missing a; moshixia
        # typed moshaxia: a for i), so the adjacent-only
        # generator could never reach the intended
        # reading (vowel audit recovery 0/240).
        neighbours = {
            "q": "wa", "w": "qeas", "e": "wrds", "r": "etdf",
            "t": "ryfg", "y": "tugh", "u": "yijh",
            "i": "uokj", "o": "iplk", "p": "ol",
            "a": "qwsz", "s": "awedxz", "d": "serfcx",
            "f": "drtgcv", "g": "ftyhvb", "h": "gyujnb",
            "j": "huiknm", "k": "jiolm", "l": "kop",
            "z": "asx", "x": "zsdc", "c": "xdfv",
            "v": "cfgb", "b": "vghn", "n": "bhjm",
            "m": "njk",
        }
        n = len(buf)
        # Region restriction: positions an edit may
        # touch. Segmentable buffer (probe lane): all.
        # Non-segmentable: the uncovered span of an
        # optimal syllable tiling, expanded by one
        # letter each side (boundary shifts).
        allowed = None
        if TYPO_REGION:
            allowed = self.uncovered_positions(buf) or None
        variants = []
        for i in range(n):
            if allowed is not None and i not in allowed:
                continue
            for ch in neighbours.get(buf[i], ""):
                variants.append(buf[:i] + ch + buf[i + 1:])
            if buf[i] in "aeiou":
                for ch in "aeiou":
                    if ch != buf[i]:
                        variants.append(
                            buf[:i] + ch + buf[i + 1:])
        for i in range(n):
            if allowed is not None and i not in allowed \
                    and i + 1 not in allowed:
                continue
            if i + 1 < n:
                variants.append(buf[:i] + buf[i + 1]
                                + buf[i] + buf[i + 2:])
            if allowed is None or i in allowed:
                variants.append(buf[:i] + buf[i + 1:])
        for i in range(n + 1):
            if allowed is not None and i not in allowed \
                    and i - 1 not in allowed:
                continue
            alphabet = ("abcdefghijklmnopqrstuvwxyz"
                        if TYPO_INS_ALL else "aeiou")
            for ch in alphabet:
                variants.append(buf[:i] + ch + buf[i:])
        return list(dict.fromkeys(variants))

    # ---- top level ----

    def unit_parses(self, buf):
        """Jianpin initial-unit parses: zh/ch/sh are one
        initial unit (rsh = r|sh ren-shi, also r|s|h).
        Returns initials keys for parses containing at
        least one digraph unit, >=2 units."""
        out = []

        def walk(pos, units, digraph):
            if pos == len(buf):
                if digraph and len(units) >= 2:
                    out.append("".join(u[0] for u in units))
                return
            if buf[pos:pos + 2] in ("zh", "ch", "sh"):
                walk(pos + 2, units + [buf[pos:pos + 2]], True)
            if buf[pos] in INITIAL_LETTERS or buf[pos] in "aeo":
                walk(pos + 1, units + [buf[pos]], digraph)

        walk(0, [], False)
        return out

    def misinput_penalty(self, buf, coverage, jianpin):
        n = len(buf)
        if not MISINPUT_PEN or n < 6 or jianpin \
                or self.is_segmentable(buf) \
                or coverage * 4 > n * 3:
            return 0
        if self._pair_codes is None:
            self._pair_codes = {r[0] for r in self.db.execute(
                "SELECT DISTINCT code FROM entries "
                "WHERE length(code) = 2")}
        pairs = [buf[i:i + 2]
                 for i in range(0, n - 1, 2)]
        ratio = sum(p in self._pair_codes
                    for p in pairs) / len(pairs)
        if ratio < 0.75:
            return 0
        return int(MISINPUT_PEN * ratio)

    def candidates(self, buf, full_set=False, previous="",
                   boundaries=None, with_source=False):
        buf = buf.lower().replace("'", "")
        if not buf:
            return []
        n = len(buf)
        # Known syllable boundaries (decoded shuangpin):
        # segmentation/coverage/jianpin verdicts are
        # known, lanes that guess them are skipped.
        known_seg = None
        if boundaries is not None:
            known_seg = [buf[a:b] for a, b in
                         zip(boundaries, boundaries[1:])]
            if "".join(known_seg) != buf:
                boundaries = known_seg = None
        best = {}
        corr_rows = []
        beam_top_norm = None
        mis_pen = 0

        def offer(text, score, consumed, source="exact",
                  low_evidence=False):
            key = (text, consumed)
            if key not in best or best[key][0] < score:
                best[key] = (score, source, low_evidence)

        exact_exists = False
        if n == 1:
            # Single letter must produce common characters:
            # exact syllable (a/e/o) plus top chars by initial.
            if buf in SYLLABLES:
                for _, word, score in self.by_pinyin(
                        buf, 400 if full_set else 60):
                    offer(word, score, 1)
            rows = self.by_initials(
                buf, 2000 if full_set else 300, word_len=1)
            for _, word, score in rows:
                if len(word) == 1:
                    offer(word, score, 1)
        else:
            full_exact_cov = False
            best_exact_evidence = None
            for rank, (word, score, _s, _c, _low) in enumerate(
                    self.span_words(buf,
                                    known_seg=known_seg)):
                if _c >= n:
                    full_exact_cov = True
                if _c >= n or (_c == 0 and _s == n):
                    if best_exact_evidence is None \
                            or score > best_exact_evidence:
                        best_exact_evidence = score
                # Pair bonus only for the head: span_words
                # returns up to 120 sorted words and every
                # one probed the gram mmap (qp-span spike
                # cohort); below rank 32 the bonus cannot
                # reach the visible head.
                bonus = (self.gram.pair_bonus(previous, word)
                         if rank < 32 else 0)
                offer(word, score + bonus, n,
                      low_evidence=_low)
            # Buffer-type feature: a buffer that does not
            # segment into syllables but matches initials
            # exactly is jianpin, not an unfinished syllable
            # -- tail completions (sh -> shi 是) must not
            # bury exact initials words (sh -> 生活).
            if known_seg is not None:
                segs = ([known_seg] if all(
                    s in SYLLABLES for s in known_seg)
                    else [])
                coverage = sum(
                    len(s) for s in known_seg
                    if s in SYLLABLES)
                jianpin = False
            else:
                segs = self.segmentations(buf)
                coverage = self.syllable_coverage(buf)
                jianpin = not segs and bool(
                    self.by_initials(buf, 20, syllables=n))
            # Tail completions guess a longer final
            # syllable than typed (pin -> ping). When an
            # exact word already covers the buffer as
            # typed, that guess is weaker evidence and
            # pays extra (jianpin: 建平 tail over exact
            # 简拼; niha has no exact word, 你好 tail
            # completion unaffected).
            exact_exists = any(
                self.by_pinyin(" ".join(seg), 1)
                for seg in segs)
            if jianpin or (not segs and coverage * 2 <= n):
                for key in self.unit_parses(buf):
                    for word, score, syl, _c, _low in \
                            self.span_words(key)[:20]:
                        if syl == len(key):
                            offer(word, score + UNIT_PARSE_OFF, n,
                              low_evidence=_low)
            tail_rows = (self.tail_words(buf)
                         if known_seg is None
                         or known_seg[-1] not in SYLLABLES
                         else [])
            tail_max = max((sc for _w, sc, _l in tail_rows),
                           default=None)
            for word, score, _low in tail_rows:
                offer(word, score
                      + (OFF_TAIL_JIANPIN if jianpin else 0)
                      - (TAIL_EXACT_EXTRA if exact_exists
                         else 0), n, "fuzzy",
                      low_evidence=_low)
            if (boundaries is not None
                    and 2 <= len(known_seg) <= 20) \
                    or 4 <= n <= 36 or (jianpin
                                and BEAM_MIN_JIANPIN <= n <= 36) \
                    or (BEAM_MIN_LOWCOV <= n <= 36
                        and not segs and coverage * 2 <= n):
                # Corrected edges ride the same DP when
                # correction intent is established before
                # the beam: illegal segment near-covered
                # with no exact-full reading (typing guard
                # applies), or segmentable probe buffer.
                corr_intent = bool(CORR_BEAM) and n >= 5 and (
                    (not segs and coverage * 2 >= n
                     and not full_exact_cov
                     and not (TYPO_TYPING_GUARD and self
                              .typing_in_progress(
                                  buf, full_exact_cov)))
                    or (segs and not full_exact_cov
                        and (len(known_seg) <= 6
                             if known_seg is not None
                             else n <= TYPO_SEG_MAXN)))
                full, prefix, corr_rows, coherent_norm = self.beam(
                    buf, previous, corrected=corr_intent,
                    boundaries=boundaries)
                # Swift segmentable clean-first: a
                # strong coherent clean reading never
                # offers corrected rows (mirror ran
                # them at base intercept -- drift).
                if corr_intent and segs and full \
                        and coherent_norm is not None:
                    _top = max(sc for _t, sc, _c in full)
                    if coherent_norm >= _top - 150 \
                            and _top > 400:
                        corr_rows = []
                if full:
                    beam_top_norm = max(
                        sc for _t, sc, _c in full)
                # Unified length-scaled intercept for
                # jianpin / low-coverage initials intent
                # at any length (fitted on eval_audit
                # short-jianpin + long-jianpin fit
                # halves). Segmentable full-pinyin and
                # near-segmentable typo buffers get none.
                if jianpin or (not segs
                               and coverage * 2 <= n):
                    intercept = int(INT_A) + int(INT_B) * n
                    if INT_COV_SCALE and not jianpin:
                        intercept = intercept * (n - coverage) // n
                    if jianpin and n == 3:
                        intercept = intercept * INT_SHORT3 // 100
                    if jianpin and n == 4:
                        intercept = intercept * INT_SHORT4 // 100
                elif segs:
                    intercept = SEG_BEAM_INT
                    if SEG_HEADWORD_TAPER and any(
                            self.by_pinyin(
                                " ".join(seg), 1)
                            for cut in (n - 1, n - 2)
                            if cut >= 2
                            and buf[cut:] not in (
                                "a", "ba", "ma", "ne",
                                "sha")
                            for seg in self.segmentations(
                                buf[:cut])
                            if len(seg) <= 2):
                        intercept -= SEG_HEADWORD_TAPER
                else:
                    intercept = 0
                # Unified evidence scale (mirror Swift
                # evidenceIntercept): s=clamp((E-3100)/2400);
                # segmentable suppresses toward 600 as exact
                # evidence grows, jianpin keeps fitted direction.
                if intercept and best_exact_evidence is not None:
                    suppress = bool(segs) and not (
                        jianpin or (not segs and coverage * 2 <= n))
                    if suppress:
                        span=_param('QP_INT_EVID_SPAN',800); sv = min(span, max(0, best_exact_evidence - _param('QP_INT_EVID_FLOOR',3100)))
                        imin=_param('QP_INT_MIN',0); intercept = imin + (intercept - imin) * (span - sv) // span
                    else:
                        pct = max(25, min(100, (best_exact_evidence - 2800) * 100 // 1200))
                        intercept = intercept * pct // 100
                uncov_pen = (BEAM_UNCOV_W * (n - coverage)
                             if not segs and not jianpin
                             else 0)
                mis_pen = (self.misinput_penalty(
                    buf, coverage, jianpin)
                    if boundaries is None else 0)
                for text, score, consumed in full:
                    offer(text, score + intercept
                          - uncov_pen - mis_pen,
                          consumed, "beam")
                for text, score, consumed in prefix:
                    offer(text, score, consumed, "beam")
            # Longest-prefix word lane: segment commit must
            # always be reachable (nihaoma -> ni hao first,
            # nssmn -> ni shuo shen me).
            hits = 0
            prefix_lengths = (
                [(b, known_seg[:i + 1]) for i, b in
                 enumerate(boundaries[1:-1])][::-1][:3]
                if boundaries else
                [(length, None) for length in
                 range(n - 1, max(1, n - 7), -1)])
            for length, seg in prefix_lengths:
                words = self.span_words(
                    buf[:length], known_seg=seg)
                if not words:
                    continue
                hits += 1
                for word, score, _s, _c, _low in words[:6]:
                    offer(word,
                          score + OFF_PREFIX - (n - length) * 60
                          + (PREFIX_JIANPIN if jianpin else 0),
                          length)
                if hits >= 2:
                    break

        # Typo correction lane: a long buffer with no
        # full-coverage candidate (hiuxuanci for
        # houxuanci, i/o are QWERTY neighbours) used to
        # fall through to a single fallback char --
        # candidate-empty class. One-edit variants
        # (adjacent-key substitution / delete / transpose)
        # that segment cleanly contribute exact words at
        # a correction penalty, or beam compositions when
        # no exact word exists; lane-isolated in rerank
        # as .fuzzy on device. Bounded: dead-end path
        # only, ~5 variants per letter, indexed lookups,
        # beam calls capped.
        _full_now = [v[0] for (_, c), v in best.items()
                     if c == n]
        # Credibility floor only for buffers that do not
        # segment into syllables: a segmentable long
        # sentence legitimately scores low normalised,
        # a non-segmentable buffer whose best full
        # coverage is beam garbage is a dead end.
        _dead_end = not self.is_segmentable(buf) and (
            not _full_now or max(_full_now) < FULL_CREDIBLE_FLOOR)
        _near_segmentable = \
            self.syllable_coverage(buf) * 2 >= n
        # Illegal-segment rule: a near-segmentable buffer
        # that does not segment contains an illegal
        # syllable segment (fian in fianxin); correction
        # intent is established and the lane must run
        # unless an exact-lane word already covers the
        # buffer as typed (mixed xgei, jianpin is
        # low-coverage and excluded above). Beam garbage
        # above the credibility floor used to block it.
        # Exact-full means a word matched as full
        # syllables over the whole buffer, not any
        # exact-source row: mixed guesses (haowjd ->
        # hao+w+j+d) counted as exact and blocked
        # correction of the buffer that produced them.
        _exact_full = full_exact_cov if n > 1 else True
        _typo_run = (not _full_now or _dead_end or (
            TYPO_GATE_NEW and not self.is_segmentable(buf)
            and not _exact_full))
        if TYPO_TYPING_GUARD and _typo_run and n >= 5 \
                and self.typing_in_progress(buf, _exact_full):
            _typo_run = False
        if n >= 5 and _near_segmentable \
                and _typo_run:
            # Exact-word correction via the probe
            # mechanism (segmentable region variants,
            # indexed byPinyin, scored sort) plus the
            # corrected compositions from the main beam
            # pass. Replaces variant span/tail probes and
            # up to 8 variant beams.
            scored = []
            variants = list(dict.fromkeys(
                self.typo_variants(buf)))
            for variant in variants:
                if not self.is_segmentable(variant):
                    continue
                rows = []
                for seg in self.segmentations(variant):
                    for _p, word, score in self.by_pinyin(
                            " ".join(seg), TYPO_SEG_ROW_LIMIT):
                        rows.append(
                            (word, self.freq(score, word)
                             + (EXACT_MULTI_BONUS
                                if len(seg) >= 2 else 0),
                             self.freq_is_neutral(
                                 score, word)))
                if rows:
                    scored.append((max(r[1] for r in rows),
                                   variant, rows))
            scored.sort(key=lambda r: -r[0])
            for _best_sc, variant, rows in scored[:6]:
                for word, score, low in sorted(
                        rows, key=lambda r: -r[1])[:3]:
                    offer(word, score - TYPO_EXACT_PENALTY, n, "fuzzy",
                          low_evidence=low)
            # Tail completion of corrected variants: the
            # typed buffer may also end mid-syllable, so
            # the intended word is one tail guess past a
            # variant that itself does not segment (the
            # trailing partial syllable). The old variant
            # lane's tail probe carried this class;
            # dropping it lost it whole. Variants ranked
            # by syllable coverage, top 6 probed.
            tail_variants = sorted(
                variants,
                key=lambda v: -self.syllable_coverage(v))[:6]
            for variant in tail_variants:
                # Mixed span words of the variant: a word
                # whose full syllables plus initials match
                # the corrected variant (typed evidence
                # at least half the letters). The old
                # variant lane carried this class too.
                for word, score, _syl, cov, low in \
                        self.span_words(
                            variant, allow_initials=True)[:12]:
                    if cov * 2 >= len(variant):
                        offer(word, score - TYPO_EXACT_PENALTY, n,
                              "fuzzy", low_evidence=low)
                
                for word, score, low in \
                        self.tail_words(variant)[:3]:
                    offer(word, score - TYPO_EXACT_PENALTY, n, "fuzzy",
                          low_evidence=low)
            uncov_pen = CORR_UNCOV_W * max(
                0, n - self.syllable_coverage(buf) - 2)
            for text, score, _c in corr_rows[:CORR_OFFER_CAP]:
                offer(text, score + TYPO_BEAM_INT
                      - uncov_pen - mis_pen,
                      n, "corrected")
        if (TYPO_SEG_PROBE
                and (2 <= len(known_seg) <= 6
                     if known_seg is not None
                     else 5 <= n <= TYPO_SEG_MAXN)
                and self.is_segmentable(buf)
                and not full_exact_cov):
            # Segmentable buffer, no exact word: a vowel
            # typo that stays segmentable (qunping for
            # quanping) reads as beam garbage and the
            # illegal-segment gate never fires. Cheap
            # probe: one-edit variants that segment
            # cleanly, exact words only, plus beam top
            # for the best variants (quanping -> quan
            # ping composition). Penalty swept against
            # sentence guards (haowande must stay).
            # Known boundaries: corrected beam edges
            # already carry whole-word correction at
            # syllable spans; the letter-variant probe
            # would re-probe ~5 variants per letter for
            # the same rows. Keep only the cheap
            # final-equivalence probe below.
            variants = ([] if boundaries is not None
                        else self.typo_variants(buf))
            scored = []
            for variant in dict.fromkeys(variants):
                if boundaries is not None and (
                        len(variant) != n or any(
                            variant[a:b] not in SYLLABLES
                            for a, b in zip(
                                boundaries,
                                boundaries[1:]))):
                    continue
                if not self.is_segmentable(variant):
                    continue
                rows = []
                variant_segs = (
                    [[variant[a:b] for a, b in zip(
                        boundaries, boundaries[1:])]]
                    if boundaries else
                    self.segmentations(variant))
                for seg in variant_segs:
                    for _p, word, score in self.by_pinyin(
                            " ".join(seg), TYPO_SEG_ROW_LIMIT):
                        rows.append((word, self.freq(score, word)
                                     + (EXACT_MULTI_BONUS
                                        if len(seg) >= 2 else 0)))
                if rows:
                    scored.append((max(sc for _w, sc in rows),
                                   variant, rows,
                                   TYPO_SEG_PENALTY))
            if TYPO_FINAL_PENALTY:
                # Final-equivalence variants of the
                # as-typed segmentation, one swapped
                # syllable each (same swap-table shape
                # as fuzzyVariants, correction intent
                # instead of a user fuzzy option).
                finals = [("uan", "un"), ("un", "uan"),
                          ("iang", "ian"), ("ian", "iang"),
                          ("uang", "uan"), ("uan", "uang"),
                          ("iong", "ong"), ("ong", "iong"),
                          ("ang", "an"), ("an", "ang"),
                          ("eng", "en"), ("en", "eng"),
                          ("ing", "in"), ("in", "ing")]
                seen_var = {v for _b, v, _r, _p in scored}
                for seg in ([known_seg]
                            if known_seg is not None
                            else self.segmentations(buf)):
                    for idx, syl in enumerate(seg):
                        for src, dst in finals:
                            if not syl.endswith(src) \
                                    or len(syl) <= len(src):
                                continue
                            swapped = syl[:-len(src)] + dst
                            if swapped not in SYLLABLES:
                                continue
                            var_seg = list(seg)
                            var_seg[idx] = swapped
                            variant = "".join(var_seg)
                            if variant in seen_var:
                                continue
                            seen_var.add(variant)
                            rows = []
                            for _p, word, score in \
                                    self.by_pinyin(
                                        " ".join(var_seg),
                                        TYPO_SEG_ROW_LIMIT):
                                rows.append(
                                    (word,
                                     self.freq(score, word)
                                     + (EXACT_MULTI_BONUS
                                        if len(seg) >= 2
                                        else 0)))
                            if rows:
                                scored.append((
                                    max(sc for _w, sc
                                        in rows),
                                    variant, rows,
                                    TYPO_FINAL_PENALTY))
            scored.sort(key=lambda r: -(r[0] - r[3]))
            if TYPO_SEG_MARGIN > -99999 and scored:
                best_full = max(_full_now) if _full_now else 0
                if scored[0][0] - scored[0][3] \
                        < best_full - TYPO_SEG_MARGIN:
                    scored = []
            for _best_sc, variant, rows, penalty in scored[:6]:
                for word, score in sorted(
                        rows, key=lambda r: -r[1])[:3]:
                    offer(word, score - penalty,
                          n, "fuzzy")
            # Corrected compositions are admitted
            # whether or not an exact whole-word
            # variant exists (composition typo has
            # none); coherence margin decides the
            # intercept (see CORR_SEG_MARGIN).
            corr_int = TYPO_SEG_BEAM_INT
            corr_boosted = False
            if corr_rows and beam_top_norm is not None:
                corr_top = max(
                    sc for _t, sc, _c in corr_rows)
                margin = corr_top - beam_top_norm
                ramp = lambda x: min(1.0, max(0.0, x / 100))
                strength = ramp(margin - 100) \
                    * ramp(CORR_SEG_MARGIN_MAX - margin) \
                    * min(1.0, max(0.0,
                        (700 - beam_top_norm) / 400))
                coherent = 0.0
                if coherent_norm is not None:
                    coherent = min(1.0, max(0.0,
                        (coherent_norm - beam_top_norm
                         + CORR_SEG_COH_WINDOW)
                        / CORR_SEG_COH_WINDOW))
                boost = CORR_SEG_BOOST_INT - coherent * (
                    CORR_SEG_BOOST_INT
                    - CORR_SEG_BOOST_COH_INT)
                corr_int = int(TYPO_SEG_BEAM_INT
                    + strength * (boost
                        - TYPO_SEG_BEAM_INT))
                corr_boosted = strength > 0.5
            offer_cap = CORR_OFFER_CAP if corr_boosted \
                else CORR_OFFER_CAP_SEG_BASE
            for text, score, _c in corr_rows[:offer_cap]:
                offer(text, score + corr_int
                      - mis_pen,
                      n, "corrected")
        if not best:
            # Candidate list is never empty: fall back to the
            # commonest character for the first letter,
            # consuming one letter, so typing can proceed.
            # First letter may not be an initial at
            # all (other-mode code buffers): scan to
            # the first position that can produce a
            # character instead of raw letters.
            for pos, ch in enumerate(buf):
                rows = self.by_initials(
                    ch, 300, word_len=1)
                hit = next((r for r in rows
                            if len(r[1]) == 1), None)
                if hit:
                    offer(hit[1], hit[2] + OFF_PREFIX,
                          pos + 1)
                    break
        if not best:
            offer(buf, 0, n)  # dictionary missing entirely

        # Learned phrases for the exact typed code merge
        # in even when the dictionary has no such word.
        syllable_count = (len(known_seg) if known_seg
                          else len((self.segmentations(buf)
                                    or [[]])[0]) or 1)
        for word, count in self.learning.get(buf, {}).items():
            # Coverage discipline (Swift mirror): a
            # learned text shorter than the syllable
            # count is partial coverage, never offered
            # as a full-consumed phrase.
            if len(word) >= syllable_count \
                    and (word, n) not in best:
                offer(word, 3000 + learn_boost(count), n)

        def boost(text, consumed):
            count = self.learning.get(
                buf[:consumed], {}).get(text, 0)
            return learn_boost(count)

        # Learning boost enters BEFORE the prefix cap:
        # boost is keyed by the consumed prefix code, so
        # a habitually picked single char （是 under shi,
        # 吗 under ma) otherwise breaks the cap invariant
        # and outranks the whole word covering the buffer
        # (shiwo -> 是 over 是我， mao -> 吗 over 毛；
        # device 吗 e=6079 = capped 5329 + 750). With
        # boost inside, the cap bounds prefix candidates
        # below the best boosted full-coverage score.
        if BOOST_BEFORE_CAP:
            for (text, consumed), (score, source, low) in \
                    list(best.items()):
                b = boost(text, consumed)
                if b:
                    best[(text, consumed)] = (score + b, source, low)
        # Two-tier cap anchor: single-char prefix
        # candidates (segment commit / learned char)
        # cap under the best full-coverage score as
        # before. Multi-char prefix words cap only
        # under a credible evidence anchor: a neutral-
        # floor addon exact score (no frequency
        # evidence) or beam garbage must not bury a
        # high-frequency word guess (addon-vs-common
        # audit class).
        # Correction guesses do not anchor the prefix
        # cap (same rule as the admission floor): a
        # corrected composition at intercept scale
        # buried segment-commit prefix rows that the
        # as-typed reading could not cover credibly.
        all_full = [v[0] for (_, c), v in best.items()
                    if c == n]
        ev_full = [v[0] for (_, c), v in best.items()
                   if c == n
                   and not (CAP_ANCHOR_EVIDENCE and v[2])]
        segmentable = self.is_segmentable(buf)
        neutral_full = [v[0] for (_, c), v in best.items()
                        if c == n and v[2]]
        # Neutral-anchor prefix words sit a fitted
        # lead over the neutral exact reading: user
        # decision 2026-12-16, addon names need not
        # rank that high, common words first; the
        # neutral floor is uncertainty, not frequency
        # evidence. Spread preserved compressed from
        # the top prefix-word score.
        # Other-mode code evidence: beam/corrected
        # invention is not a credible cap anchor, but
        # an exact/fuzzy full reading is (a typo buffer
        # hitting the same evidence keeps its corrected
        # exact word above prefix commit).
        mis_anchor = max(
            (v[0] for (_, c), v in best.items()
             if c == n and v[1] not in
             ("beam", "corrected")), default=None) \
            if mis_pen and not segmentable else None
        neutral_anchor = bool(neutral_full) and \
            (not ev_full
             or max(neutral_full) > max(ev_full))
        if CAP_ANCHOR_EVIDENCE and neutral_anchor and \
                (not ev_full
                 or max(ev_full) < CAP_ANCHOR_FLOOR):
            anchor = max(neutral_full)
            words = [(t, c, v) for (t, c), v in best.items()
                     if c < n and len(t) >= 2]
            if words:
                top = max(v[0] for _t, _c, v in words)
                for text, consumed, (score, source, low) \
                        in words:
                    capped = anchor + CAP_NEUTRAL_LEAD \
                        - (top - score) // 4 \
                        - (n - consumed) * 10
                    if score > capped:
                        best[(text, consumed)] = \
                            (capped, source, low)
        for (text, consumed), (score, source, low) in \
                list(best.items()):
            if consumed >= n:
                continue
            if len(text) >= 2 and CAP_ANCHOR_EVIDENCE \
                    and neutral_anchor:
                anchor = max(ev_full) if ev_full else None
                if anchor is None or \
                        anchor < CAP_ANCHOR_FLOOR:
                    continue
            else:
                anchor = max(all_full) if all_full else None
                if anchor is None:
                    continue
            if not segmentable and \
                    anchor < FULL_CREDIBLE_FLOOR:
                continue
            if mis_pen and not segmentable:
                if mis_anchor is None:
                    continue
                anchor = mis_anchor
            cap = anchor - 150
            if score > cap:
                if PREFIX_SOFT_CAP_DIV:
                    capped = cap - (n - consumed) * 10 \
                        - 200 + min(190, (score - cap)
                                    // PREFIX_SOFT_CAP_DIV)
                else:
                    capped = cap - (n - consumed) * 10
                best[(text, consumed)] = (capped, source, low)
        if not BOOST_BEFORE_CAP:
            for (text, consumed), (score, source, low) in \
                    list(best.items()):
                b = boost(text, consumed)
                if b:
                    best[(text, consumed)] = (score + b, source, low)
        # One row per text: the same word arriving via
        # exact (full consumed) and prefix lanes is one
        # candidate, keep its best score (device expand
        # panel showed 部著x2/不适x3 duplicates).
        by_text = {}
        for (text, consumed), (score, source, low) in best.items():
            cur = by_text.get(text)
            if cur is None or (score, consumed) > (cur[1], cur[2]):
                by_text[text] = (text, score, consumed, source)
        ranked = sorted(
            by_text.values(),
            key=lambda r: (-r[1], -r[2], r[0]),
        )
        # Beam admission window: compositions far below
        # the best candidate are garbage tail, not
        # choices; admitting them filled the expand
        # grid (and its button pool) with hundreds of
        # negative-score rows. Exact/fuzzy lanes exempt
        # (yi full set of single chars must stay whole).
        if ranked and ADMISSION_WINDOW > 0:
            # Correction (fuzzy) rows do not raise the
            # admission floor: a typo exact word at 4221
            # (wuanan -> wan an) evicted the legitimate
            # beam composition from the full set.
            ref = max((r[1] for r in ranked
                       if r[3] not in ("fuzzy", "corrected")
                       and r[2] == n),
                      default=ranked[0][1])
            floor = ref - ADMISSION_WINDOW
            kept = [r for i, r in enumerate(ranked)
                    if r[3] != "beam" or r[1] >= floor
                    or i < ADMISSION_KEEP]
            ranked = kept
        # Diversity rerank (MMR): greedy re-ordering with
        # a penalty for sharing the first/last two
        # characters with an already-placed candidate.
        # Scores themselves are untouched; this only
        # stops variant strings （开数据/可数据/快数据，
        # 常见品/拼/贫， X还有） from occupying the whole
        # head while real alternatives sit below.
        if DIVERSITY_PENALTY > 0 and len(ranked) > 2:
            # Head only: greedy MMR is quadratic in the
            # head size; the tail keeps score order.
            head, tail = ranked[:DIVERSITY_HEAD], \
                ranked[DIVERSITY_HEAD:]
            placed, rest = [], list(head)
            pre_count, suf_count = {}, {}
            while rest:
                best_i, best_key = 0, None
                for i, r in enumerate(rest):
                    shared = 0
                    if len(r[0]) >= 2:
                        shared = pre_count.get(r[0][:2], 0) \
                            + suf_count.get(r[0][-2:], 0)
                    penalty = min(
                        DIVERSITY_CAP,
                        max(0, shared - DIVERSITY_FREE)
                        * DIVERSITY_PENALTY)
                    key = (r[1] - penalty, r[2])
                    if best_key is None or key > best_key:
                        best_i, best_key = i, key
                chosen = rest.pop(best_i)
                placed.append(chosen)
                if len(chosen[0]) >= 2:
                    pre_count[chosen[0][:2]] = \
                        pre_count.get(chosen[0][:2], 0) + 1
                    suf_count[chosen[0][-2:]] = \
                        suf_count.get(chosen[0][-2:], 0) + 1
            ranked = placed + tail
        if ENGLISH:
            # Raw English second for a common word (or
            # appended when nothing Chinese matched),
            # then mixed Chinese+English second, pushing
            # raw to third -- Engine's exact order.
            texts = {r[0] for r in ranked}
            english = whole_buffer_english(buf)
            if (english is not None or not ranked) \
                    and (english or buf) not in texts:
                index = min(1, len(ranked)) \
                    if english is not None else len(ranked)
                ranked.insert(
                    index, (english or buf, 0, n, "exact"))
                texts.add(english or buf)
            mixed = [m for m in self.mixed_candidates(
                buf, english is not None)
                     if m[0] not in texts]
            if mixed:
                at = min(1, len(ranked))
                ranked[at:at] = mixed
        ranked = coverage_discipline(ranked, n)
        ranked = ranked[:400 if full_set else 80]
        if with_source:
            return ranked
        return [(t, s, c) for t, s, c, _ in ranked]

    def mixed_candidates(self, buf, whole_english=False):
        """Chinese exact-word prefix (1-3 syllables of
        full pinyin) + exact English word-list tail
        (>= 3 letters, no completion). At most 2, best
        prefix score first; the word list is checked
        before any dictionary query, as in Engine."""
        if len(buf) < 5 or whole_english:
            return []
        # Whole-buffer evidence beats a split guess:
        # an exact Chinese word reading the whole
        # buffer is the intent, not prefix+English.
        for seg in self.segmentations(buf):
            if self.by_pinyin(" ".join(seg), 1):
                return []
        found = []
        for split in range(2, len(buf) - 2):
            english = en_lookup(buf[split:])
            if english is None:
                continue
            best = None
            for seg in self.segmentations(buf[:split]):
                if len(seg) > 3:
                    continue
                for _p, word, score in self.by_pinyin(
                        " ".join(seg), 8):
                    freq = self.freq(score, word)
                    if best is None or freq > best[1]:
                        best = (word, freq)
            if best is not None:
                found.append((best[0] + english, best[1],
                              len(buf), "exact"))
        found.sort(key=lambda r: -r[1])
        return found[:2]


# (buffer, description, check) -- check receives the ranked
# [(text, score, consumed)] list and returns True/False.
def _rank(cands, text, consumed=None):
    for i, (t, _, c) in enumerate(cands):
        if t == text and (consumed is None or c == consumed):
            return i
    return 999


CASES = [
    ("nihao", "整词 你好 第一", lambda c: _rank(c, "你好", 5) == 0),
    ("nh", "简拼 你好 进前十", lambda c: _rank(c, "你好", 2) < 10),
    ("zssm", "简拼 这是什么 第一", lambda c: _rank(c, "这是什么", 4) == 0),
    ("zgrm", "简拼 中国人民 进前五", lambda c: _rank(c, "中国人民", 4) < 5),
    ("nihaom", "混输 你好吗 进前五", lambda c: _rank(c, "你好吗", 6) < 5),
    ("nhma", "混输 你好吗 进前五", lambda c: _rank(c, "你好吗", 4) < 5),
    ("bucyong", "混输 有整段候选", lambda c: any(x[2] == 7 for x in c[:5])),
    ("nizs", "混输 有整段候选（你再说靠学习上位）",
     lambda c: any(x[2] == 4 for x in c[:5])),
    ("xian", "歧义 先第一、西安前十",
     lambda c: _rank(c, "先", 4) == 0 and _rank(c, "西安", 4) < 10),
    ("wuanan", "歧义 午安安 可选（展开全集内）",
     lambda c: _rank(c, "午安安", 6) < 400),
    ("nabian", "那边 第一", lambda c: _rank(c, "那边", 6) == 0),
    ("nssmn", "无词条退分段：前五有 consumed>=4",
     lambda c: bool(c) and any(x[2] >= 4 for x in c[:5])),
    ("n", "单字母出常用字且不少于10个单字",
     lambda c: len(c) >= 10 and len(c[0][0]) == 1),
    ("niha", "未打完尾巴 你好 进前五", lambda c: _rank(c, "你好", 4) < 5),
    ("nihaoma", "你好吗 前三且 你好(consumed=5) 前十",
     lambda c: _rank(c, "你好吗", 7) < 3
     and _rank(c, "你好", 5) < 10),
    ("woshizhongguoren", "长句 我是中国人 进前三",
     lambda c: _rank(c, "我是中国人", 16) < 3),
    ("wojintianquxuexiao", "长句 我今天去学校 进前五",
     lambda c: _rank(c, "我今天去学校", 18) < 5),
    ("ma", "单音节 妈/马/吗 居首",
     lambda c: c and c[0][0] in ("妈", "马", "吗") and c[0][2] == 2),
    ("yi", "单音节首选常用字", lambda c: c and len(c[0][0]) == 1),
]


# Sentence-composition set: whole-sentence pinyin, the
# intended sentence should rank first (top1) and at worst
# in the top 3. Buffers stay within the 36-letter beam cap.
SENTENCES = [
    ("wojintianquxuexiaoshangke", "我今天去学校上课"),
    ("mingtianwomenyiqiquchifan", "明天我们一起去吃饭"),
    ("woxiangheyibeireshui", "我想喝一杯热水"),
    ("zhejianyifuduoshaoqian", "这件衣服多少钱"),
    ("tazuotianwanshangmeishuijiao", "他昨天晚上没睡觉"),
    ("wojuedezhegefangfahenhao", "我觉得这个方法很好"),
    ("qingbamenguanshang", "请把门关上"),
    ("waimianxiayulejidedaisan", "外面下雨了记得带伞"),
    ("womamazuodefanhenhaochi", "我妈妈做的饭很好吃"),
    ("tameitianzaoshangpaobuduanlianshenti", "他每天早上跑步锻炼身体"),
    ("womengongsimingtiankaihui", "我们公司明天开会"),
    ("zhegeshoujidedianchibunaiyong", "这个手机的电池不耐用"),
    ("tachanggechangdehenhaoting", "她唱歌唱得很好听"),
    ("haizimenzaigongyuanliwandehenkaixin", "孩子们在公园里玩得很开心"),
    ("wozuijingongzuotebiemang", "我最近工作特别忙"),
    ("ninengbunengbangwoyigemang", "你能不能帮我一个忙"),
    ("zhebenshuwoyijingkanwanle", "这本书我已经看完了"),
    ("tashuohuadeshengyintaixiaole", "他说话的声音太小了"),
    ("wodasuanzhoumoqupashan", "我打算周末去爬山"),
    ("tianqiyubaoshuomingtianqingtian", "天气预报说明天晴天"),
    ("wobayaoshiwangzaijialile", "我把钥匙忘在家里了"),
    ("zhejiafandiandecaihenhaochi", "这家饭店的菜很好吃"),
    ("taxuexihanyuxuelesannian", "他学习汉语学了三年"),
    ("womenyinggaizhenxishijian", "我们应该珍惜时间"),
    ("wogangcaigeinidadianhuameirenjie", "我刚才给你打电话没人接"),
    ("zhegewentidedaanhenjiandan", "这个问题的答案很简单"),
    ("tachuanleyitiaohongsedequnzi", "她穿了一条红色的裙子"),
    ("womeitianzuoditiequshangban", "我每天坐地铁去上班"),
    ("woceduilezhedaoti", "我测对了这道题"),
    ("zhinengshuojibennengyong", "只能说基本能用"),
    ("woxiangkankanzhebenshu", "我想看看这本书"),
    ("tabazuoyexiewanle", "他把作业写完了"),
    ("womenyiqiqukandianyingba", "我们一起去看电影吧"),
]


INITIALS_CASES = [
    ("nh", "你好"), ("zssm", "这是什么"), ("zgrm", "中国人民"),
    ("bs", "不是"), ("wsm", "为什么"), ("ky", "可以"),
    ("mt", "明天"), ("mwt", "没问题"), ("wm", "我们"),
    ("tm", "他们"), ("xj", "小姐"), ("py", "朋友"),
    ("xx", "学习"), ("sj", "时间"), ("wt", "问题"),
    ("zd", "知道"), ("xh", "喜欢"), ("dy", "电影"),
    ("sjh", "手机号"), ("wmd", "我们的"), ("nssmn", "你说什么呢"),
    ("jtdq", "今天天气"), ("mq", "目前"), ("yq", "一起"),
    ("ks", "开始"), ("js", "结束"), ("gz", "工作"),
    ("sh", "生活"), ("n", "那"), ("w", "我"), ("d", "的"),
]

# Whole-word exact vs segment-assembly: high-frequency
# exact words must not be buried by beam/prefix拼凑
# (device bu'shi case: addon overlay had nulled 不是's
# pinyin; with dual-key addons the exact row is back and
# this set guards the ranking discipline).
# Mixed input (bare initial + full syllable): spoken
# productive phrases must not be buried by lexicalised
# formal words (device xgei: wanted 先给, got 献给).
MIXED_CASES = [
    ("xgei", "先给"), ("xshuo", "先说"), ("xkan", "先看"),
    ("xchi", "先吃"), ("xqu", "先去"), ("xmai", "先买"),
    ("xdao", "先到"), ("xzuo", "先做"), ("wgei", "我给"),
    ("ngei", "你给"), ("tgei", "他给"), ("bgei", "不给"),
    ("hgei", "还给"), ("zgei", "再给"), ("dgei", "都给"),
    ("ygei", "也给"), ("jgei", "就给"), ("nhma", "你好吗"),
    ("nihaom", "你好吗"),
]

EXACT_CASES = [
    ("bushi", "不是"), ("meiyou", "没有"), ("women", "我们"),
    ("tamen", "他们"), ("keyi", "可以"), ("zhidao", "知道"),
    ("xihuan", "喜欢"), ("shijian", "时间"), ("pengyou", "朋友"),
    ("xuexi", "学习"),
]


def main():
    db_path = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_DB
    if not os.path.exists(db_path):
        print(f"missing {db_path}; run tools/build_quanpin_dict.py first")
        return 2
    engine = QuanpinEngine(db_path)
    if os.environ.get("QP_GRAM", "1") != "0" \
            and engine.gram.data is None:
        print("ERROR: gram table missing (QP_GRAM_FILE="
              + os.environ.get("QP_GRAM_FILE", "<default>")
              + "); numbers without gram are not "
              "comparable -- set QP_GRAM=0 for an "
              "explicit no-gram baseline")
        return 2
    failures = 0
    for buf, desc, check in CASES:
        t0 = time.perf_counter()
        cands = engine.candidates(buf, full_set=(buf == 'wuanan'))
        ms = (time.perf_counter() - t0) * 1000
        ok = bool(check(cands))
        failures += 0 if ok else 1
        top = " ".join(f"{t}({s},{c})" for t, s, c in cands[:5])
        print(f"{'PASS' if ok else 'FAIL'} {buf:<22} {desc} [{ms:.1f}ms]")
        print(f"     top5: {top}")
    # Full-set single syllable must reach the tail (yi -> 乙).
    full = engine.candidates("yi", full_set=True)
    ok = _rank(full, "乙", 2) < 400
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} yi(full)               "
          f"展开全集含乙 (rank {_rank(full, '乙', 2)}, total {len(full)})")
    print(f"{len(CASES) + 1 - failures}/{len(CASES) + 1} passed")
    top1 = top3 = 0
    for buf, want in SENTENCES:
        cands = engine.candidates(buf)
        rank = _rank(cands, want, len(buf))
        top1 += rank == 0
        top3 += rank < 3
        mark = "S1 " if rank == 0 else ("S3 " if rank < 3 else "MISS")
        print(f"{mark} {buf:<38} want {want} rank {rank} "
              f"top1 {cands[0][0] if cands else '-'}")
    for label, cases in (("initials", INITIALS_CASES),
                         ("mixed", MIXED_CASES),
                         ("exact", EXACT_CASES)):
        t1 = t3 = 0
        for buf, want in cases:
            cands = engine.candidates(buf)
            rank = _rank(cands, want, len(buf))
            t1 += rank == 0
            t3 += rank < 3
            if rank >= 3:
                print(f"{label} MISS {buf} want {want} rank {rank} "
                      f"top1 {cands[0][0] if cands else '-'}")
        print(f"{label} top1 {t1}/{len(cases)} top3 {t3}/{len(cases)}")
    # Device case (2026-12-15): yhl wanted 也好了, got
    # 氧化铝 first and 也好了 nowhere -- beam never ran
    # on 3-letter jianpin and its score scale could not
    # compete with exact initials words. Guard: 也好了
    # in top 5, 氧化铝 not first.
    yhl = engine.candidates("yhl", full_set=True)
    yhl_rank = _rank(yhl, "也好了", 3)
    ok = yhl_rank < 5 and yhl and yhl[0][0] != "氧化铝"
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} yhl device case "
          f"也好了 rank {yhl_rank} top1 {yhl[0][0] if yhl else '-'}")
    # Device batch 2026-12-15 (czg/houxuanci/typo/anjm):
    # beam saturation, final-bucket diversity, prefix
    # soft cap, typo dead-end. Guards, not case rules.
    czg = engine.candidates("czg", full_set=True)
    ok = _rank(czg, "存在感", 3) < 5
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} czg 存在感 rank "
          f"{_rank(czg, '存在感', 3)} top1 {czg[0][0]}")
    hxc = engine.candidates("houxuanci", full_set=True)
    ok = _rank(hxc, "候选词", 9) < 5
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} houxuanci 候选词 rank "
          f"{_rank(hxc, '候选词', 9)} top1 {hxc[0][0]}")
    typo = engine.candidates("hiuxuanci", full_set=True)
    ok = _rank(typo, "候选词", 9) < 5
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} hiuxuanci typo 候选词 "
          f"rank {_rank(typo, '候选词', 9)}")
    typo2 = engine.candidates("hiuxuanc", full_set=True)
    ok = any(c == 8 for _, _, c in typo2[:5])
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} hiuxuanc typo "
          f"full-coverage in top5 {typo2[:3]}")
    anjm = engine.candidates("anjm", full_set=True)
    prefix_scores = {sc for _, sc, c in anjm[:10] if c < 4}
    ok = len(prefix_scores) >= 3
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} anjm prefix spread "
          f"{sorted(prefix_scores, reverse=True)}")
    # Device batch 2026-12-15 (xgei/flattening/long
    # dead-end): composition evidence in guessed lanes,
    # soft beam edge cap, credibility floor.
    xgei = engine.candidates("xgei", full_set=True)
    ok = _rank(xgei, "先给", 4) < 3 and xgei[0][0] not in (
        "献给", "写给")
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} xgei 先给 "
          f"rank {_rank(xgei, '先给', 4)} top1 {xgei[0][0]}")
    for buf in ("kjkj", "guandog"):
        c = engine.candidates(buf, full_set=True)
        spread = len({sc for _, sc, _ in c[:4]})
        ok = spread >= 3
        failures += 0 if ok else 1
        print(f"{'PASS' if ok else 'FAIL'} {buf} "
              f"top4 score spread {spread} {c[:4]}")
    gd = engine.candidates("guandog", full_set=True)
    ok = _rank(gd, "管道工", 7) < 3
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} guandog 管道工 "
          f"rank {_rank(gd, '管道工', 7)}")
    for buf in ("guabdibgzhu", "guandogzhu"):
        c = engine.candidates(buf, full_set=True)
        ok = bool(c) and c[0][2] < len(buf)
        failures += 0 if ok else 1
        print(f"{'PASS' if ok else 'FAIL'} {buf} "
              f"segment-commit first {c[:3]}")
    # Device batch 2026-12-15 evening (mkm/mao/shiwo/
    # fianxin/yongfianxin/shuozhe): learning boost
    # before prefix cap, typo evidence admission +
    # illegal-segment gate + variant priority, unified
    # intercept, guessed-lane segmentable penalty.
    # Guards, not case rules; audit sets in
    # tools/eval_audit.py.
    fx = engine.candidates("fianxin", full_set=True)
    ok = _rank(fx, "点心", 7) < 3
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} fianxin typo 点心 "
          f"rank {_rank(fx, '点心', 7)} top1 {fx[0][0]}")
    yfx = engine.candidates("yongfianxin", full_set=True)
    ok = _rank(yfx, "用点心", 11) < 5
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} yongfianxin typo "
          f"用点心 rank {_rank(yfx, '用点心', 11)} "
          f"top1 {yfx[0][0]}")
    sz = engine.candidates("shuozhe", full_set=True)
    ok = sz and sz[0][0] == "说着"
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} shuozhe 说着 first "
          f"top3 {[t for t, _, _ in sz[:3]]}")
    engine.learning = {"ma": {"吗": 2}, "shi": {"是": 3}}
    mao = engine.candidates("mao")
    shiwo = engine.candidates("shiwo")
    engine.learning = {}
    ok = mao[0][0] == "毛" and shiwo[0][0] == "是我"
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} learned prefix char "
          f"mao top1 {mao[0][0]} shiwo top1 {shiwo[0][0]}")
    mkm = engine.candidates("mkm", full_set=True)
    ok = _rank(mkm, "木卡姆", 3) < 10
    failures += 0 if ok else 1
    print(f"{'PASS' if ok else 'FAIL'} mkm exact 木卡姆 "
          f"rank {_rank(mkm, '木卡姆', 3)} top1 {mkm[0][0]}")
    # Fuzzy pinyin: enabled options reach the fuzzy
    # reading; disabled, it must not surface in top 10.
    fuzzy_cases = [
        ({"zh_z"}, "zidao", "知道"),
        ({"zh_z", "sh_s"}, "zidao", "知道"),
        ({"sh_s"}, "souji", "手机"),
        ({"in_ing"}, "xin", "星"),
        ({"in_ing"}, "xinxin", "星星"),
        ({"an_ang"}, "nangfang", "南方"),
        ({"l_n"}, "nantian", "蓝天"),
        ({"f_h"}, "hujin", "附近"),
        ({"ch_c"}, "cifan", "吃饭"),
        ({"en_eng"}, "rengzhen", "认真"),
        ({"r_l"}, "luguo", "如果"),
    ]
    fuzzy_failures = 0
    for options, buf, want in fuzzy_cases:
        eng = QuanpinEngine(db_path, fuzzy=options)
        rank = _rank(eng.candidates(buf), want, len(buf))
        ok = rank < 10
        fuzzy_failures += 0 if ok else 1
        print(f"{'PASS' if ok else 'FAIL'} fuzzy {sorted(options)} "
              f"{buf} want {want} rank {rank}")
    for buf, want in (("zidao", "知道"), ("souji", "手机")):
        rank = _rank(engine.candidates(buf), want, len(buf))
        ok = rank >= 10
        fuzzy_failures += 0 if ok else 1
        print(f"{'PASS' if ok else 'FAIL'} fuzzy-off {buf} "
              f"{want} rank {rank} (must be >=10)")
    failures += fuzzy_failures
    print(f"sentences top1 {top1}/{len(SENTENCES)} "
          f"top3 {top3}/{len(SENTENCES)} "
          f"gram={'on' if engine.gram.data else 'off'} "
          f"probes={engine.gram.probes}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
