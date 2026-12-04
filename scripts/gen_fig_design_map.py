#!/usr/bin/env python3
"""
gen_fig_design_map.py - TCAS-II design-map figure (two stacked panels, single column).

(a) The range-precision coupling of a direct-indexed reciprocal table: worst-case relative
    error delta ~ 2^(w - f - 1), so the entry width (f + 1 bits, Q1.f; EXP-104) needed for a fixed delta
    grows one-for-one with the address width w. Iso-delta lines, the 18-bit BRAM18 word,
    and measured / cited design points with their BRAM18 cost (wlo_baseline.bram18, which
    reproduces EXP-078).
(b) Exp C (EXP-089): best achievable Fmax, direct-indexed (Q2.16) vs CLZ-normalized L2,
    five device families. Triangles = met at the tight clock (value is a lower bound).

Colour is secondary encoding only (marker shape + labels carry identity), so the figure
reads in greyscale print. Palette: reference slots 1-2, validated (validate_palette.js,
light: all checks pass).

Usage (needs matplotlib: py -3 on this workstation):
    py -3 scripts/gen_fig_design_map.py              # paper/figure_design_map.{pdf,png}
    py -3 scripts/gen_fig_design_map.py --with-ss    # paper/figure_design_map_ss.{pdf,png}
--with-ss adds the stored exponent: its word at delta = 1.6% is m - 1 + ceil(log2(w + 1)) bits
with m = 6 and the leading 1 hidden (EXP-104), nearly flat in w, and the measured points.
Measured BRAM18 counts are read from synth_out/l2_alt_kernels/metrics.csv.
"""

from __future__ import annotations

import csv
import sys
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wlo_baseline as W  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT = REPO_ROOT / "paper"
EXPC = REPO_ROOT / "synth_out" / "expc_devices" / "metrics.csv"
KERNELS = REPO_ROOT / "synth_out" / "l2_alt_kernels" / "metrics.csv"

C_DIRECT = "#2a78d6"   # reference categorical slot 1
C_CLZ = "#eb6834"      # reference categorical slot 2
INK = "#0b0b0b"
INK_2 = "#52514e"
GRID = "#d9d8d4"

DEVICES = [("xc7z020clg400-1", "Zynq-7020"), ("xc7s50csga324-1", "Spartan-7\n50"),
           ("xc7a100tcsg324-1", "Artix-7\n100T"), ("xc7k70tfbg484-1", "Kintex-7\n70T"),
           ("xczu3eg-sbva484-1-e", "Zynq US+\nZU3EG")]


def load_expc():
    best = {}
    with EXPC.open(newline="", encoding="utf-8") as fh:
        for r in csv.DictReader(fh):
            if r["flow"] != "retime":
                continue
            best[(r["part"], r["arch"])] = (float(r["fmax_est_mhz"]), r["timing_met"] == "1")
    return best


def measured_bram18():
    """Last metrics.csv row per point (the tcl appends on re-runs)."""
    out = {}
    with KERNELS.open(newline="", encoding="utf-8") as fh:
        for r in csv.DictReader(fh):
            out[r["point"]] = int(float(r["bram18_equiv"]))
    return out


def setup_map(ax, with_ss=False):
    ax.set_xlim(9.8, 18.2)
    ax.set_ylim(6.0 if with_ss else 13, 24.6)
    ax.set_xticks(range(10, 19, 2))
    if with_ss:
        ax.set_yticks(range(8, 25, 2))
    ax.set_xlabel("table address bits $w$ (denominator range)")
    ax.set_ylabel("entry bits")
    ax.set_title("(a) entry bits needed vs. table range" if with_ss
                 else "(a) range-precision coupling of a direct table", loc="left")
    ax.grid(color=GRID, lw=0.5)
    ax.set_axisbelow(True)


