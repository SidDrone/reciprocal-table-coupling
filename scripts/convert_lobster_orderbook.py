#!/usr/bin/env python3
"""
Convert a 5-level LOBSTER orderbook CSV into the repo's tick_data schema.

LOBSTER orderbook columns per row are:
ask_price_0, ask_vol_0, bid_price_0, bid_vol_0, ... ask_price_4, ask_vol_4, bid_price_4, bid_vol_4

Repo schema expects:
bid_price_0, bid_vol_0, ... bid_price_4, bid_vol_4, ask_price_0, ask_vol_0, ... ask_price_4, ask_vol_4
"""

from __future__ import annotations

import argparse
import csv
from pathlib import Path
from typing import List

K_LEVELS = 5
K_LOBSTER_COLUMNS = 4 * K_LEVELS
K_HEADER: List[str] = []
for _side in ("bid", "ask"):
    for _level in range(K_LEVELS):
        K_HEADER.extend([f"{_side}_price_{_level}", f"{_side}_vol_{_level}"])


def convert_price(raw_price: str) -> int:
    # LOBSTER stores prices as integer price * 10000.
    return int((int(raw_price) + 5000) // 10000)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Convert a 5-level LOBSTER orderbook CSV to repo tick_data schema")
    parser.add_argument("--input", required=True, help="Path to LOBSTER orderbook_5.csv")
    parser.add_argument("--output", required=True, help="Path to repo-schema CSV to write")
    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()

    input_path = Path(args.input)
    output_path = Path(args.output)

    row_count = 0
    with input_path.open("r", newline="", encoding="utf-8") as src, output_path.open(
        "w", newline="", encoding="utf-8"
    ) as dst:
        reader = csv.reader(src)
        writer = csv.writer(dst, quoting=csv.QUOTE_ALL)
        writer.writerow(K_HEADER)

        for row_number, row in enumerate(reader, start=1):
            if len(row) != K_LOBSTER_COLUMNS:
                raise ValueError(
                    f"Expected {K_LOBSTER_COLUMNS} columns in {input_path} row {row_number}, got {len(row)}"
                )

            bid_prices = []
            bid_vols = []
            ask_prices = []
            ask_vols = []
            for level in range(K_LEVELS):
                base = level * 4
                ask_prices.append(convert_price(row[base]))
                ask_vols.append(int(row[base + 1]))
                bid_prices.append(convert_price(row[base + 2]))
                bid_vols.append(int(row[base + 3]))

            output_row: List[int] = []
            for level in range(K_LEVELS):
                output_row.extend([bid_prices[level], bid_vols[level]])
            for level in range(K_LEVELS):
                output_row.extend([ask_prices[level], ask_vols[level]])
            writer.writerow(output_row)
            row_count += 1

    print(f"Converted {row_count} rows")
    print(f"  input:  {input_path}")
    print(f"  output: {output_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
