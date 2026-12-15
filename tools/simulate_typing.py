#!/usr/bin/env python3
"""Typing simulation on top of eval_rank's engine mirror.

Validation only, not shipped. Compares gram-in-beam on/off
(same keep 4/8/4/4 both sides; the shipped keep-5 baseline
numbers are in the Engine comment sweep) over:
- clean accuracy by sentence length
- per-key prefixes: at each syllable boundary, is the
  expected prefix text in top1/top5, and how often does
  top1 flip between consecutive keys (stability)
- typo injection: adjacent-key substitution, one-letter
  deletion (漏键), one-letter insertion (多键)
- context: gram score of the expected sentence vs the
  engine top1 given a fixed preceding context, using the
  GramModel scoring port (fragments ending at each
  position, lengths 3/4/6/7)
- cost: gram lookups and expansions per assemble call

Usage:
  python3 tools/simulate_typing.py --db DB --samples S.jsonl \
      --addon-json A.json ... --gram-bin wanxiang-gram.bin
"""
import argparse
import json
import struct
import sys
import time
from collections import defaultdict

sys.path.insert(0, "tools")
import eval_rank as E


def gram_raw(fragment):
    if E.GRAM_DATA is None:
        return None
    h = 14695981039346656037
    for b in fragment.encode():
        h ^= b
        h = (h * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    h ^= h >> 30
    h = (h * 0xBF58476D1CE4E5B9) & 0xFFFFFFFFFFFFFFFF
    h ^= h >> 27
    h = (h * 0x94D049BB133111EB) & 0xFFFFFFFFFFFFFFFF
    h ^= h >> 31
    fp = h >> 44 or 1
    idx = h % E.GRAM_SLOTS
    for _ in range(E.GRAM_SLOTS):
        slot = struct.unpack_from("<I", E.GRAM_DATA, 64 + idx * 4)[0]
        if slot == 0:
            return None
        if slot >> 12 == fp:
            return (slot & 0xFFF) / 100.0
        idx = (idx + 1) % E.GRAM_SLOTS
    return None


BASELINE = {3: 12.5, 4: 16.0, 6: 17.5, 7: 20.0}


def gram_context_score(context, candidate):
    tail = context[-6:]
    combined = tail + candidate
    total = 0.0
    for pos in range(len(tail), len(combined)):
        best = 0.0
        for length in (3, 4, 6, 7):
            start = pos - length + 1
            if start < 0:
                continue
            value = gram_raw(combined[start:pos + 1])
            if value is not None:
                best = max(best, value - BASELINE[length])
        total += min(max(best, 0.0), 2.0)
    return total / max(len(candidate), 1)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--db", required=True)
    p.add_argument("--samples", required=True)
    p.add_argument("--addon-json", action="append", default=[])
    p.add_argument("--gram-bin", required=True)
    p.add_argument("--limit", type=int, default=0)
    args = p.parse_args()
    by_code, _ = E.load_db(args.db)
    overlay = {}
    if args.addon_json:
        E.apply_addon_packs(by_code, overlay, args.addon_json)
    E.WORD_SCORE = E.build_word_score(by_code, overlay)
    E.load_gram(args.gram_bin)
    samples = [json.loads(l) for l in open(args.samples, encoding="utf-8")]
    samples = [s for s in samples if s.get("kind") == "rank"
               and len(s["code"]) >= 6]
    if args.limit:
        samples = samples[:args.limit]
    print(f"samples={len(samples)}")

    def assemble(code):
        return E.assemble_full(code, by_code, 9750, overlay,
                               penalty=2600)[0]

    for label, gram_w, penalty in (("gram-off", 0, 0),
                                   ("gram-on", 600, 200)):
        E.GRAM_W = gram_w
        E.NONCOLL_PENALTY = penalty
        t0 = time.time()
        E.GRAM_LOOKUPS[0] = 0
        calls = 0
        buckets = defaultdict(lambda: [0, 0, 0])
        for s in samples:
            got = assemble(s["code"])
            calls += 1
            syl = len(s["code"]) // 2
            key = "short<=5" if syl <= 5 else "long>=6"
            for k in (key, "all"):
                buckets[k][0] += 1
                buckets[k][1] += bool(got and got[0] == s["expect"])
                buckets[k][2] += s["expect"] in got[:5]
        for k in ("short<=5", "long>=6", "all"):
            n, t1, t5 = buckets[k]
            if n:
                print(f"[{label}] clean {k}: top1={t1}/{n} "
                      f"({t1/n:.1%}) top5={t5}/{n} ({t5/n:.1%})")
        # Per-key prefixes (every syllable boundary >=2).
        pk = [0, 0, 0]
        flips = keys = 0
        for s in samples:
            syl = len(s["code"]) // 2
            prev_top = None
            for k in range(2, syl + 1):
                got = assemble(s["code"][:k * 2])
                calls += 1
                expect_prefix = s["expect"][:k]
                pk[0] += 1
                pk[1] += bool(got and got[0] == expect_prefix)
                pk[2] += expect_prefix in got[:5]
                if prev_top is not None and got:
                    keys += 1
                    flips += not got[0].startswith(prev_top)
                prev_top = got[0] if got else prev_top
        print(f"[{label}] per-key prefix: top1={pk[1]}/{pk[0]} "
              f"({pk[1]/pk[0]:.1%}) top5={pk[2]}/{pk[0]} "
              f"({pk[2]/pk[0]:.1%}) top1-not-extended/key={flips}/{keys} "
              f"({flips/max(keys,1):.1%})")
        # Typo injection: neighbour / deletion / insertion.
        for kind in ("neighbour", "deletion", "insertion"):
            rec = [0, 0, 0]
            for idx, s in enumerate(samples, 1):
                code = s["code"]
                pos = (idx * 3 + 1) % len(code)
                if kind == "neighbour":
                    noisy = E.inject_error(code, idx)
                elif kind == "deletion":
                    noisy = code[:pos] + code[pos + 1:]
                else:
                    noisy = code[:pos] + code[pos] + code[pos:]
                got = assemble(noisy)
                calls += 1
                rec[0] += 1
                rec[1] += s["expect"] in got[:3]
                rec[2] += s["expect"] in got[:5]
            print(f"[{label}] typo {kind}: top3={rec[1]}/{rec[0]} "
                  f"({rec[1]/rec[0]:.1%}) top5={rec[2]}/{rec[0]} "
                  f"({rec[2]/rec[0]:.1%})")
        elapsed = time.time() - t0
        print(f"[{label}] cost: calls={calls} "
              f"gram_lookups/call={E.GRAM_LOOKUPS[0]/calls:.0f} "
              f"offline_ms/call={elapsed*1000/calls:.2f} "
              f"(python, relative only)")

    # Context discrimination (gram only, no model offline):
    # expected sentence should outscore a same-code rival.
    contexts = ["我今天想吃", "这个问题", "请帮我", "明天我们"]
    wins = total = 0
    for s in samples[:200]:
        got = assemble(s["code"])
        if not got or got[0] == s["expect"]:
            continue
        for ctx in contexts:
            total += 1
            wins += gram_context_score(ctx, s["expect"]) > \
                gram_context_score(ctx, got[0])
    if total:
        print(f"[context] gram prefers expected over engine "
              f"top1 rival: {wins}/{total} ({wins/total:.1%})")


if __name__ == "__main__":
    main()