def panel_map(ax, fig, with_ss=False):
    import math
    fig.canvas.draw()  # fix the data->display transform so label angles match the lines
    ws = list(range(10, 19))
    # shared exponent, Q1.f: E = w + log2(1/delta) entry bits (EXP-104)
    for k, ls, lab in ((4, (0, (1, 1.5)), "6.25%"), (5, (0, (4, 2)), "3.1%"), (6, "-", "1.6%")):
        ax.plot(ws, [w + k for w in ws], color=INK_2, lw=0.8, ls=ls, zorder=1)
        # empty lower-left start of each line; with the extended y-range (--with-ss) the
        # lines sit closer on the page, so each label hangs below its own line instead
        x0 = 10.05
        (p0, p1) = ax.transData.transform([(x0, x0 + k), (x0 + 1, x0 + 1 + k)])
        ang = math.degrees(math.atan2(p1[1] - p0[1], p1[0] - p0[0]))
        dy, va = (-0.2, "top") if with_ss else (0.15, "bottom")
        ax.text(x0, x0 + k + dy, f"$\\delta$ = {lab}", fontsize=6.5, color=INK_2,
                rotation=ang, rotation_mode="anchor", ha="left", va=va)
    ax.axhline(18, color=INK, lw=1.0, zorder=1)
    ax.text(18.1, 18.15, "18-bit BRAM18 word", fontsize=6.5, color=INK, ha="right", va="bottom")

    def point(w, e, marker, face, label, tx, ty, ha="left", va="center"):
        ax.plot(w, e, marker=marker, ms=6, mfc=face, mec=INK if face == "white" else face, mew=1.0,
                ls="none", zorder=5)
        ax.annotate(label, xy=(w, e), xytext=(tx, ty), fontsize=6.5, color=INK, ha=ha, va=va,
                    bbox=dict(boxstyle="square,pad=0.1", fc="white", ec="none"),
                    arrowprops=dict(arrowstyle="-", lw=0.5, color=INK_2, shrinkA=2, shrinkB=4), zorder=4)

    meas = measured_bram18()
    point(12, 18, "o", C_DIRECT, f"rule: {meas['kernel_direct_q1_17']} BRAM18", 9.95, 19.0)
    point(12, 15, "o", "white", f"board ($f$=14):\n{W.bram18(12, 15)} BRAM18", 10.45, 12.4)
    # w = 14 at the same delta = 1.6%: 20-bit entries, the 16K x 20 mapping measured in EXP-099
    point(14, 20, "s", C_CLZ, f"worst-case $w$, same $\\delta$: {meas['kernel_direct_w14']} BRAM18", 9.95, 22.6)
    point(12, 20, "x", INK, "PET ROM, 4096$\\times$20", 9.95, 20.9)
    point(17, 23, "s", "white", f"NDVI worst-case $w$: {W.bram18(17, 23)} BRAM18", 16.0, 23.9, ha="right")
    ax.annotate("", xy=(13.9, 19.75), xytext=(12.1, 17.9),
                arrowprops=dict(arrowstyle="->", lw=0.8, color=C_CLZ, connectionstyle="arc3,rad=-0.35"))
    if with_ss:
        ws = list(range(10, 19))
        ax.step(ws, [5 + math.ceil(math.log2(w + 1)) for w in ws], where="mid", color=C_DIRECT,
                lw=1.0, ls=(0, (4, 2)), zorder=2)
        ax.text(18.05, 10.4, r"stored, $\delta$=1.6%: $5+\lceil\log_2(w+1)\rceil$",
                fontsize=6.5, color=INK, ha="right", va="bottom",
                bbox=dict(boxstyle="square,pad=0.05", fc="white", ec="none"), zorder=4)
        # measured equal-delta pair at w = 13, delta = 3.1% (EXP-104): shared vs stored
        point(13, 18, "D", "white", f"$w$=13, $\\delta$=3.1%, shared: {meas['kernel_direct_w13_q1_17']} BRAM18",
              18.05, 15.8, ha="right")
        point(13, 8, "D", C_DIRECT, f"$w$=13, stored,\nsame $\\delta$: {meas['kernel_ss_w13_m5_h']} BRAM18",
              18.05, 7.3, ha="right")
        ax.annotate("", xy=(13, 8.45), xytext=(13, 17.55),
                    arrowprops=dict(arrowstyle="->", lw=0.8, color=C_DIRECT), zorder=2)
        # measured stored points at w = 12 (EXP-104: equal delta m = 6, equal in-range MAE m = 7)
        point(12, 9, "D", C_DIRECT, f"$w$=12, stored,\nsame $\\delta$: {meas['kernel_ss_m6_h']} BRAM18", 9.95, 7.2)
        point(12, 10, "D", "white", f"stored, MAE:\n{meas['kernel_ss_m7_h']} BRAM18", 9.95, 10.15)


def panel_fmax(ax, best):
    xs = range(len(DEVICES))
    for arch, color, marker, off in (("direct", C_DIRECT, "o", -0.12), ("clz", C_CLZ, "s", 0.12)):
        for i, (part, _) in enumerate(DEVICES):
            f, met = best[(part, arch)]
            ax.plot(i + off, f, marker="^" if met else marker, ms=6, color=color, mec=color, ls="none", zorder=3)
    ax.axhline(125, color=INK_2, lw=0.8, ls=(0, (4, 2)), zorder=1)
    ax.text(len(DEVICES) - 0.75, 115, "125 MHz application clock", fontsize=6.5, color=INK_2,
            ha="right", va="top")
    ax.plot([], [], marker="o", color=C_DIRECT, ls="none", ms=5.5, label="shared exponent (direct, 18-bit)")
    ax.plot([], [], marker="s", color=C_CLZ, ls="none", ms=5.5, label="computed exponent (CLZ)")
    ax.plot([], [], marker="^", color=INK_2, ls="none", ms=5.5, label="met at tight clock (lower bound)")
    ax.legend(fontsize=6.2, loc="upper left", frameon=False)
    ax.set_xticks(list(xs))
    ax.set_xticklabels([d for _, d in DEVICES], fontsize=6.5)
    ax.set_ylim(0, 520)
    ax.set_ylabel("best Fmax (MHz)")
    ax.set_title("(b) Fmax across devices (retimed, routed)", loc="left")
    ax.grid(axis="y", color=GRID, lw=0.5)
    ax.set_axisbelow(True)


def main() -> int:
    with_ss = "--with-ss" in sys.argv[1:]
    plt.rcParams.update({"font.size": 8, "axes.titlesize": 8, "axes.labelsize": 7.5,
                         "xtick.labelsize": 7, "ytick.labelsize": 7,
                         "axes.edgecolor": INK_2, "axes.linewidth": 0.6})
    fig, (a, b) = plt.subplots(2, 1, figsize=(3.45, 4.00), gridspec_kw={"height_ratios": [1.42, 0.72]})
    setup_map(a, with_ss)
    panel_fmax(b, load_expc())
    fig.tight_layout(h_pad=0.75)   # layout first, so panel (a)'s label angles use final axes geometry
    panel_map(a, fig, with_ss)
    stem = "figure_design_map_ss" if with_ss else "figure_design_map"
    fig.savefig(OUT / f"{stem}.pdf")
    fig.savefig(OUT / f"{stem}.png", dpi=300)
    print(f"wrote {OUT / (stem + '.pdf')} and .png")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
