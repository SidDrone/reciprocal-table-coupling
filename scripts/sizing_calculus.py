#!/usr/bin/env python3
"""
sizing_calculus.py - The three pillars of the "sizing calculus" upgrade (EXP-079).

Pillar 1 (RULE):     w = ceil(log2(quantile_{1-eps}(d) + 1)) validated against the
                     adopted/knee widths on all 7 measured workloads (5 LOBSTER
                     tickers + 2 Sentinel-2 scenes), with an explicit corruption
                     flag when the rule's input is dominated by the upstream
                     ingestion clamp (the co-sizing failure mode).

Pillar 2 (BOUND):    Exact enumeration of reciprocal-LUT quantization error for
                     the Q2.14 direct-index tables (12/13/14-bit). No sampling:
                     e(d) = LUT[d] - 2^14/d for every d, and the induced OBI
                     error bound |numer * e(d)| <= d * |e(d)|.

Pillar 3 (FIDELITY): Decision agreement between the exact RTL-mirror LUT path and
                     ideal division (same ingestion clamp, same denominator
                     clamp, infinite-precision reciprocal) on full tick files,
                     per-tick and stateful (BUF_N rolling sum), using the tuned
                     thresholds. Isolates reciprocal quantization - the axis
                     quantisation_sensitivity.py (ingestion clamp) does not cover.

Arithmetic mirrors sw/sw_baseline_l2.cpp / rtl exactly:
    obi = saturate_i16(numer * LUT[min(denom, N-1)]),  LUT[d] = round(2^14 / d)

Usage:
    python scripts/sizing_calculus.py                       # all three pillars
    python scripts/sizing_calculus.py --csv data/foo.csv    # fidelity on one file
"""

from __future__ import annotations

import argparse
import csv
import json
import math
from collections import deque
from pathlib import Path
from typing import Dict, List, Sequence

REPO_ROOT = Path(__file__).resolve().parent.parent

K_LEVELS = 5
K_MAX_VOL = 1023
K_FRAC = 14
K_SCALE = 1 << K_FRAC
K_L3_WEIGHTS = [5, 4, 3, 2, 1]
K_BUY_THRESH_L2 = 0x2880
K_SELL_MAG_L2 = 0x10000 - 0xDE80
K_BUY_THRESH_L3 = 0x2980
K_SELL_MAG_L3 = 0x10000 - 0xDE00
K_EPS_PCT = 1.0  # target residual clamp rate for the width rule (1%)

# Workload stats sources (all frozen artifacts)
K_TRANSFER_STATS = REPO_ROOT / "paper" / "transfer_denom_stats.csv"
K_NDVI_STATS = [
    ("NDVI-Geneva", REPO_ROOT / "paper" / "ndvi" / "geneva_stats.json", 13),
    ("NDVI-Sahara", REPO_ROOT / "paper" / "ndvi" / "sahara_stats.json", 14),
]
K_ADOPTED_WIDTHS = {"AAPL": 12, "AMZN": 12, "GOOG": 12}  # equity L2 knee widths
K_CEILING_CORRUPT_PCT = 50.0  # >this % of mass at the ingestion ceiling => input corrupted


def saturate_i16(value: int) -> int:
    return max(-32768, min(32767, int(value)))


def build_lut(addr_bits: int, frac: int = K_FRAC) -> List[int]:
    """Regenerate the direct-index Q2.<frac> table with gen_recip_lut.py's formula
    (entry width frac + 2; frac = 16 is the adopted EXP-083 table)."""
    max_val = (1 << (frac + 2)) - 1
    entries = [max_val]  # d=0 saturates
    entries += [min(round((1 << frac) / d), max_val) for d in range(1, 1 << addr_bits)]
    return entries


def verify_lut_against_hex(entries: Sequence[int], hex_path: Path) -> bool:
    if not hex_path.exists():
        return False
    with hex_path.open("r", encoding="ascii") as handle:
        file_entries = [int(line.strip(), 16) for line in handle if line.strip()]
    return list(entries) == file_entries


