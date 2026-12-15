#!/usr/bin/env python3
"""Diff two dictionary versions into an incremental patch JSON.

Usage: make_patch.py OLD NEW FROM_VERSION TO_VERSION OUT.json
                    [--allow-large-change]

OLD/NEW are either base dictionary DBs (.db, entries table) or
addon packages (.json patch payloads; the addon's content is its
upserts minus its deletes). Both sides must be the same kind.

Inputs are validated before any patch is written: same kind on
both sides, version fields inside addon JSON must match the
FROM/TO arguments, DB schema and rows must be sane, and an
abnormal row-count jump (new count outside 50%-150% of old)
aborts instead of silently emitting a patch -- pass
--allow-large-change only when such a jump is intended.

The patch contains only changed rows: upserts for new/changed
(code, word) scores, deletes for removed ones. Upload OUT.json
next to the dictionary and register it in manifest.json (see
update_manifest.py and tools/README.md). The keyboard chains
patches from the local version; if no chain reaches the target
version it falls back to the full download.
"""
import hashlib
import json
import os
import sqlite3
import sys


def fail(message):
    sys.exit(f"error: {message}")


def check_row(row, where):
    if not (isinstance(row, (list, tuple)) and len(row) == 3):
        fail(f"{where}: row must be [code, word, score], got {row!r}")
    code, word, score = row
    if not isinstance(code, str) or not code:
        fail(f"{where}: code must be a non-empty string, got {code!r}")
    if not isinstance(word, str) or not word:
        fail(f"{where}: word must be a non-empty string, got {word!r}")
    try:
        score = int(score)
    except (TypeError, ValueError):
        fail(f"{where}: score must be an integer, got {score!r}")
    return code, word, score


def rows_from_payload(payload, where):
    if not isinstance(payload, dict):
        fail(f"{where}: top level must be a JSON object")
    upserts = payload.get("upserts")
    if not isinstance(upserts, list):
        fail(f"{where}: 'upserts' must be a list")
    deletes = payload.get("deletes", [])
    if not isinstance(deletes, list):
        fail(f"{where}: 'deletes' must be a list")
    rows = {}
    for row in upserts:
        code, word, score = check_row(row, where)
        if (code, word) in rows:
            fail(f"{where}: duplicate upsert for ({code!r}, {word!r})")
        rows[(code, word)] = score
    for row in deletes:
        if not (isinstance(row, (list, tuple)) and len(row) == 2
                and all(isinstance(x, str) and x for x in row)):
            fail(f"{where}: delete must be [code, word], got {row!r}")
        rows.pop((row[0], row[1]), None)
    return rows


def load_json(path, expected_version, side):
    try:
        with open(path, encoding="utf-8") as f:
            payload = json.load(f)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as e:
        fail(f"{side} input {path}: cannot read JSON ({e})")
    if isinstance(payload, dict):
        # A full addon package carries {from: "", to: <version>};
        # a patch payload carries {from: <old>, to: <version>}.
        # Either way "to" (and "version" if present) names the
        # version this file's content represents.
        for field in ("to", "version"):
            value = payload.get(field)
            if value not in (None, "") and value != expected_version:
                fail(f"{side} input {path}: JSON field {field!r} is "
                     f"{value!r}, expected {expected_version!r} -- "
                     f"wrong file or wrong version argument")
    return rows_from_payload(payload, f"{side} input {path}")


def load_db(path, side):
    # Read-only URI so a missing/typo'd path errors instead of
    # sqlite silently creating an empty file.
    uri = "file:" + os.path.abspath(path) + "?mode=ro"
    try:
        conn = sqlite3.connect(uri, uri=True)
        try:
            columns = [r[1] for r in
                       conn.execute("PRAGMA table_info(entries)")]
            if not columns:
                fail(f"{side} input {path}: no 'entries' table -- "
                     f"not a dictionary DB")
            missing = {"code", "word", "score"} - set(columns)
            if missing:
                fail(f"{side} input {path}: entries table missing "
                     f"columns {sorted(missing)} (has {columns})")
            raw = conn.execute(
                "SELECT code, word, score FROM entries").fetchall()
        finally:
            conn.close()
    except sqlite3.Error as e:
        fail(f"{side} input {path}: cannot read DB ({e})")
    rows = {}
    for row in raw:
        code, word, score = check_row(row, f"{side} input {path}")
        if (code, word) in rows:
            fail(f"{side} input {path}: duplicate row for "
                 f"({code!r}, {word!r})")
        rows[(code, word)] = score
    return rows


def kind_of(path, side):
    if path.endswith(".db"):
        return "db"
    if path.endswith(".json"):
        return "json"
    fail(f"{side} input {path}: must end in .db (base dictionary) "
         f"or .json (addon package)")


def main():
    args = sys.argv[1:]
    allow_large = "--allow-large-change" in args
    args = [a for a in args if a != "--allow-large-change"]
    if len(args) != 5:
        sys.exit(__doc__)
    old_path, new_path, from_v, to_v, out = args
    if from_v == to_v:
        fail("FROM_VERSION and TO_VERSION must differ")
    for path, side in ((old_path, "old"), (new_path, "new")):
        if not os.path.isfile(path):
            fail(f"{side} input {path}: file not found")
    if os.path.abspath(out) in (os.path.abspath(old_path),
                                 os.path.abspath(new_path)):
        fail("output path must not overwrite an input file")
    old_kind, new_kind = kind_of(old_path, "old"), kind_of(new_path, "new")
    if old_kind != new_kind:
        fail(f"input kinds differ: old is .{old_kind}, new is "
             f".{new_kind} -- both must be .db or both addon .json")
    if old_kind == "json":
        old = load_json(old_path, from_v, "old")
        new = load_json(new_path, to_v, "new")
    else:
        old = load_db(old_path, "old")
        new = load_db(new_path, "new")
    if not old:
        fail(f"old input {old_path}: zero entries -- wrong or empty file")
    if not new:
        fail(f"new input {new_path}: zero entries -- wrong or empty file")
    ratio = len(new) / len(old)
    if not allow_large and not 0.5 <= ratio <= 1.5:
        fail(f"row count jumps from {len(old)} to {len(new)} "
             f"({ratio:.2f}x), outside the sane 0.50x-1.50x range -- "
             f"wrong file pair? Pass --allow-large-change if intended")
    upserts = [[code, word, str(score)] for (code, word), score in new.items()
               if old.get((code, word)) != score]
    deletes = [[code, word] for (code, word) in old if (code, word) not in new]
    if not upserts and not deletes:
        fail("old and new content are identical -- no patch to make; "
             "check the input files and version arguments")
    payload = {"from": from_v, "to": to_v,
               "upserts": sorted(upserts), "deletes": sorted(deletes)}
    data = json.dumps(payload, ensure_ascii=False,
                      separators=(",", ":")).encode()
    with open(out, "wb") as f:
        f.write(data)
    print(f"upserts={len(upserts)} deletes={len(deletes)} bytes={len(data)}")
    print("sha256=" + hashlib.sha256(data).hexdigest())


if __name__ == "__main__":
    main()
