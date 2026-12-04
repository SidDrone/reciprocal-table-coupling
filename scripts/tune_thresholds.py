#!/usr/bin/env python3
"""
Tune L2/L3 strategy thresholds from real tick data.

Method:
- compute RTL-aligned L2/L3 per-tick OBI values from the raw CSV
- build the stateful rolling-sum stream for BUF_N ticks
- take buy/sell quantiles on that rolling-sum distribution
- map them back to raw per-tick thresholds by dividing by BUF_N
- round to a configurable Q2.14 step for cleaner top.v defaults

The rounded raw thresholds are what top.v stores; stateful mode multiplies
them by BUF_N internally to reach the sum-domain thresholds used by strat_algo.
"""

from __future__ import annotations

import argparse
import csv
import math
from collections import deque
from pathlib import Path
from typing import Dict, Iterable, List, Tuple

K_LEVELS = 5
K_MAX_VOL = 1023
K_L2_LUT_SIZE = 4096
K_L3_LUT_SIZE = 16384
K_L2_MAX_DENOM = K_L2_LUT_SIZE - 1
K_L3_MAX_DENOM = K_L3_LUT_SIZE - 1
K_L3_WEIGHTS = [5, 4, 3, 2, 1]


def clamp_volume(raw_value: int) -> int:
    return max(0, min(int(raw_value), K_MAX_VOL))


def load_recip_lut(lut_path: Path, expected_size: int) -> List[int]:
    values: List[int] = []
    with lut_path.open("r", encoding="ascii") as handle:
        for line_number, line in enumerate(handle, start=1):
            cleaned = line.strip()
            if not cleaned:
                continue
            value = int(cleaned, 16)
            if value < 0 or value > 0xFFFF:
                raise ValueError(f"Out-of-range LUT value at line {line_number}: {cleaned!r}")
            values.append(value)
    if len(values) != expected_size:
        raise ValueError(f"Expected {expected_size} LUT entries, got {len(values)}")
    return values


def saturate_i16(value: int) -> int:
    return max(-32768, min(32767, int(value)))


def parse_csv_rows(csv_path: Path, limit: int | None) -> List[Dict[str, int]]:
    rows: List[Dict[str, int]] = []
    with csv_path.open("r", newline="", encoding="utf-8") as handle:
        reader = csv.DictReader(handle)
        required = [f"{side}_vol_{level}" for side in ("bid", "ask") for level in range(K_LEVELS)]
        missing = [name for name in required if name not in (reader.fieldnames or [])]
        if missing:
            raise ValueError(f"CSV header missing required columns: {', '.join(missing)}")
        for idx, row in enumerate(reader):
            if limit is not None and idx >= limit:
                break
            rows.append({key: int(value) for key, value in row.items() if value is not None and value != ""})
    if not rows:
        raise ValueError(f"No tick rows parsed from {csv_path}")
    return rows


def compute_l2(rows: Iterable[Dict[str, int]], recip_lut: List[int]) -> List[int]:
    values: List[int] = []
    for row in rows:
        bid_total = sum(clamp_volume(row[f"bid_vol_{level}"]) for level in range(K_LEVELS))
        ask_total = sum(clamp_volume(row[f"ask_vol_{level}"]) for level in range(K_LEVELS))
        numer = bid_total - ask_total
        denom_clamped = min(bid_total + ask_total, K_L2_MAX_DENOM)
        values.append(saturate_i16(numer * recip_lut[denom_clamped]))
    return values


def compute_l3(rows: Iterable[Dict[str, int]], recip_lut: List[int]) -> List[int]:
    values: List[int] = []
    for row in rows:
        weighted_bid_total = sum(
            clamp_volume(row[f"bid_vol_{level}"]) * K_L3_WEIGHTS[level] for level in range(K_LEVELS)
        )
        weighted_ask_total = sum(
            clamp_volume(row[f"ask_vol_{level}"]) * K_L3_WEIGHTS[level] for level in range(K_LEVELS)
        )
        numer = weighted_bid_total - weighted_ask_total
        denom_clamped = min(weighted_bid_total + weighted_ask_total, K_L3_MAX_DENOM)
        values.append(saturate_i16(numer * recip_lut[denom_clamped]))
    return values


def rolling_sum(values: Iterable[int], buf_n: int) -> List[int]:
    window = deque([0] * buf_n, maxlen=buf_n)
    running = 0
    sums: List[int] = []
    for value in values:
        oldest = window[0]
        window.append(value)
        running += value - oldest
        sums.append(running)
    return sums


def percentile(sorted_values: List[int], p: float) -> float:
    if not sorted_values:
        raise ValueError("Cannot compute percentile of an empty list")
    k = (len(sorted_values) - 1) * p / 100.0
    floor_idx = math.floor(k)
    ceil_idx = math.ceil(k)
    if floor_idx == ceil_idx:
        return float(sorted_values[int(k)])
    frac = k - floor_idx
    return sorted_values[floor_idx] * (1.0 - frac) + sorted_values[ceil_idx] * frac


def round_step(value: float, step: int) -> int:
    return int(math.floor((value / step) + 0.5)) * step


def twos_comp_16(value: int) -> int:
    return value & 0xFFFF


def evaluate_stateful(values: Iterable[int], buf_n: int, buy_raw: int, sell_mag: int) -> Tuple[float, float, float]:
    sums = rolling_sum(values, buf_n)
    total = len(sums)
    buy = sum(1 for value in sums if value > buy_raw * buf_n)
    sell = sum(1 for value in sums if value < -(sell_mag * buf_n))
    hold = total - buy - sell
    return 100.0 * buy / total, 100.0 * sell / total, 100.0 * hold / total


