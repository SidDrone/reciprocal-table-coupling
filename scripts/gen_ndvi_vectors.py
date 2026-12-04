#!/usr/bin/env python3
"""
gen_ndvi_vectors.py - Golden models and bit-exact vectors for rtl/ndvi_kernels.v (EXP-105).

NDVI = (a - b) / (a + b), a = NIR, b = red (16-bit Sentinel-2 L2A DN); numer = a - b,
d = a + b; output signed Q2.14, saturated. One model per exponent placement, mirroring
the RTL arithmetic exactly (numpy int64, floor shifts as Verilog >>>):
  shared  : T = Q1.f table, d clamped to 2^w - 1 (flagged); (numer*T + 2^(f-15)) >> (f-14)
  stored  : hidden-1 table {k', M[m-2:0]}; (((numer*M) << (16-m)) >> k') + 1) >> 1
  clz     : s = highest set bit of d, 8-bit normalized index, 256 x 24 mantissa table;
            ((numer*mant >> (s+7)) + 1) >> 1; never clamps
  seg     : (EXP-109a, rtl/ndvi_seg_kernel.v) segmented Q1.f table, K address bits, step G,
            NSEG segments; s = first segment with (d >> G*s) < 2^K;
            ((numer << (MAX_SH - G*s)) * T[d >> G*s] + 2^(OS-1)) >> OS, OS = f - 14 + MAX_SH;
            never clamps (K = 10, G = 2, NSEG = 5 covers every 17-bit d)

Vectors (identical for every kernel): 200,000 pixels sampled (seed 105) from each of
Geneva (w = 13) and semiarid Spain (w = 14), directed edges (both clamp boundaries,
d = 0, bands at 0 / 65535), and 20,000 uniform random pairs.

Usage:
  python scripts/gen_ndvi_vectors.py --arch shared --addr-w 14 --frac 18 \
      --lut data/recip_lut_l2_w14_q1_18.hex --out sim_out/ndvi_exact/x/vec
  python scripts/gen_ndvi_vectors.py --mae     -> paper/notes/ndvi_kernel_accuracy.csv
"""

from __future__ import annotations

import argparse
import csv
from pathlib import Path

import numpy as np

import wlo_baseline as W

REPO_ROOT = Path(__file__).resolve().parent.parent
K_SEED = 105
K_PER_SCENE = 200_000
K_RANDOM = 20_000


def load_lut(path: str) -> np.ndarray:
    with (REPO_ROOT / path).open(encoding="ascii") as fh:
        return np.array([int(x, 16) for x in fh if x.strip()], dtype=np.int64)


def sat16(q: np.ndarray) -> np.ndarray:
    return np.clip(q, -32768, 32767)


def shared(a, b, lut, w, f):
    numer, d = a - b, a + b
    dmax = (1 << w) - 1
    clamped = d > dmax
    q = (numer * lut[np.minimum(d, dmax)] + (1 << (f - 15))) >> (f - 14)
    return clamped.astype(np.int64), sat16(q)


def stored(a, b, lut, w, m):
    numer, d = a - b, a + b
    dmax = (1 << w) - 1
    clamped = d > dmax
    e = lut[np.minimum(d, dmax)]
    kp = e >> (m - 1)
    mant = (e & ((1 << (m - 1)) - 1)) | (1 << (m - 1))
    q = ((((numer * mant) << (16 - m)) >> kp) + 1) >> 1
    return clamped.astype(np.int64), sat16(q)


def highest_set_bit(d: np.ndarray) -> np.ndarray:
    s = np.zeros_like(d)
    for i in range(17):
        s = np.where((d >> i) & 1 == 1, i, s)
    return s


def clz(a, b, lut):
    numer, d = a - b, a + b
    s = highest_set_bit(d)
    idx = np.where(s >= 8, d >> np.maximum(s - 8, 0), d << np.maximum(8 - s, 0)) & 0xFF
    q = (((numer * lut[idx]) >> (s + 7)) + 1) >> 1
    return np.zeros_like(d), sat16(q)


def seg(a, b, lut, k, g, nseg, f=17):
    numer, d = a - b, a + b
    assert int(d.max()) < 1 << (k + g * (nseg - 1)), "d beyond the last segment"
    max_sh = g * (nseg - 1)
    out_shift = (f - 14) + max_sh
    s = np.zeros_like(d)
    for j in range(1, nseg):
        s += (d >> (g * (j - 1))) >= (1 << k)
    q = (((numer << (max_sh - g * s)) * lut[d >> (g * s)]) + (1 << (out_shift - 1))) >> out_shift
    return np.zeros_like(d), sat16(q)


def scene(name: str):
    if name == "Geneva":
        num, d = W.load_geneva()
    else:
        z = np.load(REPO_ROOT / "paper" / "ndvi" / f"scene_{name}.npz")
        num, d = z["num"].astype(np.int64), z["d"].astype(np.int64)
    assert ((d + num) % 2 == 0).all()
    a, b = (d + num) // 2, (d - num) // 2
    assert a.min() >= 0 and b.min() >= 0 and max(a.max(), b.max()) < 1 << 16
    return a, b


