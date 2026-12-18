#!/usr/bin/env python3
"""Build the symbol addon pack (natural-symbols, kind=addon).

Typing a symbol's Chinese name offers the symbol itself as a
candidate （摄氏度 -> ℃/°C, 平方米 -> ㎡/m², 大于等于 -> ≥).
No symbol list is hand-written here; every (name, symbol) pair
comes from a downloaded open source:

1. rime-ice (雾凇拼音， GPL-3.0) opencc/others.txt -- the
   name -> symbol mapping rime itself uses for its OpenCC
   candidate filter. Sections used: 数学 / 单位 / 笔画标点 /
   音乐 / 键盘符号 (other sections are names, dates, radicals
   and jokes, not symbols). First response after the name is
   the primary symbol, the rest are alternates.
2. Unicode CLDR zh annotations (Unicode License v3) --
   characters in Unicode symbol categories (Sm/Sc/Sk/So,
   below U+3000 so emoji pictographs stay out) with their
   Chinese names; this is where 箭头 -> →, 人民币 -> ¥,
   美元 -> $, 欧元 -> € come from. The tts name outranks
   keyword names.
3. rime-ice symbols_v.yaml -- the v-mode category table.
   Category labels from its vhelp index （星号/箭头/货币/
   单位/数学/几何/方块/符号/标点） become names for every
   symbol in the category, in table order, at lower
   priority than a name-specific row. This is where
   星号 -> ★ comes from (CLDR has no zh name for ★).
   The same table supplies compatibility equivalents: a
   single character whose NFKC form equals a mapped
   symbol's NFKC form is offered under the same name
   (°C -> ℃, °F -> ℉, m² -> ㎡), so the composed unit
   glyphs users expect appear next to the source spelling.

Pinyin for a name comes from the unified dictionary
(rime-ice derived, same source as the base pack): the
whole-word reading when present, else each character's
best single-char reading. Names with no reading are
dropped and counted, never guessed. Shuangpin codes are
the natural-code conversion of that pinyin (build_dict.
convert), all variants, exactly like base-pack rows.

Rows are dual-key addon rows: upserts [code, symbol, score]
plus dual [code, symbol, pinyin, initials], so one pack
serves shuangpin (code) and quanpin/jianpin (pinyin/
initials) through the existing addon channel -- no new
kind, no bundled data, App「更新词库」downloads it like
every other addon. Stored score is source priority in the
addon band (8100-9200); Engine.frequencyScore maps a
non-Han overlay row to the neutral floor plus a small
priority offset, so symbols sit just behind the name word
itself instead of flattening to one tie.

Usage:
    python3 tools/build_symbol_addon.py [--version 2026.12.18.1]
        [--unified-db ~/workspace/quanpin-keyboard/Keyboard/unified_dict.db]
        [--output-dir dict-src]

Sources are cached in dict-src/symbols/ (gitignored) and
re-downloaded only when missing; delete to refresh.
"""
import argparse
import collections
import hashlib
import json
import os
import re
import sqlite3
import sys
import unicodedata
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_dict import convert  # natural-code conversion

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCES = {
    "others.txt":
        "https://raw.githubusercontent.com/iDvel/rime-ice/main/opencc/others.txt",
    "symbols_v.yaml":
        "https://raw.githubusercontent.com/iDvel/rime-ice/main/symbols_v.yaml",
    "cldr-zh-annotations.json":
        "https://raw.githubusercontent.com/unicode-org/cldr-json/main/"
        "cldr-json/cldr-annotations-full/annotations/zh/annotations.json",
}
OTHERS_SECTIONS = {"数学", "单位", "笔画标点", "音乐", "键盘符号"}
# v-mode categories whose label is a name users type for the
# symbols themselves. Editorial choice of categories only;
# labels and symbol order come from the source table.
CATEGORY_CODES = ["vxh", "vjt", "vhb", "vdw", "vsx",
                  "vjh", "vfk", "vfh", "vbd"]
CATEGORY_CAP = 60
HAN_RE = re.compile(r"^[\u3400-\u4dbf\u4e00-\u9fff]+$")
HAS_HAN_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff]")

