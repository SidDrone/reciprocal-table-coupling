#!/usr/bin/env python3
"""
wlo_f_probe.py - EXP-102 (PRE-REGISTERED in STATUS.md): do two moments of the data predict the
fraction width f that simulation-based WLO picks at the range rule's w?

Model (no fitted constant): rounding error of round(2^f/d) ~ U(-1/2, 1/2), so output noise power is
E[num^2] / (12 4^f) and
    S_hat(f) = 10 log10(12 E[y^2] / E[num^2]) + 20 log10(2) f    (y = num/d, all d > 0)
    f_hat(T) = smallest f in 8..18 with S_hat(f) >= T
Measured: wlo_baseline.evaluate (EXP-083 model) at the rule's w, f = 8..18;
    f_WLO(T) = smallest f with measured SQNR >= T.
Descriptive (rel_p99 targets): f_WLO, guaranteed-delta f = w - 1 + ceil(log2(1/delta)) (EXP-086),
and a quantile predictor f_q = ceil(log2(x*/target)), x* solving
    c + (1 - c) E_in[max(0, 1 - 2x/d)] = 0.01   (c = clamp share).

Usage:  py -3 scripts/wlo_f_probe.py
Output: paper/notes/wlo_f_probe.csv (+ summary on stdout)
"""

from __future__ import annotations

import csv
import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lob_transfer as L  # noqa: E402
import mean_premium as MP  # noqa: E402
import wlo_baseline as W  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT = REPO_ROOT / "paper" / "notes" / "wlo_f_probe.csv"
FS = list(W.K_F_RANGE)
SQNR_T = W.K_SQNR_TARGETS_DB
REL_T = W.K_REL_P99_TARGETS
DB_PER_BIT = 20.0 * math.log10(2.0)
EXP083 = {"AAPL": "AAPL", "AMZN": "AMZN", "GOOG": "GOOG", "Geneva": "NDVI-Geneva", "Sahara": "NDVI-Sahara"}


def first_f(vals: dict, ok) -> int | None:
    return next((f for f in FS if ok(vals[f])), None)


def quantile_x(d_in: np.ndarray, c: float) -> float | None:
    """x* with c + (1 - c) E_in[max(0, 1 - 2x/d)] = 0.01; None if the clamp share alone >= 1%."""
    if c >= 0.01:
        return None
    dd = d_in.astype(np.float64)

    def g(x):
        return c + (1.0 - c) * float(np.mean(np.maximum(0.0, 1.0 - 2.0 * x / dd)))

    lo, hi = 0.0, float(dd.max()) / 2.0
    for _ in range(60):
        mid = 0.5 * (lo + hi)
        lo, hi = (mid, hi) if g(mid) > 0.01 else (lo, mid)
    return 0.5 * (lo + hi)