def evaluate_stateless(values: Iterable[int], buy_raw: int, sell_mag: int) -> Tuple[float, float, float]:
    value_list = list(values)
    total = len(value_list)
    buy = sum(1 for value in value_list if value > buy_raw)
    sell = sum(1 for value in value_list if value < -sell_mag)
    hold = total - buy - sell
    return 100.0 * buy / total, 100.0 * sell / total, 100.0 * hold / total


def format_rate_triplet(rates: Tuple[float, float, float]) -> str:
    buy_pct, sell_pct, hold_pct = rates
    return f"buy={buy_pct:.2f}% sell={sell_pct:.2f}% hold={hold_pct:.2f}%"


def report_level(name: str, values: List[int], buf_n: int, buy_q: float, sell_q: float, round_to: int) -> None:
    sums = rolling_sum(values, buf_n)
    sorted_sums = sorted(sums)

    exact_buy_sum = percentile(sorted_sums, buy_q)
    exact_sell_sum = percentile(sorted_sums, sell_q)
    exact_buy_raw = exact_buy_sum / buf_n
    exact_sell_mag = abs(exact_sell_sum) / buf_n

    rounded_buy_raw = round_step(exact_buy_raw, round_to)
    rounded_sell_mag = round_step(exact_sell_mag, round_to)

    exact_stateful = evaluate_stateful(values, buf_n, int(round(exact_buy_raw)), int(round(exact_sell_mag)))
    rounded_stateful = evaluate_stateful(values, buf_n, rounded_buy_raw, rounded_sell_mag)
    rounded_stateless = evaluate_stateless(values, rounded_buy_raw, rounded_sell_mag)

    print(f"{name} threshold tuning")
    print(f"  tick count:              {len(values)}")
    print(f"  rolling BUF_N:           {buf_n}")
    print(f"  buy quantile:            {buy_q:.2f}%")
    print(f"  sell quantile:           {sell_q:.2f}%")
    print(f"  exact buy sum threshold: {exact_buy_sum:.1f}")
    print(f"  exact sell sum threshold:{exact_sell_sum:.1f}")
    print(f"  exact raw buy:           {exact_buy_raw:.3f} ({int(round(exact_buy_raw))} dec)")
    print(f"  exact raw sell:         -{exact_sell_mag:.3f} ({int(round(exact_sell_mag))} dec)")
    print(f"  rounded raw buy:         0x{rounded_buy_raw:04X} ({rounded_buy_raw / 16384.0:.4f})")
    print(
        f"  rounded raw sell:        0x{twos_comp_16(-rounded_sell_mag):04X} "
        f"(-{rounded_sell_mag / 16384.0:.4f})"
    )
    print(f"  rounded raw step:        {round_to} ({round_to / 16384.0:.5f})")
    print(f"  exact stateful rates:    {format_rate_triplet(exact_stateful)}")
    print(f"  rounded stateful rates:  {format_rate_triplet(rounded_stateful)}")
    print(f"  rounded stateless rates: {format_rate_triplet(rounded_stateless)}")
    print()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Tune L2/L3 thresholds from real tick data")
    parser.add_argument("--csv", required=True, help="Path to input tick_data.csv")
    parser.add_argument("--lut-l2", default="data/recip_lut.hex", help="Path to L2 reciprocal LUT hex file")
    parser.add_argument("--lut-l3", default="data/recip_lut_l3.hex", help="Path to L3 reciprocal LUT hex file")
    parser.add_argument("--buf-n", type=int, default=16, help="Rolling-window size for stateful mode")
    parser.add_argument("--buy-quantile", type=float, default=95.0, help="Upper rolling-sum quantile for buy tuning")
    parser.add_argument("--sell-quantile", type=float, default=5.0, help="Lower rolling-sum quantile for sell tuning")
    parser.add_argument("--round-step", type=int, default=128, help="Q2.14 rounding step for final raw thresholds")
    parser.add_argument("--limit", type=int, help="Optional max row count")
    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()

    if args.buf_n <= 0:
        raise ValueError("--buf-n must be >= 1")
    if args.round_step <= 0:
        raise ValueError("--round-step must be >= 1")
    if not (0.0 < args.sell_quantile < args.buy_quantile < 100.0):
        raise ValueError("Expected 0 < sell_quantile < buy_quantile < 100")

    rows = parse_csv_rows(Path(args.csv), args.limit)
    l2_lut = load_recip_lut(Path(args.lut_l2), K_L2_LUT_SIZE)
    l3_lut = load_recip_lut(Path(args.lut_l3), K_L3_LUT_SIZE)
    l2_values = compute_l2(rows, l2_lut)
    l3_values = compute_l3(rows, l3_lut)

    print("Threshold tuning configuration")
    print(f"  CSV:                    {args.csv}")
    print(f"  L2 reciprocal LUT:      {args.lut_l2}")
    print(f"  L3 reciprocal LUT:      {args.lut_l3}")
    print(f"  BUF_N:                  {args.buf_n}")
    print(f"  buy quantile:           {args.buy_quantile}")
    print(f"  sell quantile:          {args.sell_quantile}")
    print(f"  rounding step:          {args.round_step}")
    print()

    report_level("L2", l2_values, args.buf_n, args.buy_quantile, args.sell_quantile, args.round_step)
    report_level("L3", l3_values, args.buf_n, args.buy_quantile, args.sell_quantile, args.round_step)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
