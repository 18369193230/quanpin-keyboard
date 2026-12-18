#!/usr/bin/env python3
"""Build the full-coverage Chinese addon pack (natural-full).

User directive 2026-12-18: dictionary must be complete -- dialect,
internet slang, hot words, every domain. All entries come from
downloaded open-source word lists; nothing is invented here.
Pinyin comes from the source tables where present; tables without
pinyin (rime-ice tencent, THUOCL) are annotated with the pypinyin
library's bundled data (same method as build_addon_dual.py).
Traditional forms are folded to simplified with OpenCC t2s so they
do not pollute simplified candidates under the same pinyin.

Sources (downloaded into dict-src/full/, gitignored):
  - 雾凇拼音 rime-ice (GPL-3.0) cn_dicts/ext, tencent （腾讯词向量，
    网络流行语）, others
  - 白霜拼音 rime-frost (GPL-3.0) cn_dicts/ext, tencent, others +
    cn_dicts_cell domain tables （食物/游戏/成语/医学/地名/人名/
    数理化/历史/文学/体育/动物/棋类/地理/产业/输入法/电脑/热门）
  - 万象 rime-wanxiang-data (CC-BY-4.0) dicts/fangyan （方言）,
    diming, mingren, yiren, huaxue, yaopin, yixue, wuzhong, abbrev
  - THUOCL 清华开放中文词库 (MIT) IT/动物/财经/汽车/成语/地名/
    食物/法律/历史名人/医学/诗词
  - AIME 在线词库 (CC-BY-4.0) AI 公司产品/AI 术语/互联网品牌热词

Dedup against the shipped base (natural-standard) + expand +
symbols packs by (word, pinyin) and (code, word): only genuinely
new rows are emitted. Scores sit in the long-tail band
(2900-5200, hot words up to 5600) so new rows surface as exact
candidates without outranking established common words.

Output: dict-src/natural-full-addon-<version>.json in the same
dual-key addon format as natural-expand ({from,to,upserts,dual}).
Upload + manifest steps: tools/README.md「发全量补充包」.
"""
import argparse
import collections
import hashlib
import json
import math
import os
import re
import sqlite3
import sys
import unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
sys.path.insert(0, os.path.join(ROOT, "dict-src", "pylibs"))
from build_dict import convert  # natural-code conversion

HAN = re.compile(r"^[\u3400-\u4dbf\u4e00-\u9fff]+$")
SYL = re.compile(r"^[a-z]+$")

try:
    from opencc import OpenCC
    _t2s = OpenCC("t2s").convert
except Exception:
    _t2s = lambda s: s

try:
    from pypinyin import lazy_pinyin
except Exception:
    lazy_pinyin = None


def strip_tones(pinyin):
    out = []
    for syl in pinyin.split():
        syl = syl.replace("ü", "v").replace("Ü", "v")
        syl = "".join(c for c in unicodedata.normalize("NFD", syl)
                      if unicodedata.category(c) != "Mn")
        syl = syl.replace("u:", "v").lower()
        out.append(syl)
    return out


def score_for(kind, weight):
    if kind == "hot":      # aime weight 1-100
        return int(4600 + 10 * min(weight, 100))
    if kind == "thuocl":   # raw corpus frequency
        return int(min(5000, 3000 + 450 * math.log10(weight + 1)))
    if kind == "fangyan":  # no weight in source
        return 3700
    if kind == "tencent":  # uniform weight 100, long-tail slang
        return 3100
    if kind == "cell":     # domain tables, weight mostly 0
        return int(min(4200, 3200 + 400 * math.log10(weight + 1)))
    # rime weight scale
    return int(min(4600, 2900 + 550 * math.log10(weight + 1)))


def parse_rime(path):
    """Yield (word, syllables|None, weight)."""
    in_body = False
    with open(path, encoding="utf-8", errors="ignore") as f:
        for line in f:
            line = line.rstrip("\n")
            if line == "...":
                in_body = True
                continue
            if not in_body or not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            word = parts[0].strip()
            if not word:
                continue
            syls, weight = None, 0.0
            if len(parts) >= 2:
                p = parts[1].strip()
                try:
                    weight = float(p)
                except ValueError:
                    syls = strip_tones(p)
                    if len(parts) >= 3:
                        try:
                            weight = float(parts[2])
                        except ValueError:
                            pass
            yield word, syls, weight


