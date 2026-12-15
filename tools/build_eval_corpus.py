#!/usr/bin/env python3
"""Build the real-corpus offline eval set (tools/eval/corpus_samples.jsonl).

Companion to the hand-written tools/eval/samples.jsonl: that set is 200+
everyday sentences written by hand; this one is sampled from three real
Chinese corpora so the ranker gets a scale that was not authored alongside
it. See tools/eval/CORPUS.md for sources, licences and construction bias.

Sources (downloaded at run time, cached under --cache-dir):
- tatoeba : Tatoeba Mandarin (cmn) sentence export, CC BY 2.0 FR.
            https://downloads.tatoeba.org/exports/per_language/cmn/cmn_sentences.tsv.bz2
            Rolling weekly export, not version-pinned upstream; the script
            prints the sha256 of what it actually downloaded.
- ud-gsd  : UD Chinese GSD, simplified variant (UD_Chinese-GSDSimp),
            CC BY-SA 4.0, pinned to a commit. The original GSD treebank is
            traditional Chinese; GSDSimp is the UD project's own simplified
            conversion (OpenCC + manual fixes), which is what this keyboard
            types. Genre is wiki text.
- zhwiki  : Chinese Wikipedia article intros via the MediaWiki API
            (generator=allpages windows + prop=extracts, uselang=zh-hans),
            CC BY-SA. The full zhwiki dump is >1 GB compressed, so this
            samples deterministic title windows instead; live wiki content
            means a rerun on a later date can pick slightly different text.

Unit and filters (identical for all three sources):
- Text is split into segments on Chinese/ASCII punctuation and whitespace.
  A segment is kept iff it is 4-12 chars, every char is a CJK unified
  ideograph (U+4E00-U+9FFF), and every char has a 2-letter code in the
  base dictionary. Tatoeba rows are single sentences, so their segments
  are usually the whole sentence; UD/zhwiki sentences are long, so their
  segments are clauses/fragments of real sentences. That asymmetry is a
  known bias, documented in CORPUS.md.
- The dictionary-coverage requirement doubles as a simplified-Chinese
  filter: segments containing traditional-only characters have no code
  for those characters and drop out.
- Segments already present as `expect` in tools/eval/samples.jsonl are
  excluded so the two sets do not double-count the same text.
- Deduplication is global across sources (first source in the order
  tatoeba -> ud-gsd -> zhwiki wins the attribution).
- Sampling is a seeded shuffle of the sorted candidate pool
  (seed 20261214, +1/+2 per source), then take the quota in shuffle
  order. Same pools + same seed => same selection.

Encoding: each character is encoded as its highest-score 2-letter code
in the base dictionary, exactly the char_code logic of
tools/eval_rank.py load_db (same query order, first row wins score ties).
Polyphonic characters therefore always use that one fixed reading,
whether or not it is the reading the source sentence intended. This
matches how samples.jsonl was generated and is the main known deviation
from real typing; see CORPUS.md.

Quotas: tatoeba 1050, ud-gsd 450, zhwiki 800 (total 2300). Tatoeba is
the only conversational source, so it gets the largest share; UD GSD's
genre is also wiki text, so ud-gsd + zhwiki together (written register)
are kept near half the set.

Usage:
  python3 tools/build_eval_corpus.py --db /tmp/natural-2026.12.14.1.db
  python3 tools/build_eval_corpus.py --db <base.db> --offline   # cache only
"""
import argparse
import bz2
import collections
import hashlib
import json
import os
import random
import re
import sqlite3
import sys
import time
import urllib.parse
import urllib.request

SEED = 20261214
QUOTAS = {"tatoeba": 1050, "ud-gsd": 450, "zhwiki": 800}
SOURCE_ORDER = ["tatoeba", "ud-gsd", "zhwiki"]

TATOEBA_URL = ("https://downloads.tatoeba.org/exports/per_language/cmn/"
               "cmn_sentences.tsv.bz2")
