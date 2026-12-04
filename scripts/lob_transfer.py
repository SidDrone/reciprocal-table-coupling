#!/usr/bin/env python3
"""
lob_transfer.py - EXP-093: does a reciprocal table sized on one day stay right on other days?

Protocol PRE-REGISTERED in STATUS.md EXP-093 (fixed before any data was fetched):
Tardis.dev free `book_snapshot_5` for deribit BTC-PERPETUAL and ETH-PERPETUAL on 2024-MM-01
(MM = 01..12); one snapshot row = one tick; level volume in contracts = amount / contract size;
ingestion q = min(1023, floor(contracts / u)) with u = 2^k, k the smallest k >= 0 such that
<= 1% of the calibration day's level volumes exceed 1023*u; d = sum of the 10 q, num = bids - asks.

Per day (own calibration): p99, rule w = ceil(log2(p99 + 1)), knee (<= 0.5%), rule clamp %,
WLO joint pick at rel_p99 <= 2%, coupling f at delta = 2% (w + 5), share of d == 0.
Transfer: every ordered pair (i, j != i) of one instrument: day j quantized with u_i and sized
with w_i; criterion: clamp rate <= 2%. Also w_j(u_i) - w_i and day j's ingestion clamp under u_i.

Inputs: data/external/tardis/deribit_book_snapshot_5_2024-MM-01_<SYM>.csv.gz (gitignored;
SHA256SUMS.txt alongside). Level matrices are cached as .npz next to them.
Run with the interpreter that has pandas (py -3 on this workstation):
    py -3 scripts/lob_transfer.py
Outputs: paper/lob/transfer_days.csv, paper/lob/transfer_pairs.csv, paper/lob/transfer_summary.json
"""

from __future__ import annotations

import csv
import json
import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import normdiff_domain_analysis as N  # noqa: E402
import wlo_baseline as W  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parent.parent
RAW_DIR = REPO_ROOT / "data" / "external" / "tardis"
OUT_DIR = REPO_ROOT / "paper" / "lob"
SYMBOLS = {"BTC-PERPETUAL": 10.0, "ETH-PERPETUAL": 1.0}   # contract size, USD
DAYS = [f"2024-{m:02d}-01" for m in range(1, 13)]
K_LEVELS = 5
K_VOL_MAX = 1023
K_INGEST_CLAMP = 0.01      # calibration: <= 1% of level volumes above 1023*u
K_EPS_PCT = 1.0            # rule: w from the 99th percentile
K_TRANSFER_CLAMP = 2.0     # transfer criterion, percent (2 * eps)
K_WLO_REL = 0.02
K_DELTA = 0.02             # coupling rule f = w - 1 + ceil(log2(1/delta)) = w + 5


def raw_path(sym: str, day: str) -> Path:
    return RAW_DIR / f"deribit_book_snapshot_5_{day}_{sym}.csv.gz"


def load_levels(sym: str, day: str) -> np.ndarray | None:
    """(n_ticks, 10) contracts, bids 0..4 then asks 0..4; cached."""
    cache = RAW_DIR / f"levels_{day}_{sym}.npz"
    if cache.exists():
        return np.load(cache)["v"]
    src = raw_path(sym, day)
    if not src.exists():
        return None
    import pandas as pd
    cols = [f"bids[{i}].amount" for i in range(K_LEVELS)] + [f"asks[{i}].amount" for i in range(K_LEVELS)]
    df = pd.read_csv(src, usecols=cols, dtype="float64")
    v = np.floor(df[cols].fillna(0.0).to_numpy() / SYMBOLS[sym]).astype(np.int64)
    np.savez_compressed(cache, v=v)
    return v


def calib_k(v: np.ndarray) -> int:
    k = 0
    while np.mean(v > K_VOL_MAX * (1 << k)) > K_INGEST_CLAMP:
        k += 1
    return k


def quantize(v: np.ndarray, k: int):
    q = np.minimum(v >> k, K_VOL_MAX)
    d = q.sum(axis=1)
    num = q[:, :K_LEVELS].sum(axis=1) - q[:, K_LEVELS:].sum(axis=1)
    return num, d


def rule_w(d: np.ndarray) -> tuple[int, float]:
    p99 = N.percentile(np.sort(d), 100.0 - K_EPS_PCT)
    return max(1, math.ceil(math.log2(p99 + 1.0))), p99


def clamp_pct(d: np.ndarray, w: int) -> float:
    return 100.0 * float(np.mean(d > (1 << w) - 1))


