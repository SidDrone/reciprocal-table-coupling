#!/usr/bin/env python3
"""
seg_family_analysis.py - Exact error and memory analysis of the reciprocal-table
family between the direct table and full (CLZ) normalization.

Family (rtl/feature_unit_l2_seg.v): index directly below 2^m, by d >> g*s above it.
    T[i] = round(2^f / i),  1/d ~ T[d >> g*s] / 2^(f + g*s)
Worst-case relative error of the reciprocal over every integer d:

    delta(m, g, f) <= 2^(m - f - 1) + 2^-(m - g)      rounding + index truncation

  m = range width (no coarse segment): second term absent -> delta = 2^(m-f-1), the
      shared exponent's range-precision coupling (eq. 1 of the draft, EXP-086).
  In the draft's terms this is a fourth placement: the exponent is DERIVED FROM THE
  ADDRESS (which segment d falls in), so it costs no entry bits and no table depth.
  The two terms balance at m* = (f + 1 + g) / 2: below it truncation dominates,
  above it rounding does. A direct table sits at the far rounding-dominated end.

Everything in part 1 and 2 is EXACT enumeration over every denominator 1..10230 (the
whole post-ingestion range, 2 x 5 x 1023); no sampling and no workload data, so it
runs from a clean checkout. Part 3 (data-weighted, the EXP-088 basis) runs only when
a tick file is available.

Part 1  reciprocal error per design: exact max over all d, the closed-form bound,
        BRAM18 cost (RAMB18 aspect ratios; reproduces EXP-078 / EXP-086 costs)
Part 2  how much of a direct table is redundant: distinct entries, and the exact
        minimum number of distinct reciprocal values any scheme needs for a given
        relative error over the integers 1..D (greedy interval cover, optimal)
Part 3  output error in Q2.14 units against exact unclamped division: every d with
        the most one-sided book it admits (the worst case for absolute error) plus
        seeded random books; AAPL ticks and stateful decision flips when present

Usage:
    python scripts/seg_family_analysis.py
    python scripts/seg_family_analysis.py --ticks data/tick_data_full_aapl_lobster_2012-06-21.csv
"""

from __future__ import annotations

import argparse
import math
import random
from pathlib import Path
from typing import Callable, Dict, List, Sequence, Tuple

import arch_accuracy as A
import clz_safety_gap as C
import gen_l2_seg_vectors as V
import sizing_calculus as S

REPO_ROOT = Path(__file__).resolve().parent.parent
K_D_MAX = V.K_D_MAX            # 10230
K_SIDE_MAX = V.K_SIDE_MAX      # 5115
K_DEFAULT_TICKS = REPO_ROOT / "data" / "tick_data_full_aapl_lobster_2012-06-21.csv"
K_SEED = 20261114
K_N_RANDOM = 200_000

K_F = V.K_FRAC                 # 17: Q1.17 in 18 bits, the rule's format since EXP-104

# (label, m, g, nseg): the five simulated / synthesized points (sim_l2_seg_exact.sh,
# synth_l2_seg_kernels.tcl), then one analysis-only point with a finer step.
K_SEG_POINTS: List[Tuple[str, int, int, int]] = [
    ("seg m=12 g=2 (rule's table, clamp -> shift)", 12, 2, 2),
    ("seg m=11 g=3 (two segments)", 11, 3, 2),
    ("seg m=11 g=1 (four segments)", 11, 1, 4),
    ("seg m=10 g=4 (two segments)", 10, 4, 2),
    ("seg m=10 g=2 (three segments)", 10, 2, 3),
    ("seg m=10 g=1 (five segments)", 10, 1, 5),
]


def bram18(entries: int, width: int) -> int:
    """Fewest RAMB18 for an entries x width ROM over the 7-series aspect ratios."""
    return min(math.ceil(entries / dep) * math.ceil(width / wd)
               for dep, wd in ((16384, 1), (8192, 2), (4096, 4), (2048, 9), (1024, 18), (512, 36)))


