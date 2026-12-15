#!/usr/bin/env python3
"""Build qp_dict.db (full-pinyin dictionary) for the keyboard.

Source: https://github.com/iDvel/rime-ice (GPL-3.0),
cn_dicts/8105 + cn_dicts/base -- the same source and the
same weight thresholds as tools/build_dict.py (8105 single
chars keep everything, base words weight >= 1000).

Unlike build_dict.py nothing is transcoded: each entry's
pinyin is stored exactly as the source spells it (space
separated syllables), because the quanpin engine matches
typed full pinyin / initials / mixed input against the
syllables themselves. The initials column is one letter
per syllable (zh/ch/sh collapse to z/c/s, zero-initial
syllables use their first letter), which is what makes
jianpin (nh, zssm) and ping/qiao-she mixed typing work
with a single indexed lookup.

Schema: entries(pinyin, initials, word, score) with
indexes on (pinyin, score DESC) and (initials, score DESC).
score = int(log10(weight + 1) * 1000), same scale as the
shuangpin dictionary.

The .dict.yaml sources are downloaded into dict-src/
(gitignored) when missing. qp_dict.db itself is not
committed (see .gitignore); dictionary delivery to the
device is a separate step, like dict.db.
"""
import math
import os
import sqlite3
import sys
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "dict-src")
OUT = os.path.join(ROOT, "Keyboard", "qp_dict.db")
BASE_URL = "https://raw.githubusercontent.com/iDvel/rime-ice/main/cn_dicts"


def ensure_source(name):
    path = os.path.join(SRC, f"{name}.dict.yaml")
    if os.path.exists(path) and os.path.getsize(path) > 0:
        return path
    os.makedirs(SRC, exist_ok=True)
    url = f"{BASE_URL}/{name}.dict.yaml"
    print(f"downloading {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "quanpin-dict-build"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        data = resp.read()
    with open(path, "wb") as f:
        f.write(data)
    print(f"  {len(data)} bytes -> {path}")
    return path


def initial_of(syllable):
    # One letter per syllable: zh/ch/sh -> z/c/s so that
    # zssm and zhssm-style habits both resolve through the
    # same initials key; zero-initial syllables (ai, en,
    # ou...) key on their first letter.
    return syllable[0]


def load(name, min_weight):
    rows = []
    with open(ensure_source(name), encoding="utf-8") as f:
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
            syllables = pinyin.split()
            if len(syllables) != len(word):
                continue
            if not all(s.isalpha() and s.islower() for s in syllables):
                continue
            rows.append((word, syllables, weight))
    return rows


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else OUT
    entries = {}
    for word, syllables, weight in load("8105", 0) + load("base", 1000):
        pinyin = " ".join(syllables)
        initials = "".join(initial_of(s) for s in syllables)
        score = int(math.log10(weight + 1) * 1000)
        key = (pinyin, word)
        if key not in entries or entries[key][1] < score:
            entries[key] = (initials, score)
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    if os.path.exists(out):
        os.remove(out)
    db = sqlite3.connect(out)
    db.execute(
        "CREATE TABLE entries (pinyin TEXT NOT NULL, "
        "initials TEXT NOT NULL, word TEXT NOT NULL, "
        "score INTEGER NOT NULL)"
    )
    db.executemany(
        "INSERT INTO entries VALUES (?, ?, ?, ?)",
        [
            (pinyin, initials, word, score)
            for (pinyin, word), (initials, score) in entries.items()
        ],
    )
    db.execute(
        "CREATE INDEX idx_qp_pinyin ON entries (pinyin, score DESC, word)"
    )
    db.execute(
        "CREATE INDEX idx_qp_initials ON entries (initials, score DESC, word)"
    )
    db.execute("CREATE INDEX idx_qp_word ON entries (word, score DESC)")
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"entries={len(entries)} db_bytes={os.path.getsize(out)} out={out}")


if __name__ == "__main__":
    sys.exit(main())
