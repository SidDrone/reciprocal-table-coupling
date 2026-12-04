#!/usr/bin/env python3
"""
seg_workloads.py - EXP-108 (PRE-REGISTERED in STATUS.md, commit ba2a5f1): do the two winning
segmented reciprocal tables of EXP-107 hold across the 37 workloads of EXP-100 / Table I?

Per workload, w = the range rule (lob_transfer.rule_w, eps = 1%), all tables Q1.17 in 18 bits:
  shared  T[d], 2^w entries                         (the rule row)
  P1      k = w-1, g = 3, 2 segments                (EXP-107 m11_g3 at w = 12)
  P2      k = w-2, g = 2, 3 segments                (EXP-107 m10_g2 at w = 12)
  P3      k = w-2, g = 4, 2 segments                (EXP-107 m10_g4, caution row; not in the rule)
  T[i] = round-half-up(2^17 / i); segment s = smallest s with (d >> g*s) < 2^k;
  reciprocal = T[d >> g*s] / 2^(17 + g*s)

  S   = in-range samples, 1 <= d <= 2^w - 1, each once
  M1  = mean over S of |recip(d) * d - 1|              (primary, all 37)
  M2  = mean over S of |num| / d * |recip(d) * d - 1|  (secondary, 36 with a numerator)
  model: segment 1 pays off above d* = sqrt((2^g - 1) * 2^(f+1)); predicted win iff 2^k >= d*
Sanity (H0): AAPL bit-exact output MAE (Q2.14 LSB, in range) reproduces EXP-107
  (shared 15.00, P1 11.45, P2 6.81, P3 19.23).

Usage:  py -3 scripts/seg_workloads.py
Output: paper/notes/seg_workloads.csv (+ summary on stdout)
"""

from __future__ import annotations

import csv
import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_l2_seg_vectors as V  # noqa: E402
import lob_transfer as L  # noqa: E402
import mean_premium as MP  # noqa: E402
import sizing_calculus as S  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT = REPO_ROOT / "paper" / "notes" / "seg_workloads.csv"
F = 17
EXP107_AAPL = {"shared": 15.00, "P1": 11.45, "P2": 6.81, "P3": 19.23}


def designs(w: int):
    """name -> (k, g, nseg); shared is k = w with no coarse segment."""
    return {"P1": (w - 1, 3, 2), "P2": (w - 2, 2, 3), "P3": (w - 2, 4, 2)}


def d_star(g: int, f: int = F) -> float:
    return math.sqrt(((1 << g) - 1) * 2.0 ** (f + 1))


