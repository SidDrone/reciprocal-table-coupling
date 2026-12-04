#!/usr/bin/env python3
"""
gen_l2_vectors.py - Bit-exact golden vectors for feature_unit_l2 at a given
entry width (tb/tb_feature_unit_l2_exact.v).

Golden model (mirrors rtl/feature_unit_l2.v, F = frac bits):
    numer = bid - ask;  d = bid + ask;  idx = min(d, 2^w - 1);  clamped = d > 2^w - 1
    recip = LUT[idx]                      (read from the hex file, not recomputed)
    p     = numer * recip + (2^(F-15) if F > 14 else 0)
    obi   = sat_int16(p >> (F - 14))      (arithmetic shift = floor)

Vectors: every tick of the AAPL LOBSTER file (per-level volumes clamped to
1023, as the ingress does), directed edges (empty book, one-sided books,
full-scale book, d around the 2^w - 1 clamp boundary, d = 1), and uniform
random books.

Output files (one hex word per line, for $readmemh):
    <prefix>_in.hex   {ask_depth[49:0], bid_depth[49:0]}  (100 bits)
    <prefix>_exp.hex  {clamped, obi[15:0]}                (17 bits)

Usage:
    python scripts/gen_l2_vectors.py --frac 16 --lut data/recip_lut_l2_q16.hex --out sim_out/l2_exact/q16
    python scripts/gen_l2_vectors.py --frac 14 --lut data/recip_lut.hex       --out sim_out/l2_exact/q14
"""

from __future__ import annotations

import argparse
import csv
import random
from pathlib import Path
from typing import List, Sequence, Tuple

REPO_ROOT = Path(__file__).resolve().parent.parent

K_LEVELS = 5
K_MAX_VOL = 1023
K_ADDR_W = 12
K_SEED = 20261024
K_N_RANDOM = 20000

Book = Tuple[Sequence[int], Sequence[int]]


def load_lut(path: Path) -> List[int]:
    with path.open("r", encoding="ascii") as handle:
        return [int(line.strip(), 16) for line in handle if line.strip()]


def golden(bid_lv: Sequence[int], ask_lv: Sequence[int], lut: Sequence[int], frac: int) -> Tuple[int, int]:
    bid, ask = sum(bid_lv), sum(ask_lv)
    numer, d = bid - ask, bid + ask
    nmax = (1 << K_ADDR_W) - 1
    clamped = int(d > nmax)
    shift = frac - 14
    p = numer * lut[min(d, nmax)] + ((1 << (shift - 1)) if shift > 0 else 0)
    q = p >> shift
    return clamped, max(-32768, min(32767, q))


def golden_ss(bid_lv: Sequence[int], ask_lv: Sequence[int], lut: Sequence[int],
              mant_w: int = 14, hidden: bool = False) -> Tuple[int, int]:
    """Mirror of rtl/feature_unit_l2_ss.v: entry = {k'[3:0], M[m-1:0]}, or with
    hidden = True (HIDDEN = 1, EXP-104) {k'[3:0], M[m-2:0]} and M's leading 1 re-inserted."""
    bid, ask = sum(bid_lv), sum(ask_lv)
    numer, d = bid - ask, bid + ask
    nmax = (1 << K_ADDR_W) - 1
    e = lut[min(d, nmax)]
    if hidden:
        kp, m = e >> (mant_w - 1), (e & ((1 << (mant_w - 1)) - 1)) | (1 << (mant_w - 1))
    else:
        kp, m = e >> mant_w, e & ((1 << mant_w) - 1)
    q = (((numer * m) << (16 - mant_w) >> kp) + 1) >> 1
    return int(d > nmax), max(-32768, min(32767, q))


def aapl_books() -> List[Book]:
    path = REPO_ROOT / "data" / "tick_data_full_aapl_lobster_2012-06-21.csv"
    books: List[Book] = []
    with path.open("r", newline="", encoding="utf-8") as handle:
        for row in csv.DictReader(handle):
            books.append((
                [min(max(int(row[f"bid_vol_{lv}"]), 0), K_MAX_VOL) for lv in range(K_LEVELS)],
                [min(max(int(row[f"ask_vol_{lv}"]), 0), K_MAX_VOL) for lv in range(K_LEVELS)],
            ))
    return books


