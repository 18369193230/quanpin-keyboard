#!/usr/bin/env python3
"""Offline replay of PerfLog rerank-detail entries.

Local files only; this tool never touches the network. The log
contains the user's typed context, so treat it as private and
do not upload it anywhere.

What it parses (Shared/PerfLog.swift + rerankDetailText):
  --- seg ---
  <buffer> -> <top1> / <top2> / <top3>
  <buffer> -> rerank[applied|not-applied]: <top1> / ...
  --- rerank detail (last 20; ...) ---
  #<seq> <buffer> changed=<true|false> ctx[<len>]="<tail24>" \
      tier=<small|large|-> ctxTok=N prefix=N[(cut32)] sufMax=N \
      drop=A+B/<head> [pin=w1,w2]
    b<before>>a<after> <text> c<consumed> <exact|beam|fuzzy|corr|phrase> \
        e=<engine score> m=<model logp>|m=- [bl=<blend>] [ov=-<penalty>]
        [g=<gram collocation score>] [L=<boost>]
  #<seq> <buffer> scores=nil <meta>     (counted, skipped)

Replay mirrors KeyboardViewController.runRerank: candidates
reorder only inside their (consumed, isCorrection) group, where
fuzzy/corr are the correction lane and exact/beam/phrase are
not; blend = e + w*m + gram_w*g (gram_w=300 shipped, g absent
in pre-gram logs counts as 0), beam sentences additionally pay
w_override * max(0, bestBeamLogpInGroup - m - margin); pinned
words (header pin=) are then moved into the top 3. Candidates
with m=- keep their slot. Only the logged head (top 10) can
move; ranks beyond it are not in the log.

Parameter sweeps:
  uniform weight w in {100,150,200,250,300,400} for every lane,
    with the beam override coefficient scaled to the same w
    (on device both are 200);
  exact-lane weight wexact in {200,300,434} with beam (and
    correction) weight held at 200, override coefficient 200;
  beam override margin in {0,1,2,3,inf} nats at w=200
    (2 is shipped; inf disables the override);
  promotion gate in {0,100,200,400} at w=200: a replayed order
    whose new top-1 beats the engine top-1's blend by less than
    the gate is not applied at all (whole list stays engine
    order). This is a hypothetical gate, not shipped behaviour;
  gram weight in {0,150,300,450,600} at w=200 (300 shipped;
    entries logged before the gram model have no g= and are
    unaffected by this sweep);
  head truncation {10,16}: 10 is the logged head and replays
    as-is; 16 cannot be simulated from this log -- candidates
    11-16 and their e/m are never recorded -- so it is reported
    as not simulatable rather than estimated.

Ground truth: the log records no pick. A pick is inferred only
when the next detail entry's ctx is the same document grown by
appending: ctx length increases, the overlapping ctx tails
agree, and the appended text starts with one of this entry's
candidate texts (longest match wins). That inference assumes
no deletion, cursor move, or app switch between the two
reranks, and that the first appended word is the pick (a
partial-consumed pick followed by more typing still matches by
prefix). Samples where inference fails contribute only the
changed rate, never accuracy, and are counted separately.
The seg section carries no context or pick, so it cannot yield
truth; it is only cross-checked against the logged rerank
top-3 for the same buffer.

Usage:
  python3 tools/replay_rerank.py <perflog.txt> [--json]
  python3 tools/replay_rerank.py tools/eval/replay_fixture.log
"""
import argparse
import json
import math
import re
import sys
from collections import defaultdict

CORRECTION_SOURCES = {"fuzzy", "corr"}
SHIPPED_W = 200
SHIPPED_MARGIN = 2.0
SHIPPED_GRAM_W = 300

HEADER_RE = re.compile(
    r'^#(\d+)\s+(\S+)\s+changed=(true|false)\s+'
    r'ctx\[(\d+)\]="((?:[^"\\]|\\.)*)"\s*(.*?)\s*$')
NIL_RE = re.compile(r'^#(\d+)\s+(\S+)\s+scores=nil\b')
CAND_RE = re.compile(
    r'^\s+b(\d+)>a(\d+)\s+(.+?)\s+c(\d+)\s+'
    r'(exact|beam|fuzzy|corr|phrase)\s+e=(-?\d+)'
    r'(?:\s+m=(-?\d+(?:\.\d+)?|-))?'
    r'(?:\s+bl=(-?\d+(?:\.\d+)?))?'
    r'(?:\s+ov=(-?\d+(?:\.\d+)?))?'
    r'(?:\s+g=(-?\d+(?:\.\d+)?))?'
    r'(?:\s+L=(\d+))?\s*$')
