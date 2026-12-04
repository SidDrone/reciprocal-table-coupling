#!/usr/bin/env python3
"""
mean_premium.py - EXP-100 (PRE-REGISTERED in STATUS.md, commit e722dc1): is the shared-vs-stored
premium at equal MEAN error set by the mean denominator?

Per workload (37: 3 equities, 10 NDVI scenes, 24 crypto days), with w from the range rule (6):
  S      = in-range, unclamped samples, 1 <= d <= 2^w - 1
  eps_sh = mean over S of |T[d] d / 2^f - 1|, T = gen_recip_lut.reciprocal_fixed_q(d, f), f = 16
           (Python round() on 2^f/d; a tie would need 2^(f+1)/d odd, impossible for d < 2^(f+1),
           so this equals the pre-registered round-half-up)
  eps_st = mean over S of |M d / 2^(m-1+k') - 1|, (k', M) = gen_recip_lut_ss.entry(d, m), m = 4..12
  m_tilde = m where log2 eps_st(m) = log2 eps_sh (linear interpolation in log2 error)
  m_hat   = f - log2 E[d] - log2 ln 2      (mean predictor)
  m_r     = f + 1 - w                       (range predictor: equal worst-case delta)
  span    = log2(q99 / q1) of d over S
Secondary (report only): the same matching on mean |num|/d * relative error (normalized-difference
absolute error) where a numerator exists.

Usage:  py -3 scripts/mean_premium.py
Output: paper/notes/mean_premium.csv (+ summary on stdout)
"""

from __future__ import annotations

import csv
import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_recip_lut as G  # noqa: E402
import gen_recip_lut_ss as SS  # noqa: E402
import lob_transfer as L  # noqa: E402
import wlo_baseline as W  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT = REPO_ROOT / "paper" / "notes" / "mean_premium.csv"
F = 16
MS = list(range(4, 13))
BIOMES = ["corn_belt_iowa", "boreal_finland", "semiarid_spain", "urban_paris", "wetland_wadden",
          "rainforest_amazon", "savanna_kenya", "desert_australia"]


def workloads():
    for t in ("AAPL", "AMZN", "GOOG"):
        num, d = W.load_equity(t)
        yield "equities", t, num, d
    num, d = W.load_geneva()
    yield "NDVI", "Geneva", num, d
    _, d = W.load_sahara()
    yield "NDVI", "Sahara", None, d
    for site in BIOMES:
        z = np.load(REPO_ROOT / "paper" / "ndvi" / f"scene_{site}.npz")
        yield "NDVI", site, z["num"].astype(np.int64), z["d"].astype(np.int64)
    for sym in L.SYMBOLS:
        for day in L.DAYS:
            v = L.load_levels(sym, day)
            if v is None:
                yield "crypto", f"{sym[:3]} {day}", None, None
                continue
            num, d = L.quantize(v, L.calib_k(v))
            yield "crypto", f"{sym[:3]} {day}", num.astype(np.int64), d.astype(np.int64)


def rel_tables(w: int):
    """Relative entry error per d (index d, d = 0 unused) for the shared table and each m."""
    ds = np.arange(1 << w, dtype=np.float64)
    ds[0] = 1.0
    t = np.array([G.reciprocal_fixed_q(int(x), F) for x in range(1 << w)], dtype=np.float64)
    sh = np.abs(t * ds / 2.0 ** F - 1.0)
    st = {}
    for m in MS:
        e = [(0, 1 << (m - 1))] + [SS.entry(x, m) for x in range(1, 1 << w)]
        kp = np.array([a for a, _ in e], dtype=np.float64)
        mm = np.array([b for _, b in e], dtype=np.float64)
        st[m] = np.abs(mm * ds / 2.0 ** (m - 1 + kp) - 1.0)
    return sh, st


def match(e_sh: float, e_st: dict) -> float | None:
    for a, b in zip(MS, MS[1:]):
        if e_st[a] >= e_sh >= e_st[b]:
            la, lb, ls = math.log2(e_st[a]), math.log2(e_st[b]), math.log2(e_sh)
            return a + (la - ls) / (la - lb)
    return None


