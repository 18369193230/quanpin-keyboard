#!/usr/bin/env python3
"""Same-class audit sets for the quanpin candidate model.

Built 2026-12-15 after device evidence that the fitting
sets missed whole input classes (short jianpin 2-5
letters, mixed full+initial, exact word vs learned
prefix single char, one-edit typos incl. illegal
syllable segments). Device cases (mkm/mao/shiwo/
fianxin/ceu) are signal checks only, never in a set.

Construction (no invented words):
- Dictionary classes: rows of the unified dictionary
  itself (rime-ice + wordfreq rescore; see
  tools/build_unified_dict.py), sampled deterministically
  by score band. Input encodings are derived from the
  row's own pinyin/initials columns.
- Corpus class: tools/eval/corpus_samples.jsonl real
  segments (Tatoeba/UD/zhwiki, tools/eval/CORPUS.md)
  mapped per character through the dictionary's
  highest-score single-char reading, as in
  eval_long_jianpin.py.

Classes (each split fit/test by the same seed; sweep on
fit, report test):
  short-jianpin   2-5 initials letters -> word/segment
  mixed           initial+full / full+initial encodings
  exact-vs-prefix 2-syllable word typed whole; also with
                  a simulated learned first char (the
                  mao/shiwo mechanism: learning boost
                  must not let a prefix single char
                  outrank the whole word)
  full-vs-partial 2/3/4-syllable word typed whole with
                  known syllable boundaries (shuangpin
                  decode path); top1 must be
                  full-coverage, never a single char /
                  partial prefix (veuiua mechanism),
                  also with strong simulated learning
                  (every char + prefix word, count 10);
                  partialAboveBestFull and
                  partialAboveFull must be 0
  typo            one adjacent-key substitution /
                  deletion / transposition at first /
                  middle / last letter of a common
                  word's pinyin (illegal-segment class)

Usage: eval_audit.py [db] [--half fit|test|all]
       [--class name]   (default: all classes, both)
Env params are eval_quanpin.py's QP_* knobs.
"""
import importlib.util
import json
import os
import random
import sqlite3
import sys
import time
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NEIGHBOURS = {
    "q": "wa", "w": "qeas", "e": "wrds", "r": "etdf",
    "t": "ryfg", "y": "tugh", "u": "yijh", "i": "uokj",
    "o": "iplk", "p": "ol", "a": "qwsz", "s": "awedxz",
    "d": "serfcx", "f": "drtgcv", "g": "ftyhvb",
    "h": "gyujnb", "j": "huiknm", "k": "jiolm", "l": "kop",
    "z": "asx", "x": "zsdc", "c": "xdfv", "v": "cfgb",
    "b": "vghn", "n": "bhjm", "m": "njk",
}