def vectors():
    rng = np.random.default_rng(K_SEED)
    parts_a, parts_b = [], []
    for name in ("Geneva", "semiarid_spain"):
        a, b = scene(name)
        pick = rng.choice(len(a), K_PER_SCENE, replace=False)
        parts_a.append(a[pick]); parts_b.append(b[pick])
    da, db = [0, 65535, 65535, 0, 1, 65535, 32768], [0, 65535, 0, 65535, 0, 1, 32768]
    for w in (13, 14):
        for d in range((1 << w) - 4, (1 << w) + 4):
            for a in (0, d // 3, d // 2, d - (d // 7), d):
                da.append(a); db.append(d - a)
    parts_a.append(np.array(da)); parts_b.append(np.array(db))
    parts_a.append(rng.integers(0, 1 << 16, K_RANDOM)); parts_b.append(rng.integers(0, 1 << 16, K_RANDOM))
    return np.concatenate(parts_a).astype(np.int64), np.concatenate(parts_b).astype(np.int64)


def model(args, a, b):
    if args.arch == "shared":
        return shared(a, b, load_lut(args.lut), args.addr_w, args.frac)
    if args.arch == "stored":
        return stored(a, b, load_lut(args.lut), args.addr_w, args.mant_w)
    if args.arch == "seg":
        return seg(a, b, load_lut(args.lut), args.addr_w, args.g, args.nseg)
    return clz(a, b, load_lut(args.lut))


# kernel -> (scene its table was sized for, model args)
KERNELS = {
    "shared_w13": ("Geneva", dict(arch="shared", addr_w=13, frac=17, lut="data/recip_lut_l2_w13_q1_17.hex")),
    "stored_w13_m6": ("Geneva", dict(arch="stored", addr_w=13, mant_w=6, lut="data/recip_lut_l2_ss_w13_m6_h.hex")),
    "shared_w14": ("semiarid_spain", dict(arch="shared", addr_w=14, frac=18, lut="data/recip_lut_l2_w14_q1_18.hex")),
    "stored_w14_m7": ("semiarid_spain", dict(arch="stored", addr_w=14, mant_w=7, lut="data/recip_lut_l2_ss_w14_m7_h.hex")),
    "stored_w14_m6": ("semiarid_spain", dict(arch="stored", addr_w=14, mant_w=6, lut="data/recip_lut_l2_ss_w14_m6_h.hex")),
    "clz_on_geneva": ("Geneva", dict(arch="clz", lut="data/recip_lut_l2_clz.hex")),
    "clz_on_spain": ("semiarid_spain", dict(arch="clz", lut="data/recip_lut_l2_clz.hex")),
    # EXP-109a: one segmented kernel serves both scenes (no w, no clamp)
    "seg_on_geneva": ("Geneva", dict(arch="seg", addr_w=10, g=2, nseg=5, lut="data/recip_lut_l2_seg_m10_q1_17.hex")),
    "seg_on_spain": ("semiarid_spain", dict(arch="seg", addr_w=10, g=2, nseg=5, lut="data/recip_lut_l2_seg_m10_q1_17.hex")),
}


def mae_report() -> int:
    rows = []
    for kname, (sname, kw) in KERNELS.items():
        a, b = scene(sname)
        args = argparse.Namespace(**{"addr_w": 14, "frac": None, "mant_w": None, "g": 2, "nseg": 5, **kw})
        clamped, q = model(args, a, b)
        d = a + b
        ref = (a - b) * 16384.0 / d
        w = 13 if sname == "Geneva" else 14
        inr = d <= (1 << w) - 1
        err = np.abs(q - ref)
        rows.append({"kernel": kname, "scene": sname, "pixels": len(d),
                     "clamp_pct": round(100.0 * float(np.mean(~inr)), 4),
                     "mae_in_lsb": round(float(err[inr].mean()), 3),
                     "max_in_lsb": round(float(err[inr].max()), 1),
                     "mae_all_lsb": round(float(err.mean()), 3)})
        print(rows[-1])
    out = REPO_ROOT / "paper" / "notes" / "ndvi_kernel_accuracy.csv"
    with out.open("w", newline="", encoding="utf-8") as fh:
        wr = csv.DictWriter(fh, fieldnames=list(rows[0]))
        wr.writeheader(); wr.writerows(rows)
    print(f"wrote {out}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="NDVI kernel golden vectors / accuracy")
    ap.add_argument("--arch", choices=["shared", "stored", "clz", "seg"])
    ap.add_argument("--addr-w", type=int, default=14)
    ap.add_argument("--frac", type=int)
    ap.add_argument("--mant-w", type=int)
    ap.add_argument("--g", type=int, default=2, help="seg: shift step")
    ap.add_argument("--nseg", type=int, default=5, help="seg: number of segments")
    ap.add_argument("--lut")
    ap.add_argument("--out")
    ap.add_argument("--mae", action="store_true")
    args = ap.parse_args()
    if args.mae:
        return mae_report()
    a, b = vectors()
    clamped, q = model(args, a, b)
    out = REPO_ROOT / args.out
    out.parent.mkdir(parents=True, exist_ok=True)
    with open(f"{out}_in.hex", "w", encoding="ascii", newline="\n") as fin, \
         open(f"{out}_exp.hex", "w", encoding="ascii", newline="\n") as fexp:
        for ai, bi, ci, qi in zip(a.tolist(), b.tolist(), clamped.tolist(), q.tolist()):
            fin.write(f"{(bi << 16) | ai:08X}\n")
            fexp.write(f"{(ci << 16) | (qi & 0xFFFF):05X}\n")
    print(f"wrote {len(a)} vectors to {out}_in.hex / _exp.hex "
          f"(clamped {int(clamped.sum())}, saturated {int(np.isin(q, (32767, -32768)).sum())})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
