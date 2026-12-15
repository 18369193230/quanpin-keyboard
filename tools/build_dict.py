#!/usr/bin/env python3
"""Build dict.db for the keyboard extension from rime-ice dictionaries.

Source: https://github.com/iDvel/rime-ice (GPL-3.0), cn_dicts/8105 + base.
Each entry's full pinyin is converted to natural-code double pinyin codes.
Zero-initial syllables get both the classic spelling (ai/an/ou/en/ei/ao)
and the final-key spelling (al/aj/ob/ef/ez/ak) so either habit works.
"""
import math
import os
import re
import sqlite3
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "dict-src")
OUT = os.path.join(ROOT, "Keyboard", "dict.db")

RULES = [
    (r"iu$", "Q"), (r"[iu]a$", "W"), (r"[uv]an$", "R"), (r"[uv]e$", "T"),
    (r"ing$|uai$", "Y"), (r"^sh", "U"), (r"^ch", "I"), (r"^zh", "V"),
    (r"uo$", "O"), (r"[uv]n$", "P"), (r"(.)i?ong$", r"\1S"),
    (r"[iu]ang$", "D"), (r"(.)en$", r"\1F"), (r"(.)eng$", r"\1G"),
    (r"(.)ang$", r"\1H"), (r"ian$", "M"), (r"(.)an$", r"\1J"),
    (r"iao$", "C"), (r"(.)ao$", r"\1K"), (r"(.)ai$", r"\1L"),
    (r"(.)ei$", r"\1Z"), (r"ie$", "X"), (r"ui$", "V"),
    (r"(.)ou$", r"\1B"), (r"in$", "N"),
]
ZERO_ALIAS = {"ai": "al", "an": "aj", "ou": "ob", "en": "ef", "ei": "ez", "ao": "ak"}


def convert(syllable):
    variants = {syllable}
    if re.match(r"^[jqxy]u$", syllable):
        variants.add(syllable[0] + "v")
    out = set()
    for v in variants:
        x = v
        if re.match(r"^[aoe](ng)?$", x):
            x = re.sub(r"^([aoe])(ng)?$", r"\1\1\2", x)
        for pat, rep in RULES:
            x = re.sub(pat, rep, x)
        out.add(x.lower())
    if syllable in ZERO_ALIAS:
        out.add(ZERO_ALIAS[syllable])
    return {c for c in out if len(c) == 2 and c.isalpha()}


def load(name, min_weight):
    rows = []
    with open(os.path.join(SRC, f"{name}.dict.yaml"), encoding="utf-8") as f:
        for line in f:
            if line.startswith("#") or "\t" not in line:
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3:
                continue
            word, pinyin = parts[0], parts[1]
            try:
                weight = float(parts[2])
            except ValueError:
                continue
            if weight < min_weight:
                continue
            if not all("\u4e00" <= ch <= "\u9fff" for ch in word):
                continue
            if len(word) > 8:
                continue
            rows.append((word, pinyin.split(), weight))
    return rows


def main():
    # Default: bundled dictionary. --cloud OUT: larger dictionary hosted
    # for in-keyboard cloud import (8105 + base>=100 + ext).
    cloud_out = None
    if len(sys.argv) > 2 and sys.argv[1] == "--cloud":
        cloud_out = sys.argv[2]
    entries = {}
    if cloud_out:
        sources = load("8105", 0) + load("base", 100) + load("ext", 0)
    else:
        # 8105 single chars: keep everything; base words: weight >= 1000.
        sources = load("8105", 0) + load("base", 1000)
    for word, syllables, weight in sources:
        code_sets = [convert(s) for s in syllables]
        if any(not cs for cs in code_sets):
            continue
        codes = {""}
        for cs in code_sets:
            codes = {c + x for c in codes for x in cs}
            if len(codes) > 16:
                break
        score = int(math.log10(weight + 1) * 1000)
        for code in codes:
            key = (code, word)
            if key not in entries or entries[key] < score:
                entries[key] = score
    out = cloud_out or OUT
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    if os.path.exists(out):
        os.remove(out)
    db = sqlite3.connect(out)
    db.execute("CREATE TABLE entries (code TEXT NOT NULL, word TEXT NOT NULL, score INTEGER NOT NULL)")
    db.executemany(
        "INSERT INTO entries VALUES (?, ?, ?)",
        [(code, word, score) for (code, word), score in entries.items()],
    )
    db.execute("CREATE INDEX idx_code_word ON entries (code, score DESC, word)")
    db.execute("CREATE INDEX idx_word ON entries (word, score DESC)")
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"entries={len(entries)} db_bytes={os.path.getsize(out)}")


if __name__ == "__main__":
    sys.exit(main())
