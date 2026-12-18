#!/usr/bin/env python3
"""Register a dictionary release in manifest.json.

Usage:
  update_manifest.py MANIFEST.json DICT_ID \
      --version NEW_VERSION --file FULL_PACKAGE --url FULL_URL \
      [--entries N] \
      [--patch-from OLD_VERSION --patch-file PATCH.json \
       --patch-url PATCH_URL]

Everything checkable is validated before the manifest is touched,
and sha256/bytes/entries are computed from the files, never
trusted from the command line (--entries, if given, must match
the computed count):

- the full package kind matches the entry kind (base = .db,
  addon = .json, poetry = .txt anchor<TAB>next lines with
  anchors sorted, enwords = .txt ASCII-letter lines strictly
  increasing by lowercase), its schema/rows are sane, and an addon JSON's
  version fields must name NEW_VERSION;
- file names and URLs carry the version (patch names carry both
  from and to), so a released file is never replaced in place;
- re-registering the version already in the manifest with
  different content is refused;
- a patch payload's from/to must match --patch-from/--version,
  --patch-from must be the version currently in the manifest
  (chain continuity for installed users), and every patch row
  must agree with the new full package (upserts present with the
  same score, deletes absent).

Existing patch entries are kept: the keyboard chains them, so
never delete old patch entries or files while any install may
still be on an older version. See tools/README.md for the full
release procedure.
"""
import argparse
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
    delete_keys = []
    for row in deletes:
        if not (isinstance(row, (list, tuple)) and len(row) == 2
                and all(isinstance(x, str) and x for x in row)):
            fail(f"{where}: delete must be [code, word], got {row!r}")
        delete_keys.append((row[0], row[1]))
        rows.pop((row[0], row[1]), None)
    return rows, delete_keys


def load_json_file(path, where):
    if not os.path.isfile(path):
        fail(f"{where} {path}: file not found")
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as e:
        fail(f"{where} {path}: cannot read JSON ({e})")


def load_db_rows(path, where):
    if not os.path.isfile(path):
        fail(f"{where} {path}: file not found")
    uri = "file:" + os.path.abspath(path) + "?mode=ro"
    try:
        conn = sqlite3.connect(uri, uri=True)
        try:
            columns = [r[1] for r in
                       conn.execute("PRAGMA table_info(entries)")]
            if not columns:
                fail(f"{where} {path}: no 'entries' table -- "
                     f"not a dictionary DB")
            missing = {"code", "word", "score"} - set(columns)
            if missing:
                fail(f"{where} {path}: entries table missing "
                     f"columns {sorted(missing)} (has {columns})")
            raw = conn.execute(
                "SELECT code, word, score FROM entries").fetchall()
        finally:
            conn.close()
    except sqlite3.Error as e:
        fail(f"{where} {path}: cannot read DB ({e})")
    rows = {}
    for row in raw:
        code, word, score = check_row(row, f"{where} {path}")
        if (code, word) in rows:
            fail(f"{where} {path}: duplicate row for ({code!r}, {word!r})")
        rows[(code, word)] = score
    return rows


def file_info(path):
    with open(path, "rb") as f:
        data = f.read()
    return hashlib.sha256(data).hexdigest(), len(data)


