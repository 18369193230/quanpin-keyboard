#!/usr/bin/env python3
"""Rescore multi-character words of a base dictionary DB with real
word frequency (2026-12-14, base 2026.12.14.1).

Why: rime-ice base.dict.yaml puts its hand-picked common words in a
manual tier at weight 500000 + a small offset (我们 509405, 这么
500751, 设计 502372, 涉及 500499 ...). build_dict.py scores rows as
int(log10(weight + 1) * 1000), so the whole tier (~2100 words, incl.
~1670 two-character words) collapses to 5695-5710: frequency order
inside the most common words was lost (设计 5700 vs 涉及 5699).

What: for every word of 2+ characters that the wordfreq 'zh' large
list knows, the new best-reading score is a log-space blend

    new = round(0.3 * old + 0.7 * F),   F = 688 * log10(freq) + 8560

capped at 7000 (dailyScoreCeiling; addon packs stay 8100+). F is the
line fitted from single characters (8105 weight scores vs wordfreq,
log10 freq > -5, n=1543), i.e. the scale single characters already
use, so words and characters stay comparable and the existing
engine constants (boundary 9750, collocation 1000, correction 2600,
learned boosts) keep their meaning: two-character best-reading
percentiles 10/50/90/99% move 3163/3872/4900/5699 ->
3282/3926/4919/5751; the top tier spreads out instead of tying
(我们 6515, 这么 6108, 设计 6012, 涉及 5703, max 6529). 0.3 of the old score keeps
rime-ice's IME-oriented curation (同意 > 统一, 收到 > 受到, 喝水 > 河水),
which pure corpus frequency (alpha 1.0) loses.

Other readings of a word keep their deficit to its best reading
(new_row = new_best - (old_best - old_row)), so polyphone order is
unchanged. Single characters and words wordfreq does not know keep
their old score. Rows are only rescored, never added or removed.

Frequency source: wordfreq 3.1.1 (https://github.com/rspeer/wordfreq,
code Apache-2.0, data CC BY-SA 4.0; zh = Wikipedia, subtitles, news,
Google Books, web, Twitter, Jieba list). The derived dictionary is
distributed with the rime-ice GPL-3.0 data (CC BY-SA 4.0 is one-way
compatible with GPLv3); keep this attribution with the release.

Usage: pip install wordfreq==3.1.1
       rescore_dict.py OLD.db NEW.db

Also importable: build_unified_dict.py calls
rescore_connection(db) on its freshly built unified DB
(entries code/word/score/pinyin/initials) before creating
indexes, so one command produces the rescored unified
dictionary. Only rowid/word/score are read, so the old
three-column schema and the unified five-column schema
both work. Unified alias rows (zero-initial spellings,
NULL pinyin) carry exactly their main row's score, hence
exactly its deficit to the word's best reading, so the
deficit-preserving update below keeps alias and main row
in sync without treating the alias as its own reading.
"""
import math
import shutil
import sqlite3
import sys

ALPHA = 0.7
SLOPE = 688
INTERCEPT = 8560
CAP = 7000


def load_freq():
    from importlib.metadata import version
    try:
        import wordfreq
    except ImportError:
        sys.exit("wordfreq 3.1.1 required: pip install wordfreq==3.1.1")
    if version("wordfreq") != "3.1.1":
        sys.exit(f"wordfreq 3.1.1 required, found {version('wordfreq')}")
    return wordfreq.get_frequency_dict("zh", wordlist="large")


def rescore_connection(db, freq=None):
    """Rescore entries in place on an open connection.

    Schema-agnostic beyond (word, score): works on the old
    three-column base DB and the unified five-column DB.
    Returns (rows, words_rescored, rows_changed).
    """
    if freq is None:
        freq = load_freq()
    rows = db.execute("SELECT rowid, word, score FROM entries").fetchall()
    # Best-reading score per word. Alias rows duplicate their
    # main row's score, so they never raise the best and keep
    # the main row's deficit; polyphone readings keep theirs.
    best = {}
    for _, word, score in rows:
        if score > best.get(word, -1):
            best[word] = score
    new_best = {}
    for word, score in best.items():
        if len(word) < 2 or word not in freq:
            continue
        target = SLOPE * math.log10(freq[word]) + INTERCEPT
        new_best[word] = min(CAP, round((1 - ALPHA) * score + ALPHA * target))
    updates = []
    for rowid, word, score in rows:
        if word in new_best:
            new = new_best[word] - (best[word] - score)
            if new != score:
                updates.append((new, rowid))
    db.executemany("UPDATE entries SET score = ? WHERE rowid = ?", updates)
    db.commit()
    return len(rows), len(new_best), len(updates)


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, out = sys.argv[1], sys.argv[2]
    shutil.copyfile(src, out)
    db = sqlite3.connect(out)
    rows, rescored, changed = rescore_connection(db)
    db.execute("VACUUM")
    db.close()
    print(f"rows={rows} words_rescored={rescored} rows_changed={changed}")


if __name__ == "__main__":
    main()