# ---------------------------------------------------------------- Pillar 2
def enumerate_bound(addr_bits: int) -> Dict[str, float]:
    lut = build_lut(addr_bits)
    n = 1 << addr_bits
    max_e = 0.0
    max_obi_bound = 0.0
    argmax_d = 0
    for d in range(1, n):
        e = lut[d] - K_SCALE / d
        obi_bound = d * abs(e)  # |numer| <= d
        if abs(e) > max_e:
            max_e = abs(e)
        if obi_bound > max_obi_bound:
            max_obi_bound = obi_bound
            argmax_d = d
    return {
        "addr_bits": addr_bits,
        "entries": n,
        "max_recip_err_lsb": max_e,
        "max_obi_err_q214": max_obi_bound,
        "argmax_d": argmax_d,
    }


# ---------------------------------------------------------------- Pillar 1
def prescribe_width(p_quantile: float) -> int:
    return max(1, math.ceil(math.log2(p_quantile + 1.0)))


def rule_validation() -> List[Dict[str, object]]:
    rows: List[Dict[str, object]] = []
    with K_TRANSFER_STATS.open("r", newline="", encoding="utf-8") as handle:
        for rec in csv.DictReader(handle):
            ticker = rec["ticker"]
            p99 = float(rec["clamped_p99"])
            at_ceiling = float(rec["pct_at_ceiling"])
            prescribed = prescribe_width(p99)
            corrupted = at_ceiling > K_CEILING_CORRUPT_PCT
            adopted = K_ADOPTED_WIDTHS.get(ticker)
            rows.append({
                "workload": ticker,
                "p99": p99,
                "prescribed_bits": prescribed,
                "adopted_or_knee_bits": adopted if adopted is not None else "-",
                "match": (prescribed == adopted) if adopted is not None else None,
                "input_corrupted": corrupted,
                "pct_at_ceiling": at_ceiling,
            })
    for name, path, knee in K_NDVI_STATS:
        stats = json.loads(path.read_text(encoding="utf-8"))
        p99 = float(stats["denominator"]["p99"])
        prescribed = prescribe_width(p99)
        rows.append({
            "workload": name,
            "p99": p99,
            "prescribed_bits": prescribed,
            "adopted_or_knee_bits": knee,
            "match": prescribed == knee,
            "input_corrupted": False,
            "pct_at_ceiling": 0.0,
        })
    return rows


# ---------------------------------------------------------------- Pillar 3
def parse_csv_rows(csv_path: Path) -> List[Dict[str, int]]:
    rows: List[Dict[str, int]] = []
    with csv_path.open("r", newline="", encoding="utf-8") as handle:
        reader = csv.DictReader(handle)
        required = [f"{side}_vol_{level}" for side in ("bid", "ask") for level in range(K_LEVELS)]
        missing = [name for name in required if name not in (reader.fieldnames or [])]
        if missing:
            raise ValueError(f"CSV header missing required columns: {', '.join(missing)}")
        for row in reader:
            rows.append({key: int(value) for key, value in row.items() if value not in (None, "")})
    if not rows:
        raise ValueError(f"No tick rows parsed from {csv_path}")
    return rows


def clamp_volume(raw_value: int) -> int:
    return max(0, min(int(raw_value), K_MAX_VOL))