SEG_RE = re.compile(
    r'^([a-z]+)\s+->\s+(?:rerank\[(applied|not-applied)\]:\s+)?(.+)$')
META_RE = re.compile(r'(\w+)=([^\s]+)')


def unescape_ctx(tail):
    return tail.replace("\\n", "\n").replace('\\"', '"')


def parse_log(text):
    """Returns (entries, seg_rows, nil_count). Each entry is a
    dict with seq/buffer/changed/ctx_len/ctx_tail/meta/pinned/
    candidates; candidates keep log order (= rank before)."""
    entries, seg_rows = [], []
    nil_count = 0
    current = None
    in_seg = False
    for line in text.splitlines():
        if line.startswith("--- seg ---"):
            in_seg = True
            continue
        if line.startswith("--- rerank detail"):
            in_seg = False
            continue
        if in_seg:
            m = SEG_RE.match(line.strip())
            if m:
                seg_rows.append({
                    "buffer": m.group(1),
                    "rerank": m.group(2),  # None = engine order
                    "top": [t.strip() for t in m.group(3).split(" / ")],
                })
            continue
        m = NIL_RE.match(line)
        if m:
            nil_count += 1
            current = None
            continue
        m = HEADER_RE.match(line)
        if m:
            meta = dict(META_RE.findall(m.group(6)))
            pinned = meta.pop("pin", "")
            current = {
                "seq": int(m.group(1)),
                "buffer": m.group(2),
                "changed": m.group(3) == "true",
                "ctx_len": int(m.group(4)),
                "ctx_tail": unescape_ctx(m.group(5)),
                "meta": meta,
                "pinned": pinned.split(",") if pinned else [],
                "candidates": [],
            }
            entries.append(current)
            continue
        m = CAND_RE.match(line)
        if m and current is not None:
            current["candidates"].append({
                "before": int(m.group(1)),
                "after": int(m.group(2)),
                "text": m.group(3),
                "consumed": int(m.group(4)),
                "source": m.group(5),
                "e": int(m.group(6)),
                "m": None if m.group(7) in (None, "-")
                     else float(m.group(7)),
                "bl": None if m.group(8) is None else float(m.group(8)),
                "ov": None if m.group(9) is None else float(m.group(9)),
                "g": None if m.group(10) is None
                     else float(m.group(10)),
                "boost": int(m.group(11)) if m.group(11) else 0,
            })
    for entry in entries:
        entry["candidates"].sort(key=lambda c: c["before"])
    entries.sort(key=lambda e: e["seq"])
    return entries, seg_rows, nil_count


def infer_picks(entries):
    """Attach entry['pick'] (candidate text or None) and
    entry['pick_how']. See module docstring for assumptions."""
    for i, entry in enumerate(entries):
        entry["pick"] = None
        entry["pick_how"] = "no-next-ctx"
        if i + 1 >= len(entries):
            continue
        nxt = entries[i + 1]
        delta = nxt["ctx_len"] - entry["ctx_len"]
        if delta <= 0:
            entry["pick_how"] = "ctx-not-grown"
            continue
        tail, nt = entry["ctx_tail"], nxt["ctx_tail"]
        if delta > len(nt):
            entry["pick_how"] = "appended-longer-than-tail"
            continue
        appended = nt[len(nt) - delta:]
        overlap = nt[:len(nt) - delta]
        # The pre-existing context must agree where both tails
        # cover it; disagreement means another document/app or
        # an edit, and the append is not this entry's pick.
        if overlap and not tail.endswith(overlap[-len(tail):]) \
                and not overlap.endswith(tail):
            entry["pick_how"] = "ctx-overlap-mismatch"
            continue
        matches = [c["text"] for c in entry["candidates"]
                   if appended.startswith(c["text"])]
        if not matches:
            entry["pick_how"] = "appended-matches-no-candidate"
            continue
        entry["pick"] = max(matches, key=len)
        entry["pick_how"] = "next-ctx-append"


