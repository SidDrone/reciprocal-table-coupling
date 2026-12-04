#!/usr/bin/env python3
"""
gen_l2_seg_vectors.py - Tables and bit-exact golden vectors for the segmented
reciprocal table, rtl/feature_unit_l2_seg.v (tb/tb_feature_unit_l2_seg_exact.v).

Golden model (mirrors the RTL; F = frac bits, M = table address bits, G = shift
step, NSEG segments, MAX_SH = G * (NSEG - 1)):
    numer = bid - ask;  d = bid + ask
    s     = smallest s >= 0 with (d >> G*s) < 2^M
    recip = LUT[d >> G*s]                  (read from the hex file, not recomputed)
    p     = (numer << (MAX_SH - G*s)) * recip + 2^(F - 14 + MAX_SH - 1)
    obi   = sat_int16(p >> (F - 14 + MAX_SH))   (arithmetic shift = floor)
    coarse = (s != 0)

The table is the first 2^M entries of the direct table at the same fraction width:
  --frac 17 (default)  data/recip_lut_l2_q1_17.hex, Q1.17 in 18 bits, entry[0] = 0
                       (the rule's table since EXP-104)
  --frac 16            data/recip_lut_l2_q16.hex, Q2.16 in 18 bits, entry[0] saturated
                       (the first segmented run, synth_out/l2_seg_kernels)
The generator asserts that prefix identity, so segment 0 of every point is the
direct path bit for bit.

Vectors:
  - EXHAUSTIVE over the denominator: every d in 0..10230, four books each (one-sided
    as far as one side can hold, both signs; near-balanced; a seeded random split).
    Every table entry and every segment boundary is exercised.
  - directed edges: empty book, full-scale books, d = 1, d around each segment
    threshold 2^(M + G*k)
  - uniform random books
  - every AAPL LOBSTER tick, when data/tick_data_full_aapl_lobster_2012-06-21.csv is
    present (it is not tracked in git; skipped with a note otherwise)

Output files (one hex word per line, for $readmemh):
    <prefix>_in.hex   {ask_depth[49:0], bid_depth[49:0]}  (100 bits)
    <prefix>_exp.hex  {coarse, obi[15:0]}                 (17 bits)

Usage:
    python scripts/gen_l2_seg_vectors.py --m 11 --g 3 --nseg 2 --out sim_out/l2_seg_exact/m11_g3/vec
    python scripts/gen_l2_seg_vectors.py --write-tables      # data/recip_lut_l2_seg_m{10,11}_q1_17.hex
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
K_SIDE_MAX = K_LEVELS * K_MAX_VOL          # 5115
K_D_MAX = 2 * K_SIDE_MAX                   # 10230
K_DENOM_W = 14
K_FRAC = 17
K_SEED = 20261114
K_N_RANDOM = 20000
K_DIRECT_LUT = {16: REPO_ROOT / "data" / "recip_lut_l2_q16.hex",
                17: REPO_ROOT / "data" / "recip_lut_l2_q1_17.hex"}
K_AAPL = REPO_ROOT / "data" / "tick_data_full_aapl_lobster_2012-06-21.csv"

Book = Tuple[Sequence[int], Sequence[int]]


def load_lut(path: Path) -> List[int]:
    with path.open("r", encoding="ascii") as handle:
        return [int(line.strip(), 16) for line in handle if line.strip()]


def seg_table(m: int, frac: int = K_FRAC) -> List[int]:
    """2^m entries round(2^frac / i). frac = 17: Q1.f in frac+1 bits, entry 0 = 0
    (gen_recip_lut.write_direct_lut_q1); frac = 16: Q2.f in frac+2 bits, entry 0 saturated."""
    body = [((1 << frac) + i // 2) // i for i in range(1, 1 << m)]
    if frac == 16:
        max_val = (1 << (frac + 2)) - 1
        return [max_val] + [min(v, max_val) for v in body]
    assert max(body) < 1 << (frac + 1)
    return [0] + body


def table_path(m: int, frac: int = K_FRAC) -> Path:
    if m == 12:
        return K_DIRECT_LUT[frac]
    tag = "q16" if frac == 16 else f"q1_{frac}"
    return REPO_ROOT / "data" / f"recip_lut_l2_seg_m{m}_{tag}.hex"


def write_tables(ms: Sequence[int], frac: int = K_FRAC) -> None:
    direct = load_lut(K_DIRECT_LUT[frac])
    assert seg_table(12, frac) == direct, "seg_table(12) differs from the direct table"
    for m in ms:
        entries = seg_table(m, frac)
        assert entries == direct[: 1 << m], f"m={m}: not a prefix of the direct table"
        if m == 12:
            continue
        path = table_path(m, frac)
        with path.open("w", encoding="ascii", newline="\n") as handle:
            for value in entries:
                handle.write(f"{value:05X}\n")
        print(f"m={m} frac={frac}: wrote {len(entries)} x 18-bit entries to {path.relative_to(REPO_ROOT)} "
              f"(prefix of the direct table: yes)")


def segment(d: int, m: int, g: int, nseg: int) -> int:
    s = 0
    while (d >> (g * s)) >= (1 << m):
        s += 1
    if s >= nseg:
        raise ValueError(f"d={d} needs segment {s} but NSEG={nseg}")
    return s


def golden_nd(numer: int, d: int, lut: Sequence[int], m: int, g: int, nseg: int,
              frac: int = K_FRAC) -> Tuple[int, int]:
    max_sh = g * (nseg - 1)
    s = segment(d, m, g, nseg)
    out_shift = frac - 14 + max_sh
    p = (numer << (max_sh - g * s)) * lut[d >> (g * s)] + (1 << (out_shift - 1))
    q = p >> out_shift
    return int(s != 0), max(-32768, min(32767, q))


def golden(bid_lv: Sequence[int], ask_lv: Sequence[int], lut: Sequence[int],
           m: int, g: int, nseg: int, frac: int = K_FRAC) -> Tuple[int, int]:
    bid, ask = sum(bid_lv), sum(ask_lv)
    return golden_nd(bid - ask, bid + ask, lut, m, g, nseg, frac)


def split(total: int) -> List[int]:
    out = []
    for _ in range(K_LEVELS):
        take = min(total, K_MAX_VOL)
        out.append(take)
        total -= take
    assert total == 0
    return out


def exhaustive_books() -> List[Book]:
    """Four books per denominator d = 0..10230."""
    rng = random.Random(K_SEED)
    books: List[Book] = []
    for d in range(K_D_MAX + 1):
        hi = min(d, K_SIDE_MAX)          # as one-sided as the side limit allows
        lo = d - hi
        half = d // 2
        r = rng.randint(lo, hi)
        for bid in (hi, lo, half + (1 if d - half - 1 >= 0 and half + 1 <= K_SIDE_MAX else 0), r):
            books.append((split(bid), split(d - bid)))
    return books


def directed_books(m: int, g: int, nseg: int) -> List[Book]:
    z, f = [0] * 5, [K_MAX_VOL] * 5
    books: List[Book] = [(z, z), (f, z), (z, f), (f, f), ([1, 0, 0, 0, 0], z), (z, [1, 0, 0, 0, 0])]
    for k in range(nseg - 1):
        thr = 1 << (m + g * k)
        for d in range(thr - 3, thr + 4):
            if not 0 < d <= K_D_MAX:
                continue
            a = d // 2
            for bid, ask in ((a, d - a), (d - 7, 7), (7, d - 7)):
                if 0 <= min(bid, ask) and max(bid, ask) <= K_SIDE_MAX:
                    books.append((split(bid), split(ask)))
    return books


def random_books(n: int) -> List[Book]:
    rng = random.Random(K_SEED + 1)
    return [([rng.randint(0, K_MAX_VOL) for _ in range(K_LEVELS)],
             [rng.randint(0, K_MAX_VOL) for _ in range(K_LEVELS)]) for _ in range(n)]


def aapl_books() -> List[Book]:
    if not K_AAPL.exists():
        return []
    books: List[Book] = []
    with K_AAPL.open("r", newline="", encoding="utf-8") as handle:
        for row in csv.DictReader(handle):
            books.append((
                [min(max(int(row[f"bid_vol_{lv}"]), 0), K_MAX_VOL) for lv in range(K_LEVELS)],
                [min(max(int(row[f"ask_vol_{lv}"]), 0), K_MAX_VOL) for lv in range(K_LEVELS)],
            ))
    return books


def pack(levels: Sequence[int]) -> int:
    word = 0
    for lv, v in enumerate(levels):
        word |= v << (10 * lv)
    return word


def main() -> int:
    ap = argparse.ArgumentParser(description="feature_unit_l2_seg tables and golden vectors")
    ap.add_argument("--write-tables", action="store_true", help="write the m = 10, 11 tables and exit")
    ap.add_argument("--m", type=int)
    ap.add_argument("--g", type=int)
    ap.add_argument("--nseg", type=int)
    ap.add_argument("--frac", type=int, choices=[16, 17], default=K_FRAC, help="fraction bits (default 17)")
    ap.add_argument("--out", help="output prefix")
    args = ap.parse_args()

    if args.write_tables:
        write_tables([10, 11, 12], args.frac)
        return 0
    if None in (args.m, args.g, args.nseg, args.out):
        ap.error("--m, --g, --nseg and --out are required (or use --write-tables)")
    if args.m + args.g * (args.nseg - 1) < K_DENOM_W:
        raise SystemExit(f"m + g*(nseg-1) = {args.m + args.g * (args.nseg - 1)} does not cover "
                         f"the {K_DENOM_W}-bit denominator")

    lut = load_lut(table_path(args.m, args.frac))
    if len(lut) != 1 << args.m or lut[1] != 1 << args.frac:
        raise SystemExit(f"{table_path(args.m, args.frac)}: not a {1 << args.m}-entry table with {args.frac} fraction bits")

    aapl = aapl_books()
    books = directed_books(args.m, args.g, args.nseg) + exhaustive_books() + random_books(K_N_RANDOM) + aapl
    out = REPO_ROOT / args.out
    out.parent.mkdir(parents=True, exist_ok=True)
    n_coarse = 0
    n_sat = 0
    with open(f"{out}_in.hex", "w", encoding="ascii", newline="\n") as fin, \
         open(f"{out}_exp.hex", "w", encoding="ascii", newline="\n") as fexp:
        for bid_lv, ask_lv in books:
            coarse, obi = golden(bid_lv, ask_lv, lut, args.m, args.g, args.nseg, args.frac)
            n_coarse += coarse
            n_sat += obi in (32767, -32768)
            fin.write(f"{(pack(ask_lv) << 50) | pack(bid_lv):025X}\n")
            fexp.write(f"{(coarse << 16) | (obi & 0xFFFF):05X}\n")
    print(f"wrote {len(books)} vectors to {out}_in.hex / _exp.hex "
          f"(coarse {n_coarse}, saturated {n_sat}; AAPL ticks: "
          f"{len(aapl) if aapl else 'file absent, skipped'})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
