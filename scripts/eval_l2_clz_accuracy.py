"""
eval_l2_clz_accuracy.py - Sanity-check the CLZ-normalised L2 side architecture.

Generates a compact summary CSV over all possible L2 denominators after
ingestion (1..10230). This is not a synthesis result; it is an arithmetic
accuracy check for the side architecture before the Vivado comparison is run.
"""

from __future__ import annotations

import csv
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parent.parent
LUT_PATH = REPO_ROOT / "data" / "recip_lut_l2_clz.hex"
OUT_PATH = REPO_ROOT / "paper" / "l2_clz_accuracy_summary.csv"

MANT_BITS = 8
RECIP_FRAC_BITS = 22
OUT_FRAC_BITS = 14
MAX_DENOM = 5 * 1023 * 2


def load_lut(path: Path) -> list[int]:
    return [int(line.strip(), 16) for line in path.read_text(encoding="ascii").splitlines() if line.strip()]


def clz_recip_q22(denom: int, lut: list[int]) -> int:
    if denom == 0:
        return 0
    shift_amt = denom.bit_length() - 1
    if shift_amt >= MANT_BITS:
        norm = denom >> (shift_amt - MANT_BITS)
    else:
        norm = denom << (MANT_BITS - shift_amt)
    idx = norm & ((1 << MANT_BITS) - 1)
    recip_norm = lut[idx]
    return (recip_norm + ((1 << (shift_amt - 1)) if shift_amt else 0)) >> shift_amt


def q22_to_q14(value: int) -> int:
    shift = RECIP_FRAC_BITS - OUT_FRAC_BITS
    return (value + (1 << (shift - 1))) >> shift


def product_q22_to_q14(product: int) -> int:
    shift = RECIP_FRAC_BITS - OUT_FRAC_BITS
    return (product + (1 << (shift - 1))) >> shift


def main() -> None:
    lut = load_lut(LUT_PATH)

    recip_err_sum = 0
    obi_err_sum = 0
    max_recip_err = -1
    max_obi_err = -1
    worst_recip = None
    worst_obi = None

    for denom in range(1, MAX_DENOM + 1):
        clz_recip_value = clz_recip_q22(denom, lut)
        true_recip_q22 = round((1 << RECIP_FRAC_BITS) / denom)
        true_recip_q14 = round((1 << OUT_FRAC_BITS) / denom)
        clz_obi_q14 = product_q22_to_q14(denom * clz_recip_value)

        recip_err = abs(clz_recip_value - true_recip_q22)
        obi_err = abs(clz_obi_q14 - (1 << OUT_FRAC_BITS))

        recip_err_sum += recip_err
        obi_err_sum += obi_err

        if recip_err > max_recip_err:
            max_recip_err = recip_err
            worst_recip = (denom, clz_recip_value, true_recip_q22)

        if obi_err > max_obi_err:
            max_obi_err = obi_err
            worst_obi = (denom, clz_obi_q14, 1 << OUT_FRAC_BITS, q22_to_q14(clz_recip_value), true_recip_q14)

    rows = [
        {
            "metric": "denom_range",
            "value": f"1..{MAX_DENOM}",
            "detail": "All possible post-ingestion L2 denominators (5 bid + 5 ask, 10-bit depths).",
        },
        {
            "metric": "mean_abs_recip_error_q22",
            "value": f"{recip_err_sum / MAX_DENOM:.3f}",
            "detail": "Mean absolute reciprocal error in the CLZ internal Q2.22 domain.",
        },
        {
            "metric": "max_abs_recip_error_q22",
            "value": str(max_recip_err),
            "detail": f"worst_denom={worst_recip[0]} clz={worst_recip[1]} true={worst_recip[2]}",
        },
        {
            "metric": "mean_abs_one_sided_obi_error_q14",
            "value": f"{obi_err_sum / MAX_DENOM:.3f}",
            "detail": "Mean absolute error on the one-sided OBI=+1 sanity case after Q2.14 conversion.",
        },
        {
            "metric": "max_abs_one_sided_obi_error_q14",
            "value": str(max_obi_err),
            "detail": (
                f"worst_denom={worst_obi[0]} clz_obi={worst_obi[1]} "
                f"true_obi={worst_obi[2]} clz_recip_q14={worst_obi[3]} true_recip_q14={worst_obi[4]}"
            ),
        },
    ]

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with OUT_PATH.open("w", newline="", encoding="ascii") as handle:
        writer = csv.DictWriter(handle, fieldnames=["metric", "value", "detail"])
        writer.writeheader()
        writer.writerows(rows)

    print(f"Wrote {OUT_PATH}")


if __name__ == "__main__":
    main()