def day_row(sym: str, day: str, v: np.ndarray) -> dict:
    k = calib_k(v)
    num, d = quantize(v, k)
    w, p99 = rule_w(d)
    _, knee = N.width_sweep(d)
    keep = d > 0
    grid = [W.evaluate(num[keep], d[keep], ww, ff) for ww in W.K_W_RANGE for ff in W.K_F_RANGE]
    wlo = W.wlo_pick(grid, "rel_p99", K_WLO_REL, None)
    f_rule = w - 1 + math.ceil(math.log2(1.0 / K_DELTA))
    return {
        "symbol": sym, "day": day, "n_ticks": int(d.size), "k": k, "u_contracts": 1 << k,
        "ingest_clamp_pct": round(100.0 * float(np.mean(v > K_VOL_MAX * (1 << k))), 4),
        "d_zero_pct": round(100.0 * float(np.mean(d == 0)), 4),
        "d_p99": round(p99, 1), "d_max": int(d.max()),
        "rule_w": w, "knee_w": knee, "rule_eq_knee": w == knee,
        "rule_clamp_pct": round(clamp_pct(d, w), 4),
        "wlo_w": int(wlo["w"]) if wlo else None, "wlo_f": int(wlo["f"]) if wlo else None,
        "wlo_bram18": int(wlo["bram18"]) if wlo else None,
        "rule_eq_wlo_w": (wlo is not None and int(wlo["w"]) == w),
        "coupling_f": f_rule, "rule_bram18": W.bram18(w, f_rule + 2),
        "rule_f_minus_wlo_f": (f_rule - int(wlo["f"])) if wlo else None,
    }


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    days, pairs = [], []
    for sym in SYMBOLS:
        lv = {}
        for day in DAYS:
            v = load_levels(sym, day)
            if v is None:
                print(f"{sym} {day}: NOT AVAILABLE (reported, not replaced)")
                days.append({"symbol": sym, "day": day, "n_ticks": None})
                continue
            r = day_row(sym, day, v)
            days.append(r)
            lv[day] = (v, r)
            print(f"{sym} {day}: n={r['n_ticks']} u=2^{r['k']} p99={r['d_p99']} rule w={r['rule_w']} "
                  f"knee={r['knee_w']} WLO=({r['wlo_w']},{r['wlo_f']}) rule f={r['coupling_f']} "
                  f"clamp={r['rule_clamp_pct']}%", flush=True)
        for di, (_, ri) in lv.items():
            for dj, (vj, _) in lv.items():
                if dj == di:
                    continue
                _, d = quantize(vj, ri["k"])
                c = clamp_pct(d, ri["rule_w"])
                wj, _ = rule_w(d)
                pairs.append({
                    "symbol": sym, "calib_day": di, "test_day": dj, "k": ri["k"], "w_calib": ri["rule_w"],
                    "test_clamp_pct": round(c, 4), "transfers": c <= K_TRANSFER_CLAMP,
                    "w_test_minus_w_calib": wj - ri["rule_w"],
                    "test_ingest_clamp_pct": round(100.0 * float(np.mean(vj > K_VOL_MAX * (1 << ri["k"]))), 4),
                })

    for name, rows in (("transfer_days.csv", days), ("transfer_pairs.csv", pairs)):
        keys = []
        for r in rows:
            keys += [k for k in r if k not in keys]
        with (OUT_DIR / name).open("w", newline="", encoding="utf-8") as fh:
            wr = csv.DictWriter(fh, fieldnames=keys)
            wr.writeheader()
            wr.writerows(rows)

    summary = {}
    for sym in SYMBOLS:
        ds = [r for r in days if r["symbol"] == sym and r.get("n_ticks")]
        ps = [p for p in pairs if p["symbol"] == sym]
        dw = [p["w_test_minus_w_calib"] for p in ps]
        tc = sorted(p["test_clamp_pct"] for p in ps)
        summary[sym] = {
            "days": len(ds), "pairs": len(ps),
            "pairs_transfer": sum(p["transfers"] for p in ps),
            "test_clamp_pct_median": tc[len(tc) // 2] if tc else None,
            "test_clamp_pct_max": tc[-1] if tc else None,
            "w_drift_hist": {str(x): dw.count(x) for x in sorted(set(dw))},
            "k_values": sorted({r["k"] for r in ds}),
            "rule_w_values": sorted({r["rule_w"] for r in ds}),
            "rule_eq_knee": sum(r["rule_eq_knee"] for r in ds),
            "rule_eq_wlo_w": sum(r["rule_eq_wlo_w"] for r in ds),
            "rule_f_minus_wlo_f_hist": {str(x): [r["rule_f_minus_wlo_f"] for r in ds].count(x)
                                        for x in sorted({r["rule_f_minus_wlo_f"] for r in ds}, key=str)},
        }
    (OUT_DIR / "transfer_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(json.dumps(summary, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