def main() -> int:
    ref = {}
    with (REPO_ROOT / "paper" / "wlo_baseline.csv").open(encoding="utf-8") as fh:
        for r in csv.DictReader(fh):
            ref[(r["workload"], int(r["w"]), int(r["f"]))] = r

    rows, repro_bad = [], []
    for group, name, num, d in MP.workloads():
        if d is None:
            print(f"{group:8s} {name:22s} NOT AVAILABLE")
            continue
        w, _ = L.rule_w(d)
        keep = d > 0
        d = d[keep]
        num = None if num is None else num[keep]
        ev = {f: W.evaluate(num, d, w, f) for f in FS}
        c = float(np.mean(d > (1 << w) - 1))
        row = {"group": group, "workload": name, "w": w, "n": int(d.size), "clamp_pct": round(100 * c, 4)}

        if name in EXP083:
            for f in FS:
                r0 = ref[(EXP083[name], w, f)]
                for k in ("sqnr_db", "rel_p99"):
                    a, b = ev[f][k], float(r0[k])
                    if not (math.isnan(a) and math.isnan(b)) and abs(a - b) > 1e-9 * max(1.0, abs(b)):
                        repro_bad.append((name, f, k, a, b))

        if num is not None:
            y = num / d
            base = 10.0 * math.log10(12.0 * float(np.mean(y * y)) / float(np.mean(num.astype(np.float64) ** 2)))
            s_hat = {f: base + DB_PER_BIT * f for f in FS}
            row["S_hat_minus_meas_f18"] = round(s_hat[18] - ev[18]["sqnr_db"], 3)
            for t in SQNR_T:
                fw = first_f({f: ev[f]["sqnr_db"] for f in FS}, lambda v: v >= t)
                fh_ = first_f(s_hat, lambda v: v >= t)
                row[f"sqnr{int(t)}_f_wlo"] = fw
                row[f"sqnr{int(t)}_f_hat"] = fh_
            for f in (14, 16, 18):
                row[f"sqnr_meas_f{f}"] = round(ev[f]["sqnr_db"], 3)
                row[f"sqnr_hat_f{f}"] = round(s_hat[f], 3)

        x = quantile_x(d[d <= (1 << w) - 1], c)
        for t in REL_T:
            tag = f"rel{t * 100:g}"
            row[f"{tag}_f_wlo"] = first_f({f: ev[f]["rel_p99"] for f in FS}, lambda v: v <= t)
            row[f"{tag}_f_guar"] = w - 1 + math.ceil(math.log2(1.0 / t))
            row[f"{tag}_f_q"] = None if x is None else math.ceil(math.log2(x / t))
        rows.append(row)
        print(f"{group:8s} {name:22s} w={w} clamp={100 * c:.3f}%  "
              + "  ".join(f"{int(t)}dB: wlo={row.get(f'sqnr{int(t)}_f_wlo')} hat={row.get(f'sqnr{int(t)}_f_hat')}"
                          for t in SQNR_T if f"sqnr{int(t)}_f_wlo" in row), flush=True)

    keys = list(dict.fromkeys(k for r in rows for k in r))
    with OUT.open("w", newline="", encoding="utf-8") as fh:
        wr = csv.DictWriter(fh, fieldnames=keys)
        wr.writeheader()
        wr.writerows(rows)

    print(f"\nreproduction check vs paper/wlo_baseline.csv: {'PASS' if not repro_bad else 'FAIL ' + str(repro_bad[:5])}")

    print("\nSQNR (pre-registered): f_hat == f_WLO over WLO-feasible cases")
    feas, hits, far, misses, infeas = 0, 0, 0, [], []
    for g in ("equities", "NDVI", "crypto", None):
        fg = hg = 0
        for r in rows:
            if (g and r["group"] != g) or "sqnr30_f_wlo" not in r:
                continue
            for t in SQNR_T:
                fw, fh_ = r[f"sqnr{int(t)}_f_wlo"], r[f"sqnr{int(t)}_f_hat"]
                if fw is None:
                    if g is None:
                        infeas.append((r["workload"], t, fh_, r["clamp_pct"], r["S_hat_minus_meas_f18"]))
                    continue
                fg += 1
                hg += fh_ == fw
                if g is None:
                    feas, hits = fg, hg
                    if fh_ != fw:
                        misses.append((r["workload"], t, fw, fh_, r["clamp_pct"], r["S_hat_minus_meas_f18"]))
                        far += fh_ is None or abs(fh_ - fw) > 1
        print(f"  {g or 'TOTAL':9s} {hg}/{fg}")
    for t in SQNR_T:
        rs = [r for r in rows if "sqnr30_f_wlo" in r and r[f"sqnr{int(t)}_f_wlo"] is not None]
        print(f"  target {int(t)} dB: {sum(r[f'sqnr{int(t)}_f_hat'] == r[f'sqnr{int(t)}_f_wlo'] for r in rs)}/{len(rs)}")
    print(f"  H1: {hits}/{feas} = {100 * hits / max(feas, 1):.1f}% (need >= 90%), |diff| > 1 in {far} (need 0)")
    print("  misses (workload, T, f_WLO, f_hat, clamp%, S_hat-meas @f18):")
    for m in misses:
        print(f"    {m}")
    agree = sum(fh_ is None for _, _, fh_, _, _ in infeas)
    print(f"  WLO infeasible at rule w: {len(infeas)} cases; model also infeasible on grid in {agree}")
    for m in infeas:
        if m[2] is not None:
            print(f"    model feasible: {m}")

    print("\nrel_p99 (descriptive): agreement with f_WLO")
    for t in REL_T:
        tag = f"rel{t * 100:g}"
        rs = [r for r in rows if r[f"{tag}_f_wlo"] is not None]
        dg = [r[f"{tag}_f_guar"] - r[f"{tag}_f_wlo"] for r in rs]
        q = [r for r in rs if r[f"{tag}_f_q"] is not None]
        print(f"  {t * 100:g}%: feasible {len(rs)}; guaranteed - WLO: "
              + ", ".join(f"{v:+d} x{dg.count(v)}" for v in sorted(set(dg)))
              + f"; quantile predictor == WLO {sum(r[f'{tag}_f_q'] == r[f'{tag}_f_wlo'] for r in q)}/{len(q)}")
    print(f"wrote {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
