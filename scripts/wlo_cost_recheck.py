#!/usr/bin/env python3
"""
wlo_cost_recheck.py - EXP-104 H5: do WLO's picks move when a shared-exponent entry
is priced at f + 1 bits (unsigned Q1.f) instead of f + 2 (Q2.f)?

The accuracy of every (w, f) point is unchanged (the dropped bit only ever held
entry 0, which is read only when the numerator is 0); only the BRAM18 cost, and so
WLO's cheapest-point pick, can move. For every workload of mean_premium.workloads()
(the 37 of Table I) this evaluates the EXP-083 grid once (w = 8..16, f = 8..18,
wlo_baseline.evaluate) and picks under both costs:
  - rel_p99 <= 2% on all 37 workloads (Table I "WLO" column; EXP-083/090/093);
  - the EXP-083 targets (SQNR 30..60 dB, rel_p99 5..0.5%) on the five clean workloads
    (AAPL, AMZN, GOOG, Geneva, Sahara) -> the "feasible in 28, rule's w in 25" count.
Old-cost picks are the reproduction check against those committed counts.

Usage: python scripts/wlo_cost_recheck.py   -> paper/notes/wlo_cost_recheck.csv
"""

from __future__ import annotations

import csv
from pathlib import Path

import mean_premium as MP
import wlo_baseline as W

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT = REPO_ROOT / "paper" / "notes" / "wlo_cost_recheck.csv"
CLEAN = {"AAPL", "AMZN", "GOOG", "Geneva", "Sahara"}


def pick(rows, metric, target, extra):
    priced = [dict(r, bram18=W.bram18(r["w"], r["f"] + extra)) for r in rows]
    return W.wlo_pick(priced, metric, target, None)


def main() -> int:
    out = []
    for group, name, num, d in MP.workloads():
        if d is None:
            continue
        keep = d > 0  # d == 0 is the gate's (wlo_baseline docstring)
        d = d[keep]
        if num is not None:
            num = num[keep]
        rule_w = W.rule_width(d)[0]
        rows = [W.evaluate(num, d, w, f) for w in range(8, 17) for f in range(8, 19)]
        cases = [("rel_p99", 0.02)]
        if name in CLEAN:
            cases = ([("sqnr_db", t) for t in W.K_SQNR_TARGETS_DB]
                     + [("rel_p99", t) for t in W.K_REL_P99_TARGETS])
        for metric, target in cases:
            old, new = pick(rows, metric, target, 2), pick(rows, metric, target, 1)
            out.append({
                "group": group, "workload": name, "metric": metric, "target": target, "rule_w": rule_w,
                "old_w": old["w"] if old else "", "old_f": old["f"] if old else "",
                "old_bram18": old["bram18"] if old else "",
                "new_w": new["w"] if new else "", "new_f": new["f"] if new else "",
                "new_bram18": new["bram18"] if new else "",
            })
            print(f"{name:<24} {metric:>8} {target:>6}  rule w={rule_w}  "
                  f"old {out[-1]['old_w']}/{out[-1]['old_f']}/{out[-1]['old_bram18']}  "
                  f"new {out[-1]['new_w']}/{out[-1]['new_f']}/{out[-1]['new_bram18']}")
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with OUT.open("w", newline="", encoding="utf-8") as fh:
        wr = csv.DictWriter(fh, fieldnames=list(out[0]))
        wr.writeheader()
        wr.writerows(out)

    def count(rows, key):
        feas = [r for r in rows if r[key + "_w"] != ""]
        return len(feas), sum(r[key + "_w"] == r["rule_w"] for r in feas)

    p2 = [r for r in out if r["metric"] == "rel_p99" and r["target"] == 0.02]
    ex = [r for r in out if r["workload"] in CLEAN]
    for key in ("old", "new"):
        n, k = count(p2, key)
        n5, k5 = count(ex, key)
        print(f"{key}: rel_p99 2%: rule w = WLO w on {k}/{n}; EXP-083 grid (5 clean): feasible {n5}, rule w {k5}")
    moved = [r for r in out if (r["old_w"], r["old_f"]) != (r["new_w"], r["new_f"])]
    moved_w = [r for r in out if r["old_w"] != r["new_w"]]
    print(f"picks that move: {len(moved)} (address width moves in {len(moved_w)})")
    for r in moved:
        print("  ", r)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
