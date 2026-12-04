#!/usr/bin/env python3
"""
wlo_baseline.py - Experiment A (TCAS-II): simulation-based word-length optimization
(WLO) as the baseline for the reciprocal-LUT sizing rule.

Question: given the SAME sampled data the sizing rule uses, what table would a
conventional simulation-based WLO pick? Simulation-based WLO (e.g. Sung & Kum;
survey in Constantinides et al.) runs the fixed-point model against a
floating-point reference on representative inputs and picks the cheapest word
lengths that meet an accuracy constraint. It has no runtime gate.

Fixed-point model (generalizes sizing_calculus.py / the RTL at f = 14):
    LUT_{w,f}[k] = min(round(2^f / k), 2^(f+2) - 1),  k = 1 .. 2^w - 1
    y_fx = sat_{f+2}(num * LUT_{w,f}[min(d, 2^w - 1)]) / 2^f
Reference: y = num / d (float, no denominator clamp).

Two knobs: address width w (denominator range -> clamp) and fraction bits f
(entry precision; entry width f+2). Cost: BRAM18 count of a 2^w x (f+2) table
under the 7-series RAMB18 aspect ratios (validated against EXP-078 below).

Accuracy metrics (WLO constraint candidates):
  rel_p99 / rel_mean : per-sample relative error |LUT*d/2^f - 1|. Numerator-free
                       (y_fx/y - 1 for any num != 0, before saturation), so it
                       covers NDVI-Sahara, for which only d was saved.
  sqnr_db            : output SQNR of y_fx vs y (needs the numerator).
Also reported: clamp% = P(d > 2^w - 1), the sizing rule's own criterion.

d == 0 samples are excluded (the near-zero / bad-regime gate owns them).

Usage:
    python scripts/wlo_baseline.py                 # all workloads, writes paper/wlo_baseline.csv
"""

from __future__ import annotations

import argparse
import csv
import math
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np

REPO_ROOT = Path(__file__).resolve().parent.parent

K_LEVELS = 5
K_MAX_VOL = 1023
K_DEPLOYED_F = 14
K_EPS_PCT = 1.0  # sizing rule: w = ceil(log2(q_{1-eps} + 1))
K_W_RANGE = range(8, 17)
K_F_RANGE = range(8, 19)
K_SCL_DROP = {0, 1, 3, 8, 9, 10, 11}  # same validity mask as normdiff_domain_analysis.py
# 7-series RAMB18 aspect ratios (depth, width); 512x36 is SDP-only but valid for a ROM
K_RAMB18_ASPECTS = [(16384, 1), (8192, 2), (4096, 4), (2048, 9), (1024, 18), (512, 36)]
K_EQUITY = ["AAPL", "AMZN", "GOOG", "MSFT", "INTC"]
K_CORRUPTED = {"MSFT", "INTC"}  # >90% mass at the ingestion ceiling (EXP-079)

K_SQNR_TARGETS_DB = [30.0, 40.0, 50.0, 60.0]
K_REL_P99_TARGETS = [0.05, 0.02, 0.01, 0.005]


def bram18(w: int, entry_bits: int) -> int:
    depth = 1 << w
    return min(math.ceil(depth / d) * math.ceil(entry_bits / wd) for d, wd in K_RAMB18_ASPECTS)


def build_lut(w: int, f: int) -> np.ndarray:
    k = np.arange(1 << w, dtype=np.float64)
    k[0] = 1.0  # entry 0 unused here (d == 0 excluded)
    return np.minimum(np.round((1 << f) / k), (1 << (f + 2)) - 1).astype(np.int64)


def rule_width(d: np.ndarray, eps_pct: float = K_EPS_PCT) -> Tuple[int, float]:
    q = float(np.percentile(d, 100.0 - eps_pct, method="lower"))
    return max(1, math.ceil(math.log2(q + 1.0))), q


# ---------------------------------------------------------------- workloads
def load_equity(ticker: str) -> Tuple[np.ndarray, np.ndarray]:
    path = REPO_ROOT / "data" / f"tick_data_full_{ticker.lower()}_lobster_2012-06-21.csv"
    bid_cols = [f"bid_vol_{lv}" for lv in range(K_LEVELS)]
    ask_cols = [f"ask_vol_{lv}" for lv in range(K_LEVELS)]
    bids: List[int] = []
    asks: List[int] = []
    with path.open("r", newline="", encoding="utf-8") as handle:
        for row in csv.DictReader(handle):
            bids.append(sum(min(max(int(row[c]), 0), K_MAX_VOL) for c in bid_cols))
            asks.append(sum(min(max(int(row[c]), 0), K_MAX_VOL) for c in ask_cols))
    bid = np.asarray(bids, dtype=np.int64)
    ask = np.asarray(asks, dtype=np.int64)
    return bid - ask, bid + ask


def load_geneva() -> Tuple[np.ndarray, np.ndarray]:
    z = np.load(REPO_ROOT / "paper" / "ndvi" / "geneva_arrays.npz")
    red = z["red"].astype(np.int64)
    nir = z["nir"].astype(np.int64)
    scl = z["scl"].astype(np.int64)
    valid = (red > 0) & (nir > 0) & (~np.isin(scl, list(K_SCL_DROP)))
    num, d = nir[valid] - red[valid], nir[valid] + red[valid]
    saved = np.load(REPO_ROOT / "paper" / "ndvi" / "geneva_denom.npz")["d"]
    if not np.array_equal(np.sort(d), np.sort(saved.astype(np.int64))):
        raise SystemExit("Geneva denominators from raw arrays do not match geneva_denom.npz")
    return num, d


