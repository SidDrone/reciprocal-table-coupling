#!/usr/bin/env python3
"""
gen_l2_clz_post_vectors.py - Golden model, bit-exact vectors and AAPL accuracy for
rtl/feature_unit_l2_clz_post_kernel.v (EXP-109b): an order-book CLZ kernel that shifts
AFTER the multiply, with a 128 x 8 mantissa table sized to the rule's accuracy.

Model (mirrors the RTL):
    numer = sum(bid) - sum(ask);  d = sum(bid) + sum(ask)   (14-bit)
    s   = index of the highest set bit of d (0 for d = 0)
    i   = the 7 bits below the leading one: (d >> (s-7)) if s >= 7 else (d << (7-s)), & 127
    M   = table[i]  (data/recip_lut_l2_clz_post_128x8.hex, M[i] = min(255, round(2^8/(1+(i+0.5)/128))))
    p   = numer * M;  t = (p << 7) >> s  (floor);  obi = sat16((t + 1) >> 1)
No clamp, so the golden bit 16 (coarse / clamped) is always 0.

Vectors: the EXP-107 set (scripts/gen_l2_seg_vectors.py): exhaustive over d = 0..10230,
four books each; directed edges around every power of two; uniform random books; every AAPL
tick when the LOBSTER file is present.

Usage:
    python scripts/gen_l2_clz_post_vectors.py --out sim_out/exp109/clz_post/vec
    python scripts/gen_l2_clz_post_vectors.py --mae      # AAPL in-range MAE and stateful flips
"""

from __future__ import annotations

import argparse
from pathlib import Path
from typing import List, Sequence

import gen_l2_seg_vectors as V
import sizing_calculus as S

REPO_ROOT = Path(__file__).resolve().parent.parent
K_TABLE = REPO_ROOT / "data" / "recip_lut_l2_clz_post_128x8.hex"
K_ADDR_W = 7
K_MANT_W = 8


def load_table() -> List[int]:
    t = V.load_lut(K_TABLE)
    ref = [min(255, int(round(256 / (1 + (i + 0.5) / 128)))) for i in range(128)]
    assert t == ref, f"{K_TABLE.name} does not match its defining formula"
    return t


def golden_nd(numer: int, d: int, table: Sequence[int]) -> int:
    s = d.bit_length() - 1 if d > 0 else 0
    idx = ((d >> (s - K_ADDR_W)) if s >= K_ADDR_W else (d << (K_ADDR_W - s))) & ((1 << K_ADDR_W) - 1)
    p = numer * table[idx]
    t = (p << (15 - K_MANT_W)) >> s
    return max(-32768, min(32767, (t + 1) >> 1))


def directed_books() -> List[V.Book]:
    z, f = [0] * 5, [V.K_MAX_VOL] * 5
    books: List[V.Book] = [(z, z), (f, z), (z, f), (f, f), ([1, 0, 0, 0, 0], z), (z, [1, 0, 0, 0, 0])]
    for j in range(1, 14):
        for d in range((1 << j) - 3, (1 << j) + 4):
            if not 0 < d <= V.K_D_MAX:
                continue
            a = d // 2
            for bid, ask in ((a, d - a), (d - min(d, 7), min(d, 7)), (min(d, 7), d - min(d, 7))):
                if 0 <= min(bid, ask) and max(bid, ask) <= V.K_SIDE_MAX:
                    books.append((V.split(bid), V.split(ask)))
    return books


def write_vectors(out_prefix: str) -> int:
    table = load_table()
    aapl = V.aapl_books()
    books = directed_books() + V.exhaustive_books() + V.random_books(V.K_N_RANDOM) + aapl
    out = REPO_ROOT / out_prefix
    out.parent.mkdir(parents=True, exist_ok=True)
    n_sat = 0
    with open(f"{out}_in.hex", "w", encoding="ascii", newline="\n") as fin, \
         open(f"{out}_exp.hex", "w", encoding="ascii", newline="\n") as fexp:
        for bid_lv, ask_lv in books:
            bid, ask = sum(bid_lv), sum(ask_lv)
            obi = golden_nd(bid - ask, bid + ask, table)
            n_sat += obi in (32767, -32768)
            fin.write(f"{(V.pack(ask_lv) << 50) | V.pack(bid_lv):025X}\n")
            fexp.write(f"{obi & 0xFFFF:05X}\n")
    print(f"wrote {len(books)} vectors to {out}_in.hex / _exp.hex (saturated {n_sat}; AAPL ticks: "
          f"{len(aapl) if aapl else 'file absent, skipped'})")
    return 0


def mae_report() -> int:
    table = load_table()
    rows = S.parse_csv_rows(V.K_AAPL)
    numer, denom = [], []
    for r in rows:
        bid = sum(S.clamp_volume(r[f"bid_vol_{lv}"]) for lv in range(S.K_LEVELS))
        ask = sum(S.clamp_volume(r[f"ask_vol_{lv}"]) for lv in range(S.K_LEVELS))
        numer.append(bid - ask)
        denom.append(bid + ask)
    ref = [n * S.K_SCALE / d if d > 0 else 0.0 for n, d in zip(numer, denom)]
    vals = [golden_nd(n, d, table) if d > 0 else 0 for n, d in zip(numer, denom)]
    err = [abs(v - r) for v, r in zip(vals, ref)]
    in_err = [e for e, d in zip(err, denom) if d <= 4095]
    fid = S.fidelity_report("clz_post_128x8", vals, ref, S.K_BUY_THRESH_L2, S.K_SELL_MAG_L2, 16)
    rel = max(abs(table[((d >> ((d.bit_length() - 1) - 7)) if d.bit_length() - 1 >= 7
                         else (d << (7 - (d.bit_length() - 1)))) & 127]
                  * d / float(1 << (8 + d.bit_length() - 1)) - 1.0) for d in range(1, V.K_D_MAX + 1))
    print(f"AAPL ({len(ref)} ticks, EXP-088 basis): MAE in-range {sum(in_err) / len(in_err):.3f} LSB, "
          f"MAE all {sum(err) / len(err):.3f}, stateful flips {fid['stateful_flip_pct']:.4f}%; "
          f"exact max |rel| over d <= {V.K_D_MAX}: {100 * rel:.3f}%")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="feature_unit_l2_clz_post_kernel golden vectors / accuracy")
    ap.add_argument("--out", help="output prefix (relative to the repo root)")
    ap.add_argument("--mae", action="store_true")
    args = ap.parse_args()
    if args.mae:
        return mae_report()
    if not args.out:
        ap.error("--out or --mae is required")
    return write_vectors(args.out)


if __name__ == "__main__":
    raise SystemExit(main())
