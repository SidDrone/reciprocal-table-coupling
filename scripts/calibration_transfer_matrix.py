#!/usr/bin/env python3
"""
Build a compact calibration-transfer matrix for the adopted L2/L3 paths.

This script keeps the current hardware constants fixed:
- 10-bit per-level volume clamp on ingress
- 12-bit / 4096-entry L2 reciprocal LUT
- 14-bit / 16384-entry L3 reciprocal LUT

It varies only the tuned thresholds used by the stateful decision path.
"""

from __future__ import annotations

import argparse
import csv
from collections import deque
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Iterable, List, Sequence, Tuple

from tune_thresholds import (
    K_L2_LUT_SIZE,
    K_L3_LUT_SIZE,
    K_L3_WEIGHTS,
    clamp_volume,
    load_recip_lut,
    parse_csv_rows,
    percentile,
    rolling_sum,
    round_step,
    saturate_i16,
)

K_LEVELS = 5


@dataclass(frozen=True)
class DatasetSlice:
    name: str
    rows: Sequence[Dict[str, int]]


def compute_l2_values_and_flags(rows: Iterable[Dict[str, int]], recip_lut: Sequence[int]) -> Tuple[List[int], List[int]]:
    values: List[int] = []
    bad_ticks: List[int] = []
    max_denom = K_L2_LUT_SIZE - 1
    for row in rows:
        bid_total = sum(clamp_volume(row[f"bid_vol_{level}"]) for level in range(K_LEVELS))
        ask_total = sum(clamp_volume(row[f"ask_vol_{level}"]) for level in range(K_LEVELS))
        numer = bid_total - ask_total
        denom = bid_total + ask_total
        bad_tick = 1 if denom > max_denom else 0
        denom_clamped = min(denom, max_denom)
        values.append(saturate_i16(numer * recip_lut[denom_clamped]))
        bad_ticks.append(bad_tick)
    return values, bad_ticks


def compute_l3_values_and_flags(rows: Iterable[Dict[str, int]], recip_lut: Sequence[int]) -> Tuple[List[int], List[int]]:
    values: List[int] = []
    bad_ticks: List[int] = []
    max_denom = K_L3_LUT_SIZE - 1
    for row in rows:
        weighted_bid_total = sum(
            clamp_volume(row[f"bid_vol_{level}"]) * K_L3_WEIGHTS[level] for level in range(K_LEVELS)
        )
        weighted_ask_total = sum(
            clamp_volume(row[f"ask_vol_{level}"]) * K_L3_WEIGHTS[level] for level in range(K_LEVELS)
        )
        numer = weighted_bid_total - weighted_ask_total
        denom = weighted_bid_total + weighted_ask_total
        bad_tick = 1 if denom > max_denom else 0
        denom_clamped = min(denom, max_denom)
        values.append(saturate_i16(numer * recip_lut[denom_clamped]))
        bad_ticks.append(bad_tick)
    return values, bad_ticks


def tune_raw_thresholds(values: Sequence[int], buf_n: int, buy_q: float, sell_q: float, round_to: int) -> Tuple[int, int]:
    sums = rolling_sum(values, buf_n)
    sorted_sums = sorted(sums)
    exact_buy_sum = percentile(sorted_sums, buy_q)
    exact_sell_sum = percentile(sorted_sums, sell_q)
    exact_buy_raw = exact_buy_sum / buf_n
    exact_sell_mag = abs(exact_sell_sum) / buf_n
    return round_step(exact_buy_raw, round_to), round_step(exact_sell_mag, round_to)


def evaluate_stateful_with_quality_gate(
    values: Sequence[int],
    bad_ticks: Sequence[int],
    buf_n: int,
    buy_raw: int,
    sell_mag: int,
) -> Dict[str, float]:
    if len(values) != len(bad_ticks):
        raise ValueError("Mismatched values/bad_ticks length")

    value_window = deque([0] * buf_n, maxlen=buf_n)
    bad_window = deque([0] * buf_n, maxlen=buf_n)
    running_sum = 0
    running_bad = 0

    buy = 0
    sell = 0
    hold = 0
    bad_tick_count = 0
    bad_regime_count = 0

    buy_threshold_sum = buy_raw * buf_n
    sell_threshold_sum = -(sell_mag * buf_n)

    for value, bad_tick in zip(values, bad_ticks):
        oldest_value = value_window[0]
        value_window.append(value)
        running_sum += value - oldest_value

        oldest_bad = bad_window[0]
        bad_window.append(1 if bad_tick else 0)
        running_bad += (1 if bad_tick else 0) - oldest_bad

        bad_regime = running_bad != 0
        if bad_tick:
            bad_tick_count += 1
        if bad_regime:
            bad_regime_count += 1

        if bad_regime:
            hold += 1
        elif running_sum > buy_threshold_sum:
            buy += 1
        elif running_sum < sell_threshold_sum:
            sell += 1
        else:
            hold += 1

    total = len(values)
    return {
        "buy_pct": 100.0 * buy / total,
        "sell_pct": 100.0 * sell / total,
        "hold_pct": 100.0 * hold / total,
        "bad_tick_pct": 100.0 * bad_tick_count / total,
        "bad_regime_pct": 100.0 * bad_regime_count / total,
    }


