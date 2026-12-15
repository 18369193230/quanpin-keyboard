#!/usr/bin/env python3
"""Build dual-key (shuangpin + quanpin) addon packages from code-only addons.

Background: the unified dictionary entries(code, word, score, pinyin, initials)
is queried by shuangpin via `code` and by quanpin via `pinyin`/`initials`.
Legacy addon JSONs only carry upserts [[code, word, score], ...]; merging them
with INSERT (code, word, score) wipes pinyin/initials to NULL, so quanpin can
no longer find those words (e.g. adult addon "不是" buui overwrote the base row
and quanpin bu'shi lost 不是).

This script emits, per input addon, a new JSON that old apps can still merge
(they ignore the unknown `dual` key) and new apps can use to restore the
quanpin keys:

    {from: <old to>, to: <new version>, upserts: <original rows verbatim>,
     deletes: [], dual: [[code, word, pinyin, initials], ...]}

`to` is the old version with its last numeric segment incremented by 1
(e.g. 2026.12.09.3 -> 2026.12.09.4). Output file name is
natural-<name>-addon-<new version>.json, where <name> is parsed from the
input file name natural-<name>-addon[-<version>].json.

Pinyin sources (no word list is invented here, and pinyin is NEVER derived
backwards from the shuangpin code):
  1. Reverse lookup by word in the unified dictionary
     (雾凇拼音 rime-ice derived; pinyin/initials columns). For polyphonic
     words, the reading whose natural-code (see convert() in build_dict.py,
     same directory) equals the addon code wins; the unified row's own `code`
     column also counts as a match (zero-initial readings such as en/eng,
     whose codes ef/eg convert() alone does not produce). If no reading
     matches the code, the highest-score reading is used and counted.
     Zero-initial alias rows (pinyin IS NULL) are skipped.
  2. Words absent from the unified dictionary are filled in with the
     pypinyin library's bundled pinyin data (Style.NORMAL: ü written v,
     e.g. lv/nv/lve, and u after j/q/x/y, e.g. ju — same spelling as the
     unified dictionary). initials = first letter of each syllable
     (zh/ch/sh therefore fold to z/c/s), matching the unified dictionary
     (verified: initials == ''.join(s[0] for s in pinyin.split()) for all
     248331 non-NULL rows of unified_dict.db at build time).

A dual row is only emitted when the pinyin syllable count equals the word
length. Non-Han words / words pypinyin cannot pronounce are left out of
`dual` and counted as uncovered.

Usage:
    python3 build_addon_dual.py [--input-dir /tmp/addons]
        [--unified-db Keyboard/unified_dict.db] [--output-dir /tmp/addons_dual]

Defaults: input /tmp/addons, output /tmp/addons_dual, unified db at
<repo>/Keyboard/unified_dict.db. Prints per-package coverage. This script
only writes local files: it does not upload, touch any manifest, or commit.
"""
import argparse
import collections
import hashlib
import json
import os
import re
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_dict import convert  # natural-code conversion, see build_dict.py

from pypinyin import Style, lazy_pinyin

HAN_RE = re.compile(r"^[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff"
                    r"\U00020000-\U0002fa1f]+$")
SYLLABLE_RE = re.compile(r"^[a-z]+$")
INPUT_NAME_RE = re.compile(r"^natural-(.+)-addon(?:-[0-9.]+)?\.json$")

_convert_cache = {}


def convert_cached(syllable):
    if syllable not in _convert_cache:
        _convert_cache[syllable] = convert(syllable)
    return _convert_cache[syllable]


_codes_cache = {}


def natural_codes(pinyin):
    """All natural-code spellings of a space-separated pinyin string."""
    if pinyin not in _codes_cache:
        codes = {""}
        for syllable in pinyin.split():
            variants = convert_cached(syllable)
            if not variants:
                codes = set()
                break
            codes = {c + v for c in codes for v in variants}
        _codes_cache[pinyin] = codes
    return _codes_cache[pinyin]


def load_unified(db_path):
    """word -> list of (pinyin, initials, best_score, {row codes}), score desc.

    Rows with pinyin IS NULL (zero-initial / jqxy-v alias rows) are skipped.
    Readings are deduplicated by pinyin, keeping the highest score and every
    row code that carried that reading.
    """
    con = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    by_word = {}
    for code, word, score, pinyin, initials in con.execute(
            "SELECT code, word, score, pinyin, initials FROM entries "
            "WHERE pinyin IS NOT NULL"):
        readings = by_word.setdefault(word, {})
        entry = readings.get(pinyin)
        if entry is None:
            readings[pinyin] = [initials, score, {code}]
        else:
            entry[1] = max(entry[1], score)
            entry[2].add(code)
    con.close()
    return {
        word: sorted(
            ((pinyin, initials, score, codes)
             for pinyin, (initials, score, codes) in readings.items()),
            key=lambda r: -r[2])
        for word, readings in by_word.items()
    }


