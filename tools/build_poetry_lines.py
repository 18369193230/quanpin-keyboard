#!/usr/bin/env python3
"""Build Keyboard/poetry_lines.txt (poetry next-line association).

Source: https://github.com/chinese-poetry/chinese-poetry (MIT License).
Subset, in priority order (earlier source wins anchor collisions):
  1. mengxue/tangshisanbaishou.json  Tang shi san bai shou (t2s)
  2. mengxue/qianjiashi.json         Qian jia shi (t2s)
  3. ci.song.*.json                  top 600 by rank/ci baidu count
  4. shijing.json                    Shi jing
  5. nalan ci collection
Traditional sources are converted with OpenCC t2s
(pip install --target dict-src/pylibs opencc-python-reimplemented).
Source files are cached under dict-src/poetry/ (gitignored) and
downloaded on first run.

Output: one "anchor<TAB>next" pair per line, sorted by anchor in
UTF-8 byte order so the keyboard can binary-search the memory-mapped
file (same pattern as en_words.txt). For every adjacent segment pair
(S -> N) in a poem, anchors are every suffix of S with length >= 4
(the whole line and its >=4-char tail), so typing the full line or
its last 4+ chars both offer the next line. Segments are split on
punctuation, kept only when all-Han; anchor segment 4..14 chars,
next 3..14. At most 4 next lines per anchor.
"""
import json
import os
import re
import sys
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC_DIR = os.path.join(ROOT, "dict-src", "poetry")
OUT = os.path.join(ROOT, "Keyboard", "poetry_lines.txt")
RAW = "https://raw.githubusercontent.com/chinese-poetry/chinese-poetry/master/"
CI_TOP = 600
MAX_NEXT_PER_ANCHOR = 4

sys.path.insert(0, os.path.join(ROOT, "dict-src", "pylibs"))
try:
    from opencc import OpenCC
    _cc = OpenCC("t2s")

    def t2s(text):
        return _cc.convert(text)
except ImportError:
    def t2s(text):
        raise SystemExit(
            "OpenCC missing: pip install --target dict-src/pylibs "
            "opencc-python-reimplemented")

HAN = re.compile(r"^[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]+$")
SPLIT = re.compile(
    r"[，。；？！、：·…—「」『』《》〈〉“”‘’\"'()（）\[\]【】\s]+")


def fetch(rel_path):
    """Download (once) a repo file into dict-src/poetry/, return path."""
    name = rel_path.replace("/", "_")
    path = os.path.join(SRC_DIR, name)
    if not os.path.exists(path):
        os.makedirs(SRC_DIR, exist_ok=True)
        url = RAW + urllib.parse.quote(rel_path)
        print("download", rel_path)
        with urllib.request.urlopen(url, timeout=60) as resp:
            data = resp.read()
        with open(path, "wb") as f:
            f.write(data)
    return path


def load(rel_path):
    with open(fetch(rel_path), encoding="utf-8") as f:
        return json.load(f)


def segments(paragraphs, convert=False):
    segs = []
    for para in paragraphs:
        if convert:
            para = t2s(para)
        for seg in SPLIT.split(para):
            if seg and HAN.match(seg):
                segs.append(seg)
    return segs


def _paragraph_strings(items):
    # Some entries nest sub-poems ({subchapter, paragraphs}) inside
    # the paragraphs list (qianjiashi multi-part poems).
    out = []
    for item in items:
        if isinstance(item, str):
            out.append(item)
        elif isinstance(item, dict):
            out.extend(_paragraph_strings(item.get("paragraphs", [])))
    return out


def poems_mengxue(rel_path):
    data = load(rel_path)
    for group in data["content"]:
        for poem in group["content"]:
            yield segments(_paragraph_strings(poem["paragraphs"]),
                           convert=True)


def poems_ci_top():
    poems, ranks = [], []
    for start in range(0, 22000, 1000):
        try:
            batch = load("宋词/ci.song.%d.json" % start)
            rank = load("rank/ci/ci.song.rank.%d.json" % start)
        except Exception:
            continue
        # Rank files trail the ci files by a couple of entries in
        # the last batch; align per batch.
        n = min(len(batch), len(rank))
        poems.extend(batch[:n])
        ranks.extend(rank[:n])
    order = sorted(range(len(poems)),
                   key=lambda i: ranks[i].get("baidu", 0), reverse=True)
    for i in order[:CI_TOP]:
        yield segments(poems[i]["paragraphs"])


def poems_shijing():
    for poem in load("诗经/shijing.json"):
        yield segments(poem["content"])


def poems_nalan():
    for poem in load("纳兰性德/纳兰性德诗集.json"):
        yield segments(poem["para"])


SOURCES = [
    ("tang300", lambda: poems_mengxue("蒙学/tangshisanbaishou.json")),
    ("qianjiashi", lambda: poems_mengxue("蒙学/qianjiashi.json")),
    ("ci-top%d" % CI_TOP, poems_ci_top),
    ("shijing", poems_shijing),
    ("nalan", poems_nalan),
]


def main():
    pairs = {}  # anchor -> [next, ...] in priority order
    stats = []
    for name, gen in SOURCES:
        n_poems = n_pairs = 0
        for segs in gen():
            n_poems += 1
            for cur, nxt in zip(segs, segs[1:]):
                if not (4 <= len(cur) <= 14 and 3 <= len(nxt) <= 14):
                    continue
                if cur == nxt:
                    continue
                n_pairs += 1
                for k in range(4, len(cur) + 1):
                    anchor = cur[-k:]
                    bucket = pairs.setdefault(anchor, [])
                    if (nxt not in bucket
                            and len(bucket) < MAX_NEXT_PER_ANCHOR):
                        bucket.append(nxt)
        stats.append("%s: %d poems, %d segment pairs"
                     % (name, n_poems, n_pairs))
    lines = ["%s\t%s" % (anchor, nxt)
             for anchor in sorted(pairs, key=lambda s: s.encode("utf-8"))
             for nxt in pairs[anchor]]
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    for line in stats:
        print(line)
    print("%d anchors, %d lines, %d bytes -> %s"
          % (len(pairs), len(lines), os.path.getsize(OUT), OUT))


if __name__ == "__main__":
    main()