def check_versioned_name(path, url, versions, where):
    """File and URL basenames must match and carry the version(s),
    so a released file is never silently replaced in place."""
    base = os.path.basename(path)
    url_base = url.rstrip("/").rsplit("/", 1)[-1]
    if url_base != base:
        fail(f"{where}: URL basename {url_base!r} does not match "
             f"file name {base!r}")
    for version in versions:
        if version not in base:
            fail(f"{where}: file name {base!r} must contain version "
                 f"{version!r} (versioned names, never replace a "
                 f"released file in place)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest")
    parser.add_argument("dict_id")
    parser.add_argument("--version", required=True)
    parser.add_argument("--file", required=True,
                        help="full package file (base .db or addon .json)")
    parser.add_argument("--url", required=True, help="full package URL")
    parser.add_argument("--entries", type=int,
                        help="optional; must match the computed count")
    parser.add_argument("--patch-from", dest="patch_from")
    parser.add_argument("--patch-file")
    parser.add_argument("--patch-url")
    args = parser.parse_args()

    patch_args = [args.patch_from, args.patch_file, args.patch_url]
    if any(patch_args) and not all(patch_args):
        fail("--patch-from, --patch-file and --patch-url "
             "must be given together")
    if args.patch_from == args.version:
        fail("--patch-from must differ from --version")

    manifest = load_json_file(args.manifest, "manifest")
    dictionaries = manifest.get("dictionaries") \
        if isinstance(manifest, dict) else None
    if not isinstance(dictionaries, list):
        fail(f"manifest {args.manifest}: no 'dictionaries' list")
    matches = [d for d in dictionaries
               if isinstance(d, dict) and d.get("id") == args.dict_id]
    if not matches:
        fail(f"no dictionary with id {args.dict_id!r} in manifest")
    if len(matches) > 1:
        fail(f"manifest has {len(matches)} entries with id "
             f"{args.dict_id!r} -- fix the manifest first")
    entry = matches[0]
    is_addon = entry.get("kind") == "addon"
    is_poetry = entry.get("kind") == "poetry"
    is_enwords = entry.get("kind") == "enwords"
    current_version = entry.get("version")

    # --- validate the full package against kind and version ---
    expected_suffix = ".json" if is_addon else ".txt" if (is_poetry or is_enwords) else ".db"
    if not args.file.endswith(expected_suffix):
        fail(f"entry {args.dict_id!r} is "
             f"{'an addon' if is_addon else 'a poetry pack' if is_poetry else 'an enwords pack' if is_enwords else 'a base dictionary'}, "
             f"full package must end in {expected_suffix}: {args.file}")
    check_versioned_name(args.file, args.url, [args.version],
                         "full package")
    if is_poetry:
        if args.patch_from:
            fail("poetry packs have no patches; ship the full .txt")
        new_rows = {}
        previous = None
        with open(args.file, "rb") as f:
            for raw in f:
                line = raw.rstrip(b"\n")
                if not line:
                    continue
                anchor, tab, nxt = line.partition(b"\t")
                if not tab or not anchor or not nxt:
                    fail(f"full package {args.file}: bad line {line!r}")
                if previous is not None and anchor < previous:
                    fail(f"full package {args.file}: anchors not "
                         f"sorted at {anchor!r}")
                previous = anchor
                new_rows[(anchor, nxt)] = 0
    elif is_enwords:
        if args.patch_from:
            fail("enwords packs have no patches; ship the full .txt")
        new_rows = {}
        previous = None
        with open(args.file, "rb") as f:
            for raw in f:
                line = raw.rstrip(b"\n")
                if not line or len(line) > 64 \
                        or not line.isalpha() or not line.isascii():
                    fail(f"full package {args.file}: bad line {line!r}")
                lowered = line.lower()
                if previous is not None and lowered <= previous:
                    fail(f"full package {args.file}: words not "
                         f"strictly increasing by lowercase at "
                         f"{line!r}")
                previous = lowered
                new_rows[lowered] = 0
    elif is_addon:
        payload = load_json_file(args.file, "full package")
        if isinstance(payload, dict):
            for field in ("to", "version"):
                value = payload.get(field)
                if value not in (None, "") and value != args.version:
                    fail(f"full package {args.file}: JSON field "
                         f"{field!r} is {value!r}, expected "
                         f"{args.version!r} -- wrong file or version")
            if payload.get("from") not in (None, ""):
                fail(f"full package {args.file}: 'from' is "
                     f"{payload['from']!r}; a full addon package "
                     f"must have empty 'from' (this looks like a patch)")
        new_rows, _ = rows_from_payload(payload, f"full package {args.file}")
    else:
        new_rows = load_db_rows(args.file, "full package")
    if not new_rows:
        fail(f"full package {args.file}: zero entries -- wrong or empty file")
    entries = len(new_rows)
    if args.entries is not None and args.entries != entries:
        fail(f"--entries {args.entries} does not match the "
             f"{entries} entries computed from {args.file}")
    sha256, size = file_info(args.file)
    if current_version == args.version and entry.get("sha256") != sha256:
        fail(f"manifest already has {args.dict_id!r} at version "
             f"{args.version} with different content -- never "
             f"replace a released version in place; bump the version")

    # --- validate the patch against manifest and full package ---
    patch_sha = patch_size = None
    if args.patch_from:
        if current_version is not None \
                and args.patch_from != current_version:
            fail(f"--patch-from {args.patch_from!r} is not the "
                 f"version currently in the manifest "
                 f"({current_version!r}) -- the patch chain would "
                 f"skip installed users on {current_version!r}")
        if not args.patch_file.endswith(".json"):
            fail(f"patch file must end in .json: {args.patch_file}")
        check_versioned_name(args.patch_file, args.patch_url,
                             [args.patch_from, args.version], "patch")
        payload = load_json_file(args.patch_file, "patch")
        if not isinstance(payload, dict) \
                or payload.get("from") != args.patch_from \
                or payload.get("to") != args.version:
            got = (payload.get("from"), payload.get("to")) \
                if isinstance(payload, dict) else None
            fail(f"patch {args.patch_file}: payload from/to is "
                 f"{got!r}, expected ({args.patch_from!r}, "
                 f"{args.version!r}) -- wrong patch file")
        patch_rows, delete_keys = rows_from_payload(
            payload, f"patch {args.patch_file}")
        if not patch_rows and not delete_keys:
            fail(f"patch {args.patch_file}: no upserts or deletes -- "
                 f"empty patch, check the inputs")
        for key, score in patch_rows.items():
            if new_rows.get(key) != score:
                fail(f"patch {args.patch_file}: upsert {key!r} score "
                     f"{score} does not match the new full package "
                     f"({new_rows.get(key)!r}) -- patch and full "
                     f"package are from different releases")
        for key in delete_keys:
            if key in new_rows:
                fail(f"patch {args.patch_file}: delete {key!r} is "
                     f"still present in the new full package -- "
                     f"patch and full package disagree")
        patch_sha, patch_size = file_info(args.patch_file)

    # --- all validation passed; now update and write atomically ---
    entry["version"] = args.version
    entry["url"] = args.url
    entry["sha256"] = sha256
    entry["bytes"] = size
    entry["entries"] = entries
    if args.patch_from:
        patches = entry.setdefault("patches", [])
        patches[:] = [p for p in patches
                      if not (p.get("from") == args.patch_from
                              and p.get("to") == args.version)]
        patches.append({
            "from": args.patch_from,
            "to": args.version,
            "url": args.patch_url,
            "sha256": patch_sha,
            "bytes": patch_size,
        })
    tmp = args.manifest + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, args.manifest)
    print(f"{args.dict_id} -> {args.version} "
          f"entries={entries} bytes={size} sha256={sha256}")
    if args.patch_from:
        print(f"patch {args.patch_from} -> {args.version} "
              f"bytes={patch_size} sha256={patch_sha}")


if __name__ == "__main__":
    main()