def directed_books() -> List[Book]:
    z, f = [0] * 5, [K_MAX_VOL] * 5
    books: List[Book] = [(z, z), (f, z), (z, f), (f, f), ([1, 0, 0, 0, 0], z), (z, [1, 0, 0, 0, 0])]
    # d around the clamp boundary 4095, both signs of numer
    top = (1 << K_ADDR_W) - 1
    for d in sorted({4093, 4094, 4095, 4096, 4097, 5000, 8190,
                     top - 2, top - 1, top, top + 1, top + 2}):
        a = d // 2
        b = d - a
        for bid, ask in ((a, b), (d - 7, 7), (7, d - 7)):
            if max(bid, ask) <= K_LEVELS * K_MAX_VOL:  # one side holds at most 5115
                books.append((split(bid), split(ask)))
    return books


def split(total: int) -> List[int]:
    out = []
    for _ in range(K_LEVELS):
        take = min(total, K_MAX_VOL)
        out.append(take)
        total -= take
    assert total == 0
    return out


def random_books(n: int) -> List[Book]:
    rng = random.Random(K_SEED)
    books: List[Book] = []
    for _ in range(n):
        books.append(([rng.randint(0, K_MAX_VOL) for _ in range(K_LEVELS)],
                      [rng.randint(0, K_MAX_VOL) for _ in range(K_LEVELS)]))
    return books


def pack(levels: Sequence[int]) -> int:
    word = 0
    for lv, v in enumerate(levels):
        word |= v << (10 * lv)
    return word


def main() -> int:
    ap = argparse.ArgumentParser(description="feature_unit_l2 golden vectors")
    ap.add_argument("--arch", choices=["direct", "clz", "ss"], default="direct",
                    help="direct = feature_unit_l2 (needs --frac/--lut); clz = feature_unit_l2_clz, "
                         "golden = the clz_safety_gap.py mirror (clamped bit always 0); "
                         "ss = feature_unit_l2_ss stored-shift table (needs --lut)")
    ap.add_argument("--frac", type=int)
    ap.add_argument("--lut")
    ap.add_argument("--out", required=True, help="output prefix")
    ap.add_argument("--mant-w", type=int, default=14, help="stored-shift mantissa bits (--arch ss)")
    ap.add_argument("--addr-w", type=int, default=12,
                    help="table address width (default 12; 13 for the EXP-095 design-map points)")
    ap.add_argument("--hidden", action="store_true",
                    help="stored-shift table omits the mantissa's leading 1 (*_h.hex, EXP-104)")
    args = ap.parse_args()
    global K_ADDR_W
    K_ADDR_W = args.addr_w

    if args.arch == "clz":
        import clz_safety_gap  # mirror of rtl/feature_unit_l2_clz.v (EXP-081)

        def model(bid_lv, ask_lv):
            bid, ask = sum(bid_lv), sum(ask_lv)
            return 0, clz_safety_gap.clz_obi(bid - ask, bid + ask)
    elif args.arch == "ss":
        lut = load_lut(REPO_ROOT / args.lut)
        one = 0 if args.hidden else 1 << (args.mant_w - 1)  # entry for d = 1: k' = 0, M = 2^(m-1)
        if len(lut) != 1 << K_ADDR_W or lut[1] != one:
            raise SystemExit(f"{args.lut}: not a {1 << K_ADDR_W}-entry stored-shift table "
                             f"with {args.mant_w}-bit mantissas")

        def model(bid_lv, ask_lv):
            return golden_ss(bid_lv, ask_lv, lut, args.mant_w, args.hidden)
    else:
        lut = load_lut(REPO_ROOT / args.lut)
        if len(lut) != 1 << K_ADDR_W or lut[1] != 1 << args.frac:
            raise SystemExit(f"{args.lut}: not a {1 << K_ADDR_W}-entry Q2.{args.frac} table")

        def model(bid_lv, ask_lv):
            return golden(bid_lv, ask_lv, lut, args.frac)

    books = directed_books() + aapl_books() + random_books(K_N_RANDOM)
    out = REPO_ROOT / args.out
    out.parent.mkdir(parents=True, exist_ok=True)
    n_clamped = 0
    n_sat = 0
    with open(f"{out}_in.hex", "w", encoding="ascii", newline="\n") as fin, \
         open(f"{out}_exp.hex", "w", encoding="ascii", newline="\n") as fexp:
        for bid_lv, ask_lv in books:
            clamped, obi = model(bid_lv, ask_lv)
            n_clamped += clamped
            n_sat += obi in (32767, -32768)
            fin.write(f"{(pack(ask_lv) << 50) | pack(bid_lv):025X}\n")
            fexp.write(f"{(clamped << 16) | (obi & 0xFFFF):05X}\n")
    print(f"wrote {len(books)} vectors to {out}_in.hex / _exp.hex "
          f"(clamped {n_clamped}, saturated {n_sat})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
