#!/usr/bin/env python3
"""
gen_recip_lut_ss.py - Stored-shift reciprocal table for the direct-indexed L2 path.

Each 18-bit entry carries its own binary exponent instead of sharing one fixed point:
    entry[d] = {k'[3:0], M[13:0]},   M = round(2^(14 + k) / d),  k' = k + 1,
with k the largest integer >= -1 such that M <= 2^14 - 1. M is therefore normalized
(M >= 2^13 for every d >= 1), so the relative rounding error is <= 2^-14 for every d,
independent of the address range: the per-entry exponent removes the range-precision
coupling of a shared fixed point at the cost of 4 word bits and an output shifter
(rtl/feature_unit_l2_ss.v):
    obi = round_half_up(numer * M * 2^(1 - k'))     (Q2.14)
Entry 0 (d = 0, empty book; numer = 0 there) is 0.

General mantissa width m (--mant-w, default 14): M = round(2^(m-1+k')/d) in
[2^(m-1), 2^m), relative entry error <= 2^-m, and
    obi = round_half_up(numer * M * 2^(15 - m - k'))
which is the formula above at m = 14 (rtl/feature_unit_l2_ss.v, parameter MANT_W).

--hidden (EXP-104): M always has its top bit set (M >= 2^(m-1)), so it is not stored:
entry[d] = {k'[3:0], M[m-2:0]}, an (m+3)-bit word; the RTL (HIDDEN = 1) re-inserts it.
Same arithmetic as the full table. Entry 0 stays 0 (numer = 0 there).

Usage: python scripts/gen_recip_lut_ss.py                         -> data/recip_lut_l2_ss.hex (4096 x 18)
       python scripts/gen_recip_lut_ss.py --addr-w 13             -> data/recip_lut_l2_ss_w13.hex (8192 x 18)
       python scripts/gen_recip_lut_ss.py --addr-w 13 --mant-w 5  -> data/recip_lut_l2_ss_w13_m5.hex (8192 x 9)
(The 4-bit exponent field covers k' <= 15, i.e. any w <= 14.)
"""

from __future__ import annotations

import argparse
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SHIFT_W = 4


def entry(d: int, mant_w: int = 14) -> tuple[int, int]:
    """(k', M) for denominator d >= 1: the largest k' <= 15 with M <= 2^m - 1."""
    for kp in range(15, -1, -1):
        e = mant_w - 1 + kp                  # M = round(2^e / d); e >= m - 1 >= 0
        m = ((1 << (e + 1)) + d) // (2 * d)  # round half up
        if m <= (1 << mant_w) - 1:
            return kp, m
    raise ValueError(d)


def main() -> int:
    ap = argparse.ArgumentParser(description="stored-shift reciprocal table")
    ap.add_argument("--addr-w", type=int, default=12)
    ap.add_argument("--mant-w", type=int, default=14)
    ap.add_argument("--hidden", action="store_true", help="do not store the leading 1 (EXP-104)")
    args = ap.parse_args()
    ADDR_W, MANT_W = args.addr_w, args.mant_w
    stored_w = MANT_W - 1 if args.hidden else MANT_W
    if not 1 <= ADDR_W <= 14:
        raise SystemExit("the 4-bit exponent field covers w <= 14")
    suffix = (("" if ADDR_W == 12 else f"_w{ADDR_W}") + ("" if MANT_W == 14 else f"_m{MANT_W}")
              + ("_h" if args.hidden else ""))
    out = REPO_ROOT / "data" / f"recip_lut_l2_ss{suffix}.hex"
    digits = (SHIFT_W + stored_w + 3) // 4
    worst = 0.0
    with out.open("w", encoding="ascii", newline="\n") as fh:
        fh.write("0" * digits + "\n")
        for d in range(1, 1 << ADDR_W):
            kp, m = entry(d, MANT_W)
            assert 0 <= kp <= 15 and (1 << (MANT_W - 1)) <= m < (1 << MANT_W), (d, kp, m)
            worst = max(worst, abs(m * d / 2.0 ** (MANT_W - 1 + kp) - 1.0))
            fh.write(f"{(kp << stored_w) | (m & ((1 << stored_w) - 1)):0{digits}X}\n")
    print(f"wrote {out} ({1 << ADDR_W} x {SHIFT_W + stored_w}); worst relative entry error {worst:.3e} "
          f"(bound 2^-{MANT_W} = {2.0 ** -MANT_W:.3e})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