def parse_thuocl(path):
    with open(path, encoding="utf-8", errors="ignore") as f:
        for line in f:
            parts = line.split()
            if len(parts) < 2:
                continue
            try:
                yield parts[0], None, float(parts[1])
            except ValueError:
                continue


def parse_aime(path):
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.startswith("#") or "\t" not in line:
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 2:
                continue
            weight = 50.0
            if len(parts) >= 3:
                try:
                    weight = float(parts[2])
                except ValueError:
                    pass
            yield parts[0].strip(), strip_tones(parts[1]), weight


SOURCES = [
    # (label, kind, parser, glob-ish explicit files)
    ("rime-ice ext", "rime", parse_rime, ["ice/ext.dict.yaml", "ice/others.dict.yaml"]),
    ("rime-ice tencent 网络流行语", "tencent", parse_rime, ["ice/tencent.dict.yaml"]),
    ("rime-frost ext/tencent/others", "rime", parse_rime,
     ["frost/ext.dict.yaml", "frost/tencent.dict.yaml", "frost/others.dict.yaml"]),
    ("rime-frost 领域词库", "cell", parse_rime,
     ["frostcell/%s.dict.yaml" % n for n in
      "animal chess chess2 computer exthot food game geography history "
      "idiom industry_product inputmethod literature medication name "
      "name2 place shulihua sport".split()]),
    ("万象 方言", "fangyan", parse_rime, ["wanxiang/fangyan.dict.yaml"]),
    ("万象 分类", "rime", parse_rime,
     ["wanxiang/%s.dict.yaml" % n for n in
      "diming mingren yiren huaxue yaopin yixue wuzhong".split()]),
    ("THUOCL", "thuocl", parse_thuocl,
     ["thuocl/THUOCL_%s.txt" % n for n in
      "IT animal caijing car chengyu diming food law lishimingren "
      "medical poem".split()]),
    ("AIME 热词", "hot", parse_aime,
     ["aime/ai-companies-products.txt", "aime/ai-terms-dev-tools.txt",
      "aime/internet-brands-platforms.txt"]),
]