def streams(rows: Sequence[Dict[str, int]], lut: Sequence[int], weights: Sequence[int] | None,
            max_denom: int, frac: int = K_FRAC) -> Dict[str, List]:
    """LUT-path OBI (exact RTL mirror) and ideal-division OBI, same ingestion +
    denominator clamps, so the delta is reciprocal quantization only. For
    frac > 14 the product is rounded back to Q2.14 as feature_unit_l2 does."""
    shift = frac - K_FRAC
    round_add = (1 << (shift - 1)) if shift > 0 else 0
    lut_vals: List[int] = []
    ideal_vals: List[float] = []
    for row in rows:
        if weights is None:
            bid = sum(clamp_volume(row[f"bid_vol_{lv}"]) for lv in range(K_LEVELS))
            ask = sum(clamp_volume(row[f"ask_vol_{lv}"]) for lv in range(K_LEVELS))
        else:
            bid = sum(clamp_volume(row[f"bid_vol_{lv}"]) * weights[lv] for lv in range(K_LEVELS))
            ask = sum(clamp_volume(row[f"ask_vol_{lv}"]) * weights[lv] for lv in range(K_LEVELS))
        numer = bid - ask
        d = min(bid + ask, max_denom)
        lut_vals.append(saturate_i16((numer * lut[d] + round_add) >> shift))
        ideal_vals.append(numer * K_SCALE / d if d > 0 else float(saturate_i16(numer * lut[0])))
    return {"lut": lut_vals, "ideal": ideal_vals}


def rolling_sum(values: Sequence, buf_n: int) -> List:
    window = deque([0] * buf_n, maxlen=buf_n)
    running = 0
    sums = []
    for value in values:
        oldest = window[0]
        window.append(value)
        running += value - oldest
        sums.append(running)
    return sums


def decision(value, buy_threshold: float, sell_mag: float) -> str:
    if value > buy_threshold:
        return "buy"
    if value < -sell_mag:
        return "sell"
    return "hold"