def bump_version(version):
    parts = version.split(".")
    parts[-1] = str(int(parts[-1]) + 1)
    return ".".join(parts)


def dual_row(code, word, unified, stats):
    """Return [code, word, pinyin, initials] or None; update stats counters."""
    readings = unified.get(word)
    if readings:
        chosen = None
        source = "unified_fallback_top_score"
        for pinyin, initials, _score, row_codes in readings:
            if code in row_codes or code in natural_codes(pinyin):
                chosen = (pinyin, initials)
                source = "unified_code_match"
                break
        if chosen is None:
            chosen = (readings[0][0], readings[0][1])
        pinyin, initials = chosen
    else:
        if not HAN_RE.match(word):
            stats["uncovered_non_han"] += 1
            return None
        syllables = lazy_pinyin(word, style=Style.NORMAL)
        if (len(syllables) != len(word)
                or not all(SYLLABLE_RE.match(s) for s in syllables)):
            stats["uncovered_pypinyin_failed"] += 1
            return None
        pinyin = " ".join(syllables)
        initials = "".join(s[0] for s in syllables)
        source = "pypinyin"
    if len(pinyin.split()) != len(word):
        stats["syllable_count_mismatch"] += 1
        return None
    stats[source] += 1
    return [code, word, pinyin, initials]


def build_one(path, unified, output_dir):
    with open(path, encoding="utf-8") as f:
        addon = json.load(f)
    name = INPUT_NAME_RE.match(os.path.basename(path)).group(1)
    old_to = addon["to"]
    new_to = bump_version(old_to)
    stats = collections.Counter()
    dual = []
    for code, word, _score in addon["upserts"]:
        row = dual_row(code, word, unified, stats)
        if row is not None:
            dual.append(row)
    out = {
        "from": old_to,
        "to": new_to,
        "upserts": addon["upserts"],  # original three-column rows, verbatim
        "deletes": [],
        "dual": dual,
    }
    out_name = f"natural-{name}-addon-{new_to}.json"
    out_path = os.path.join(output_dir, out_name)
    payload = json.dumps(out, ensure_ascii=False,
                         separators=(",", ":")).encode("utf-8")
    with open(out_path, "wb") as f:
        f.write(payload)
    total = len(addon["upserts"])
    unified_n = stats["unified_code_match"] + stats["unified_fallback_top_score"]
    print(f"{out_name}: {old_to} -> {new_to}, rows={total}, dual={len(dual)} "
          f"({len(dual) / total:.2%}), unified={unified_n} "
          f"({unified_n / total:.2%}; code-match={stats['unified_code_match']}, "
          f"fallback-top-score={stats['unified_fallback_top_score']}), "
          f"pypinyin={stats['pypinyin']} ({stats['pypinyin'] / total:.2%}), "
          f"uncovered={total - len(dual)} "
          f"(non-han={stats['uncovered_non_han']}, "
          f"pypinyin-failed={stats['uncovered_pypinyin_failed']}, "
          f"syllable-mismatch={stats['syllable_count_mismatch']}), "
          f"bytes={len(payload)}, sha256={hashlib.sha256(payload).hexdigest()}")
    return out_path


def main():
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--input-dir", default="/tmp/addons")
    parser.add_argument("--unified-db",
                        default=os.path.join(repo, "Keyboard", "unified_dict.db"))
    parser.add_argument("--output-dir", default="/tmp/addons_dual")
    args = parser.parse_args()

    unified = load_unified(args.unified_db)
    print(f"unified words with pinyin: {len(unified)}")
    os.makedirs(args.output_dir, exist_ok=True)
    inputs = sorted(
        os.path.join(args.input_dir, fn) for fn in os.listdir(args.input_dir)
        if INPUT_NAME_RE.match(fn))
    if not inputs:
        print(f"no natural-*-addon*.json in {args.input_dir}", file=sys.stderr)
        return 1
    for path in inputs:
        build_one(path, unified, args.output_dir)
    return 0


if __name__ == "__main__":
    sys.exit(main())