def table(n_entries: int) -> np.ndarray:
    i = np.arange(n_entries, dtype=np.int64)
    t = ((1 << F) + i // 2) // np.maximum(i, 1)
    t[0] = 0
    return t


def rel_shared(d: np.ndarray, w: int, t: np.ndarray) -> np.ndarray:
    dc = np.minimum(d, (1 << w) - 1)
    return np.abs(t[dc] * d.astype(np.float64) / 2.0 ** F - 1.0)


def rel_seg(d: np.ndarray, k: int, g: int, nseg: int, t: np.ndarray) -> np.ndarray:
    top = (1 << (k + g * (nseg - 1))) - 1
    dc = np.minimum(d, top)
    s = np.zeros_like(dc)
    for j in range(1, nseg):
        s += (dc >> (g * (j - 1))) >= (1 << k)
    idx = dc >> (g * s)
    assert idx.max() < (1 << k)
    return np.abs(t[idx] * d.astype(np.float64) / np.exp2(F + g * s) - 1.0)


def exact_mae(num: np.ndarray, d: np.ndarray, w: int):
    """Bit-exact output MAE (Q2.14 LSB) in range, rule's shared path and golden_nd segmented paths."""
    keep = (d >= 1) & (d <= (1 << w) - 1)
    pairs = list(zip(num[keep].tolist(), d[keep].tolist()))
    ref = [n * S.K_SCALE / dd for n, dd in pairs]
    lut = S.build_lut(w, F)
    out = {"shared": float(np.mean([abs(S.saturate_i16((n * lut[dd] + 4) >> 3) - r)
                                    for (n, dd), r in zip(pairs, ref)]))}
    for name, (k, g, nseg) in designs(w).items():
        sl = V.seg_table(k)
        out[name] = float(np.mean([abs(V.golden_nd(n, dd, sl, k, g, nseg)[1] - r)
                                   for (n, dd), r in zip(pairs, ref)]))
    return out


def main() -> int:
    rows = []
    for group, name, num, d in MP.workloads():
        if d is None:
            print(f"{group:8s} {name:22s} NOT AVAILABLE (counted as miss)")
            rows.append({"group": group, "workload": name, "n": 0})
            continue
        w, _ = L.rule_w(d)
        t = table(1 << w)
        pos = d >= 1
        keep = pos & (d <= (1 << w) - 1)
        ds = d[keep]
        row = {"group": group, "workload": name, "n": int(ds.size), "w": w,
               "mean_d": round(float(ds.mean()), 1)}
        e_sh = rel_shared(ds, w, t)
        row["M1_shared"] = float(e_sh.mean())
        row["M1all_shared"] = float(rel_shared(d[pos], w, t).mean())
        q = None if num is None else np.abs(num[keep]).astype(np.float64) / ds
        if q is not None:
            row["M2_shared"] = float(np.mean(q * e_sh))
        for p, (k, g, nseg) in designs(w).items():
            e = rel_seg(ds, k, g, nseg, t)
            row[f"{p}_pred_win"] = (1 << k) >= d_star(g)
            row[f"{p}_frac_in_seg1"] = round(float(np.mean(ds >= (1 << k))), 5)
            row[f"M1_{p}"] = float(e.mean())
            row[f"ratio_{p}"] = round(row[f"M1_{p}"] / row["M1_shared"], 4)
            row[f"win_{p}"] = row[f"M1_{p}"] <= row["M1_shared"]
            row[f"strict_{p}"] = row[f"M1_{p}"] < row["M1_shared"]
            row[f"M1all_{p}"] = float(rel_seg(d[pos], k, g, nseg, t).mean())
            if q is not None:
                row[f"M2_{p}"] = float(np.mean(q * e))
                row[f"win2_{p}"] = row[f"M2_{p}"] <= row["M2_shared"]
        if group == "equities":
            mae = exact_mae(num, d, w)
            for kk, v in mae.items():
                row[f"MAEq14_{kk}"] = round(v, 3)
        rows.append(row)
        print(f"{group:8s} {name:22s} w={w:2d} E[d]={row['mean_d']:8.1f}  M1 sh={row['M1_shared']:.3e}  "
              + "  ".join(f"{p} {row[f'ratio_{p}']:.3f}{'' if row[f'win_{p}'] else ' LOSS'}"
                          f"{' (pred)' if row[f'{p}_pred_win'] else ''} seg1={row[f'{p}_frac_in_seg1']:.3f}"
                          for p in ("P1", "P2", "P3"))
              + ("" if group != "equities" else
                 "  MAE " + " ".join(f"{kk}={row[f'MAEq14_{kk}']}" for kk in ("shared", "P1", "P2", "P3"))),
              flush=True)

    OUT.parent.mkdir(parents=True, exist_ok=True)
    keys = []
    for r in rows:
        for k in r:
            if k not in keys:
                keys.append(k)
    with OUT.open("w", newline="", encoding="utf-8") as fh:
        wr = csv.DictWriter(fh, fieldnames=keys)
        wr.writeheader()
        wr.writerows(rows)

    print("\nd* (f = 17): " + ", ".join(f"g {g}: {d_star(g):.0f}" for g in (2, 3, 4)))
    aapl = next(r for r in rows if r["workload"] == "AAPL")
    h0 = all(abs(aapl[f"MAEq14_{k}"] - v) <= 0.01 for k, v in EXP107_AAPL.items())
    print(f"H0 (AAPL reproduces EXP-107): {'PASS' if h0 else 'FAIL'}  "
          + " ".join(f"{k}={aapl[f'MAEq14_{k}']} (exp {v})" for k, v in EXP107_AAPL.items()))

    ok = [r for r in rows if r.get("n")]
    print("\nH1 (every predicted workload matches or beats on M1):")
    for p in ("P1", "P2", "P3"):
        pred = [r for r in ok if r[f"{p}_pred_win"]]
        miss = [r["workload"] for r in pred if not r[f"win_{p}"]]
        print(f"  {p}: {len(pred) - len(miss)}/{len(pred)} predicted workloads win"
              + (f"; misses: {miss}" if miss else ""))
    print("\nH2 (match or beat on M1, >= 34 of 37) and by group / w:")
    for p in ("P1", "P2", "P3"):
        tot = sum(bool(r.get(f"win_{p}")) for r in rows)
        strict = sum(bool(r.get(f"strict_{p}")) for r in rows)
        grp = " ".join(f"{g} {sum(bool(r.get(f'win_{p}')) for r in rows if r['group'] == g)}/"
                       f"{sum(r['group'] == g for r in rows)}" for g in ("equities", "NDVI", "crypto"))
        byw = " ".join(f"w{w} {sum(r[f'win_{p}'] for r in ok if r['w'] == w)}/{sum(r['w'] == w for r in ok)}"
                       for w in sorted({r['w'] for r in ok}))
        print(f"  {p}: {tot}/37 (strict {strict})  [{grp}]  [{byw}]")
    print("\nH3 (M2, predicted workloads with a numerator):")
    for p in ("P1", "P2", "P3"):
        pred = [r for r in ok if r[f"{p}_pred_win"] and f"win2_{p}" in r]
        allw = [r for r in ok if f"win2_{p}" in r]
        print(f"  {p}: predicted {sum(r[f'win2_{p}'] for r in pred)}/{len(pred)};  "
              f"all {sum(r[f'win2_{p}'] for r in allw)}/{len(allw)}")
    print(f"\nwrote {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