def blend_scores(entry, weight_for, override_w, margin,
                 gram_w=SHIPPED_GRAM_W):
    """{candidate index: blend} for scored candidates.
    weight_for(source) -> model weight for that lane."""
    cands = entry["candidates"]
    groups = defaultdict(list)
    for idx, c in enumerate(cands):
        if c["m"] is not None or c["g"] is not None:
            groups[(c["consumed"],
                    c["source"] in CORRECTION_SOURCES)].append(idx)
    blends = {}
    for idxs in groups.values():
        beam_best = max((cands[i]["m"] for i in idxs
                         if cands[i]["source"] == "beam"
                         and cands[i]["m"] is not None),
                        default=None)
        for i in idxs:
            c = cands[i]
            key = (c["e"]
                   + weight_for(c["source"]) * (c["m"] or 0)
                   + gram_w * (c["g"] or 0))
            if (c["source"] == "beam" and beam_best is not None
                    and c["m"] is not None):
                key -= override_w * max(
                    0.0, beam_best - c["m"] - margin)
            blends[i] = key
    return blends


def replay_order(entry, weight_for, override_w=SHIPPED_W,
                 margin=SHIPPED_MARGIN, gate=0,
                 gram_w=SHIPPED_GRAM_W):
    """Replayed candidate texts in order (logged head only)."""
    cands = entry["candidates"]
    blends = blend_scores(entry, weight_for, override_w,
                          margin, gram_w)
    order = list(range(len(cands)))
    groups = defaultdict(list)
    for idx in blends:
        c = cands[idx]
        groups[(c["consumed"],
                c["source"] in CORRECTION_SOURCES)].append(idx)
    for slots in groups.values():
        if len(slots) < 2:
            continue
        ranked = sorted(slots, key=lambda i: -blends[i])
        for slot, src in zip(sorted(slots), ranked):
            order[slot] = src
    # Pin learned words into the top 3, relative order kept
    # (engine iterates pinned reversed, inserting at index 2).
    texts = [cands[i]["text"] for i in order]
    for word in reversed(entry["pinned"]):
        if word in texts:
            at = texts.index(word)
            if at >= 3:
                texts.insert(2, texts.pop(at))
    if gate and texts and cands and texts[0] != cands[0]["text"]:
        # Hypothetical promotion gate: the new top-1 must beat
        # the engine top-1's blend by the gate, else the whole
        # rerank is not applied. Unscored top-1 (m=-) cannot be
        # beaten on blend, so the gate blocks.
        new_idx = next(i for i, c in enumerate(cands)
                       if c["text"] == texts[0])
        lead = blends.get(new_idx, -math.inf) \
            - blends.get(0, math.inf)
        if lead < gate:
            texts = [c["text"] for c in cands]
    return texts


def evaluate(entries, weight_for, override_w=SHIPPED_W,
             margin=SHIPPED_MARGIN, gate=0,
             gram_w=SHIPPED_GRAM_W):
    """Changed rates over all entries; accuracy only over
    entries with an inferred pick."""
    changed = top_changed = 0
    truth_n = top1 = top3 = 0
    for entry in entries:
        before = [c["text"] for c in entry["candidates"]]
        after = replay_order(entry, weight_for, override_w,
                             margin, gate, gram_w)
        changed += int(after != before)
        top_changed += int(bool(after and before)
                           and after[0] != before[0])
        if entry["pick"] is not None:
            truth_n += 1
            top1 += int(bool(after) and after[0] == entry["pick"])
            top3 += int(entry["pick"] in after[:3])
    return {"n": len(entries), "changed": changed,
            "top1_changed": top_changed, "truth_n": truth_n,
            "top1": top1, "top3": top3}


