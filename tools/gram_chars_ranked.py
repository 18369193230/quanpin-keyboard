#!/usr/bin/env python3
"""Rank characters by dictionary-weighted frequency for the
gram distill filter (build_gram_distill.c keeps fragments
whose characters are all in the top 2500).

Usage: gram_chars_ranked.py <natural-standard.db> > chars_ranked.txt
"""
import collections
import sqlite3
import sys

db = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
charw = collections.Counter()
for word, score in db.execute("select word, score from entries"):
    weight = 10 ** ((score - 6500) / 1000)
    for ch in set(word):
        charw[ch] += weight
for ch, weight in charw.most_common():
    print(ord(ch), f"{weight:.4f}", ch)