def main() -> int:
    cache, rows = {}, []
    for group, name, num, d in workloads():
        if d is None:
            print(f"{group:8s} {name:22s} NOT AVAILABLE (reported, counted as miss)")
            rows.append({"group": group, "workload": name, "n": 0})
            continue
        w, _ = L.rule_w(d)
        if w not in cache:
            cache[w] = rel_tables(w)
        sh, st = cache[w]
        keep = (d >= 1) & (d <= (1 << w) - 1)
        ds = d[keep]
        hist = np.bincount(ds, minlength=1 << w).astype(np.float64)
        n = hist.sum()
        e_sh = float(hist @ sh / n)
        e_st = {m: float(hist @ st[m] / n) for m in MS}
        m_t = match(e_sh, e_st)
        mean_d = float(ds.mean())
        m_hat = F - math.log2(mean_d) - math.log2(math.log(2.0))
        m_r = F + 1 - w
        q1, q99 = np.percentile(ds, [1.0, 99.0])
        span = math.log2(q99 / max(q1, 1.0))
        row = {"group": group, "workload": name, "n": int(n), "w": w,
               "clamped_pct": round(100.0 * float(np.mean(d > (1 << w) - 1)), 4),
               "mean_d": round(mean_d, 1), "span_oct": round(span, 3),
               "eps_sh": e_sh, "m_tilde": None if m_t is None else round(m_t, 3),
               "m_hat": round(m_hat, 3), "m_r": m_r,
               "err_hat": None if m_t is None else round(m_hat - m_t, 3),
               "err_r": None if m_t is None else round(m_r - m_t, 3),
               "w_minus_log2_mean": round(w - math.log2(mean_d), 3)}
        for m in MS:
            row[f"eps_st_m{m}"] = e_st[m]
        if num is not None:
            q = np.abs(num[keep]).astype(np.float64) / ds
            a_sh = float(np.mean(q * sh[ds]))
            a_st = {m: float(np.mean(q * st[m][ds])) for m in MS}
            m2 = match(a_sh, a_st)
            row["sec_m_tilde"] = None if m2 is None else round(m2, 3)
            row["sec_err_hat"] = None if m2 is None else round(m_hat - m2, 3)
        rows.append(row)
        print(f"{group:8s} {name:22s} w={w:2d} E[d]={mean_d:8.1f} span={span:5.2f}  "
              f"m~={row['m_tilde']}  m^={row['m_hat']:.3f} ({row['err_hat']})  "
              f"m_r={m_r} ({row['err_r']})  sec m~={row.get('sec_m_tilde')}  "
              f"eps_sh={e_sh:.3e} eps_st(4)={e_st[4]:.3e}", flush=True)

    OUT.parent.mkdir(parents=True, exist_ok=True)
    keys = sorted({k for r in rows for k in r}, key=lambda k: list(rows[-1]).index(k) if k in rows[-1] else 99)
    with OUT.open("w", newline="", encoding="utf-8") as fh:
        wr = csv.DictWriter(fh, fieldnames=keys)
        wr.writeheader()
        wr.writerows(rows)

    def passed(r, key):
        return r.get(key) is not None and abs(r[key]) <= 0.5

    print("\nH1 / H3 pass rates (|predictor - m_tilde| <= 0.5 bit):")
    for g in ("equities", "NDVI", "crypto", None):
        rs = [r for r in rows if g is None or r["group"] == g]
        h1 = sum(passed(r, "err_hat") for r in rs)
        h3 = sum(passed(r, "err_r") for r in rs)
        print(f"  {g or 'TOTAL':9s} mean predictor {h1}/{len(rs)}   range predictor {h3}/{len(rs)}")
    misses = [r for r in rows if not passed(r, "err_hat")]
    print("\nH1 misses (H2: each should have span < 1 octave):")
    for r in misses:
        print(f"  {r['group']} {r['workload']}: err={r.get('err_hat')} span={r.get('span_oct')}")
    far = [r for r in rows if r.get("w_minus_log2_mean") is not None and r["w_minus_log2_mean"] >= 1.5]
    h3b = sum(r["err_r"] is not None and abs(r["err_r"]) >= 1.0 for r in far)
    print(f"\nH3b: range predictor misses by >= 1 bit on {h3b}/{len(far)} workloads with w - log2 E[d] >= 1.5")
    print(f"wrote {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