def load_module():
    spec = importlib.util.spec_from_file_location(
        "eval_quanpin", os.path.join(ROOT, "tools",
                                     "eval_quanpin.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def dict_words(db, syllables, min_score, cap, rng):
    rows = db.execute(
        "SELECT pinyin, initials, word, score FROM entries "
        "WHERE pinyin IS NOT NULL AND initials IS NOT NULL "
        "AND score BETWEEN ? AND 7000 "
        "AND length(word) = ? ORDER BY score DESC",
        (min_score, syllables)).fetchall()
    rows = [r for r in rows
            if len(r[0].split()) == syllables
            and len(r[1]) == syllables]
    rng.shuffle(rows)
    return rows[:cap]


def dict_words_band(db, syllables, lo, hi, cap, rng):
    rows = db.execute(
        "SELECT pinyin, initials, word, score FROM entries "
        "WHERE pinyin IS NOT NULL AND initials IS NOT NULL "
        "AND score BETWEEN ? AND ? "
        "AND length(word) = ? ORDER BY score DESC",
        (lo, hi, syllables)).fetchall()
    rows = [r for r in rows
            if len(r[0].split()) == syllables
            and len(r[1]) == syllables]
    rng.shuffle(rows)
    return rows[:cap]


def build(db_path):
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    rng = random.Random(20261215)
    sets = {}

    # Short jianpin: dictionary words 2/3 syllables by
    # initials + corpus segments 4/5 chars by initials.
    cases = []
    for syl, cap in ((2, 160), (3, 160)):
        for _py, initials, word, _s in dict_words(
                db, syl, 4200, cap, rng):
            cases.append((initials, word, f"dict{syl}"))
    char_init = {}
    char_py = {}
    for word, pinyin in db.execute(
            "SELECT word, pinyin FROM entries "
            "WHERE length(word) = 1 AND pinyin IS NOT NULL "
            "AND pinyin != '' ORDER BY score DESC"):
        if word not in char_init:
            char_py[word] = pinyin.split()[0]
            char_init[word] = pinyin.split()[0][0]
    corpus = [json.loads(line) for line in open(os.path.join(
        ROOT, "tools", "eval", "corpus_samples.jsonl"))]
    for length, cap in ((4, 120), (5, 120)):
        pool = [r["expect"] for r in corpus
                if len(r["expect"]) == length
                and all(c in char_init for c in r["expect"])]
        rng.shuffle(pool)
        for text in pool[:cap]:
            cases.append(("".join(char_init[c] for c in text),
                          text, f"corpus{length}"))
    sets["short-jianpin"] = cases

    # Mixed: 2-syllable dictionary words typed
    # initial+full and full+initial.
    cases = []
    for pinyin, _i, word, _s in dict_words(db, 2, 4500, 240, rng):
        syl = pinyin.split()
        cases.append((syl[0][0] + syl[1], word, "init+full"))
        cases.append((syl[0] + syl[1][0], word, "full+init"))
    sets["mixed"] = cases

    # Exact whole word vs prefix single char.
    cases = []
    for pinyin, _i, word, _s in dict_words(db, 2, 4500, 240, rng):
        cases.append(("".join(pinyin.split()), word,
                      "exact", pinyin.split()[0]))
    sets["exact-vs-prefix"] = cases

    # Full-coverage vs partial: multi-syllable exact
    # word typed whole, boundaries known (decoded
    # shuangpin). Separate rng so other sets keep
    # their composition.
    rng3 = random.Random(20261221)
    cases = []
    for syl in (2, 3, 4):
        for pinyin, _i, word, _s in dict_words(
                db, syl, 4200, 240, rng3):
            parts = pinyin.split()
            bounds = [0]
            for part in parts:
                bounds.append(bounds[-1] + len(part))
            cases.append(("".join(parts), word,
                          f"syl{syl}", parts[0],
                          bounds[-1], bounds))
    sets["full-vs-partial"] = cases

    # Typo: one edit in a common word's concatenated
    # pinyin. Substitution uses a QWERTY neighbour,
    # position strata first/middle/last.
    cases = []
    pool = []
    for syl in (2, 3):
        pool += dict_words(db, syl, 4500, 400, rng)
    rng.shuffle(pool)
    for pinyin, _i, word, _s in pool:
        buf = "".join(pinyin.split())
        if len(buf) < 5:
            continue
        for pos_name, pos in (("first", 0),
                              ("mid", len(buf) // 2),
                              ("last", len(buf) - 1)):
            sub = NEIGHBOURS[buf[pos]][0]
            cases.append((buf[:pos] + sub + buf[pos + 1:],
                          word, f"sub-{pos_name}"))
        cases.append((buf[:-2] + buf[-1] + buf[-2],
                      word, "transpose"))
        cases.append((buf[:2] + buf[3:], word, "delete"))
        if len(cases) >= 600:
            break
    sets["typo"] = cases[:600]

    # Vowel-substitution typo that stays segmentable
    # (qunping for quanping class, 2026-12-15 device
    # log): one vowel letter swapped for another vowel,
    # typed buffer still splits into legal syllables,
    # so the illegal-segment gate never fires and beam
    # garbage reads as the intended word. Separate rng
    # so the sets above keep their exact composition.
    import importlib.util as _ilu
    _spec = _ilu.spec_from_file_location(
        "eval_quanpin_syl",
        os.path.join(ROOT, "tools", "eval_quanpin.py"))
    _mod = _ilu.module_from_spec(_spec)
    _spec.loader.exec_module(_mod)
    syllables = _mod.SYLLABLES

    def segmentable(buf):
        reach = [False] * (len(buf) + 1)
        reach[0] = True
        for pos in range(len(buf)):
            if not reach[pos]:
                continue
            for ln in range(1, min(6, len(buf) - pos) + 1):
                if buf[pos:pos + ln] in syllables:
                    reach[pos + ln] = True
        return reach[len(buf)]

    rng2 = random.Random(20261216)
    pool = []
    for syl in (2, 3):
        pool += dict_words(db, syl, 4500, 600, rng2)
    rng2.shuffle(pool)
    cases = []
    for pinyin, _i, word, _s in pool:
        buf = "".join(pinyin.split())
        if len(buf) < 5:
            continue
        done = False
        positions = [i for i, ch in enumerate(buf)
                     if ch in "aeiou"]
        rng2.shuffle(positions)
        for pos in positions:
            for vowel in "aeiou":
                if vowel == buf[pos]:
                    continue
                typed = buf[:pos] + vowel + buf[pos + 1:]
                if typed != buf and segmentable(typed):
                    cases.append((typed, word, "vowel-sub"))
                    done = True
                    break
            if done:
                break
        if len(cases) >= 240:
            break
    # Final-equivalence typo stratum: one syllable's
    # final swapped for its confusable partner
    # (un/uan, in/ing, an/ang, en/eng, ian/iang,
    # uan/uang, ong/iong). The typed buffer changes
    # length for the un/uan class, so one-letter-edit
    # generators cannot reach the intended reading.
    # Separate rng; vowel-sub stratum unchanged.
    rng2b = random.Random(20261220)
    finals = [("uan", "un"), ("un", "uan"),
              ("iang", "ian"), ("ian", "iang"),
              ("uang", "uan"), ("uan", "uang"),
              ("iong", "ong"), ("ong", "iong"),
              ("ang", "an"), ("an", "ang"),
              ("eng", "en"), ("en", "eng"),
              ("ing", "in"), ("in", "ing")]
    pool = []
    for syl in (2, 3):
        pool += dict_words(db, syl, 4500, 800, rng2b)
    rng2b.shuffle(pool)
    final_cases = []
    for pinyin, _i, word, _s in pool:
        parts = pinyin.split()
        done = False
        order = list(range(len(parts)))
        rng2b.shuffle(order)
        for idx in order:
            syl = parts[idx]
            for src, dst in finals:
                if syl.endswith(src) and len(syl) > len(src):
                    swapped = syl[:-len(src)] + dst
                    if swapped in syllables:
                        typed_parts = list(parts)
                        typed_parts[idx] = swapped
                        final_cases.append(
                            ("".join(typed_parts), word,
                             "final-swap"))
                        done = True
                        break
            if done:
                break
        if len(final_cases) >= 240:
            break
    sets["typo-vowel"] = cases + final_cases

    # Jianpin initial-unit class (rsh device,
    # 2026-12-15): zh/ch/sh typed as a whole initial
    # unit (ren-shi -> rsh). Dictionary 2/3-syllable
    # words with a zh/ch/sh initial in a non-first
    # syllable, typed first-unit-expanded. Separate
    # rng, sets above unchanged.
    rng3 = random.Random(20261217)
    cases = []
    for syl, cap in ((2, 160), (3, 160)):
        rows = []
        for pinyin, _i, word, _s in dict_words(
                db, syl, 4200, 4000, rng3):
            parts = pinyin.split()
            units = []
            ok = False
            for idx, part in enumerate(parts):
                unit = part[:2] if part[:2] in (
                    "zh", "ch", "sh") else part[0]
                if idx > 0 and len(unit) == 2:
                    ok = True
                units.append(unit if idx > 0 else part[0])
            if ok:
                rows.append(("".join(units), word,
                             f"unit{syl}"))
        rng3.shuffle(rows)
        cases += rows[:cap]
    sets["jianpin-units"] = cases

    # Complete-tail competition (zheshisha device,
    # 2026-12-15): buffer segments cleanly into full
    # syllables and the last syllable is itself complete
    # (sha), yet the tail lane guesses a longer syllable
    # (sha -> shang, 这世上） and outranks the as-typed
    # composition （这是啥）. Two strata, both with no
    # exact whole-word entry so the composition is the
    # intended reading: high-frequency 2-syllable word +
    # colloquial particle （啥/呢/吧/吗/啊， pinyin from
    # the dictionary's own single-char rows), and
    # 4-char corpus segments typed in full pinyin.
    # Separate rng, sets above unchanged.
    rng4 = random.Random(20261218)
    exact_py = {r[0] for r in db.execute(
        "SELECT DISTINCT pinyin FROM entries "
        "WHERE pinyin IS NOT NULL")}
    cases = []
    particles = []
    for ch in "啥呢吧吗啊":
        row = db.execute(
            "SELECT pinyin FROM entries WHERE word = ? "
            "AND length(word) = 1 AND pinyin IS NOT NULL "
            "ORDER BY score DESC LIMIT 1", (ch,)).fetchone()
        if row:
            particles.append((ch, row[0].split()[0]))
    pool = dict_words(db, 2, 4800, 1200, rng4)
    per = 240 // max(1, len(particles))
    for ch, py in particles:
        got = 0
        for pinyin, _i, word, _s in pool:
            full = pinyin + " " + py
            if full in exact_py:
                continue
            cases.append(("".join(full.split()),
                          word + ch, f"particle-{ch}"))
            got += 1
            if got >= per:
                break
    pool3 = [r["expect"] for r in corpus
             if len(r["expect"]) == 4
             and all(c in char_py for c in r["expect"])]
    rng4.shuffle(pool3)
    got = 0
    for text in pool3:
        full = " ".join(char_py[c] for c in text)
        if full in exact_py:
            continue
        cases.append(("".join(full.split()), text,
                      "corpus4-full"))
        got += 1
        if got >= 160:
            break
    sets["tail-complete"] = cases

    # Addon-name vs common word (zhuyong device,
    # 2026-12-16): buffer is the exact pinyin of an
    # addon-only word (stored score > 7000, source
    # priority; frequency lane falls to the neutral
    # floor, no frequency evidence) sharing first
    # syllable + second initial with a high-frequency
    # daily word. The common word only reaches the
    # list as a prefix/mixed guess (consumed = first
    # syllable + initial), and the prefix cap anchors
    # on the neutral-floor exact score, burying it
    # regardless of its frequency. Two intended
    # readings of the same buffers are measured:
    # addon-vs-common (intended common word) and
    # addon-exact (intended addon word, the guard:
    # typing a name in full must keep it reachable).
    # Needs a merged dictionary (addon rows dual-keyed);
    # on the base unified dictionary the class is empty.
    # Device case excluded. Separate rng, sets above
    # unchanged.
    rng5 = random.Random(20261219)
    # Only buffers with no daily exact reading: if a
    # daily word already reads the buffer exactly, it
    # is the intended reading and the common-word
    # guess is not competing with the addon name.
    daily_py = {r[0] for r in db.execute(
        "SELECT DISTINCT pinyin FROM entries "
        "WHERE pinyin IS NOT NULL AND score <= 7000")}
    addon = {}
    for pinyin, word in db.execute(
            "SELECT pinyin, word FROM entries "
            "WHERE pinyin IS NOT NULL AND score > 7000 "
            "AND length(word) = 2"):
        parts = pinyin.split()
        if len(parts) == 2:
            addon.setdefault(
                (parts[0], parts[1][0]), []).append(
                    (pinyin, word))
    common_cases = []
    exact_cases = []
    pool = dict_words(db, 2, 5500, 4000, rng5)
    for pinyin, _i, word, _s in pool:
        parts = pinyin.split()
        key = (parts[0], parts[1][0])
        cands = [a for a in addon.get(key, [])
                 if a[0].split()[1] != parts[1]
                 and a[1] != word
                 and a[0] not in daily_py]
        if not cands:
            continue
        rng5.shuffle(cands)
        addon_py, addon_word = cands[0]
        buf = "".join(addon_py.split())
        if buf == "zhuyong" and word == "主要":
            continue
        consumed = len(parts[0]) + 1
        common_cases.append(
            (buf, word, "addon-full", None, consumed))
        exact_cases.append(
            (buf, addon_word, "addon-full"))
        if len(buf) >= 6:
            common_cases.append(
                (buf[:-1], word, "addon-mid", None,
                 consumed))
            exact_cases.append(
                (buf[:-1], addon_word, "addon-mid"))
        if len(common_cases) >= 480:
            break
    sets["addon-vs-common"] = common_cases
    sets["addon-exact"] = exact_cases

    # Low-frequency band (2026-12-16 foundation audit):
    # the fitting sets sampled score >= 4200-4500, but
    # the dictionary body sits at 3300-4200 (158780 of
    # 268503 rows) and was never fitted. Same
    # construction as the classes above, band-restricted
    # deterministic sampling from the dictionary's own
    # rows; separate rng, sets above unchanged.
    rng6 = random.Random(20261221)
    cases = []
    for syl, cap in ((2, 160), (3, 160)):
        for _py, initials, word, _s in dict_words_band(
                db, syl, 3300, 4200, cap, rng6):
            cases.append((initials, word, f"low-init{syl}"))
    for syl, cap in ((2, 120), (3, 120)):
        for pinyin, _i, word, _s in dict_words_band(
                db, syl, 3300, 4200, cap, rng6):
            cases.append(("".join(pinyin.split()), word,
                          f"low-exact{syl}"))
    for pinyin, _i, word, _s in dict_words_band(
            db, 2, 3300, 4200, 160, rng6):
        syl = pinyin.split()
        cases.append((syl[0][0] + syl[1], word,
                      "low-mixed"))
    sets["lowfreq"] = cases

    # Composition class: cleanly segmentable buffer
    # with no exact whole-word entry, intended reading
    # is a two-word composition of dictionary rows
    # (the segBeamIntercept / beam-normalisation
    # intent class). Strata by word syllable counts;
    # the single-syllable tail stratum exercises
    # beam endings. Separate rng.
    rng7 = random.Random(20261222)
    cases = []
    words2 = dict_words_band(db, 2, 4200, 7000, 900, rng7)
    words1 = dict_words_band(db, 1, 5000, 7000, 300, rng7)
    words3 = dict_words_band(db, 3, 4200, 7000, 600, rng7)
    for label, left, right, cap in (
            ("comp-2+2", words2, words2, 160),
            ("comp-2+1", words2, words1, 120),
            ("comp-1+2", words1, words2, 120),
            ("comp-3+2", words3, words2, 120)):
        got = 0
        tries = 0
        while got < cap and tries < cap * 30:
            tries += 1
            a = left[rng7.randrange(len(left))]
            b = right[rng7.randrange(len(right))]
            if a[2] == b[2]:
                continue
            full = a[0] + " " + b[0]
            if full in exact_py:
                continue
            cases.append(("".join(full.split()),
                          a[2] + b[2], label))
            got += 1
    sets["composition"] = cases

    # Long-composition typo (2026-12-16): a multi-
    # syllable composition (corpus segment, no exact
    # whole-word entry) typed in full pinyin with one
    # edit -- neighbour substitution / letter deletion
    # / extra neighbour letter / transposition -- that
    # leaves an illegal syllable segment. The typo
    # class above only had dictionary words, whose
    # correction rides the exact lane on the raw
    # dictionary scale; a corrected composition rides
    # the beam normalised scale against prefix exact
    # words and was never measured. Device buffers
    # excluded. Separate rng, sets above unchanged.
    rng8 = random.Random(20261223)
    cases = []
    pool = [r["expect"] for r in corpus
            if 3 <= len(r["expect"]) <= 5
            and all(c in char_py for c in r["expect"])]
    rng8.shuffle(pool)
    per = {"sub": 80, "delete": 80,
           "insert": 80, "transpose": 80}
    got = dict.fromkeys(per, 0)
    for text in pool:
        if all(got[k] >= per[k] for k in per):
            break
        full = " ".join(char_py[c] for c in text)
        if full in exact_py:
            continue
        buf = "".join(full.split())
        if len(buf) < 7:
            continue
        kind = min(per, key=lambda k: got[k] / per[k])
        order = list(range(len(buf)))
        rng8.shuffle(order)
        typed = None
        for pos in order:
            if kind == "sub":
                cand = (buf[:pos]
                        + NEIGHBOURS[buf[pos]][0]
                        + buf[pos + 1:])
            elif kind == "delete":
                cand = buf[:pos] + buf[pos + 1:]
            elif kind == "insert":
                cand = (buf[:pos]
                        + NEIGHBOURS[buf[pos]][0]
                        + buf[pos:])
            else:
                if pos + 1 >= len(buf):
                    continue
                cand = (buf[:pos] + buf[pos + 1]
                        + buf[pos] + buf[pos + 2:])
            if cand == buf or cand in (
                    "haobuhaoyobg", "youdiabla",
                    "yiudianla"):
                continue
            # Illegal-segment class only: typed buffer
            # does not segment, coverage stays high.
            if segmentable(cand):
                continue
            typed = cand
            break
        if typed is None:
            continue
        cases.append((typed, text, f"long-{kind}"))
        got[kind] += 1
    sets["typo-long"] = cases

    # Shuangpin-code misinput (2026-12-16 device):
    # natural-code buffers typed in quanpin mode.
    # The intended reading is unreachable by
    # construction; the measured failure is a beam /
    # corrected garbage composition occupying the
    # head over honest readings (prefix commit,
    # single char, exact/initials word). Dictionary
    # words by their own code column + corpus
    # segments encoded per character through the
    # dictionary's highest-score code. Buffers that
    # honestly read as the intended word (code ==
    # initials or concatenated pinyin) excluded.
    # Separate rng, sets above unchanged.
    rng9 = random.Random(20261224)
    char_code = {}
    for code, word in db.execute(
            "SELECT code, word FROM entries "
            "WHERE length(word) = 1 AND length(code) = 2 "
            "ORDER BY score DESC"):
        char_code.setdefault(word, code)
    cases = []
    for syl, cap in ((3, 160), (4, 160)):
        rows = [(code, word) for code, pinyin, ini,
                word in db.execute(
                    "SELECT code, pinyin, initials, word "
                    "FROM entries WHERE pinyin IS NOT NULL "
                    "AND initials IS NOT NULL AND score "
                    "BETWEEN 4200 AND 7000 AND "
                    "length(word) = ?", (syl,))
                if len(code) == 2 * syl
                and len(pinyin.split()) == syl
                and code != ini
                and code != "".join(pinyin.split())]
        rng9.shuffle(rows)
        cases += [(code, word, f"code{syl}")
                  for code, word in rows[:cap]]
    pool = [r["expect"] for r in corpus
            if 3 <= len(r["expect"]) <= 5
            and all(c in char_code and c in char_py
                    for c in r["expect"])]
    rng9.shuffle(pool)
    got = 0
    for text in pool:
        code = "".join(char_code[c] for c in text)
        if code == "".join(char_init[c] for c in text) \
                or code == "".join(char_py[c]
                                   for c in text):
            continue
        cases.append((code, text, "corpus-code"))
        got += 1
        if got >= 160:
            break
    sets["sp-misinput"] = cases

    # Partial continuation (2026-12-16 device): a
    # complete word typed in full, then the next
    # syllable started with 1-2 letters. The head
    # mixed re-segmentation guesses (shorter consumed,
    # invented syllable boundaries) with the honest
    # readings: the longer word being typed, the
    # composition word+next char, and committing the
    # complete word. Strata measure each intended
    # reading of the same buffer shape; commit strata
    # carry the prefix word's consumed length.
    # Dictionary rows + word/char compositions from
    # dictionary rows only. Separate rng.
    rng10 = random.Random(20261225)
    cases = []
    for pinyin, _i, word, _s in dict_words(
            db, 3, 4200, 320, rng10):
        parts = pinyin.split()
        head = "".join(parts[:2])
        for plen in (1, 2):
            if len(parts[2]) <= plen:
                continue
            buf = head + parts[2][:plen]
            cases.append((buf, word, f"cont3-{plen}"))
            cases.append((buf, word[:2], f"commit3-{plen}",
                          None, len(head)))
    words2 = dict_words(db, 2, 4500, 400, rng10)
    words1 = dict_words_band(db, 1, 5000, 7000, 200, rng10)
    got = {1: 0, 2: 0}
    tries = 0
    while (got[1] < 160 or got[2] < 160) \
            and tries < 20000:
        tries += 1
        a = words2[rng10.randrange(len(words2))]
        b = words1[rng10.randrange(len(words1))]
        head = "".join(a[0].split())
        tail = b[0].split()[0]
        for plen in (1, 2):
            if got[plen] >= 160 or len(tail) <= plen:
                continue
            buf = head + tail[:plen]
            if a[0] + " " + tail in exact_py:
                continue
            cases.append((buf, a[2] + b[2],
                          f"comp-{plen}"))
            cases.append((buf, a[2], f"commit2-{plen}",
                          None, len(head)))
            got[plen] += 1
    sets["partial-continuation"] = cases
    # English mixed input (merged-engine stage 2;
    # Engine baseline behaviour): whole common-English
    # buffer offers the raw letters second, Chinese
    # exact-word prefix + exact English word-list tail
    # offers the mixed candidate second, a non-common
    # English word does not flood the head, and an
    # incomplete English tail completes to nothing.
    # Construction from the shipped word list
    # (Keyboard/en_words.txt), the common-English set
    # and dictionary rows that are the top reading of
    # their pinyin (so the mixed prefix is the word
    # the lane itself would pick). Separate rng, sets
    # above unchanged.
    rng10 = random.Random(20261225)
    en_words = []
    en_path = os.path.join(ROOT, "Keyboard", "en_words.txt")
    if os.path.exists(en_path):
        en_words = [line.strip() for line in open(en_path)
                    if line.strip()]
    common = sorted(_mod.COMMON_ENGLISH)
    cases = [(word,
              _mod.whole_buffer_english(word) or word,
              "common-whole") for word in common]
    # Whole-buffer word-list admission (the ios
    # mechanism): sampled list words typed whole must
    # surface in list casing at rank <= 1, including
    # casing words (iOS/WiFi class, 2808 in the list).
    casing = [w for w in en_words
              if w.lower() != w and w.isalpha()
              and 3 <= len(w) <= 8]
    rng10.shuffle(casing)
    cases += [(w.lower(), w, "whole-casing")
              for w in casing[:120]]
    tails = [w for w in en_words
             if w.islower() and w.isalpha()
             and 3 <= len(w) <= 6]
    rng10.shuffle(tails)
    top_word = {}
    for pinyin, word in db.execute(
            "SELECT pinyin, word FROM entries "
            "WHERE pinyin IS NOT NULL "
            "ORDER BY score DESC"):
        top_word.setdefault(pinyin, word)
    for syl, cap in ((1, 80), (2, 80)):
        got = 0
        for pinyin, _i, word, _s in dict_words(
                db, syl, 5000, 2000, rng10):
            if top_word.get(pinyin) != word:
                continue
            tail = tails[(got * 37 + syl) % len(tails)]
            buf = "".join(pinyin.split()) + tail
            cases.append((buf, word + tail,
                          f"mixed{syl}"))
            cases.append((buf[:-1], word + tail,
                          "incomplete-tail"))
            got += 1
            if got >= cap:
                break
    noise = [w for w in tails
             if len(w) >= 4 and w not in _mod.COMMON_ENGLISH]
    rng10.shuffle(noise)
    cases += [(w, w, "whole-list") for w in noise[:120]]
    sets["en-mixed"] = cases

    # Four-syllable composition typo (2026-12-17
    # device: gj'dr'pc'ld gan-duan-piao-liang, expand
    # grid all incoherent 1+1+2 stitchings, no
    # corrected composition anywhere). A coherent
    # corpus 4-char phrase typed with known syllable
    # boundaries (decoded shuangpin shape) and one
    # syllable swapped for a confusable final / vowel
    # that stays a legal syllable, so the buffer
    # segmentable-probe lane is the only correction
    # path and no exact whole-word variant exists for
    # a composition. The clean stratum is the guard:
    # the same phrases typed correctly must not be
    # buried by corrected alternatives. Corpus rows
    # only (coherent phrases, not random word pairs:
    # a random pair is itself incoherent and cannot
    # fit a coherence gate). Separate rng, sets above
    # unchanged; device case excluded.
    rng11 = random.Random(20261227)
    pool4 = [r["expect"] for r in corpus
             if len(r["expect"]) == 4
             and all(c in char_py for c in r["expect"])]
    rng11.shuffle(pool4)
    finals4 = [("uan", "un"), ("un", "uan"),
               ("iang", "ian"), ("ian", "iang"),
               ("uang", "uan"), ("uan", "uang"),
               ("iong", "ong"), ("ong", "iong"),
               ("ang", "an"), ("an", "ang"),
               ("eng", "en"), ("en", "eng"),
               ("ing", "in"), ("in", "ing")]
    cases = []
    got = {"clean4": 0, "typo4-final": 0,
           "typo4-vowel": 0}
    for text in pool4:
        if all(v >= 160 for v in got.values()):
            break
        syls = [char_py[c] for c in text]
        if " ".join(syls) in exact_py:
            continue
        bounds = [0]
        for s in syls:
            bounds.append(bounds[-1] + len(s))
        if got["clean4"] < 160:
            cases.append(("".join(syls), text, "clean4",
                          None, bounds[-1], bounds))
            got["clean4"] += 1
        order = list(range(4))
        rng11.shuffle(order)
        for kind in ("typo4-final", "typo4-vowel"):
            if got[kind] >= 160:
                continue
            typed = None
            for idx in order:
                syl = syls[idx]
                swaps = []
                if kind == "typo4-final":
                    for src, dst in finals4:
                        if syl.endswith(src) and \
                                len(syl) > len(src):
                            swaps.append(
                                syl[:-len(src)] + dst)
                else:
                    for pos, ch in enumerate(syl):
                        if ch in "aeiou":
                            swaps += [
                                syl[:pos] + v
                                + syl[pos + 1:]
                                for v in "aeiou"
                                if v != ch]
                rng11.shuffle(swaps)
                for sw in swaps:
                    if sw == syl or \
                            sw not in syllables:
                        continue
                    cand = list(syls)
                    cand[idx] = sw
                    if " ".join(cand) in exact_py:
                        continue
                    typed = cand
                    break
                if typed:
                    break
            if typed:
                tb = [0]
                for s in typed:
                    tb.append(tb[-1] + len(s))
                cases.append(("".join(typed), text,
                              kind, None, tb[-1], tb))
                got[kind] += 1
    sets["comp4-typo"] = cases

    return sets


def split(cases):
    fit, test = [], []
    strata = defaultdict(list)
    for case in cases:
        strata[case[2]].append(case)
    for key in sorted(strata):
        half = len(strata[key]) // 2
        fit += strata[key][:half]
        test += strata[key][half:]
    return fit, test


def rank_of(cands, text, consumed):
    for i, (t, _s, c) in enumerate(cands):
        if t == text and c == consumed:
            return i
    return 999


def run(engine, cases, label, learn_sim=False):
    agg = defaultdict(lambda: [0] * 9)
    start = time.time()
    for case in cases:
        buf, text, stratum = case[:3]
        if learn_sim:
            # Strong learning simulation (device
            # mechanism): every char of the word picked
            # habitually under its own syllable code,
            # plus the prefix word -- learning boost
            # must not lift partial coverage over the
            # best full-coverage clean candidate.
            bounds0 = case[5] if len(case) > 5 else None
            if bounds0:
                parts = [buf[bounds0[i]:bounds0[i + 1]]
                         for i in range(len(bounds0) - 1)]
                learn = {part: {text[i]: 10}
                         for i, part in enumerate(parts)}
                if len(parts) >= 3:
                    learn["".join(parts[:2])] = {
                        text[:2]: 10}
                engine.learning = learn
            else:
                engine.learning = {case[3]: {text[0]: 10}}
        bounds = case[5] if len(case) > 5 else None
        cands = engine.candidates(buf, boundaries=bounds,
                                  with_source=True)
        texts = [t for t, _s, _c, _src in cands]
        assert len(texts) == len(set(texts)), \
            f"duplicate candidates for {buf}: {texts[:16]}"
        # Cases may carry an expected consumed length
        # (prefix-guess intended readings); default is
        # the whole buffer.
        want = case[4] if len(case) > 4 else len(buf)
        rank = rank_of([(t, sc, c) for t, sc, c, _src
                        in cands], text, want)
        a = agg[stratum]
        a[0] += 1
        a[1] += rank == 0
        a[2] += rank < 3
        a[3] += rank < 5
        a[4] += rank < 16
        a[5] += bool(cands) and cands[0][2] < len(buf)
        first_full = next(
            (i for i, c in enumerate(cands)
             if c[2] == len(buf)), None)
        a[6] += first_full is not None and any(
            c[2] < len(buf) for c in cands[:first_full])
        # Invariant (D1): no partial-coverage row
        # above ANY full-coverage row, any source.
        full_rows = [i for i, c in enumerate(cands)
                     if c[2] == len(buf)]
        a[7] += bool(full_rows) and any(
            c[2] != len(buf)
            for c in cands[:full_rows[-1]])
        a[8] += any(c[2] < len(buf) for c in cands[:8])
    if learn_sim:
        engine.learning = {}
    elapsed = time.time() - start
    tot = [0] * 9
    print(f"[{label}] n={len(cases)} {elapsed:.1f}s")
    for key in sorted(agg):
        a = agg[key]
        print(f"  {key}: n={a[0]} top1={a[1]} top3={a[2]} "
              f"top5={a[3]} top16={a[4]} "
              f"partialTop1={a[5]} "
              f"partialAboveBestFull={a[6]} "
              f"partialAboveFull={a[7]} "
              f"partialTop8={a[8]}")
        for j in range(9):
            tot[j] += a[j]
    print(f"  TOTAL: n={tot[0]} top1={tot[1]} top3={tot[2]} "
          f"top5={tot[3]} top16={tot[4]} "
          f"partialTop1={tot[5]} "
          f"partialAboveBestFull={tot[6]} "
          f"partialAboveFull={tot[7]} "
          f"partialTop8={tot[8]}")
    return tot


def run_misinput(engine, cases, label):
    """Garbage-head rate for shuangpin-code buffers:
    top candidate is a full-consumed composition of
    3+ chars that no exact/initials/mixed word lane
    produced (beam/corrected invention), vs honest
    head (prefix commit, short word, span word) vs
    raw-buffer fallback."""
    agg = defaultdict(lambda: [0, 0, 0, 0])
    start = time.time()
    for buf, _text, stratum in cases:
        cands = engine.candidates(buf)
        texts = [t for t, _s, _c in cands]
        assert len(texts) == len(set(texts)), \
            f"duplicate candidates for {buf}: {texts[:16]}"
        top, _score, consumed = cands[0]
        span = {w for w, *_ in engine.span_words(buf)}
        a = agg[stratum]
        a[0] += 1
        if top == buf:
            a[3] += 1
        elif consumed == len(buf) and len(top) >= 3 \
                and top not in span:
            a[1] += 1
        else:
            a[2] += 1
    elapsed = time.time() - start
    tot = [0] * 4
    print(f"[{label}] n={len(cases)} {elapsed:.1f}s")
    for key in sorted(agg):
        a = agg[key]
        print(f"  {key}: n={a[0]} garbage={a[1]} "
              f"honest={a[2]} raw={a[3]}")
        for j in range(4):
            tot[j] += a[j]
    print(f"  TOTAL: n={tot[0]} garbage={tot[1]} "
          f"honest={tot[2]} raw={tot[3]}")
    return tot


def run_enmixed(engine, cases, label):
    """Position contract: whole-buffer English (common
    set, word list, casing words) and mixed candidate
    sit second (rank 1; rank 0 only when no Chinese
    candidate precedes -- a Chinese collision keeps
    the Chinese first candidate, space commits it),
    incomplete tails stay out of the top 5."""
    agg = defaultdict(lambda: [0, 0])
    start = time.time()
    for buf, text, stratum in cases:
        cands = engine.candidates(buf)
        texts = [t for t, _s, _c in cands]
        assert len(texts) == len(set(texts)), \
            f"duplicate candidates for {buf}: {texts[:16]}"
        rank = texts.index(text) if text in texts else 999
        if stratum in ("common-whole", "whole-list",
                       "whole-casing"):
            ok = rank <= 1 and (
                rank == 0 or not texts[0].isascii())
        elif stratum.startswith("mixed"):
            ok = rank <= 2
        else:  # incomplete-tail
            ok = rank >= 5
        a = agg[stratum]
        a[0] += 1
        a[1] += ok
    elapsed = time.time() - start
    tot = [0, 0]
    print(f"[{label}] n={len(cases)} {elapsed:.1f}s")
    for key in sorted(agg):
        a = agg[key]
        print(f"  {key}: n={a[0]} pass={a[1]}")
        tot[0] += a[0]
        tot[1] += a[1]
    print(f"  TOTAL: n={tot[0]} pass={tot[1]}")
    return tot


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    half = "all"
    only = None
    for a in sys.argv[1:]:
        if a.startswith("--half="):
            half = a.split("=", 1)[1]
        if a.startswith("--class="):
            only = a.split("=", 1)[1]
    db_path = args[0] if args else os.path.join(
        ROOT, "Keyboard", "unified_dict.db")
    module = load_module()
    engine = module.QuanpinEngine(db_path)
    if os.environ.get("QP_GRAM", "1") != "0" \
            and engine.gram.data is None:
        print("ERROR: gram table missing (QP_GRAM_FILE="
              + os.environ.get("QP_GRAM_FILE", "<default>")
              + "); audit numbers without gram are not "
              "comparable -- set QP_GRAM=0 for an "
              "explicit no-gram baseline")
        sys.exit(2)
    if not hasattr(engine, "learning"):
        engine.learning = {}
    sets = build(db_path)
    empty = []
    for name, cases in sets.items():
        if only and name != only:
            continue
        if not cases:
            # An empty class silently passing is how a
            # whole input class went unmeasured; alarm
            # and fail the run (e.g. addon classes on
            # the base dictionary need the merged DB).
            print(f"WARNING: class {name} is EMPTY -- "
                  "not measured")
            empty.append(name)
            continue
        fit, test = split(cases)
        if name == "sp-misinput":
            if half in ("fit", "all"):
                run_misinput(engine, fit, f"{name} fit")
            if half in ("test", "all"):
                run_misinput(engine, test, f"{name} test")
            continue
        if name == "en-mixed":
            if half in ("fit", "all"):
                run_enmixed(engine, fit, f"{name} fit")
            if half in ("test", "all"):
                run_enmixed(engine, test, f"{name} test")
            continue
        if half in ("fit", "all"):
            run(engine, fit, f"{name} fit")
            if name in ("exact-vs-prefix", "full-vs-partial"):
                run(engine, fit, f"{name}+learned-char fit",
                    learn_sim=True)
        if half in ("test", "all"):
            run(engine, test, f"{name} test")
            if name in ("exact-vs-prefix", "full-vs-partial"):
                run(engine, test, f"{name}+learned-char test",
                    learn_sim=True)
    if empty:
        print("ERROR: empty classes: " + ", ".join(empty))
        sys.exit(3)


if __name__ == "__main__":
    main()