UD_COMMIT = "b79a1c2f7ba7f9b264808d91c6886a67b7f847a3"
UD_URL = ("https://raw.githubusercontent.com/UniversalDependencies/"
          "UD_Chinese-GSDSimp/" + UD_COMMIT + "/zh_gsdsimp-ud-{split}.conllu")
ZHWIKI_API = "https://zh.wikipedia.org/w/api.php"
USER_AGENT = "shuangpin-eval-corpus/1.0 (offline keyboard ranker eval)"

HAN = re.compile(r"^[\u4e00-\u9fff]+$")
SEGMENT_SPLIT = re.compile(
    r"[，。！？；：、…—·「」『』（）《》〈〉【】“”‘’.,!?;:\s]+")
MIN_LEN, MAX_LEN = 4, 12


def load_char_code(db_path):
    """Highest-score 2-letter code per char; mirrors eval_rank.load_db."""
    db = sqlite3.connect(db_path)
    char_code = {}
    for code, word, score in db.execute(
            "SELECT code, word, score FROM entries"):
        if len(word) == 1 and len(code) == 2:
            prev = char_code.get(word)
            if prev is None or score > prev[1]:
                char_code[word] = (code, score)
    db.close()
    return char_code


def segments(text, char_code):
    """Yield kept segments of one text under the shared filters."""
    for seg in SEGMENT_SPLIT.split(text):
        if (MIN_LEN <= len(seg) <= MAX_LEN and HAN.match(seg)
                and all(ch in char_code for ch in seg)):
            yield seg


def fetch(url, cache_path, offline):
    """Download url to cache_path (unless cached/offline); return bytes."""
    if os.path.exists(cache_path):
        data = open(cache_path, "rb").read()
    elif offline:
        sys.exit(f"--offline but cache miss: {cache_path} ({url})")
    else:
        last = None
        for attempt in range(3):
            try:
                req = urllib.request.Request(
                    url, headers={"User-Agent": USER_AGENT})
                with urllib.request.urlopen(req, timeout=120) as resp:
                    data = resp.read()
                break
            except Exception as exc:  # retry transient network failures
                last = exc
                time.sleep(2 * (attempt + 1))
        else:
            sys.exit(f"download failed after 3 tries: {url}: {last}")
        os.makedirs(os.path.dirname(cache_path), exist_ok=True)
        with open(cache_path, "wb") as f:
            f.write(data)
    digest = hashlib.sha256(data).hexdigest()
    print(f"  {os.path.basename(cache_path)}: {len(data)} bytes "
          f"sha256={digest}")
    return data


def tatoeba_pool(cache_dir, offline, char_code):
    print("tatoeba:")
    data = fetch(TATOEBA_URL, os.path.join(
        cache_dir, "cmn_sentences.tsv.bz2"), offline)
    pool, rows = set(), 0
    for line in bz2.decompress(data).decode("utf-8").splitlines():
        parts = line.split("\t")
        if len(parts) < 3:
            continue
        rows += 1
        pool.update(segments(parts[2], char_code))
    print(f"  {rows} sentences -> {len(pool)} unique kept segments")
    return pool


def ud_pool(cache_dir, offline, char_code):
    print("ud-gsd (GSDSimp, pinned commit):")
    pool, rows = set(), 0
    for split in ("train", "dev", "test"):
        data = fetch(UD_URL.format(split=split), os.path.join(
            cache_dir, f"zh_gsdsimp-ud-{split}.conllu"), offline)
        for line in data.decode("utf-8").splitlines():
            if line.startswith("# text = "):
                rows += 1
                pool.update(segments(line[len("# text = "):], char_code))
    print(f"  {rows} sentences -> {len(pool)} unique kept segments")
    return pool