def fmt_row(label, r):
    acc = (f"top1={r['top1']}/{r['truth_n']} "
           f"top3={r['top3']}/{r['truth_n']}"
           if r["truth_n"] else "top1=n/a (no inferred picks)")
    return (f"{label:<28} changed={r['changed']}/{r['n']} "
            f"top1_changed={r['top1_changed']}/{r['n']} {acc}")


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("log", help="PerfLog text file (local only)")
    p.add_argument("--json", action="store_true",
                   help="also print machine-readable results")
    args = p.parse_args()
    with open(args.log, encoding="utf-8", errors="replace") as f:
        entries, seg_rows, nil_count = parse_log(f.read())
    if not entries:
        print("no rerank detail entries parsed; is this a PerfLog "
              "copy with the rerank detail section?")
        return 1
    infer_picks(entries)
    results = {}

    truth = [e for e in entries if e["pick"] is not None]
    how = defaultdict(int)
    for e in entries:
        how[e["pick_how"]] += 1
    print(f"entries={len(entries)} scores_nil={nil_count} "
          f"seg_rows={len(seg_rows)}")
    print("pick inference: " + " ".join(
        f"{k}={v}" for k, v in sorted(how.items())))
    if truth:
        engine_top1 = sum(
            e["candidates"][0]["text"] == e["pick"] for e in truth)
        logged_top1 = sum(
            min(e["candidates"], key=lambda c: c["after"])["text"]
            == e["pick"] for e in truth)
        print(f"inferred-pick baseline: engine top1="
              f"{engine_top1}/{len(truth)} logged-rerank top1="
              f"{logged_top1}/{len(truth)}")
    else:
        print("inferred-pick baseline: none; accuracy not "
              "reported, changed rates only")

    # Sanity: shipped parameters must reproduce the logged
    # after-order. A mismatch means the log format or the
    # replay model drifted from the device code.
    match = 0
    for e in entries:
        logged = [c["text"] for c in sorted(
            e["candidates"], key=lambda c: c["after"])]
        replayed = replay_order(e, lambda s: SHIPPED_W)
        match += int(logged == replayed)
    print(f"baseline replay (w=200, margin=2, gram_w=300) "
          f"reproduces logged "
          f"order: {match}/{len(entries)}")
    results["baseline_match"] = [match, len(entries)]

    # seg cross-check: logged applied top-3 vs detail after-order
    # for the same buffer (last detail entry wins).
    detail_top3 = {}
    for e in entries:
        detail_top3[e["buffer"]] = [c["text"] for c in sorted(
            e["candidates"], key=lambda c: c["after"])][:3]
    seg_checked = seg_agree = 0
    for row in seg_rows:
        if row["rerank"] == "applied" \
                and row["buffer"] in detail_top3:
            seg_checked += 1
            seg_agree += int(row["top"] == detail_top3[row["buffer"]])
    if seg_checked:
        print(f"seg applied top3 agrees with detail after-order: "
              f"{seg_agree}/{seg_checked}")

    print("\nuniform weight (override coefficient = w):")
    results["uniform_w"] = {}
    for w in (100, 150, 200, 250, 300, 400):
        r = evaluate(entries, lambda s, w=w: w, override_w=w)
        results["uniform_w"][w] = r
        print("  " + fmt_row(f"w={w}", r))

    print("\nexact-lane weight (beam/correction w=200, "
          "override coefficient 200):")
    results["exact_w"] = {}
    for we in (200, 300, 434):
        r = evaluate(
            entries,
            lambda s, we=we: we if s in ("exact", "phrase") else 200)
        results["exact_w"][we] = r
        print("  " + fmt_row(f"wexact={we} wbeam=200", r))

    print("\nbeam override margin at w=200 (nats; inf = off):")
    results["margin"] = {}
    for margin in (0, 1, 2, 3, math.inf):
        r = evaluate(entries, lambda s: SHIPPED_W, margin=margin)
        results["margin"][str(margin)] = r
        print("  " + fmt_row(f"margin={margin}", r))

    print("\npromotion gate at w=200 (hypothetical; whole rerank "
          "blocked unless new top1 blend lead >= gate):")
    results["gate"] = {}
    for gate in (0, 100, 200, 400):
        r = evaluate(entries, lambda s: SHIPPED_W, gate=gate)
        results["gate"][gate] = r
        print("  " + fmt_row(f"gate={gate}", r))

    print("\ngram weight at w=200 (300 shipped; pre-gram "
          "logs have no g= and do not move):")
    results["gram_w"] = {}
    for gw in (0, 150, 300, 450, 600):
        r = evaluate(entries, lambda s: SHIPPED_W, gram_w=gw)
        results["gram_w"][gw] = r
        print("  " + fmt_row(f"gram_w={gw}", r))

    print("\nhead truncation:")
    r = evaluate(entries, lambda s: SHIPPED_W)
    print("  " + fmt_row("head=10 (as logged)", r))
    print("  head=16: NOT SIMULATABLE from this log -- "
          "candidates 11-16 and their e/m are not recorded; "
          "needs a log format change or on-device A/B")
    results["head"] = {"10": r, "16": "not simulatable"}

    if args.json:
        print("\n" + json.dumps(results, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
