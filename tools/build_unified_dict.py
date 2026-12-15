#!/usr/bin/env python3
"""Build the unified dictionary (one download, both engines).

Source: https://github.com/iDvel/rime-ice (GPL-3.0),
cn_dicts/8105 + cn_dicts/base -- same source and same
weight thresholds as tools/build_dict.py (shuangpin) and
tools/build_quanpin_dict.py (quanpin): 8105 single chars
keep everything, base words weight >= 1000.

One row per (pinyin, word) carrying every key both
engines need, all derived at build time from the source
pinyin (no runtime transcoding either way):

    entries(code, word, score, pinyin, initials)

- code: natural-code shuangpin, 2 letters per syllable.
  The shuangpin engine's existing
  SELECT ... WHERE code = ? queries work unchanged.
- pinyin: space-separated syllables, exactly as the
  source spells them (quanpin exact / tail lanes).
- initials: one letter per syllable, zh/ch/sh collapsed
  to z/c/s (quanpin jianpin / mixed lanes).
- score: int(log10(weight + 1) * 1000) from the source
  weight, then wordfreq-rescored in place by
  tools/rescore_dict.py (2+ char words blended toward
  real frequency, polyphone deficits and alias rows kept
  in sync) -- the same ranking scale the shipped
  natural-standard 2026.12.14.1 used. Requires
  wordfreq==3.1.1 in the build environment; the build
  fails loudly without it rather than shipping raw
  rime-ice scores.

Multi-code variants (zero-initial alias spellings such
as ai -> al, jqxy u/v): the main row carries the
canonical code; each extra code gets an alias row with
the same word/score and NULL pinyin/initials, so the
shuangpin alias habit keeps working while quanpin
queries (pinyin = ? / initials = ?) never see
duplicates. Addon overlay rows inserted by the app
(INSERT INTO entries (code, word, score)) likewise land
with NULL pinyin/initials and stay shuangpin-only until
dual-key addon packages exist.

Indexes: idx_code_word (code, score DESC, word) --
shuangpin hot path, covering as before;
idx_qp_pinyin (pinyin, score DESC) and
idx_qp_initials (initials, score DESC) -- quanpin;
word/pinyin come from a rowid lookup on the LIMITed
result (measured no slower offline, saves ~5MB);
idx_word (word, score DESC) -- both (word lookups;
shipped so Engine.ensureWordIndex is a no-op instead
of building it synchronously on first keyboard open).

The .dict.yaml sources live in dict-src/ (gitignored,
downloaded by build_quanpin_dict.ensure_source). The
.db itself is not committed; it replaces the
natural-standard base in the existing catalog at
https://jtcdm.xyz/shuangpin/manifest.json (same entry,
same download flow -- the old shuangpin app reads the
code column exactly as before).
"""
import math
import os
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_dict import convert
from build_quanpin_dict import initial_of, load
from rescore_dict import rescore_connection

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Keyboard", "unified_dict.db")


def code_variants(syllables):
    """All natural-code spellings for a syllable sequence.

    Same cartesian expansion as build_dict.py (cap 16);
    first variant is the canonical one (sorted for
    determinism, preferring the classic zero-initial
    spelling over the final-key alias).
    """
    code_sets = [convert(s) for s in syllables]
    if any(not cs for cs in code_sets):
        return []
    codes = {""}
    for cs in code_sets:
        codes = {c + x for c in codes for x in cs}
        if len(codes) > 16:
            break
    return sorted(codes)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else OUT
    # (pinyin, word) -> (initials, score, [codes])
    entries = {}
    for word, syllables, weight in load("8105", 0) + load("base", 1000):
        pinyin = " ".join(syllables)
        initials = "".join(initial_of(s) for s in syllables)
        score = int(math.log10(weight + 1) * 1000)
        key = (pinyin, word)
        if key in entries and entries[key][1] >= score:
            continue
        codes = code_variants(syllables)
        if not codes:
            continue
        entries[key] = (initials, score, codes)

    rows = []
    alias_rows = 0
    for (pinyin, word), (initials, score, codes) in entries.items():
        rows.append((codes[0], word, score, pinyin, initials))
        for alias in codes[1:]:
            rows.append((alias, word, score, None, None))
            alias_rows += 1

    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    if os.path.exists(out):
        os.remove(out)
    db = sqlite3.connect(out)
    # Larger pages: fewer b-tree interior pages for a
    # read-only, mmap-served dictionary on device.
    db.execute("PRAGMA page_size = 16384")
    db.execute(
        "CREATE TABLE entries (code TEXT NOT NULL, "
        "word TEXT NOT NULL, score INTEGER NOT NULL, "
        "pinyin TEXT, initials TEXT)"
    )
    db.executemany("INSERT INTO entries VALUES (?, ?, ?, ?, ?)", rows)
    db.commit()
    # Wordfreq rescore before indexing, so the score-ordered
    # indexes are built once on final scores.
    _, rescored, changed = rescore_connection(db)
    db.execute(
        "CREATE INDEX idx_code_word "
        "ON entries (code, score DESC, word)"
    )
    db.execute(
        "CREATE INDEX idx_qp_pinyin "
        "ON entries (pinyin, score DESC)"
    )
    db.execute(
        "CREATE INDEX idx_qp_initials "
        "ON entries (initials, score DESC)"
    )
    db.execute("CREATE INDEX idx_word ON entries (word, score DESC)")
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(
        f"entries={len(entries)} alias_rows={alias_rows} "
        f"rows={len(rows)} words_rescored={rescored} "
        f"rows_changed={changed} "
        f"db_bytes={os.path.getsize(out)} out={out}"
    )


if __name__ == "__main__":
    sys.exit(main())