def fidelity_report(name: str, lut_vals: Sequence, ideal_vals: Sequence,
                    buy: int, sell_mag: int, buf_n: int) -> Dict[str, object]:
    abs_errs = sorted(abs(a - b) for a, b in zip(lut_vals, ideal_vals))
    n = len(abs_errs)

    def pct(q: float) -> float:
        return abs_errs[min(n - 1, int(n * q))]

    per_tick_flips = sum(
        1 for a, b in zip(lut_vals, ideal_vals)
        if decision(a, buy, sell_mag) != decision(b, buy, sell_mag)
    )
    lut_sums = rolling_sum(lut_vals, buf_n)
    ideal_sums = rolling_sum(ideal_vals, buf_n)
    sum_abs_errs = sorted(abs(a - b) for a, b in zip(lut_sums, ideal_sums))
    stateful_flips = 0
    flip_margins: List[float] = []
    for a, b in zip(lut_sums, ideal_sums):
        da = decision(a, buy * buf_n, sell_mag * buf_n)
        db = decision(b, buy * buf_n, sell_mag * buf_n)
        if da != db:
            stateful_flips += 1
            flip_margins.append(min(abs(b - buy * buf_n), abs(b + sell_mag * buf_n)))
    return {
        "name": name,
        "ticks": n,
        "mae": sum(abs_errs) / n,
        "p99_abs_err": pct(0.99),
        "max_abs_err": abs_errs[-1],
        "per_tick_flips": per_tick_flips,
        "per_tick_flip_pct": 100.0 * per_tick_flips / n,
        "stateful_mae": sum(sum_abs_errs) / n,
        "stateful_max_abs_err": sum_abs_errs[-1],
        "stateful_flips": stateful_flips,
        "stateful_flip_pct": 100.0 * stateful_flips / n,
        "max_flip_margin": max(flip_margins) if flip_margins else 0.0,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Sizing-calculus analysis (EXP-079)")
    parser.add_argument("--csv", default=str(REPO_ROOT / "data" / "tick_data_full_aapl_lobster_2012-06-21.csv"))
    parser.add_argument("--buf-n", type=int, default=16)
    parser.add_argument("--skip-fidelity", action="store_true")
    args = parser.parse_args()

    print("=== Pillar 2: exact reciprocal-LUT error enumeration (Q2.14 direct-index) ===")
    lut12 = build_lut(12)
    lut14 = build_lut(14)
    print(f"  12-bit table matches data/recip_lut.hex:      "
          f"{verify_lut_against_hex(lut12, REPO_ROOT / 'data' / 'recip_lut.hex')}")
    print(f"  14-bit table matches data/recip_lut_l3.hex:   "
          f"{verify_lut_against_hex(lut14, REPO_ROOT / 'data' / 'recip_lut_l3.hex')}")
    bounds = {}
    for bits in (12, 13, 14):
        b = enumerate_bound(bits)
        bounds[bits] = b
        print(f"  {bits}-bit: max recip err = {b['max_recip_err_lsb']:.6f} LSB, "
              f"worst-case OBI err bound = {b['max_obi_err_q214']:.1f} Q2.14 "
              f"(at d={b['argmax_d']}, = {100 * b['max_obi_err_q214'] / K_SCALE:.3f}% of full scale)")
    print()

    print(f"=== Pillar 1: width rule w = ceil(log2(p99+1)) vs adopted/knee widths (eps={K_EPS_PCT}%) ===")
    print(f"  {'workload':<12} {'p99':>8} {'rule':>5} {'adopted':>8} {'match':>6} {'corrupted-input':>16}")
    for row in rule_validation():
        match = {True: "YES", False: "NO", None: "-"}[row["match"]]
        corrupt = f"YES ({row['pct_at_ceiling']:.0f}% at ceiling)" if row["input_corrupted"] else "no"
        print(f"  {row['workload']:<12} {row['p99']:>8.0f} {row['prescribed_bits']:>5} "
              f"{str(row['adopted_or_knee_bits']):>8} {match:>6} {corrupt:>16}")
    print()

    if args.skip_fidelity:
        return 0

    print(f"=== Pillar 3: decision fidelity, LUT path vs ideal division ({Path(args.csv).name}) ===")
    rows = parse_csv_rows(Path(args.csv))
    lut12_q16 = build_lut(12, 16)
    print(f"  12-bit Q2.16 table matches data/recip_lut_l2_q16.hex: "
          f"{verify_lut_against_hex(lut12_q16, REPO_ROOT / 'data' / 'recip_lut_l2_q16.hex')}")
    l2 = streams(rows, lut12, None, (1 << 12) - 1)
    l2_q16 = streams(rows, lut12_q16, None, (1 << 12) - 1, frac=16)
    l3 = streams(rows, lut14, K_L3_WEIGHTS, (1 << 14) - 1)
    for name, s, buy, sell in (
        ("L2", l2, K_BUY_THRESH_L2, K_SELL_MAG_L2),
        ("L2-Q16", l2_q16, K_BUY_THRESH_L2, K_SELL_MAG_L2),
        ("L3", l3, K_BUY_THRESH_L3, K_SELL_MAG_L3),
    ):
        r = fidelity_report(name, s["lut"], s["ideal"], buy, sell, args.buf_n)
        print(f"  {name}: {r['ticks']} ticks")
        print(f"    per-tick   MAE {r['mae']:.3f} Q2.14, p99 {r['p99_abs_err']:.1f}, max {r['max_abs_err']:.1f}"
              f" | decision flips {r['per_tick_flips']} ({r['per_tick_flip_pct']:.4f}%)")
        print(f"    stateful   MAE {r['stateful_mae']:.3f} Q2.14-sum, max {r['stateful_max_abs_err']:.1f}"
              f" | decision flips {r['stateful_flips']} ({r['stateful_flip_pct']:.4f}%)")
        if name == "L2-Q16":
            print(f"    all stateful flips within {r['max_flip_margin']:.1f} Q2.14-sum of a threshold")
            continue
        print(f"    all stateful flips within {r['max_flip_margin']:.1f} Q2.14-sum of a threshold"
              f" (a-priori bound: {args.buf_n} x {bounds[12 if name == 'L2' else 14]['max_obi_err_q214']:.0f})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