def hex_sell_threshold(sell_mag: int) -> str:
    return f"0x{((-sell_mag) & 0xFFFF):04X}"


def build_dataset_slices(aapl_rows: Sequence[Dict[str, int]], intc_rows: Sequence[Dict[str, int]]) -> Dict[str, DatasetSlice]:
    split_index = len(aapl_rows) // 2
    return {
        "AAPL_H1": DatasetSlice("AAPL_H1", aapl_rows[:split_index]),
        "AAPL_H2": DatasetSlice("AAPL_H2", aapl_rows[split_index:]),
        "AAPL_FULL": DatasetSlice("AAPL_FULL", aapl_rows),
        "INTC_FULL": DatasetSlice("INTC_FULL", intc_rows),
    }


def write_csv(output_csv: Path, rows: Sequence[Dict[str, object]]) -> None:
    output_csv.parent.mkdir(parents=True, exist_ok=True)
    fieldnames = [
        "level",
        "calibration_source",
        "evaluation_target",
        "buy_threshold_hex",
        "sell_threshold_hex",
        "source_bad_tick_pct",
        "source_bad_regime_pct",
        "target_bad_tick_pct",
        "target_bad_regime_pct",
        "delta_bad_tick_pp",
        "delta_bad_regime_pp",
        "target_self_buy_pct",
        "target_self_sell_pct",
        "target_self_hold_pct",
        "transferred_buy_pct",
        "transferred_sell_pct",
        "transferred_hold_pct",
        "buy_drift_pp",
        "sell_drift_pp",
        "hold_drift_pp",
    ]
    with output_csv.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=fieldnames)
        writer.writeheader()
        for row in rows:
            writer.writerow(row)