# Stored-score priority bands (addon band 8100-9200).
SCORE_OTHERS_PRIMARY = 8650
SCORE_OTHERS_ALT = 8620
SCORE_CLDR_TTS = 8640
SCORE_CLDR_NAME = 8610
SCORE_NFKC_EQUIV = 8630
# Category order is curated common-first, so it outranks
# CLDR keyword names （箭头 as a keyword on every arrow)
# but not a name-specific primary symbol.
SCORE_CATEGORY = 8635  # minus position in the category


def fetch_sources(cache_dir):
    os.makedirs(cache_dir, exist_ok=True)
    paths = {}
    for name, url in SOURCES.items():
        path = os.path.join(cache_dir, name)
        if not os.path.exists(path):
            print(f"download {url}")
            with urllib.request.urlopen(url) as r, \
                    open(path, "wb") as f:
                f.write(r.read())
        paths[name] = path
    return paths


def usable_symbol(symbol):
    """A candidate symbol: non-empty, no Han (those are words
    the base dictionary already offers), no whitespace."""
    return bool(symbol) and not HAS_HAN_RE.search(symbol) \
        and not any(ch.isspace() for ch in symbol)


def parse_others(path, add, stats):
    section = None
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if "\t" not in line:
                continue
            name, responses = line.split("\t", 1)
            if name.startswith("----------"):
                label = name.strip("-")
                section = label if label in OTHERS_SECTIONS else None
                continue
            if section is None or not HAN_RE.match(name):
                continue
            symbols = [s for s in responses.split(" ")
                       if s and s != name and usable_symbol(s)]
            for i, symbol in enumerate(symbols):
                add(name, symbol,
                    SCORE_OTHERS_PRIMARY if i == 0
                    else SCORE_OTHERS_ALT - i)
                stats["others"] += 1


def parse_cldr(path, add, stats):
    with open(path, encoding="utf-8") as f:
        annotations = json.load(f)["annotations"]["annotations"]
    for char, names in annotations.items():
        if len(char) != 1 or ord(char) >= 0x3000:
            continue
        if not unicodedata.category(char).startswith("S"):
            continue
        if not usable_symbol(char):
            continue
        for name in names.get("tts", []):
            if len(name) >= 2 and HAN_RE.match(name):
                add(name, char, SCORE_CLDR_TTS)
                stats["cldr"] += 1
        for name in names.get("default", []):
            if len(name) >= 2 and HAN_RE.match(name):
                add(name, char, SCORE_CLDR_NAME)
                stats["cldr"] += 1


def parse_symbols_v(path):
    """Return (labels, categories): vhelp label per code and
    the symbol list per code, in source order."""
    labels = {}
    categories = {}
    with open(path, encoding="utf-8") as f:
        text = f.read()
    for code, label in re.findall(
            r'"(v[a-z0-9]+)\(([^)]+)\)"', text):
        labels.setdefault(code, label)
    for match in re.finditer(
            r"^\s*'(v[a-z0-9]+)':\s*\[(.*)\]\s*$",
            text, re.M):
        code, body = match.group(1), match.group(2)
        symbols = []
        for item in body.split(","):
            item = item.strip().strip("'\"")
            if item and usable_symbol(item):
                symbols.append(item)
        if symbols:
            categories[code] = symbols
    return labels, categories


def add_categories(labels, categories, add, stats):
    for code in CATEGORY_CODES:
        label = labels.get(code)
        if not label or not HAN_RE.match(label):
            continue
        for i, symbol in enumerate(
                categories.get(code, [])[:CATEGORY_CAP]):
            add(label, symbol, SCORE_CATEGORY - i)
            stats["category"] += 1


def add_nfkc_equivalents(categories, pairs, add, stats):
    """°C -> ℃: single chars from the v-mode table whose
    NFKC form equals a mapped symbol's NFKC form."""
    by_nfkc = collections.defaultdict(set)
    for symbols in categories.values():
        for symbol in symbols:
            if len(symbol) == 1:
                by_nfkc[unicodedata.normalize("NFKC", symbol)] \
                    .add(symbol)
    for (name, symbol) in list(pairs):
        for equiv in by_nfkc.get(
                unicodedata.normalize("NFKC", symbol), ()):
            if equiv != symbol:
                add(name, equiv, SCORE_NFKC_EQUIV)
                stats["nfkc"] += 1


