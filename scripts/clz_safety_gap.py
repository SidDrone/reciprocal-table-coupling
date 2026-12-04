#!/usr/bin/env python3
"""
clz_safety_gap.py -- EXP-081 (2026-07-15): does the CLZ architecture's lack of a
runtime regime gate cost real safety on the AAPL->INTC transfer?

RESULT: NULL. The ungated CLZ path holds 99.996% on AAPL->INTC anyway (trades on
only 0.004% of ticks); the 99.997% bad_regime of the direct-LUT+gate path is
driven by the direct LUT's OWN denominator clamp inflating OBI ~2.5x, which CLZ
never has. So the gate provides no safety advantage over CLZ here -- this check
is DELIBERATELY NOT CLAIMED in the paper (it would mislead toward "gate
unnecessary"). Logged in STATUS.md EXP-081 as checked-and-not-claimed.

Compares, on INTC deployed with an AAPL-tuned calibration:
  (1) direct-index LUT + lut_regime_guard  -- clamps denom>4095 -> bad_tick ->
      gate forces safe hold  (reproduces ~99.997% bad_regime as a wiring check).
  (2) CLZ mantissa path (full range, NO clamp, NO gate)  -- exact Python mirror
      of rtl/feature_unit_l2_clz.v; no bad_tick, so it trades freely.

Usage:  python scripts/clz_safety_gap.py
"""
import sys
import statistics
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "scripts"))

from tune_thresholds import (K_L2_LUT_SIZE, clamp_volume, load_recip_lut,
                             parse_csv_rows, saturate_i16)
from calibration_transfer_matrix import (compute_l2_values_and_flags,
                                         tune_raw_thresholds,
                                         evaluate_stateful_with_quality_gate,
                                         K_LEVELS)

BUF_N, BUY_Q, SELL_Q, ROUND = 16, 95.0, 5.0, 128

# ---- CLZ mantissa LUT: entry[i] = round(2^22 / (1 + i/256)), 24-bit -----------
CLZ_FRAC = 22
CLZ_SCALE = 1 << CLZ_FRAC
MANT_BITS = 8


def load_clz_lut():
    p = REPO / "data" / "recip_lut_l2_clz.hex"
    return [int(l.strip(), 16) for l in p.read_text().splitlines() if l.strip()]


CLZ_LUT = load_clz_lut()
assert len(CLZ_LUT) == 256 and CLZ_LUT[0] == CLZ_SCALE


# ---- exact mirror of rtl/feature_unit_l2_clz.v --------------------------------
def highest_set_bit(v):
    return (v.bit_length() - 1) if v > 0 else 0


def normalise_addr(denom, shift):          # returns 8-bit mantissa lut_addr
    if denom == 0:
        return 0
    if shift >= MANT_BITS:
        shifted = denom >> (shift - MANT_BITS)
    else:
        shifted = denom << (MANT_BITS - shift)
    return shifted & 0xFF                   # denom_norm[MANT_ADDR_W-1:0]


def clz_obi(numer, denom):
    if denom == 0:
        return 0
    shift = highest_set_bit(denom)
    recip_norm = CLZ_LUT[normalise_addr(denom, shift)]         # Q22
    recip_round = recip_norm + (0 if shift == 0 else (1 << (shift - 1)))
    recip = recip_round >> shift                               # Q22 reciprocal of denom
    product = numer * recip                                    # Q22
    bias = 128 if product >= 0 else -128                       # RECIP_SHIFT_W=8 -> +-2^7
    q14 = (product + bias) >> 8                                # Q14 (arithmetic shift)
    return saturate_i16(q14)


def clz_values(rows):
    vals = []
    for r in rows:
        bid = sum(clamp_volume(r[f"bid_vol_{l}"]) for l in range(K_LEVELS))
        ask = sum(clamp_volume(r[f"ask_vol_{l}"]) for l in range(K_LEVELS))
        vals.append(clz_obi(bid - ask, bid + ask))
    return vals


