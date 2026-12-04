#!/usr/bin/env python3
"""
mean_premium_fsweep.py - EXP-101 (PRE-REGISTERED in STATUS.md): EXP-100's mean-denominator
predictor across f = 13..18, i.e. is the equal-mean-error premium independent of delta?

Same workloads, w, sample set S and matching as scripts/mean_premium.py (EXP-100), except
f in {13..18} and the stored grid m = 1..14. Each workload is reduced once to histograms over d
in S (count, and sum of |num|/d for the secondary metric); every f is evaluated from those.

Usage:  py -3 scripts/mean_premium_fsweep.py
Output: paper/notes/mean_premium_fsweep.csv (+ summary on stdout)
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
import mean_premium as MP  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT = REPO_ROOT / "paper" / "notes" / "mean_premium_fsweep.csv"
EXP100 = REPO_ROOT / "paper" / "notes" / "mean_premium.csv"
FS = [13, 14, 15, 16, 17, 18]
MS = list(range(1, 15))
TESTED = [13, 14, 15, 17, 18]


def shared_err(w: int, f: int) -> np.ndarray:
    ds = np.arange(1 << w, dtype=np.float64)
    ds[0] = 1.0
    t = np.array([G.reciprocal_fixed_q(int(x), f) for x in range(1 << w)], dtype=np.float64)
    return np.abs(t * ds / 2.0 ** f - 1.0)


def stored_err(w: int, m: int) -> np.ndarray:
    ds = np.arange(1 << w, dtype=np.float64)
    ds[0] = 1.0
    e = [(0, 1 << (m - 1))] + [SS.entry(x, m) for x in range(1, 1 << w)]
    kp = np.array([a for a, _ in e], dtype=np.float64)
    mm = np.array([b for _, b in e], dtype=np.float64)
    return np.abs(mm * ds / 2.0 ** (m - 1 + kp) - 1.0)


def match(e_sh: float, e_st: dict) -> float | None:
    for a, b in zip(MS, MS[1:]):
        if e_st[a] >= e_sh >= e_st[b]:
            la, lb, ls = math.log2(e_st[a]), math.log2(e_st[b]), math.log2(e_sh)
            return a + (la - ls) / (la - lb)
    return None


def main() -> int:
    wl = []
    for group, name, num, d in MP.workloads():
        if d is None:
            print(f"{group:8s} {name:22s} NOT AVAILABLE (counted as miss)")
            wl.append((group, name, None))
            continue
        w, _ = L.rule_w(d)
        keep = (d >= 1) & (d <= (1 << w) - 1)
        ds = d[keep]
        cnt = np.bincount(ds, minlength=1 << w).astype(np.float64)
        qs = None
        if num is not None:
            qs = np.bincount(ds, weights=np.abs(num[keep]).astype(np.float64) / ds, minlength=1 << w)
        q1, q99 = np.percentile(ds, [1.0, 99.0])
        wl.append((group, name, dict(w=w, cnt=cnt, qs=qs, mean_d=float(ds.mean()),
                                     span=math.log2(q99 / max(q1, 1.0)))))
        print(f"loaded {group:8s} {name:22s} w={w}", flush=True)

    st_cache, sh_cache, rows = {}, {}, []
    for f in FS:
        for group, name, x in wl:
            if x is None:
                rows.append({"f": f, "group": group, "workload": name})
                continue
            w, cnt = x["w"], x["cnt"]
            if (w, f) not in sh_cache:
                sh_cache[(w, f)] = shared_err(w, f)
            for m in MS:
                if (w, m) not in st_cache:
                    st_cache[(w, m)] = stored_err(w, m)
            sh = sh_cache[(w, f)]
            n = cnt.sum()
            e_sh = float(cnt @ sh / n)
            e_st = {m: float(cnt @ st_cache[(w, m)] / n) for m in MS}
            m_t = match(e_sh, e_st)
            m_hat = f - math.log2(x["mean_d"]) - math.log2(math.log(2.0))
            m_r = f + 1 - w
            row = {"f": f, "group": group, "workload": name, "w": w,
                   "delta": 2.0 ** (w - f - 1), "mean_d": round(x["mean_d"], 1),
                   "span_oct": round(x["span"], 3), "eps_sh": e_sh,
                   "m_tilde": None if m_t is None else round(m_t, 3), "m_hat": round(m_hat, 3),
                   "m_r": m_r, "err_hat": None if m_t is None else round(m_hat - m_t, 3),
                   "err_r": None if m_t is None else round(m_r - m_t, 3)}
            if x["qs"] is not None:
                qs = x["qs"]
                a_sh = float(qs @ sh / n)
                a_st = {m: float(qs @ st_cache[(w, m)] / n) for m in MS}
                m2 = match(a_sh, a_st)
                row["sec_m_tilde"] = None if m2 is None else round(m2, 3)
                row["sec_err_hat"] = None if m2 is None else round(m_hat - m2, 3)
            rows.append(row)

    keys = list(dict.fromkeys(k for r in rows for k in r))
    with OUT.open("w", newline="", encoding="utf-8") as fh:
        wr = csv.DictWriter(fh, fieldnames=keys)
        wr.writeheader()
        wr.writerows(rows)

    def ok(r, key):
        return r.get(key) is not None and abs(r[key]) <= 0.5

    # reproduction check against EXP-100 (f = 16, bracketed cells)
    ref = {r["workload"]: r["m_tilde"] for r in csv.DictReader(EXP100.open(encoding="utf-8"))}
    bad = [(r["workload"], r["m_tilde"], ref.get(r["workload"])) for r in rows
           if r["f"] == 16 and ref.get(r["workload"]) and r.get("m_tilde") != float(ref[r["workload"]])]
    print(f"\nreproduction check f=16 vs EXP-100: {'PASS' if not bad else 'FAIL ' + str(bad)}")

    print("\nper f: H1 mean predictor | range predictor | secondary (|err|<=0.5)   max|err_hat|")
    for f in FS:
        rf = [r for r in rows if r["f"] == f]
        grp = "  ".join(f"{g} {sum(ok(r, 'err_hat') for r in rf if r['group'] == g)}/"
                        f"{sum(r['group'] == g for r in rf)}" for g in ("equities", "NDVI", "crypto"))
        errs = [abs(r["err_hat"]) for r in rf if r.get("err_hat") is not None]
        sec = [r for r in rf if "sec_m_tilde" in r]
        tag = "" if f in TESTED else "  (reproduction, not scored)"
        print(f"  f={f}: {sum(ok(r, 'err_hat') for r in rf)}/{len(rf)} [{grp}] | "
              f"{sum(ok(r, 'err_r') for r in rf)}/{len(rf)} | "
              f"{sum(ok(r, 'sec_err_hat') for r in sec)}/{len(sec)}   "
              f"max {max(errs):.3f} median {float(np.median(errs)):.3f}{tag}")
        for r in rf:
            if not ok(r, "err_hat"):
                print(f"      miss: {r['group']} {r['workload']}: m^={r.get('m_hat')} "
                      f"m~={r.get('m_tilde')} err={r.get('err_hat')} delta={r.get('delta')}")

    spreads = []
    for group, name, x in wl:
        v = [r["m_tilde"] - r["f"] for r in rows if r["workload"] == name and r.get("m_tilde") is not None]
        if len(v) > 1:
            spreads.append((max(v) - min(v), name))
    spreads.sort()
    print(f"\nspread of m~ - f across f: median {spreads[len(spreads) // 2][0]:.3f}, "
          f"max {spreads[-1][0]:.3f} ({spreads[-1][1]})")
    print(f"wrote {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
