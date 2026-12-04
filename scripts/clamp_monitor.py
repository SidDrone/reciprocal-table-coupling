#!/usr/bin/env python3
"""
clamp_monitor.py - TCAS-II rescue item R2: the sizing spec epsilon (target
residual clamp rate) as an on-chip quantity.

Two results, host-side on frozen data:

1. Gate-cost bound. lut_regime_guard holds while any of the last N = BUF_N
   ticks was clamped (exact: one clamped term corrupts the N-tick rolling sum).
   Each clamped tick therefore holds at most N ticks, so
       hold fraction <= N * clamp fraction
   deterministically (no independence assumption). A table sized to clamp
   rate eps bounds the gate's availability cost by N * eps.
   Measured here against the exact rolling-window hold (cross-check: AAPL
   self-hold = 0.786% in paper/transfer_denom_stats.csv).

2. Recalibration monitor (proposed hardware, not in the RTL yet). Tumbling
   blocks of M ticks; at each block end, alarm if clamps_in_block > T.
   2a: T = ceil(c * eps * M), i.e. set from eps alone.
   2b: T = the largest block clamp count on the calibration data (sized from
       the measured distribution, like the table itself). Cost: one log2(M)-bit tick counter, one clamp
   counter, one comparator, one sticky flag. Reports, per (M, c):
     - false alarms on benign deployments (table sized on AAPL, run on
       AAPL / AMZN / GOOG; NDVI table sized on Geneva, run on Geneva),
     - detection delay (ticks to first alarm) on shifted deployments
       (AAPL table on INTC / MSFT; Geneva table on Sahara).

Usage:
    python scripts/clamp_monitor.py
"""

from __future__ import annotations

import math
from pathlib import Path
from typing import Dict, List, Optional

import numpy as np

import wlo_baseline as W

REPO_ROOT = Path(__file__).resolve().parent.parent

K_EPS = 0.01          # sizing spec (1%, EXP-079)
K_BUF_N = 16          # lut_regime_guard window = imbalance_buffer depth
K_BLOCKS = [256, 1024, 4096]
K_C = [1.0, 2.0, 4.0]


def held_mask(clamped: np.ndarray, n: int) -> np.ndarray:
    """Exact lut_regime_guard semantics: held at t iff any clamp in [t-n+1, t]."""
    c = np.concatenate([[0], np.cumsum(clamped.astype(np.int64))])
    t = np.arange(1, clamped.size + 1)
    return (c[t] - c[np.maximum(t - n, 0)]) > 0


def monitor(clamped: np.ndarray, m: int, thresh: int) -> List[int]:
    """Block indices (0-based) whose clamp count exceeds thresh (full blocks only)."""
    n_blocks = clamped.size // m
    counts = clamped[: n_blocks * m].reshape(n_blocks, m).sum(axis=1)
    return [int(i) for i in np.nonzero(counts > thresh)[0]]


def main() -> int:
    wl = W.load_workloads()
    tables = {"AAPL": W.rule_width(wl["AAPL"][1])[0], "NDVI-Geneva": W.rule_width(wl["NDVI-Geneva"][1])[0]}
    deployments = [
        # (sized on, run on, expected)
        ("AAPL", "AAPL", "benign"), ("AAPL", "AMZN", "benign"), ("AAPL", "GOOG", "benign"),
        ("AAPL", "INTC", "shift"), ("AAPL", "MSFT", "shift"),
        ("NDVI-Geneva", "NDVI-Geneva", "benign"), ("NDVI-Geneva", "NDVI-Sahara", "shift"),
    ]

    print(f"Tables: AAPL-sized w={tables['AAPL']}, Geneva-sized w={tables['NDVI-Geneva']} (rule, eps={K_EPS:.0%})\n")
    print(f"=== 1. Gate-cost bound: hold <= N x clamp (N = {K_BUF_N}); equity only (NDVI has no rolling sum) ===")
    print(f"  {'deployment':<16} {'clamp%':>8} {'hold%':>8} {'bound%':>8}")
    clamp_series: Dict[str, np.ndarray] = {}
    for src, dst, kind in deployments:
        d = wl[dst][1]
        clamped = d > (1 << tables[src]) - 1
        clamp_series[f"{src}->{dst}"] = clamped
        if not dst.startswith("NDVI"):
            hold = 100.0 * held_mask(clamped, K_BUF_N).mean()
            cr = 100.0 * clamped.mean()
            print(f"  {src + '->' + dst:<16} {cr:>8.3f} {hold:>8.3f} {min(100.0, K_BUF_N * cr):>8.3f}")
    print()

    print("=== 2. Recalibration monitor: block M, alarm if clamps > ceil(c*eps*M) ===")
    header = f"  {'M':>5} {'c':>4} {'T':>4} | " + " | ".join(f"{s}->{t}"[:16].ljust(16) for s, t, _ in deployments)
    print(header)
    print("  " + "-" * (len(header) - 2))
    for m in K_BLOCKS:
        for c in K_C:
            thresh = math.ceil(c * K_EPS * m)
            cells = []
            for src, dst, kind in deployments:
                clamped = clamp_series[f"{src}->{dst}"]
                alarms = monitor(clamped, m, thresh)
                n_blocks = clamped.size // m
                if kind == "benign":
                    cells.append(f"FA {len(alarms)}/{n_blocks}".ljust(16))
                else:
                    first: Optional[int] = alarms[0] if alarms else None
                    cells.append(("det @" + (f"{(first + 1) * m}" if first is not None else " never")).ljust(16))
            print(f"  {m:>5} {c:>4.0f} {thresh:>4} | " + " | ".join(cells))
    print("\n  FA = false-alarm blocks / full blocks; det @ = ticks (pixels) elapsed at the first alarm\n")

    print("=== 2b. Recalibration monitor, T = max block clamp count on the calibration data ===")
    for m in K_BLOCKS[1:]:
        for cal in tables:
            cal_series = clamp_series[f"{cal}->{cal}"]
            n_cal = cal_series.size // m
            thresh = int(cal_series[: n_cal * m].reshape(n_cal, m).sum(axis=1).max())
            cells = []
            for src, dst, kind in deployments:
                if src != cal or dst == cal:
                    continue
                series = clamp_series[f"{src}->{dst}"]
                alarms = monitor(series, m, thresh)
                first = f"{(alarms[0] + 1) * m}" if alarms else "never"
                cells.append(f"{dst} ({kind}): {len(alarms)}/{series.size // m} alarmed, first @{first}")
            print(f"  M={m:<5} calibrated on {cal:<12} T={thresh:>4} ({100.0 * thresh / m:.1f}%): " + "; ".join(cells))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