def direct_table(w: int, f: int) -> List[int]:
    """Shared-exponent table in Q1.f: round(2^f / d), entry 0 = 0 (EXP-104)."""
    return [0] + [((1 << f) + d // 2) // d for d in range(1, 1 << w)]


def seg_recip_rel(d: int, lut: Sequence[int], m: int, g: int, nseg: int, frac: int = K_F) -> float:
    s = V.segment(d, m, g, nseg)
    return lut[d >> (g * s)] * d / float(1 << (frac + g * s)) - 1.0


def min_distinct_values(d_max: int, delta: float) -> int:
    """Exact minimum number of reciprocal values r such that every integer d in
    1..d_max has some r with |r*d - 1| <= delta. One value covers the integers in
    [(1-delta)/r, (1+delta)/r], a ratio (1+delta)/(1-delta); greedy left-to-right
    interval cover is optimal."""
    ratio = (1.0 + delta) / (1.0 - delta)
    count, d = 0, 1
    while d <= d_max:
        count += 1
        d = math.floor(d * ratio) + 1
    return count


def part1() -> None:
    print("Part 1 - reciprocal relative error, EXACT over every d in 1..%d\n" % K_D_MAX)
    print(f"  {'design':<46} {'table':>10} {'BRAM18':>6} {'max |rel|':>10} {'bound':>9} {'covers':>12}")

    def row(label: str, table: str, cost: object, mx: float, bound: object, covers: str) -> None:
        b = f"{bound:9.5f}" if isinstance(bound, float) else f"{bound:>9}"
        print(f"  {label:<46} {table:>10} {cost!s:>6} {mx:>10.5f} {b} {covers:>12}")

    for w, f in ((12, 17), (14, 17), (14, 18)):
        lut = direct_table(w, f)
        top = min(K_D_MAX, (1 << w) - 1)
        mx = max(abs(lut[d] * d / float(1 << f) - 1.0) for d in range(1, top + 1))
        tag = "rule" if w == 12 else "worst-case range"
        row(f"shared w={w} Q1.{f} ({tag})", f"{1 << w}x{f + 1}", bram18(1 << w, f + 1), mx,
            2.0 ** (w - f - 1), f"d<={top}" + (" CLAMP" if top < K_D_MAX else ""))

    for label, m, g, nseg in K_SEG_POINTS:
        lut = V.seg_table(m)
        rel = [seg_recip_rel(d, lut, m, g, nseg) for d in range(1, K_D_MAX + 1)]
        mx = max(abs(x) for x in rel)
        bound = 2.0 ** (m - K_F - 1) + 2.0 ** -(m - g)
        assert mx <= bound, f"{label}: exact max {mx} exceeds the closed-form bound {bound}"
        row(label, f"{1 << m}x18", bram18(1 << m, 18), mx, bound, f"d<={K_D_MAX}")

    # CLZ mirror (bit-exact vs rtl/feature_unit_l2_clz.v, EXP-088): effective reciprocal in Q22.
    def clz_rel(d: int) -> float:
        sh = C.highest_set_bit(d)
        rn = C.CLZ_LUT[C.normalise_addr(d, sh)]
        rec = (rn + (0 if sh == 0 else (1 << (sh - 1)))) >> sh
        return rec * d / float(1 << 22) - 1.0

    mx = max(abs(clz_rel(d)) for d in range(1, K_D_MAX + 1))
    row("CLZ-normalized, 8-bit mantissa (RTL mirror)", "256x24", "0 (LUT)", mx, "-", f"d<={K_D_MAX}")
    print("\n  bound = 2^(m-f-1) + 2^-(m-g); for the shared rows only the first term (no coarse segment).")
    print("  BRAM18 = bit-count model, table only (kernel scope; Vivado's measured counts can exceed it")
    print("  on deep tables, EXP-104). The shared w=12 row clamps and holds above d = 4095.\n")


def part2() -> None:
    print("Part 2 - redundancy of a direct table and the memory floor\n")
    for w, f in ((12, 17), (14, 17), (14, 18)):
        lut = direct_table(w, f)
        top = min(K_D_MAX, (1 << w) - 1)
        distinct = len(set(lut[1 : top + 1]))
        print(f"  shared w={w} Q1.{f}: {distinct} distinct entries among the {top} addressable ones "
              f"({100.0 * distinct / top:.1f}%)")
    print()
    print(f"  {'target delta':>14} {'min distinct values, d<=4095':>30} {'d<=10230':>10}")
    for e in (5, 6, 7, 8):
        delta = 2.0 ** -e
        print(f"  {'2^-%d = %.2f%%' % (e, 100 * delta):>14} {min_distinct_values(4095, delta):>30} "
              f"{min_distinct_values(K_D_MAX, delta):>10}")
    print("\n  (exact minimum over ANY table scheme: each stored value serves a ratio-(1+d)/(1-d) run of\n"
          "   denominators. Direct indexing spends one entry per denominator instead.)\n")


def trunc_div_q14(numer: int, d: int) -> int:
    if d == 0:
        return 0
    q = abs(numer) * S.K_SCALE // d
    return S.saturate_i16(q if numer >= 0 else -q)


def models() -> Dict[str, Callable[[int, int], int]]:
    """Same arithmetic as arch_accuracy.py for the rows it shares (shared Q1.17, stored
    m = 6 / 7, CLZ, divider), so their data-weighted numbers reproduce EXP-104."""
    lut17 = S.build_lut(12, 17)
    ss6, ss7 = A.load_ss_lut("recip_lut_l2_ss_m6.hex"), A.load_ss_lut("recip_lut_l2_ss_m7.hex")
    out: Dict[str, Callable[[int, int], int]] = {
        "shared w=12 Q1.17 (rule, clamps)":
            lambda n, d: S.saturate_i16((n * lut17[min(d, 4095)] + 4) >> 3),
        "stored m=6 (equal delta, clamps)": lambda n, d: A.ss_obi(n, d, ss6, 6),
        "stored m=7 (equal MAE, clamps)": lambda n, d: A.ss_obi(n, d, ss7, 7),
    }
    for label, m, g, nseg in K_SEG_POINTS:
        lut = V.seg_table(m)
        out[label] = (lambda n, d, lut=lut, m=m, g=g, nseg=nseg: V.golden_nd(n, d, lut, m, g, nseg)[1])
    out["CLZ-normalized (RTL mirror)"] = C.clz_obi
    out["divider (truncating, exact contract)"] = trunc_div_q14
    return out


def err_stats(fn: Callable[[int, int], int], pairs: Sequence[Tuple[int, int]]) -> Tuple[float, float, float]:
    errs = sorted(abs(fn(n, d) - n * S.K_SCALE / d) for n, d in pairs if d > 0)
    return sum(errs) / len(errs), errs[int(0.99 * (len(errs) - 1))], errs[-1]


def part3(ticks: Path) -> None:
    print("Part 3 - output error vs exact unclamped division (Q2.14 units; 16384 = 1.0)\n")
    one_sided: List[Tuple[int, int]] = []
    for d in range(1, K_D_MAX + 1):
        nmax = min(d, K_SIDE_MAX) - (d - min(d, K_SIDE_MAX))
        one_sided += [(nmax, d), (-nmax, d)]
    in_range = [(n, d) for n, d in one_sided if d <= 4095]
    rng = random.Random(K_SEED)
    rnd = []
    for _ in range(K_N_RANDOM):
        bid = sum(rng.randint(0, V.K_MAX_VOL) for _ in range(V.K_LEVELS))
        ask = sum(rng.randint(0, V.K_MAX_VOL) for _ in range(V.K_LEVELS))
        rnd.append((bid - ask, bid + ask))

    print(f"  {'path':<46} | {'one-sided, all d: max':>21} {'d<=4095: max':>13} | {'random books: MAE':>17} {'max':>8}")
    for name, fn in models().items():
        _, _, mx_all = err_stats(fn, one_sided)
        _, _, mx_in = err_stats(fn, in_range)
        mae_r, _, mx_r = err_stats(fn, rnd)
        print(f"  {name:<46} | {mx_all:>21.1f} {mx_in:>13.1f} | {mae_r:>17.2f} {mx_r:>8.1f}")
    print("\n  one-sided = for each d, the largest |numer| a 5-level book admits (both signs): worst\n"
          "  absolute error per denominator. Random books are uniform per-level volumes, NOT a workload:\n"
          "  their denominators concentrate near 5115, where the w=12 tables clamp.\n")

    if not ticks.exists():
        print(f"  [{ticks.relative_to(REPO_ROOT) if ticks.is_relative_to(REPO_ROOT) else ticks} not present: "
              f"data-weighted rows skipped. Re-run where the LOBSTER conversion exists.]")
        return
    rows = S.parse_csv_rows(ticks)
    numer, denom = [], []
    for r in rows:
        bid = sum(S.clamp_volume(r[f"bid_vol_{lv}"]) for lv in range(S.K_LEVELS))
        ask = sum(S.clamp_volume(r[f"ask_vol_{lv}"]) for lv in range(S.K_LEVELS))
        numer.append(bid - ask)
        denom.append(bid + ask)
    ref = [n * S.K_SCALE / d if d > 0 else 0.0 for n, d in zip(numer, denom)]
    n_over = sum(d > 4095 for d in denom)
    print(f"  {ticks.name}: {len(ref)} ticks, {n_over} with d > 4095 ({100.0 * n_over / len(ref):.3f}%); "
          f"EXP-088 basis (tuned thresholds, BUF_N = 16, no regime gate)\n")
    print(f"  {'path':<46} {'MAE in':>7} {'MAE all':>8} {'p99 all':>8} {'max all':>8} {'stateful flips':>15}")
    for name, fn in models().items():
        vals = [fn(n, d) if d > 0 else 0 for n, d in zip(numer, denom)]
        abs_err = [abs(v - r) for v, r in zip(vals, ref)]
        in_err = [e for e, d in zip(abs_err, denom) if d <= 4095]
        errs = sorted(abs_err)
        fid = S.fidelity_report(name, vals, ref, S.K_BUY_THRESH_L2, S.K_SELL_MAG_L2, 16)
        print(f"  {name:<46} {sum(in_err) / len(in_err):>7.2f} {sum(errs) / len(errs):>8.2f} "
              f"{errs[int(0.99 * (len(errs) - 1))]:>8.1f} {errs[-1]:>8.1f} {fid['stateful_flip_pct']:>14.4f}%")
    print("\n  'MAE in' = ticks with d <= 4095, the Table II basis (EXP-104: shared Q1.17 15.00 / 0.0912%,\n"
          "  stored m=6 29.07 / 0.123%, m=7 14.49 / 0.0855%; CLZ 5.47 / 0.048%). The shared and stored rows\n"
          "  clamp above 4095; the segmented and CLZ rows do not.")


def main() -> int:
    ap = argparse.ArgumentParser(description="segmented reciprocal-table family: exact error and memory analysis")
    ap.add_argument("--ticks", type=Path, default=K_DEFAULT_TICKS, help="repo-schema tick CSV for the data-weighted rows")
    args = ap.parse_args()

    # Segment 0 of every point is the rule's shared Q1.17 path, bit for bit.
    lut12 = S.build_lut(12, 17)
    assert V.seg_table(12)[1:] == list(lut12[1:4096])
    for _, m, g, nseg in K_SEG_POINTS:
        lut = V.seg_table(m)
        for d in range(1, 1 << m):
            for n in (d, -d, d // 3):
                if abs(n) <= K_SIDE_MAX and d <= K_D_MAX:
                    assert V.golden_nd(n, d, lut, m, g, nseg)[1] == S.saturate_i16((n * lut12[d] + 4) >> 3)
    print("check: segment 0 of every segmented point equals the rule's shared Q1.17 path bit for bit\n")

    part1()
    part2()
    part3(args.ticks if args.ticks.is_absolute() else (Path.cwd() / args.ticks).resolve())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
