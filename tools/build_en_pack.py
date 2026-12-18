#!/usr/bin/env python3
"""Build the daily-English pack (natural-english).

Scope (user 2026-12-18): daily use is enough -- CarPlay / iOS /
happy level, no academic word list. Sources, all downloaded:
  - current Keyboard/en_words.txt (rime-ice en, GPL-3.0; itself
    google-10000-english derived)
  - 白霜 rime-frost (GPL-3.0) en_dicts/en （日常两万词） + en_ext
    （科技/系统词：CarPlay, Ctrl, Fn...)
  - 万象 rime-wanxiang-data (CC-BY-4.0) dicts/en, weight >= 100
    tier only (frequency-ranked, keeps the pack daily-sized)
  - AIME 在线词库 (CC-BY-4.0) AI 公司与产品英文条目 (OpenAI 等）
Oxford dictionaries are copyrighted and are NOT used.

Outputs:
  dict-src/natural-english-<version>.txt
      en_words.txt format (one cased word per line, sorted by
      lowercase) for the push channel: manifest kind="enwords",
      same download/swap mechanism as the poetry pack; keyboard
      prefers the downloaded file, falls back to the bundled one.
      (Code side: EnglishWords loader path change, next version.)
  dict-src/natural-english-addon-<version>.json
      dual-key addon rows for cased/tech words missing from the
      current bundled list (CarPlay...), so they surface through
      the existing addon channel even before the enwords loader
      ships. code = lowercase spelling, word = cased spelling.
"""
import argparse
import hashlib
import json
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ALPHA = re.compile(r"^[A-Za-z]{2,}$")


def parse_rime(path):
    body = False
    with open(path, encoding="utf-8", errors="ignore") as f:
        for line in f:
            line = line.rstrip("\n")
            if line == "...":
                body = True
                continue
            if not body or not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            weight = 0.0
            if len(parts) >= 3:
                try:
                    weight = float(parts[2])
                except ValueError:
                    pass
            yield parts[0].strip(), weight


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--version", default="2026.12.18.1")
    args = ap.parse_args()
    full = os.path.join(ROOT, "dict-src", "full")

    current = [l.strip() for l in
               open(os.path.join(ROOT, "Keyboard", "en_words.txt"))]
    current_keys = {w.lower() for w in current}
    best = {}   # lower -> cased (prefer non-all-lowercase casing)
    tier = {}

    def add(word, t):
        if not ALPHA.match(word):
            return
        key = word.lower()
        if key not in best or (best[key] == key and word != key):
            best[key] = word
        tier[key] = max(tier.get(key, 0), t)

    for w in current:
        add(w, 3)
    for w, _ in parse_rime(os.path.join(full, "frost", "en.dict.yaml")):
        add(w, 3)
    for w, _ in parse_rime(os.path.join(full, "frost", "en_ext.dict.yaml")):
        add(w, 4)   # tech/system proper nouns
    for w, weight in parse_rime(os.path.join(full, "wanxiang", "en.dict.yaml")):
        if weight >= 100:
            add(w, 2)
    aime_en = []
    for name in ("ai-companies-products", "ai-terms-dev-tools",
                 "internet-brands-platforms"):
        p = os.path.join(full, "aime", name + ".txt")
        for line in open(p, encoding="utf-8"):
            if line.startswith("#") or "\t" not in line:
                continue
            word = line.split("\t")[0].strip()
            if ALPHA.match(word):
                add(word, 4)
                aime_en.append(word)

    words = [best[k] for k in sorted(best)]
    out_txt = os.path.join(ROOT, "dict-src",
                           "natural-english-%s.txt" % args.version)
    with open(out_txt, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(words) + "\n")
    data = open(out_txt, "rb").read()
    print("enwords", len(words), "words (current", len(current), ")",
          len(data), "bytes sha256", hashlib.sha256(data).hexdigest())
    for probe in ("carplay", "ios", "happy", "openai", "wifi"):
        print(" ", probe, "->", best.get(probe))

    # Addon rows: cased/tech words the bundled list lacks today.
    upserts, dual = [], []
    for key in sorted(best):
        word = best[key]
        if key in current_keys:
            continue
        if word == key and tier[key] < 4:
            continue   # plain lowercase daily words ride enwords only
        upserts.append([key, word, "5200"])
        dual.append([key, word, key, key[0]])
    payload = {"from": "", "to": args.version, "upserts": upserts,
               "deletes": [], "dual": dual}
    out_json = os.path.join(ROOT, "dict-src",
                            "natural-english-addon-%s.json" % args.version)
    with open(out_json, "w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, separators=(",", ":"))
    data = open(out_json, "rb").read()
    print("english addon rows", len(upserts), len(data),
          "bytes sha256", hashlib.sha256(data).hexdigest())
    print(" addon samples", [u[1] for u in upserts[:15]])


if __name__ == "__main__":
    main()
