#!/usr/bin/env python3
"""
ndvi_more_scenes.py - EXP-090: the reciprocal-LUT sizing rule on more NDVI scenes.

Scene selection is PRE-REGISTERED in STATUS.md EXP-090 (8 biome sites; per site the
lowest-cloud Sentinel-2 L2A item in its 2021 growing window, processing baseline
< 04.00 only, cloud < 10%). Processing is identical to EXP-076
(normdiff_domain_analysis.py): decimated 2000x2000 nearest read of B04/B08/SCL,
same SCL validity mask, d = NIR + Red (DN).

Per scene, reported regardless of outcome:
  p99 (normdiff percentile), rule width ceil(log2(p99+1)) (eps = 1%), clamp-rate
  knee (<= 0.5%, width_sweep), WLO joint pick at rel_p99 <= 2% (wlo_baseline grid),
  coupling-rule entry width at delta = 2^-5, near-zero (d < 300) mass.

Run with the interpreter that has rasterio (py -3 on this workstation):
    py -3 scripts/ndvi_more_scenes.py
Outputs: paper/ndvi/more_scenes.csv, paper/ndvi/more_scenes.json, and
paper/ndvi/scene_<site>.npz (num, d; gitignored).
"""

from __future__ import annotations

import csv
import json
import math
import sys
import urllib.request
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import normdiff_domain_analysis as N  # noqa: E402
import wlo_baseline as W  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = REPO_ROOT / "paper" / "ndvi"
STAC = "https://earth-search.aws.element84.com/v1/search"
K_SIZE = 2000
K_NEAR_ZERO_DN = 300
K_EPS_PCT = 1.0
K_WLO_REL = 0.02
K_DELTA_EXP = 5          # coupling rule at delta = 2^-5
K_MAX_CLOUD = 10.0
NORTH = ("2021-06-01T00:00:00Z", "2021-08-31T23:59:59Z")
ANY_2021 = ("2021-01-01T00:00:00Z", "2021-12-31T23:59:59Z")

# Pre-registered sites (STATUS.md EXP-090): name, lat, lon, window
SITES = [
    ("corn_belt_iowa", 42.0, -93.5, NORTH),
    ("boreal_finland", 62.5, 26.0, NORTH),
    ("semiarid_spain", 37.5, -4.5, NORTH),
    ("urban_paris", 48.86, 2.35, NORTH),
    ("wetland_wadden", 53.3, 5.5, NORTH),
    ("rainforest_amazon", -3.1, -60.0, ANY_2021),
    ("savanna_kenya", -1.5, 35.1, ANY_2021),
    ("desert_australia", -25.3, 131.0, ANY_2021),
]


def stac_pick(lat: float, lon: float, window) -> dict | None:
    body = {
        "collections": ["sentinel-2-l2a"],
        "intersects": {"type": "Point", "coordinates": [lon, lat]},
        "datetime": f"{window[0]}/{window[1]}",
        "query": {"eo:cloud_cover": {"lt": K_MAX_CLOUD}},
        "limit": 200,
    }
    req = urllib.request.Request(STAC, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        feats = json.load(resp).get("features", [])
    ok = []
    for f in feats:
        base = f["properties"].get("s2:processing_baseline", "99")
        try:
            if float(base) >= 4.0:
                continue
        except ValueError:
            continue
        ok.append(f)
    if not ok:
        return None
    return min(ok, key=lambda f: f["properties"]["eo:cloud_cover"])


def analyse(site: str, item: dict) -> dict:
    from rasterio.enums import Resampling
    hw = (K_SIZE, K_SIZE)
    a = item["assets"]
    red = N.read_decimated(a["red"]["href"], hw, Resampling.nearest).astype(np.int64)
    nir = N.read_decimated(a["nir"]["href"], hw, Resampling.nearest).astype(np.int64)
    scl = N.read_decimated(a["scl"]["href"], hw, Resampling.nearest).astype(np.int64)
    valid = (red > 0) & (nir > 0) & (~np.isin(scl, list(N.SCL_DROP)))
    num, d = nir[valid] - red[valid], nir[valid] + red[valid]
    np.savez_compressed(OUT_DIR / f"scene_{site}.npz", num=num.astype(np.int32), d=d.astype(np.int32))

    ds = np.sort(d)
    p99 = N.percentile(ds, 99.0)
    rule_w = max(1, math.ceil(math.log2(p99 + 1.0)))
    _, knee = N.width_sweep(d)
    keep = d > 0
    grid = [W.evaluate(num[keep], d[keep], w, f) for w in W.K_W_RANGE for f in W.K_F_RANGE]
    wlo = W.wlo_pick(grid, "rel_p99", K_WLO_REL, None)
    water = scl[valid] == N.SCL_WATER
    return {
        "site": site, "scene_id": item["id"], "datetime": item["properties"]["datetime"][:10],
        "cloud_pct": round(item["properties"]["eo:cloud_cover"], 3),
        "baseline": item["properties"].get("s2:processing_baseline"),
        "n_valid": int(valid.sum()), "valid_pct": round(100.0 * valid.mean(), 2),
        "water_pct": round(100.0 * water.mean(), 2) if water.size else 0.0,
        "d_p99": round(p99, 1), "d_max": int(ds[-1]),
        "rule_w": rule_w, "knee_w": knee, "rule_eq_knee": rule_w == knee,
        "rule_clamp_pct": round(100.0 * float(np.mean(d > (1 << rule_w) - 1)), 4),
        "wlo_w": int(wlo["w"]) if wlo else None, "wlo_f": int(wlo["f"]) if wlo else None,
        "rule_eq_wlo_w": (wlo is not None and int(wlo["w"]) == rule_w),
        "coupling_f": rule_w - 1 + K_DELTA_EXP,
        "near_zero_pct": round(100.0 * float(np.mean(d < K_NEAR_ZERO_DN)), 4),
    }


def main() -> int:
    rows = []
    for site, lat, lon, window in SITES:
        item = stac_pick(lat, lon, window)
        if item is None:
            print(f"{site}: NO QUALIFYING SCENE (reported, not replaced)")
            rows.append({"site": site, "scene_id": None})
            continue
        print(f"{site}: {item['id']} cloud {item['properties']['eo:cloud_cover']:.2f}% "
              f"baseline {item['properties'].get('s2:processing_baseline')} -> reading ...", flush=True)
        r = analyse(site, item)
        rows.append(r)
        print(f"  p99 {r['d_p99']}  rule w={r['rule_w']}  knee={r['knee_w']}  WLO w={r['wlo_w']} f={r['wlo_f']}  "
              f"near-zero {r['near_zero_pct']}%  valid {r['valid_pct']}%", flush=True)

    all_keys = []
    for r in rows:
        for k in r:
            if k not in all_keys:
                all_keys.append(k)
    with (OUT_DIR / "more_scenes.csv").open("w", newline="", encoding="utf-8") as fh:
        wr = csv.DictWriter(fh, fieldnames=all_keys)
        wr.writeheader()
        wr.writerows(rows)
    (OUT_DIR / "more_scenes.json").write_text(json.dumps(rows, indent=2), encoding="utf-8")
    done = [r for r in rows if r.get("scene_id")]
    print(f"\n{len(done)}/{len(rows)} scenes; rule == knee in {sum(r['rule_eq_knee'] for r in done)}, "
          f"rule == WLO depth in {sum(r['rule_eq_wlo_w'] for r in done)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