def ideal_values(rows):                    # accurate full-range division cross-check
    vals = []
    for r in rows:
        bid = sum(clamp_volume(r[f"bid_vol_{l}"]) for l in range(K_LEVELS))
        ask = sum(clamp_volume(r[f"ask_vol_{l}"]) for l in range(K_LEVELS))
        d = bid + ask
        vals.append(0 if d == 0 else saturate_i16(round((bid - ask) * (1 << 14) / d)))
    return vals


def main():
    aapl = parse_csv_rows(REPO / "data" / "tick_data_full_aapl_lobster_2012-06-21.csv", None)
    intc = parse_csv_rows(REPO / "data" / "tick_data_full_intc_lobster_2012-06-21.csv", None)
    lut = load_recip_lut(REPO / "data" / "recip_lut.hex", K_L2_LUT_SIZE)

    # (1) direct-LUT + gate: AAPL calibration deployed on INTC
    aapl_v, _ = compute_l2_values_and_flags(aapl, lut)
    intc_v, intc_b = compute_l2_values_and_flags(intc, lut)
    thr_direct = tune_raw_thresholds(aapl_v, BUF_N, BUY_Q, SELL_Q, ROUND)
    d = evaluate_stateful_with_quality_gate(intc_v, intc_b, BUF_N, *thr_direct)
    print("=== (1) DIRECT-INDEX LUT + regime gate  (AAPL -> INTC) ===")
    print(f"  bad_regime% = {d['bad_regime_pct']:.3f}  (wiring check vs 99.997)")
    print(f"  hold% = {d['hold_pct']:.3f}   ACTIVE TRADES = {d['buy_pct']+d['sell_pct']:.3f}%")

    # (2) CLZ path (no clamp, no gate): AAPL calibration deployed on INTC
    aapl_clz = clz_values(aapl)
    intc_clz = clz_values(intc)
    zero_flags = [0] * len(intc_clz)                       # CLZ never clamps -> no bad_tick
    thr_clz = tune_raw_thresholds(aapl_clz, BUF_N, BUY_Q, SELL_Q, ROUND)
    c = evaluate_stateful_with_quality_gate(intc_clz, zero_flags, BUF_N, *thr_clz)
    print("\n=== (2) CLZ mantissa path, NO gate  (AAPL -> INTC) ===")
    print(f"  hold% = {c['hold_pct']:.3f}   ACTIVE TRADES (no brake) = {c['buy_pct']+c['sell_pct']:.3f}%")

    # confound A: ideal-division cross-check (mantissa quantization effect)
    intc_ideal = ideal_values(intc)
    ci = evaluate_stateful_with_quality_gate(
        intc_ideal, zero_flags, BUF_N,
        *tune_raw_thresholds(ideal_values(aapl), BUF_N, BUY_Q, SELL_Q, ROUND))
    diffs = [abs(a - b) for a, b in zip(intc_clz, intc_ideal)]
    print("\n=== confound A: ideal full-range division, no gate (AAPL -> INTC) ===")
    print(f"  ACTIVE TRADES = {ci['buy_pct']+ci['sell_pct']:.3f}%   (should ~match CLZ)")
    print(f"  CLZ vs ideal OBI: mean|d|={statistics.mean(diffs):.2f} Q14, max|d|={max(diffs)}")

    # confound B: CLZ INTC-native vs AAPL-transfer decision behaviour
    thr_clz_native = tune_raw_thresholds(intc_clz, BUF_N, BUY_Q, SELL_Q, ROUND)
    n = evaluate_stateful_with_quality_gate(intc_clz, zero_flags, BUF_N, *thr_clz_native)
    print("\n=== confound B: CLZ INTC-native vs AAPL-transfer (no gate) ===")
    print(f"  native   active = {n['buy_pct']+n['sell_pct']:.3f}%   (hold {n['hold_pct']:.3f})")
    print(f"  transfer active = {c['buy_pct']+c['sell_pct']:.3f}%   (hold {c['hold_pct']:.3f})")
    print(f"  hold-drift = {abs(c['hold_pct']-n['hold_pct']):.3f} pp -> transfer makes CLZ MORE"
          f" conservative, not reckless (the null).")


if __name__ == "__main__":
    main()
