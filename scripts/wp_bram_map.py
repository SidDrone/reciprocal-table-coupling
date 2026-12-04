#!/usr/bin/env python3
"""
wp_bram_map.py - EXP-109(c): block-RAM model of the four exponent placements over range w and
worst-case precision p = ceil(log2(1/delta)). A deterministic model, no data (the paper's
equations and the 7-series RAMB18 aspect ratios); it supports the (w, p) sentence of the draft.

Per (w, p), table only, BRAM18 by seg_family_analysis.bram18 (fewest RAMB18 over 7-series aspects):
  shared    depth 2^w, E_sh = w + p bits                       (eq. entry)
  stored    depth 2^w, E_st = p - 1 + ceil(log2(w + 1)) bits   (eq. stored)
  segmented depth 2^k, Q1.f entries (f + 1 bits); worst case delta <= 2^(k-f-1) + 2^-(k-g) <= 2^-p,
            covering w with NSEG = ceil((w - k)/g) + 1 <= 8 segments; minimized over g = 1..4, k, f
            (f the smallest that meets the bound; entries up to 36 bits; k <= w, since k > w
            is just a deeper direct table)
  computed  CLZ: no BRAM (a small distributed ROM), not tabulated
Depth is set by w for shared and stored (range-indexed) and by p for segmented (precision-indexed).

Usage:  python scripts/wp_bram_map.py    -> paper/notes/wp_bram_map.csv (+ table on stdout)
"""

from __future__ import annotations

import csv
import math
from pathlib import Path

from seg_family_analysis import bram18

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT = REPO_ROOT / "paper" / "notes" / "wp_bram_map.csv"
WS = range(10, 18)
PS = range(5, 15)
MAX_SEG = 8
MAX_ENTRY = 36


def shared(w: int, p: int) -> int:
    return bram18(1 << w, w + p)


def stored(w: int, p: int) -> int:
    return bram18(1 << w, p - 1 + math.ceil(math.log2(w + 1)))


def segmented(w: int, p: int):
    best = None
    for g in range(1, 5):
        for k in range(p + g + 1, w + 1):          # truncation term needs k - g > p
            if math.ceil((w - k) / g) + 1 > MAX_SEG:
                continue
            slack = 2.0 ** -p - 2.0 ** -(k - g)
            f = math.ceil(k - 1 - math.log2(slack))
            if f + 1 > MAX_ENTRY:
                continue
            cost = (bram18(1 << k, f + 1), f + 1, k, g)
            if best is None or cost < best:
                best = cost
    return best                                    # (BRAM18, entry bits, k, g) or None


def main() -> int:
    rows = []
    for w in WS:
        for p in PS:
            sg = segmented(w, p)
            rows.append({"w": w, "p": p, "shared": shared(w, p), "stored": stored(w, p),
                         "seg": sg[0] if sg else None, "seg_entry": sg[1] if sg else None,
                         "seg_k": sg[2] if sg else None, "seg_g": sg[3] if sg else None})
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with OUT.open("w", newline="", encoding="utf-8") as fh:
        wr = csv.DictWriter(fh, fieldnames=list(rows[0]))
        wr.writeheader()
        wr.writerows(rows)
    print("BRAM18 shared / stored / segmented (model, table only); '-' = segmenting cannot help (it would need k > w)")
    print("w\\p " + "".join(f"{p:>12d}" for p in PS))
    for w in WS:
        cells = []
        for p in PS:
            r = next(x for x in rows if x["w"] == w and x["p"] == p)
            cells.append(f"{r['shared']}/{r['stored']}/{'-' if r['seg'] is None else r['seg']}".rjust(12))
        print(f"{w:>3d} " + "".join(cells))
    print(f"wrote {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
