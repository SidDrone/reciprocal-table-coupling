#!/usr/bin/env python3
"""
arch_accuracy.py - Same-basis accuracy of the L2 division architectures (pivot
item: risk #5, "CLZ accuracy is not like-for-like with the direct table").

One reference for every path: the exact OBI, numer * 2^14 / d, with NO denominator
clamp (the true quantity). Same AAPL ticks, same ingestion clamp (10-bit volumes),
same tuned thresholds and BUF_N = 16 rolling sum for the decision metric.

Paths (all mirror the RTL arithmetic):
  direct Q2.14 : sizing_calculus.streams, 12-bit table, board-measured build
  direct Q2.16 : same, 18-bit entries (EXP-085; RTL bit-exact vs this model)
  CLZ          : clz_safety_gap.clz_obi (mirror of feature_unit_l2_clz.v; validated
                 against ideal division in EXP-081, NOT bit-exact against the RTL)
  divider      : truncating (numer << 14) / d, the div_gen Radix2 integer contract
                 (EXP-082, bit-exact in netlist simulation)
  stored-shift : data/recip_lut_l2_ss.hex, entry {k', M}, round(numer * M * 2^(1-k'))
                 (rtl/feature_unit_l2_ss.v; RTL + routed netlist bit-exact vs this mirror,
                 EXP-094). A design-map point, not a deployed configuration.
  stored-shift m = 5 : data/recip_lut_l2_ss_m5.hex, 9-bit entry, same delta (3.03%) as the
                 adopted Q2.16 table (EXP-097; RTL + routed netlist bit-exact).
  direct Q1.17 : the rule's table once the unneeded top bit is dropped (EXP-104): f = 17 in
                 the same 18-bit word; entries for d >= 1 as gen_recip_lut.py's Q1.17 table.
  stored-shift m = 6 / 7 : equal delta (1.54%) to Q1.17 / the equal-MAE candidate (EXP-104;
                 the hidden-1 tables compute the same outputs as these).

Reported over all ticks and over in-range ticks (d <= 4095); the direct paths clamp
above that, and those ticks are held by the regime gate in deployment.

Usage:
    python scripts/arch_accuracy.py
"""

from __future__ import annotations

from pathlib import Path
from typing import Dict, List, Sequence

import numpy as np

import clz_safety_gap as C
import sizing_calculus as S

REPO_ROOT = Path(__file__).resolve().parent.parent
K_CSV = REPO_ROOT / "data" / "tick_data_full_aapl_lobster_2012-06-21.csv"
K_NMAX = (1 << 12) - 1


def trunc_div_q14(numer: int, d: int) -> int:
    if d == 0:
        return 0
    q = abs(numer) * S.K_SCALE // d
    return S.saturate_i16(q if numer >= 0 else -q)


def load_ss_lut(name: str = "recip_lut_l2_ss.hex") -> List[int]:
    with (REPO_ROOT / "data" / name).open(encoding="ascii") as fh:
        return [int(x, 16) for x in fh if x.strip()]


def ss_obi(numer: int, d: int, lut: Sequence[int], mant_w: int = 14) -> int:
    # entry {k'[3:0], M[m-1:0]}; same arithmetic as gen_l2_vectors.golden_ss
    e = lut[min(d, K_NMAX)]
    m = e & ((1 << mant_w) - 1)
    return S.saturate_i16(((((numer * m) << (16 - mant_w)) >> (e >> mant_w)) + 1) >> 1)


def stats(name: str, vals: Sequence[float], ref: Sequence[float], mask: np.ndarray) -> Dict[str, object]:
    v = np.asarray(vals, dtype=np.float64)
    r = np.asarray(ref, dtype=np.float64)
    e = np.abs(v - r)
    fid = S.fidelity_report(name, list(v), list(r), S.K_BUY_THRESH_L2, S.K_SELL_MAG_L2, 16)
    return {
        "name": name,
        "mae_all": float(e.mean()), "p99_all": float(np.percentile(e, 99)), "max_all": float(e.max()),
        "mae_in": float(e[mask].mean()), "max_in": float(e[mask].max()),
        "stateful_flip_pct": fid["stateful_flip_pct"],
    }


def main() -> int:
    rows = S.parse_csv_rows(K_CSV)
    numer: List[int] = []
    denom: List[int] = []
    for row in rows:
        bid = sum(S.clamp_volume(row[f"bid_vol_{lv}"]) for lv in range(S.K_LEVELS))
        ask = sum(S.clamp_volume(row[f"ask_vol_{lv}"]) for lv in range(S.K_LEVELS))
        numer.append(bid - ask)
        denom.append(bid + ask)
    d_arr = np.asarray(denom)
    in_range = d_arr <= K_NMAX
    ref = [n * S.K_SCALE / d if d > 0 else 0.0 for n, d in zip(numer, denom)]

    lut14 = S.build_lut(12)
    lut16 = S.build_lut(12, 16)
    lut_ss = load_ss_lut()
    lut_ss5 = load_ss_lut("recip_lut_l2_ss_m5.hex")
    lut17 = S.build_lut(12, 17)
    lut_ss6 = load_ss_lut("recip_lut_l2_ss_m6.hex")
    lut_ss7 = load_ss_lut("recip_lut_l2_ss_m7.hex")
    paths = {
        "direct Q2.14 (board build)": [S.saturate_i16(n * lut14[min(d, K_NMAX)]) for n, d in zip(numer, denom)],
        "direct Q2.16 (adopted)": [S.saturate_i16((n * lut16[min(d, K_NMAX)] + 2) >> 2) for n, d in zip(numer, denom)],
        "CLZ-normalized (mirror)": [C.clz_obi(n, d) for n, d in zip(numer, denom)],
        "divider (trunc, exact contract)": [trunc_div_q14(n, d) for n, d in zip(numer, denom)],
        "stored-shift direct (map point)": [ss_obi(n, d, lut_ss) for n, d in zip(numer, denom)],
        "stored-shift m = 5 (equal delta)": [ss_obi(n, d, lut_ss5, 5) for n, d in zip(numer, denom)],
        "direct Q1.17 (rule, EXP-104)": [S.saturate_i16((n * lut17[min(d, K_NMAX)] + 4) >> 3)
                                         for n, d in zip(numer, denom)],
        "stored-shift m = 6": [ss_obi(n, d, lut_ss6, 6) for n, d in zip(numer, denom)],
        "stored-shift m = 7": [ss_obi(n, d, lut_ss7, 7) for n, d in zip(numer, denom)],
    }

    print(f"AAPL: {len(ref)} ticks, {int((~in_range).sum())} with d > {K_NMAX} "
          f"({100.0 * (~in_range).mean():.3f}%); reference = exact unclamped OBI (Q2.14 units)\n")
    print(f"  {'path':<32} {'MAE all':>8} {'p99 all':>8} {'max all':>8} | {'MAE in':>7} {'max in':>7} | {'stateful flips':>14}")
    for name, vals in paths.items():
        r = stats(name, vals, ref, in_range)
        print(f"  {name:<32} {r['mae_all']:>8.2f} {r['p99_all']:>8.1f} {r['max_all']:>8.1f} | "
              f"{r['mae_in']:>7.2f} {r['max_in']:>7.1f} | {r['stateful_flip_pct']:>13.4f}%")
    print("\n  'in' = in-range ticks (d <= 4095); stateful flips over all ticks vs the exact reference,"
          " tuned thresholds, BUF_N = 16, no regime gate")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
