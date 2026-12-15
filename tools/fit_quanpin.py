#!/usr/bin/env python3
"""Grid-fit the quanpin scoring-model weights on the
offline eval sets in eval_quanpin.py (20 lane cases +
33 sentences + 31 initials + 10 exact). Objective:
sum over sets of top1 + 0.5*top3, lane cases must stay
20/20. Each grid point runs eval_quanpin.py as a
subprocess with QP_* env overrides; results print as a
table for tools/FITTING.md. Usage: fit_quanpin.py [db]
"""
import itertools
import os
import re
import subprocess
import sys

GRID = {
    "QP_OFF_INITIALS": [-250, -450, -650],
    "QP_BEAM_WORD_PENALTY": [1800, 2400, 3000],
    "QP_OFF_SINGLE_INITIAL": [-1600, -2200, -2800],
}


def run(env_extra, db):
    env = dict(os.environ, **env_extra)
    out = subprocess.run(
        [sys.executable, "tools/eval_quanpin.py", db],
        capture_output=True, text=True, env=env).stdout
    lane = re.search(r"(\d+)/20 passed", out)
    score = 0.0
    detail = {}
    for label in ("initials", "exact", "sentences"):
        m = re.search(rf"{label} top1 (\d+)/\d+ top3 (\d+)/", out)
        if m:
            detail[label] = (int(m.group(1)), int(m.group(2)))
            score += int(m.group(1)) + 0.5 * int(m.group(2))
    return (int(lane.group(1)) if lane else 0), score, detail


def main():
    db = sys.argv[1] if len(sys.argv) > 1 else \
        "Keyboard/unified_dict.db"
    keys = list(GRID)
    best = None
    for values in itertools.product(*(GRID[k] for k in keys)):
        extra = {k: str(v) for k, v in zip(keys, values)}
        lane, score, detail = run(extra, db)
        print(extra, "lane", lane, "score", score, detail,
              flush=True)
        if lane == 20 and (best is None or score > best[0]):
            best = (score, extra, detail)
    print("BEST", best)


if __name__ == "__main__":
    main()