def existing_keys():
    word_pinyin, code_word = set(), set()
    db = os.path.join(ROOT, "dict-src", "natural-standard-2026.12.16.1.db")
    c = sqlite3.connect("file:%s?mode=ro" % db, uri=True)
    for code, word, pinyin in c.execute(
            "SELECT code, word, pinyin FROM entries"):
        code_word.add((code, word))
        if pinyin:
            word_pinyin.add((word, pinyin))
    for name in ("natural-expand-addon-2026.12.16.1.json",
                 "natural-symbols-addon-2026.12.18.1.json"):
        p = os.path.join(ROOT, "dict-src", name)
        if not os.path.exists(p):
            continue
        d = json.load(open(p))
        for code, word, *_ in d["upserts"]:
            code_word.add((code, word))
        for code, word, pinyin, _ in d.get("dual", []):
            word_pinyin.add((word, pinyin))
    return word_pinyin, code_word


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--version", default="2026.12.18.1")
    ap.add_argument("--stats-only", action="store_true")
    ap.add_argument("--db-out", help="merged base DB path: base+expand+symbols+english+full")
    args = ap.parse_args()
    src_dir = os.path.join(ROOT, "dict-src", "full")
    exist_wp, exist_cw = existing_keys()
    print("existing word+pinyin %d code+word %d" % (len(exist_wp), len(exist_cw)))

    best = {}   # (word, pinyin) -> [score, label]
    stats = collections.Counter()
    for label, kind, parser, files in SOURCES:
        new_here = 0
        for rel in files:
            path = os.path.join(src_dir, rel)
            if not os.path.exists(path):
                print("MISSING", rel)
                continue
            for word, syls, weight in parser(path):
                stats[label + " raw"] += 1
                word = _t2s(word)
                if not (2 <= len(word) <= 8):
                    stats[label + " len-drop"] += 1
                    continue
                if HAN.match(word):
                    if syls is None:
                        if lazy_pinyin is None:
                            stats[label + " no-pypinyin"] += 1
                            continue
                        syls = lazy_pinyin(word)
                    if len(syls) != len(word) or not all(
                            SYL.match(s) for s in syls):
                        stats[label + " syl-drop"] += 1
                        continue
                elif kind == "hot" and syls and all(
                        SYL.match(s) for s in syls):
                    pass  # mixed han/alnum hot words, e.g. 栓Q
                else:
                    stats[label + " nonhan-drop"] += 1
                    continue
                pinyin = " ".join(syls)
                if (word, pinyin) in exist_wp:
                    stats[label + " dup-existing"] += 1
                    continue
                score = score_for(kind, weight)
                key = (word, pinyin)
                if key not in best:
                    new_here += 1
                    best[key] = [score, label]
                elif score > best[key][0]:
                    best[key][0] = score
        stats[label + " NEW"] = new_here
        print("%-28s new %d" % (label, new_here))

    # Emit dual-key rows: main code carries dual, alias codes 3-col.
    upserts, dual = [], []
    skipped_code = 0
    for (word, pinyin), (score, label) in sorted(best.items()):
        syls = pinyin.split()
        code_sets = [convert(s) for s in syls]
        if any(not cs for cs in code_sets):
            skipped_code += 1
            continue
        codes = [""]
        for cs in code_sets:
            codes = [c + x for c in codes for x in sorted(cs)][:8]
        main = codes[0]
        if (main, word) in exist_cw:
            skipped_code += 1
            continue
        initials = "".join(s[0] for s in syls)
        upserts.append([main, word, str(score)])
        dual.append([main, word, pinyin, initials])
        for alias in codes[1:]:
            if (alias, word) not in exist_cw:
                upserts.append([alias, word, str(score)])
    print("unique new word+pinyin %d, rows %d (dual %d), code-skip %d"
          % (len(best), len(upserts), len(dual), skipped_code))
    for k in sorted(stats):
        print(" ", k, stats[k])
    if args.stats_only:
        # samples: new words per label
        by_label = collections.defaultdict(list)
        for (word, pinyin), (score, label) in best.items():
            if len(by_label[label]) < 8:
                by_label[label].append(word)
        for label, ws in by_label.items():
            print(label, "samples:", " ".join(ws))
        return
    if args.db_out:
        import shutil
        shutil.copy(os.path.join(ROOT, "dict-src",
                                 "natural-standard-2026.12.16.1.db"),
                    args.db_out)
        c = sqlite3.connect(args.db_out)
        rows = []
        for name in ("natural-expand-addon-2026.12.16.1.json",
                     "natural-symbols-addon-2026.12.18.1.json",
                     "natural-english-addon-2026.12.18.1.json"):
            d = json.load(open(os.path.join(ROOT, "dict-src", name)))
            dualmap = {(x[0], x[1]): (x[2], x[3]) for x in d.get("dual", [])}
            for code, word, score in d["upserts"]:
                py, ini = dualmap.get((code, word), (None, None))
                rows.append((code, word, int(score), py, ini))
        dualmap = {(x[0], x[1]): (x[2], x[3]) for x in dual}
        for code, word, score in upserts:
            py, ini = dualmap.get((code, word), (None, None))
            rows.append((code, word, int(score), py, ini))
        c.executemany(
            "INSERT OR REPLACE INTO entries(code,word,score,pinyin,initials)"
            " VALUES(?,?,?,?,?)", rows)
        c.commit()
        print("merged rows inserted", len(rows),
              "total", c.execute("SELECT count(*) FROM entries").fetchone()[0],
              "distinct words",
              c.execute("SELECT count(DISTINCT word) FROM entries").fetchone()[0])
        # Ship the table only: the four query indexes are
        # 282MB of the 431MB pack and gzip barely shrinks
        # them (184MB download vs 66MB table-only). They are
        # derived data; Engine.ensureWordIndex rebuilds all
        # four at import on device. Row order is untouched,
        # so score-tie ordering matches the indexed pack.
        for idx in ("idx_code_word", "idx_qp_pinyin",
                    "idx_qp_initials", "idx_word", "idx_code"):
            c.execute("DROP INDEX IF EXISTS " + idx)
        c.execute("DROP TABLE IF EXISTS sqlite_stat1")
        c.commit()
        c.execute("VACUUM")
        c.commit(); c.close()
        data = open(args.db_out, "rb").read()
        print(args.db_out, len(data), "bytes sha256",
              hashlib.sha256(data).hexdigest())
        return
    payload = {"from": "", "to": args.version, "upserts": upserts,
               "deletes": [], "dual": dual}
    out = os.path.join(ROOT, "dict-src",
                       "natural-full-addon-%s.json" % args.version)
    with open(out, "w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, separators=(",", ":"))
    data = open(out, "rb").read()
    print(out, len(data), "bytes sha256", hashlib.sha256(data).hexdigest())


if __name__ == "__main__":
    main()