def load_sahara() -> Tuple[None, np.ndarray]:
    d = np.load(REPO_ROOT / "paper" / "ndvi" / "sahara_denom.npz")["d"].astype(np.int64)
    return None, d


def load_workloads() -> Dict[str, Tuple[Optional[np.ndarray], np.ndarray]]:
    out: Dict[str, Tuple[Optional[np.ndarray], np.ndarray]] = {}
    for t in K_EQUITY:
        out[t] = load_equity(t)
    out["NDVI-Geneva"] = load_geneva()
    out["NDVI-Sahara"] = load_sahara()
    return out


# ---------------------------------------------------------------- evaluation
def evaluate(num: Optional[np.ndarray], d: np.ndarray, w: int, f: int) -> Dict[str, float]:
    lut = build_lut(w, f)
    nmax = (1 << w) - 1
    idx = np.minimum(d, nmax)
    entry = lut[idx]
    rel = np.abs(entry * d / float(1 << f) - 1.0)
    res = {
        "w": w, "f": f, "entry_bits": f + 2, "bram18": bram18(w, f + 2),
        "clamp_pct": 100.0 * float(np.mean(d > nmax)),
        "rel_mean": float(rel.mean()),
        "rel_p99": float(np.percentile(rel, 99.0)),
        "rel_max": float(rel.max()),
        "sqnr_db": float("nan"), "mae": float("nan"), "max_abs_err": float("nan"),
    }
    if num is not None:
        lo, hi = -(1 << (f + 1)), (1 << (f + 1)) - 1
        y_fx = np.clip(num * entry, lo, hi) / float(1 << f)
        y = num / d
        err = y_fx - y
        noise = float(np.sum(err * err))
        res["sqnr_db"] = 10.0 * math.log10(float(np.sum(y * y)) / noise) if noise > 0 else float("inf")
        res["mae"] = float(np.mean(np.abs(err)))
        res["max_abs_err"] = float(np.max(np.abs(err)))
    return res


def wlo_pick(rows: List[Dict[str, float]], metric: str, target: float, f_fixed: Optional[int]
             ) -> Optional[Dict[str, float]]:
    """Cheapest (BRAM18, then fewer address bits, then fewer entry bits) point meeting the target."""
    ok = []
    for r in rows:
        if f_fixed is not None and r["f"] != f_fixed:
            continue
        v = r[metric]
        if math.isnan(v):
            return None
        meets = v >= target if metric == "sqnr_db" else v <= target
        if meets:
            ok.append(r)
    if not ok:
        return None
    return min(ok, key=lambda r: (r["bram18"], r["w"], r["f"]))


def main() -> int:
    ap = argparse.ArgumentParser(description="Experiment A: simulation-based WLO baseline")
    ap.add_argument("--out-csv", default=str(REPO_ROOT / "paper" / "wlo_baseline.csv"))
    args = ap.parse_args()

    # BRAM model check against EXP-078 (measured total = LUT table + 1 other BRAM18)
    for w, measured in ((12, 5), (13, 9), (14, 17)):
        model = bram18(w, 16)
        print(f"BRAM model check: w={w} 16-bit entries -> {model} (+1 = {model + 1}, EXP-078 measured {measured})")
    print()

    workloads = load_workloads()
    all_rows: List[Dict[str, object]] = []
    for name, (num, d) in workloads.items():
        n_zero = int(np.sum(d == 0))
        keep = d > 0
        d = d[keep]
        num = num[keep] if num is not None else None
        rw, q = rule_width(d)
        rows = [evaluate(num, d, w, f) for w in K_W_RANGE for f in K_F_RANGE]
        for r in rows:
            all_rows.append({"workload": name, **r})
        tag = "  [CORRUPTED INPUT]" if name in K_CORRUPTED else ""
        print(f"=== {name}: n={d.size} (d==0 excluded: {n_zero}), p99={q:.0f}, rule w={rw}{tag}")

        print(f"  address-only sweep at deployed f={K_DEPLOYED_F}:")
        print(f"    {'w':>3} {'BRAM18':>6} {'clamp%':>8} {'rel_mean':>9} {'rel_p99':>8} {'SQNR dB':>8}")
        for r in rows:
            if r["f"] == K_DEPLOYED_F:
                mark = "  <- rule" if r["w"] == rw else ""
                print(f"    {r['w']:>3} {r['bram18']:>6} {r['clamp_pct']:>8.3f} {r['rel_mean']:>9.5f} "
                      f"{r['rel_p99']:>8.4f} {r['sqnr_db']:>8.2f}{mark}")

        for metric, targets in (("sqnr_db", K_SQNR_TARGETS_DB), ("rel_p99", K_REL_P99_TARGETS)):
            for t in targets:
                a = wlo_pick(rows, metric, t, K_DEPLOYED_F)
                j = wlo_pick(rows, metric, t, None)
                if a is None and j is None and metric == "sqnr_db" and num is None:
                    continue

                def fmt(p):
                    if p is None:
                        return "infeasible"
                    return (f"w={p['w']:>2} f={p['f']:>2} BRAM18={p['bram18']:>2} "
                            f"clamp={p['clamp_pct']:.3f}%")
                print(f"  WLO {metric} {'>=' if metric == 'sqnr_db' else '<='} {t:<6}: "
                      f"addr-only[{fmt(a)}]  joint[{fmt(j)}]")
        print()

    out = Path(args.out_csv)
    with out.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(all_rows[0].keys()))
        writer.writeheader()
        writer.writerows(all_rows)
    print(f"wrote {out.relative_to(REPO_ROOT)} ({len(all_rows)} rows)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