def load_pinyin(db_path):
    con = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    word_best = {}
    char_best = {}
    for word, score, pinyin in con.execute(
            "SELECT word, score, pinyin FROM entries "
            "WHERE pinyin IS NOT NULL"):
        if word not in word_best or score > word_best[word][0]:
            word_best[word] = (score, pinyin)
        if len(word) == 1 and " " not in pinyin:
            if word not in char_best \
                    or score > char_best[word][0]:
                char_best[word] = (score, pinyin)
    con.close()
    return word_best, char_best


def pinyin_of(name, word_best, char_best):
    if name in word_best:
        return word_best[name][1]
    syllables = []
    for ch in name:
        if ch not in char_best:
            return None
        syllables.append(char_best[ch][1])
    return " ".join(syllables)


def code_variants(pinyin):
    codes = {""}
    for syllable in pinyin.split():
        variants = convert(syllable)
        if not variants:
            return []
        codes = {c + v for c in codes for v in variants}
        if len(codes) > 16:
            break
    return sorted(codes)


def main():
    parser = argparse.ArgumentParser(
        description=__doc__.splitlines()[0])
    parser.add_argument("--version", default="2026.12.18.1")
    parser.add_argument(
        "--unified-db",
        default=os.path.expanduser(
            "~/workspace/quanpin-keyboard/Keyboard/unified_dict.db"))
    parser.add_argument("--output-dir",
                        default=os.path.join(ROOT, "dict-src"))
    args = parser.parse_args()

    paths = fetch_sources(
        os.path.join(ROOT, "dict-src", "symbols"))
    stats = collections.Counter()
    pairs = {}  # (name, symbol) -> best stored score

    def add(name, symbol, score):
        key = (name, symbol)
        if score > pairs.get(key, -1):
            pairs[key] = score

    parse_others(paths["others.txt"], add, stats)
    parse_cldr(paths["cldr-zh-annotations.json"], add, stats)
    labels, categories = parse_symbols_v(paths["symbols_v.yaml"])
    add_categories(labels, categories, add, stats)
    add_nfkc_equivalents(categories, pairs, add, stats)

    word_best, char_best = load_pinyin(args.unified_db)
    upserts = []
    dual = []
    names = set()
    for (name, symbol), score in sorted(pairs.items()):
        pinyin = pinyin_of(name, word_best, char_best)
        if pinyin is None:
            stats["no_pinyin"] += 1
            continue
        codes = code_variants(pinyin)
        if not codes:
            stats["no_code"] += 1
            continue
        initials = "".join(s[0] for s in pinyin.split())
        names.add(name)
        for code in codes:
            upserts.append([code, symbol, str(score)])
        # Dual keys only on the canonical code: alias-code
        # rows merge with NULL pinyin/initials, exactly like
        # base-pack alias rows, or quanpin sees the symbol
        # once per shuangpin spelling variant.
        dual.append([codes[0], symbol, pinyin, initials])
    upserts.sort()
    dual.sort()

    payload = {"from": "", "to": args.version,
               "upserts": upserts, "deletes": [], "dual": dual}
    data = json.dumps(payload, ensure_ascii=False,
                      separators=(",", ":")).encode("utf-8")
    os.makedirs(args.output_dir, exist_ok=True)
    out_name = f"natural-symbols-addon-{args.version}.json"
    out_path = os.path.join(args.output_dir, out_name)
    with open(out_path, "wb") as f:
        f.write(data)
    print(f"{out_name}: names={len(names)} pairs={len(pairs)} "
          f"rows={len(upserts)} bytes={len(data)} "
          f"sha256={hashlib.sha256(data).hexdigest()}")
    print("source rows:", dict(stats))
    by_name = collections.defaultdict(list)
    for (name, symbol), score in pairs.items():
        by_name[name].append((score, symbol))
    for sample in ["摄氏度", "华氏度", "平方米", "立方米",
                   "大于等于", "小于等于", "乘号", "箭头",
                   "星号", "人民币", "美元", "欧元", "英镑",
                   "千分号", "千克", "公里", "度"]:
        got = [s for _, s in sorted(
            by_name.get(sample, []), reverse=True)]
        print(f"  {sample}: {' '.join(got) or '(none)'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