def build_transfer_rows(
    level_name: str,
    dataset_slices: Dict[str, DatasetSlice],
    values_by_slice: Dict[str, Sequence[int]],
    bad_ticks_by_slice: Dict[str, Sequence[int]],
    buf_n: int,
    buy_q: float,
    sell_q: float,
    round_to: int,
) -> List[Dict[str, object]]:
    thresholds: Dict[str, Tuple[int, int]] = {}
    self_metrics: Dict[str, Dict[str, float]] = {}
    for slice_name in dataset_slices:
        thresholds[slice_name] = tune_raw_thresholds(values_by_slice[slice_name], buf_n, buy_q, sell_q, round_to)
        self_metrics[slice_name] = evaluate_stateful_with_quality_gate(
            values_by_slice[slice_name],
            bad_ticks_by_slice[slice_name],
            buf_n,
            *thresholds[slice_name],
        )

    row_specs = [
        ("AAPL_H1", "AAPL_H1"),
        ("AAPL_H1", "AAPL_H2"),
        ("AAPL_H2", "AAPL_H1"),
        ("AAPL_H2", "AAPL_H2"),
        ("AAPL_FULL", "AAPL_FULL"),
        ("AAPL_FULL", "INTC_FULL"),
        ("INTC_FULL", "INTC_FULL"),
    ]

    rows: List[Dict[str, object]] = []
    for calibration_source, evaluation_target in row_specs:
        buy_raw, sell_mag = thresholds[calibration_source]
        transferred_metrics = evaluate_stateful_with_quality_gate(
            values_by_slice[evaluation_target],
            bad_ticks_by_slice[evaluation_target],
            buf_n,
            buy_raw,
            sell_mag,
        )
        target_baseline = self_metrics[evaluation_target]
        source_baseline = self_metrics[calibration_source]
        rows.append(
            {
                "level": level_name,
                "calibration_source": calibration_source,
                "evaluation_target": evaluation_target,
                "buy_threshold_hex": f"0x{buy_raw:04X}",
                "sell_threshold_hex": hex_sell_threshold(sell_mag),
                "source_bad_tick_pct": f'{source_baseline["bad_tick_pct"]:.4f}',
                "source_bad_regime_pct": f'{source_baseline["bad_regime_pct"]:.4f}',
                "target_bad_tick_pct": f'{transferred_metrics["bad_tick_pct"]:.4f}',
                "target_bad_regime_pct": f'{transferred_metrics["bad_regime_pct"]:.4f}',
                "delta_bad_tick_pp": f'{transferred_metrics["bad_tick_pct"] - source_baseline["bad_tick_pct"]:.4f}',
                "delta_bad_regime_pp": f'{transferred_metrics["bad_regime_pct"] - source_baseline["bad_regime_pct"]:.4f}',
                "target_self_buy_pct": f'{target_baseline["buy_pct"]:.4f}',
                "target_self_sell_pct": f'{target_baseline["sell_pct"]:.4f}',
                "target_self_hold_pct": f'{target_baseline["hold_pct"]:.4f}',
                "transferred_buy_pct": f'{transferred_metrics["buy_pct"]:.4f}',
                "transferred_sell_pct": f'{transferred_metrics["sell_pct"]:.4f}',
                "transferred_hold_pct": f'{transferred_metrics["hold_pct"]:.4f}',
                "buy_drift_pp": f'{abs(transferred_metrics["buy_pct"] - target_baseline["buy_pct"]):.4f}',
                "sell_drift_pp": f'{abs(transferred_metrics["sell_pct"] - target_baseline["sell_pct"]):.4f}',
                "hold_drift_pp": f'{abs(transferred_metrics["hold_pct"] - target_baseline["hold_pct"]):.4f}',
            }
        )
    return rows


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Generate the calibration-transfer matrix")
    parser.add_argument(
        "--aapl-csv",
        default="data/tick_data_full_aapl_lobster_2012-06-21.csv",
        help="Full AAPL repo-schema CSV",
    )
    parser.add_argument(
        "--intc-csv",
        default="data/tick_data_full_intc_lobster_2012-06-21.csv",
        help="Full INTC repo-schema CSV",
    )
    parser.add_argument("--lut-l2", default="data/recip_lut.hex", help="L2 reciprocal LUT hex file")
    parser.add_argument("--lut-l3", default="data/recip_lut_l3.hex", help="L3 reciprocal LUT hex file")
    parser.add_argument("--buf-n", type=int, default=16, help="Rolling window size")
    parser.add_argument("--buy-quantile", type=float, default=95.0, help="Upper rolling-sum quantile")
    parser.add_argument("--sell-quantile", type=float, default=5.0, help="Lower rolling-sum quantile")
    parser.add_argument("--round-step", type=int, default=128, help="Q2.14 threshold rounding step")
    parser.add_argument(
        "--output-csv",
        default="paper/calibration_transfer_matrix.csv",
        help="Output CSV path",
    )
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

    aapl_rows = parse_csv_rows(Path(args.aapl_csv), None)
    intc_rows = parse_csv_rows(Path(args.intc_csv), None)
    dataset_slices = build_dataset_slices(aapl_rows, intc_rows)

    l2_lut = load_recip_lut(Path(args.lut_l2), K_L2_LUT_SIZE)
    l3_lut = load_recip_lut(Path(args.lut_l3), K_L3_LUT_SIZE)

    l2_values_by_slice: Dict[str, Sequence[int]] = {}
    l2_bad_ticks_by_slice: Dict[str, Sequence[int]] = {}
    l3_values_by_slice: Dict[str, Sequence[int]] = {}
    l3_bad_ticks_by_slice: Dict[str, Sequence[int]] = {}

    for slice_name, dataset_slice in dataset_slices.items():
        l2_values_by_slice[slice_name], l2_bad_ticks_by_slice[slice_name] = compute_l2_values_and_flags(
            dataset_slice.rows, l2_lut
        )
        l3_values_by_slice[slice_name], l3_bad_ticks_by_slice[slice_name] = compute_l3_values_and_flags(
            dataset_slice.rows, l3_lut
        )

    rows = []
    rows.extend(
        build_transfer_rows(
            "L2",
            dataset_slices,
            l2_values_by_slice,
            l2_bad_ticks_by_slice,
            args.buf_n,
            args.buy_quantile,
            args.sell_quantile,
            args.round_step,
        )
    )
    rows.extend(
        build_transfer_rows(
            "L3",
            dataset_slices,
            l3_values_by_slice,
            l3_bad_ticks_by_slice,
            args.buf_n,
            args.buy_quantile,
            args.sell_quantile,
            args.round_step,
        )
    )

    write_csv(Path(args.output_csv), rows)

    print("Calibration-transfer matrix generated")
    print(f"  AAPL CSV:     {args.aapl_csv}")
    print(f"  INTC CSV:     {args.intc_csv}")
    print(f"  BUF_N:        {args.buf_n}")
    print(f"  output CSV:   {args.output_csv}")
    for level_name in ("L2", "L3"):
        print(f"  {level_name}: {sum(1 for row in rows if row['level'] == level_name)} rows")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
