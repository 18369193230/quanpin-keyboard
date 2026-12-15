#!/usr/bin/env python3
"""Build Keyboard/en_words.txt (English word list for mixed input).

Source: https://github.com/iDvel/rime-ice (GPL-3.0), en_dicts/en.dict.yaml,
the same project and license as the Chinese dictionary (build_dict.py).
Put en.dict.yaml in dict-src/ (or pass its path) and run this script.

Output: one word per line in its original casing (iPhone, WiFi), only
ASCII letters, at least 3 letters, one spelling per lowercase form
(the all-lowercase spelling wins when both exist), sorted by the
lowercase form so the keyboard can binary-search it without loading
it into memory.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "dict-src", "en.dict.yaml")
OUT = os.path.join(ROOT, "Keyboard", "en_words.txt")


def main():
    best = {}
    in_body = False
    with open(SRC, encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if line == "...":
                in_body = True
                continue
            if not in_body or not line or line.startswith("#"):
                continue
            word = line.split("\t")[0].strip()
            if len(word) < 3 or not (word.isascii() and word.isalpha()):
                continue
            key = word.lower()
            if key not in best or word == key:
                best[key] = word
    words = [best[k] for k in sorted(best)]
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(words) + "\n")
    print(f"{len(words)} words -> {OUT}")


if __name__ == "__main__":
    main()