def zhwiki_pool(cache_dir, offline, char_code, quota, max_rounds):
    """Deterministic allpages title windows + intro extracts.

    Round r starts windows at U+4E00 + r*0x200 + i*0x400 (i in 0..31),
    20 articles per window. Rounds repeat with shifted starts until the
    pool has 30% headroom over the quota (cross-source dedup eats some)
    or max_rounds is exhausted. Responses are cached per window so an
    --offline rerun reproduces the same pool.
    """
    print("zhwiki (MediaWiki API, allpages windows + intro extracts):")
    pool, articles = set(), 0
    for rnd in range(max_rounds):
        for i in range(32):
            start = chr(0x4E00 + rnd * 0x200 + i * 0x400)
            params = {
                "action": "query", "format": "json",
                "generator": "allpages", "gapnamespace": 0,
                "gaplimit": 20, "gapfrom": start,
                "prop": "extracts", "explaintext": 1, "exintro": 1,
                "uselang": "zh-hans",
            }
            url = ZHWIKI_API + "?" + urllib.parse.urlencode(params)
            cache_path = os.path.join(
                cache_dir, f"zhwiki_r{rnd}_w{i:02d}.json")
            data = fetch(url, cache_path, offline)
            pages = json.loads(data).get("query", {}).get("pages", {})
            for page in pages.values():
                extract = page.get("extract") or ""
                if extract:
                    articles += 1
                    pool.update(segments(extract, char_code))
            if not offline:
                time.sleep(0.2)  # be polite to the API
        print(f"  round {rnd}: {articles} article intros so far -> "
              f"{len(pool)} unique kept segments")
        if len(pool) >= quota * 1.3:
            break
    return pool


def main():
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--db", default="/tmp/natural-2026.12.14.1.db",
                   help="base dictionary DB (entries table)")
    p.add_argument("--out", default=os.path.join(
        repo, "tools/eval/corpus_samples.jsonl"))
    p.add_argument("--samples", default=os.path.join(
        repo, "tools/eval/samples.jsonl"),
        help="existing set whose expect texts are excluded")
    p.add_argument("--cache-dir",
                   default="/tmp/shuangpin-eval-corpus-cache")
    p.add_argument("--seed", type=int, default=SEED)
    p.add_argument("--offline", action="store_true",
                   help="use only the download cache")
    p.add_argument("--zhwiki-rounds", type=int, default=4)
    for source in SOURCE_ORDER:
        p.add_argument(f"--{source}", type=int, default=QUOTAS[source],
                       help=f"quota for {source}")
    args = p.parse_args()
    quotas = {s: getattr(args, s.replace("-", "_")) for s in SOURCE_ORDER}

    char_code = load_char_code(args.db)
    print(f"base dictionary: {len(char_code)} chars with a 2-letter code")

    seen = set()
    if os.path.exists(args.samples):
        for line in open(args.samples, encoding="utf-8"):
            if line.strip():
                seen.add(json.loads(line)["expect"])
        print(f"excluding {len(seen)} expect texts from {args.samples}")

    pools = {
        "tatoeba": tatoeba_pool(args.cache_dir, args.offline, char_code),
        "ud-gsd": ud_pool(args.cache_dir, args.offline, char_code),
        "zhwiki": zhwiki_pool(args.cache_dir, args.offline, char_code,
                              quotas["zhwiki"], args.zhwiki_rounds),
    }

    rows = []
    for idx, source in enumerate(SOURCE_ORDER):
        pool = sorted(pools[source])
        random.Random(args.seed + idx).shuffle(pool)
        picked = []
        for seg in pool:
            if seg in seen:
                continue
            seen.add(seg)
            picked.append(seg)
            if len(picked) == quotas[source]:
                break
        if len(picked) < quotas[source]:
            sys.exit(f"{source}: pool exhausted at {len(picked)}/"
                     f"{quotas[source]} after dedup; raise "
                     f"--zhwiki-rounds or lower the quota, do not pad")
        for seg in sorted(picked):
            rows.append({
                "code": "".join(char_code[ch][0] for ch in seg),
                "expect": seg,
                "source": source,
                "kind": "rank",
            })
        dist = collections.Counter(len(s) for s in picked)
        print(f"{source}: picked {len(picked)} "
              f"(pool {len(pools[source])}), length dist "
              f"{dict(sorted(dist.items()))}")

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
    dist = collections.Counter(len(r["expect"]) for r in rows)
    print(f"wrote {len(rows)} samples to {args.out}")
    print(f"total length dist {dict(sorted(dist.items()))}")


if __name__ == "__main__":
    main()
