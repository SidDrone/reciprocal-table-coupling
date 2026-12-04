#!/usr/bin/env python3
"""
Domain-agnostic reciprocal-LUT sizing analysis for the normalized-difference
kernel r = (a - b)/(a + b), instantiated here on Sentinel-2 NDVI.

Core (domain-agnostic): given bounded-unsigned arrays a, b, produce the same
exhibits as the equity pipeline --- denominator distribution stats, an 8-16 bit
clamp-rate width sweep with a two-sided knee, and the near-zero-denominator
("bad regime") mass that the validity gate must cover.

Front-end (this file): NDVI from Sentinel-2 L2A COGs on the public sentinel-cogs
bucket. NDVI = (NIR - Red)/(NIR + Red), so a=NIR(B08), b=Red(B04); d = a + b.

Reusable for the fallback domains (Michelson contrast, stereo-audio L+R): swap
the front-end that yields (a, b); the core below is unchanged.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
# rasterio is imported lazily inside the functions that need it (read_decimated /
# main) so this module's reusable core (percentile, width_sweep) can be imported
# by other tools -- e.g. scripts/size_lut.py -- on hosts without rasterio/GDAL.

# --- Sentinel-2 SCL classes to DROP (clouds/nodata/snow); keep water & shadow
#     because those are exactly the near-zero regime we want to characterise. ---
SCL_DROP = {0, 1, 3, 8, 9, 10, 11}  # nodata, sat/defective, cloud shadow, cloud x2, cirrus, snow
SCL_WATER = 6


def read_decimated(url: str, out_hw, resampling) -> np.ndarray:
    import rasterio
    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN="EMPTY_DIR",
                      GDAL_HTTP_MAX_RETRY="3", GDAL_HTTP_RETRY_DELAY="1"):
        with rasterio.open(f"/vsicurl/{url}") as ds:
            return ds.read(1, out_shape=out_hw, resampling=resampling)


def percentile(sorted_arr: np.ndarray, q: float) -> float:
    return float(np.interp(q / 100.0 * (len(sorted_arr) - 1),
                           np.arange(len(sorted_arr)), sorted_arr))


def width_sweep(d: np.ndarray, min_bits=8, max_bits=16, eps_pct=0.5):
    n = d.size
    rows = []
    for bits in range(min_bits, max_bits + 1):
        max_addr = (1 << bits) - 1
        clamp = int(np.count_nonzero(d > max_addr))
        rows.append((bits, max_addr, clamp, 100.0 * clamp / n))
    knee = next((b for b, _, _, r in rows if r <= eps_pct), None)
    return rows, knee


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--red-url", required=True)
    ap.add_argument("--nir-url", required=True)
    ap.add_argument("--scl-url", required=True)
    ap.add_argument("--scene-id", default="unknown")
    ap.add_argument("--size", type=int, default=2000, help="decimated read edge (px)")
    ap.add_argument("--near-zero-dn", type=int, default=300,
                    help="d below this DN counts as near-zero regime (gate)")
    ap.add_argument("--out-json", default="paper/ndvi/ndvi_stats.json")
    ap.add_argument("--save-denom", help="np.savez_compressed path for the valid denominators")
    ap.add_argument("--save-arrays", help="np.savez_compressed path for decimated red/nir/scl (raw input)")
    args = ap.parse_args()

    from rasterio.enums import Resampling
    hw = (args.size, args.size)
    print(f"reading decimated {args.size}x{args.size} from {args.scene_id} ...")
    red = read_decimated(args.red_url, hw, Resampling.nearest).astype(np.int64)
    nir = read_decimated(args.nir_url, hw, Resampling.nearest).astype(np.int64)
    scl = read_decimated(args.scl_url, hw, Resampling.nearest).astype(np.int64)

    # validity: real reflectance (nodata=0) and not cloud/nodata/snow
    valid = (red > 0) & (nir > 0) & (~np.isin(scl, list(SCL_DROP)))
    n_total = int(red.size)
    n_valid = int(valid.sum())

    r_v, n_v, scl_v = red[valid], nir[valid], scl[valid]
    d = (r_v + n_v).astype(np.int64)                     # denominator a+b (DN)
    ndvi = (n_v - r_v) / np.maximum(d, 1)                # safe ratio

    # --- sanity checks ---
    ndvi_min, ndvi_max = float(ndvi.min()), float(ndvi.max())
    in_range = bool(ndvi_min >= -1.0 - 1e-9 and ndvi_max <= 1.0 + 1e-9)
    water = scl_v == SCL_WATER
    veg = scl_v == 4
    water_ndvi_mean = float(ndvi[water].mean()) if water.any() else float("nan")
    veg_ndvi_mean = float(ndvi[veg].mean()) if veg.any() else float("nan")

    # --- denominator distribution (comparable to AAPL stats row) ---
    ds = np.sort(d)
    stats = {"min": int(ds[0]), "mean": float(d.mean()),
             "p99": percentile(ds, 99.0), "max": int(ds[-1])}

    # --- width sweep + knee ---
    rows, knee = width_sweep(d)

    # --- near-zero / bad-regime mass (what the validity gate covers) ---
    near_zero = d < args.near_zero_dn
    bad_regime_pct = 100.0 * int(near_zero.sum()) / n_valid
    # how much of the near-zero mass is water/shadow (the physical regime)
    nz_water_frac = (100.0 * int((near_zero & water).sum()) / int(near_zero.sum())
                     if near_zero.any() else float("nan"))

    # ---------- report ----------
    print(f"\n=== {args.scene_id} : NDVI normalized-difference sizing ===")
    print(f"pixels: {n_total:,} total, {n_valid:,} valid ({100*n_valid/n_total:.1f}%)")
    print(f"SCL water pixels: {int(water.sum()):,} ({100*int(water.sum())/n_valid:.2f}% of valid)")
    print("\n-- sanity --")
    print(f"NDVI range: [{ndvi_min:.3f}, {ndvi_max:.3f}]  in[-1,1]={in_range}")
    print(f"NDVI mean over water(SCL6):     {water_ndvi_mean:+.3f}   (expect low/negative)")
    print(f"NDVI mean over vegetation(SCL4):{veg_ndvi_mean:+.3f}   (expect high positive)")
    print("\n-- denominator d = NIR+Red (DN) --")
    print(f"min={stats['min']}  mean={stats['mean']:.0f}  p99={stats['p99']:.0f}  max={stats['max']}")
    print("\n-- width sweep (clamp rate vs LUT address width) --")
    for bits, max_addr, clamp, pct in rows:
        mark = "  <- knee" if bits == knee else ""
        print(f"  {bits:2d}-bit (<= {max_addr:5d}): {pct:8.4f}%  ({clamp} clamps){mark}")
    print(f"knee (<=0.5% clamp): {knee}-bit")
    print("\n-- near-zero regime (validity gate) --")
    print(f"d < {args.near_zero_dn} DN: {bad_regime_pct:.4f}% of valid pixels")
    print(f"  of which water/shadow-consistent (SCL water): {nz_water_frac:.1f}%")

    out = {"scene_id": args.scene_id, "n_total": n_total, "n_valid": n_valid,
           "water_pct_of_valid": 100 * int(water.sum()) / n_valid,
           "ndvi_range": [ndvi_min, ndvi_max], "ndvi_in_range": in_range,
           "water_ndvi_mean": water_ndvi_mean, "veg_ndvi_mean": veg_ndvi_mean,
           "denominator": stats,
           "width_sweep": [{"bits": b, "max_addr": m, "clamp": c, "clamp_pct": p}
                           for b, m, c, p in rows],
           "knee_bits": knee, "near_zero_dn": args.near_zero_dn,
           "bad_regime_pct": bad_regime_pct, "near_zero_water_frac": nz_water_frac}
    Path(args.out_json).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out_json).write_text(json.dumps(out, indent=2), encoding="utf-8")
    print(f"\nwrote {args.out_json}")
    if args.save_denom:
        Path(args.save_denom).parent.mkdir(parents=True, exist_ok=True)
        np.savez_compressed(args.save_denom, d=d.astype(np.int32))
        print(f"wrote {args.save_denom}")
    if args.save_arrays:
        Path(args.save_arrays).parent.mkdir(parents=True, exist_ok=True)
        np.savez_compressed(args.save_arrays, red=red.astype(np.uint16),
                            nir=nir.astype(np.uint16), scl=scl.astype(np.uint8))
        print(f"wrote {args.save_arrays}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
