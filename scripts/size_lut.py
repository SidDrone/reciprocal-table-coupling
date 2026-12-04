#!/usr/bin/env python3
"""
size_lut.py - Unified entry point for the data-driven reciprocal-LUT sizing
methodology (the "sizing calculus", EXP-079), packaged as one tool.

Given a workload trace of the normalized-difference kernel r = (a - b)/(a + b),
it prescribes the reciprocal-LUT address width with the closed-form rule

        w = ceil(log2( q_{1-eps} + 1 ))

reports the measured residual clamp rate at that width, flags the upstream-clamp
corruption failure mode (the MSFT/INTC artifact), reports the near-zero-denominator
("bad regime") mass the runtime quality gate must cover, and can emit the sized
Q2.14 reciprocal LUT (.hex/.coe).

This is a *packaging* layer: all real logic is imported from the scripts that own
it, so there is exactly one implementation of each piece --
  - width rule / rule validation : scripts/sizing_calculus.py
  - quantile + width sweep        : scripts/normdiff_domain_analysis.py
  - Q2.14 reciprocal + writers    : scripts/gen_recip_lut.py

Inputs (auto-detected):
  - repo-schema tick CSV  (bid_vol_0..N / ask_vol_0..N)  -> denominator = sum of
                          per-level volumes, each clamped to the ingestion ceiling
  - two-column a,b CSV    (headers a,b or exactly two columns) -> denominator a+b
  - .npz denominator array (key 'd', or first array)     -> denominator directly
                          (the paper/ndvi/*_denom.npz artifacts load here)

Usage:
  python scripts/size_lut.py --input data/tick_data_full_aapl_lobster_2012-06-21.csv
  python scripts/size_lut.py --input paper/ndvi/geneva_denom.npz --eps 1.0
  python scripts/size_lut.py --input trace.csv --emit-lut data/my_recip_lut --json out.json
  python scripts/size_lut.py --selftest      # reproduce EXP-079 Pillar-1 (acceptance test)
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import re
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

# --- reuse by import: one owner per piece of logic (no duplication) ----------
from sizing_calculus import prescribe_width, rule_validation, K_CEILING_CORRUPT_PCT  # noqa: E402
from normdiff_domain_analysis import percentile, width_sweep  # noqa: E402
from gen_recip_lut import reciprocal_fixed, write_hex, write_coe, DATA_BITS, FRAC_BITS  # noqa: E402

DEFAULT_INGESTION_CEILING = 1023  # repo-schema per-level 10-bit volume clamp
DEFAULT_NEAR_ZERO_DN = 300        # near-zero-denominator gate threshold


# --------------------------------------------------------------- denominators
def _bidask_levels(fieldnames: List[str]) -> int:
    bid = {int(m.group(1)) for f in fieldnames if (m := re.fullmatch(r"bid_vol_(\d+)", f.strip()))}
    ask = {int(m.group(1)) for f in fieldnames if (m := re.fullmatch(r"ask_vol_(\d+)", f.strip()))}
    return len(bid & ask)


def load_from_tick_csv(path: Path, ceiling: int, n_levels: int) -> Tuple[np.ndarray, float, str]:
    """Repo-schema tick CSV: denominator = sum_i clamp(bid_vol_i) + clamp(ask_vol_i).
    At-ceiling mass = fraction of ticks whose denominator is pinned at the maximum
    achievable value 2*n_levels*ceiling (i.e. every level saturated the clamp)."""
    denoms: List[int] = []
    ceil_denom = 2 * n_levels * ceiling
    with path.open("r", newline="", encoding="utf-8") as handle:
        reader = csv.DictReader(handle)
        for row in reader:
            bid = sum(min(max(0, int(row[f"bid_vol_{i}"])), ceiling) for i in range(n_levels))
            ask = sum(min(max(0, int(row[f"ask_vol_{i}"])), ceiling) for i in range(n_levels))
            denoms.append(bid + ask)
    d = np.asarray(denoms, dtype=np.int64)
    at_ceiling = 100.0 * float(np.count_nonzero(d >= ceil_denom)) / d.size
    return d, at_ceiling, f"repo tick CSV, {n_levels} levels, ingestion ceiling {ceiling} (max denom {ceil_denom})", ceiling


def load_from_ab_csv(path: Path, fieldnames: List[str], ceiling: Optional[int]) -> Tuple[np.ndarray, float, str]:
    """Two-column a,b CSV: denominator = a + b (each clamped to ceiling if given)."""
    cols = [f.strip() for f in fieldnames]
    a_col, b_col = (("a", "b") if {"a", "b"} <= set(cols) else (cols[0], cols[1]))
    a_vals, b_vals = [], []
    with path.open("r", newline="", encoding="utf-8") as handle:
        for row in csv.DictReader(handle):
            a_vals.append(int(row[a_col]))
            b_vals.append(int(row[b_col]))
    a = np.asarray(a_vals, dtype=np.int64)
    b = np.asarray(b_vals, dtype=np.int64)
    if ceiling is not None:
        a = np.minimum(np.maximum(a, 0), ceiling)
        b = np.minimum(np.maximum(b, 0), ceiling)
        d = a + b
        ceil_denom = 2 * ceiling
        at_ceiling = 100.0 * float(np.count_nonzero(d >= ceil_denom)) / d.size
        detail = f"a,b CSV ('{a_col}','{b_col}'), clamped to ceiling {ceiling} (max denom {ceil_denom})"
        eff_ceiling = ceiling
    else:
        d = a + b
        at_ceiling = 100.0 * float(np.count_nonzero(d >= d.max())) / d.size
        detail = f"a,b CSV ('{a_col}','{b_col}'), no ceiling given (at-ceiling = mass at observed max {int(d.max())})"
        eff_ceiling = None
    return d, at_ceiling, detail, eff_ceiling


def load_from_npz(path: Path, ceiling: Optional[int]) -> Tuple[np.ndarray, float, str]:
    """.npz denominator array (key 'd' or first array)."""
    with np.load(path) as z:
        key = "d" if "d" in z.files else z.files[0]
        d = z[key].astype(np.int64).ravel()
    if ceiling is not None:
        at_ceiling = 100.0 * float(np.count_nonzero(d >= ceiling)) / d.size
        detail = f"npz array '{key}', at-ceiling = mass at/above --ceiling {ceiling}"
    else:
        at_ceiling = 100.0 * float(np.count_nonzero(d >= d.max())) / d.size
        detail = f"npz array '{key}', no ceiling given (at-ceiling = mass at observed max {int(d.max())})"
    return d, at_ceiling, detail, ceiling


def load_denominators(path: Path, ceiling: Optional[int]) -> Tuple[np.ndarray, float, str, Optional[int]]:
    if path.suffix.lower() == ".npz":
        return load_from_npz(path, ceiling)
    with path.open("r", newline="", encoding="utf-8") as handle:
        fieldnames = next(csv.reader(handle))
    if _bidask_levels(fieldnames) >= 1:
        n_levels = _bidask_levels(fieldnames)
        return load_from_tick_csv(path, DEFAULT_INGESTION_CEILING if ceiling is None else ceiling, n_levels)
    if len(fieldnames) >= 2:
        return load_from_ab_csv(path, fieldnames, ceiling)
    raise ValueError(f"Unrecognized trace schema in {path}: need repo tick columns, an a,b CSV, or an .npz array")


# --------------------------------------------------------------------- analyse
def analyse(d: np.ndarray, eps_pct: float, near_zero_dn: int, at_ceiling_pct: float,
            source_detail: str, ceiling: Optional[int]) -> Dict[str, object]:
    ds = np.sort(d)
    q_level = 100.0 - eps_pct                          # q_{1-eps}
    q_value = percentile(ds, q_level)                  # reuse normdiff quantile
    width = prescribe_width(q_value)                   # reuse the width rule
    max_addr = (1 << width) - 1
    clamp_rate = 100.0 * float(np.count_nonzero(d > max_addr)) / d.size
    bad_regime = 100.0 * float(np.count_nonzero(d < near_zero_dn)) / d.size
    corrupted = at_ceiling_pct > K_CEILING_CORRUPT_PCT
    sweep_rows, sweep_knee = width_sweep(ds, min_bits=8, max_bits=16, eps_pct=eps_pct)
    return {
        "source": source_detail,
        "ticks": int(d.size),
        "eps_pct": eps_pct,
        "quantile_level_pct": q_level,
        "q_value": q_value,
        "prescribed_width_bits": width,
        "prescribed_entries": 1 << width,
        "max_addr": max_addr,
        "measured_clamp_rate_pct": clamp_rate,
        "clamp_target_met": clamp_rate <= eps_pct,
        "near_zero_dn": near_zero_dn,
        "bad_regime_pct": bad_regime,
        "ceiling": ceiling,
        "at_ceiling_pct": at_ceiling_pct,
        "input_corrupted": corrupted,
        "corruption_threshold_pct": K_CEILING_CORRUPT_PCT,
        "width_sweep": [{"bits": b, "max_addr": m, "clamp": c, "clamp_pct": p} for b, m, c, p in sweep_rows],
        "sweep_knee_bits": sweep_knee,
        "denom_min": int(ds[0]),
        "denom_max": int(ds[-1]),
    }


def emit_lut(width: int, prefix: Path) -> Tuple[Path, Path]:
    """Write the sized Q2.14 reciprocal LUT via the gen_recip_lut writers."""
    entries = [reciprocal_fixed(d) for d in range(1 << width)]
    prefix.parent.mkdir(parents=True, exist_ok=True)
    hex_path = prefix.with_suffix(".hex")
    coe_path = prefix.with_suffix(".coe")
    write_hex(entries, hex_path, DATA_BITS)
    write_coe(
        entries, coe_path,
        [f"; Reciprocal LUT - {1 << width} x {DATA_BITS}-bit fixed-point (Q{DATA_BITS-FRAC_BITS}.{FRAC_BITS})",
         "; Entry d: round(2^14 / d), d=0 saturates to 0xFFFF; sized by scripts/size_lut.py"],
        DATA_BITS,
    )
    return hex_path, coe_path


def print_report(res: Dict[str, object]) -> None:
    print("=== reciprocal-LUT sizing ===")
    print(f"  source:               {res['source']}")
    print(f"  samples:              {res['ticks']:,}")
    print(f"  denominator min/max:  {res['denom_min']} / {res['denom_max']}")
    print(f"  target clamp rate:    eps = {res['eps_pct']}%  (quantile q_{{{res['quantile_level_pct']:.2f}}} = {res['q_value']:.1f})")
    print(f"  PRESCRIBED WIDTH:     w = ceil(log2({res['q_value']:.1f}+1)) = {res['prescribed_width_bits']} bits "
          f"({res['prescribed_entries']} entries, addr<= {res['max_addr']})")
    ok = "MET" if res["clamp_target_met"] else "NOT MET"
    print(f"  measured clamp rate:  {res['measured_clamp_rate_pct']:.4f}% at {res['prescribed_width_bits']} bits  [{ok} vs {res['eps_pct']}%]")
    print(f"  quality gate:         near-zero-dn < {res['near_zero_dn']} -> bad-regime mass {res['bad_regime_pct']:.4f}%")
    ceil_txt = res["ceiling"] if res["ceiling"] is not None else "n/a"
    if res["input_corrupted"]:
        print(f"  *** CORRUPTED INPUT WARNING: {res['at_ceiling_pct']:.1f}% of denominators at the ingestion "
              f"ceiling (> {res['corruption_threshold_pct']:.0f}%) -- the prescribed width is an artifact of the")
        print(f"      upstream clamp (ceiling={ceil_txt}), NOT the true workload. Co-size the ingestion path first. ***")
    else:
        print(f"  input health:         OK ({res['at_ceiling_pct']:.1f}% at ceiling {ceil_txt}, <= {res['corruption_threshold_pct']:.0f}%)")
    print(f"  (context) sweep knee: {res['sweep_knee_bits']}-bit at eps={res['eps_pct']}%")


# --------------------------------------------------------------------- selftest
def run_selftest() -> int:
    """Acceptance test: reproduce the EXP-079 Pillar-1 table (all 7 workloads)
    from the frozen artifacts and assert 5/5 rule matches + 2 corruption flags."""
    rows = rule_validation()
    print("=== --selftest : EXP-079 Pillar-1 reproduction (frozen artifacts) ===")
    print(f"  {'workload':<12} {'p99':>7} {'rule':>5} {'adopted/knee':>13} {'match':>6} {'corrupted':>10}")
    matches, corruptions = [], []
    for r in rows:
        match = {True: "YES", False: "NO", None: "-"}[r["match"]]
        corrupt = f"YES({r['pct_at_ceiling']:.0f}%)" if r["input_corrupted"] else "no"
        print(f"  {r['workload']:<12} {r['p99']:>7.0f} {r['prescribed_bits']:>5} "
              f"{str(r['adopted_or_knee_bits']):>13} {match:>6} {corrupt:>10}")
        if r["match"] is True:
            matches.append(r["workload"])
        if r["input_corrupted"]:
            corruptions.append(r["workload"])

    ok = True
    if len(matches) != 5:
        print(f"  FAIL: expected 5 rule matches, got {len(matches)}: {matches}")
        ok = False
    if set(corruptions) != {"MSFT", "INTC"}:
        print(f"  FAIL: expected corruption flags on {{MSFT, INTC}}, got {sorted(corruptions)}")
        ok = False
    # every non-corrupted workload must be one of the 5 validated matches
    clean_nonmatch = [r["workload"] for r in rows if not r["input_corrupted"] and r["match"] is not True]
    if clean_nonmatch:
        print(f"  FAIL: clean workloads that did not match the rule: {clean_nonmatch}")
        ok = False

    print()
    if ok:
        print(f"  PASS: 5/5 rule matches ({', '.join(matches)}) + 2 corruption flags ({', '.join(corruptions)}).")
        return 0
    print("  SELFTEST FAILED.")
    return 1


# ------------------------------------------------------------------------- main
def main() -> int:
    ap = argparse.ArgumentParser(description="Data-driven reciprocal-LUT sizing tool (EXP-079)")
    ap.add_argument("--input", help="trace: repo tick CSV, two-column a,b CSV, or .npz denominator array")
    ap.add_argument("--eps", type=float, default=1.0, help="target residual clamp rate %% (default 1.0)")
    ap.add_argument("--near-zero-dn", type=int, default=DEFAULT_NEAR_ZERO_DN, help="near-zero-denominator gate threshold")
    ap.add_argument("--ceiling", type=int, help="known upstream ingestion ceiling (per-sample clamp), optional")
    ap.add_argument("--emit-lut", help="path prefix to write the sized Q2.14 LUT (.hex + .coe)")
    ap.add_argument("--json", help="write the full result as JSON to this path")
    ap.add_argument("--selftest", action="store_true", help="reproduce EXP-079 Pillar-1 and assert (acceptance test)")
    args = ap.parse_args()

    if args.selftest:
        return run_selftest()
    if not args.input:
        ap.error("--input is required (or use --selftest)")
    if args.eps <= 0.0 or args.eps >= 100.0:
        ap.error("--eps must be in (0, 100)")

    path = Path(args.input)
    if not path.is_absolute():
        path = (REPO_ROOT / path) if not path.exists() else path
    d, at_ceiling, detail, eff_ceiling = load_denominators(path, args.ceiling)
    res = analyse(d, args.eps, args.near_zero_dn, at_ceiling, detail, eff_ceiling)
    print_report(res)

    if args.emit_lut:
        hex_path, coe_path = emit_lut(int(res["prescribed_width_bits"]), Path(args.emit_lut))
        res["emitted_lut_hex"] = str(hex_path)
        res["emitted_lut_coe"] = str(coe_path)
        print(f"  emitted LUT:          {hex_path}  +  {coe_path}")
    if args.json:
        Path(args.json).parent.mkdir(parents=True, exist_ok=True)
        Path(args.json).write_text(json.dumps(res, indent=2), encoding="utf-8")
        print(f"  wrote JSON:           {args.json}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
