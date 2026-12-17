#!/usr/bin/env python3
"""Merged-engine parity gate: shuangpin codes decoded to
pinyin, fed to the quanpin mirror (eval_quanpin), scored
on the eval_rank sentence corpus. The decoder mirrors
PinyinDisplay.decodePair in Keyboard/Engine.swift (the
one natural-code table; this is its offline mirror, the
same arrangement eval_quanpin/eval_rank already use).

Usage: eval_merge.py [path/to/unified_dict.db]
Prints top1/top5; compare with eval_rank's shuangpin
caliber before flipping candidate routing. Gram state
is printed and must match the shuangpin side: the
mirror silently runs gram-off when .eval/
wanxiang-gram-v1.bin is absent (worth ~26 top1 here),
so set QP_GRAM_FILE explicitly outside a full checkout.
"""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import eval_quanpin as eq
import eval_rank as er

ZERO_INITIAL = {
    "aa": "a", "ai": "ai", "al": "ai", "an": "an", "aj": "an",
    "ah": "ang", "ao": "ao", "ak": "ao",
    "ee": "e", "ei": "ei", "ez": "ei", "en": "en", "ef": "en",
    "eg": "eng", "er": "er",
    "oo": "o", "ou": "ou", "ob": "ou",
}


def initial_name(key):
    return {"v": "zh", "i": "ch", "u": "sh"}.get(key, key)


def decode_pair(first, second):
    pair = first + second
    if pair in ZERO_INITIAL:
        return ZERO_INITIAL[pair]
    if first in "aeo":
        return pair
    initial = initial_name(first)
    if second == "q":
        final = "iu"
    elif second == "w":
        final = ("a" if initial == "y"
                 else "ia" if first in "jqxld" else "ua")
    elif second == "e":
        final = "e"
    elif second == "r":
        final = "uan"
    elif second == "t":
        final = "ve" if first in "nl" else "ue"
    elif second == "y":
        final = ("uai" if initial in
                 ("g", "k", "h", "zh", "ch", "sh") else "ing")
    elif second == "u":
        final = "u"
    elif second == "i":
        final = "i"
    elif second == "o":
        final = "o" if initial in "wy" or first in "bpmf" else "uo"
    elif second == "p":
        final = "un"
    elif second == "a":
        final = "a"
    elif second == "s":
        final = "iong" if first in "jqx" else "ong"
    elif second == "d":
        final = ("iang" if first in "jqxnl"
                 else "ang" if initial == "y" else "uang")
    elif second == "f":
        final = "en"
    elif second == "g":
        final = "eng"
    elif second == "h":
        final = "ang"
    elif second == "j":
        final = "an"
    elif second == "k":
        final = "ao"
    elif second == "l":
        final = "ai"
    elif second == "z":
        final = "ei"
    elif second == "x":
        final = "e" if initial == "y" else "ie"
    elif second == "c":
        final = "ao" if initial == "y" else "iao"
    elif second == "v":
        # Dictionary pinyin column stores v, not ü
        # (nv/lv/lve; zero ü rows in the consolidated
        # base pack), and QuanpinEngine rejects
        # non-ASCII buffers outright.
        final = ("u" if first in "jqxy"
                 else "v" if first in "nl" else "ui")
    elif second == "b":
        final = "ou"
    elif second == "n":
        final = "in"
    elif second == "m":
        final = "ian"
    else:
        final = second
    return initial + final


def decode(buffer):
    """Code buffer -> (pinyin, boundaries) where
    boundaries maps pinyin offsets to code offsets at
    each syllable edge (odd tail = dangling initial)."""
    parts = []
    boundaries = [(0, 0)]
    pinyin_len = 0
    index = 0
    while index + 1 < len(buffer):
        syllable = decode_pair(buffer[index], buffer[index + 1])
        parts.append(syllable)
        pinyin_len += len(syllable)
        index += 2
        boundaries.append((pinyin_len, index))
    if index < len(buffer):
        tail = initial_name(buffer[index])
        parts.append(tail)
        pinyin_len += len(tail)
        boundaries.append((pinyin_len, index + 1))
    return "".join(parts), boundaries


def main():
    db = sys.argv[1] if len(sys.argv) > 1 else eq.DEFAULT_DB
    _by_code, char_code = er.load_db(db)
    engine = eq.QuanpinEngine(db)
    samples = []
    for text in er.SENTENCES:
        text = text.strip()
        if not text or any(ch not in char_code for ch in text):
            continue
        code = "".join(char_code[ch][0] for ch in text)
        samples.append((code, text))
    started = time.time()
    hit = top5 = 0
    misses = []
    for code, text in samples:
        pinyin, bounds = decode(code)
        texts = [c[0] for c in engine.candidates(
            pinyin,
            boundaries=[b[0] for b in bounds])]
        if texts and texts[0] == text:
            hit += 1
        else:
            misses.append((code, pinyin, text, texts[:5]))
        if text in texts[:5]:
            top5 += 1
    elapsed = time.time() - started
    print(f"gram_on={engine.gram.data is not None} "
          f"merged-path top1 {hit}/{len(samples)} "
          f"top5 {top5}/{len(samples)} "
          f"({elapsed:.1f}s, {elapsed / max(1, len(samples)) * 1000:.0f}ms/sentence offline)")
    for miss in misses[:20]:
        print(" miss", miss)


if __name__ == "__main__":
    main()
