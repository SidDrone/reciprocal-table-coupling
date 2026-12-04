#!/usr/bin/env bash
#
# sim_exp109.sh -- EXP-109 bit-exact checks, RTL and (where scripts/synth_exp109.tcl wrote
# one) the routed funcsim netlist on each part:
#   ndvi_seg  rtl/ndvi_seg_kernel.v               vs gen_ndvi_vectors.py --arch seg
#             (the EXP-105 vector set, 420,087), tb/tb_ndvi_kernel_exact.v
#   clz_post  rtl/feature_unit_l2_clz_post_kernel.v vs gen_l2_clz_post_vectors.py
#             (the EXP-107 vector set), tb/tb_l2_clz_post_kernel.v
# Run from the repo root:  [POINTS="ndvi_seg clz_post"] [RTL_ONLY=1] bash scripts/sim_exp109.sh
#
set -uo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
PY="${PY:-python}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
GLBL="$VIVADO_BIN/../data/verilog/src/glbl.v"
OUT="$ROOT/sim_out/exp109"
SYN="$ROOT/synth_out/exp109"
mkdir -p "$OUT"
summary="$OUT/summary.txt"
touch "$summary"

declare -A TB TOP SRCS INIT GEN
TB[ndvi_seg]=tb_ndvi_kernel_exact;   TOP[ndvi_seg]=ndvi_seg_kernel
SRCS[ndvi_seg]='ndvi_seg_kernel recip_lut'; INIT[ndvi_seg]=recip_lut_l2_seg_m10_q1_17.hex
GEN[ndvi_seg]='scripts/gen_ndvi_vectors.py --arch seg --addr-w 10 --g 2 --nseg 5 --lut data/recip_lut_l2_seg_m10_q1_17.hex'
TB[clz_post]=tb_l2_clz_post_kernel;  TOP[clz_post]=feature_unit_l2_clz_post_kernel
SRCS[clz_post]='feature_unit_l2_clz_post_kernel recip_lut_dist'; INIT[clz_post]=recip_lut_l2_clz_post_128x8.hex
GEN[clz_post]='scripts/gen_l2_clz_post_vectors.py'

for point in ${POINTS:-ndvi_seg clz_post}; do
    vdir="$OUT/$point"
    mkdir -p "$vdir"
    if [ ! -f "$vdir/vec_in.hex" ]; then
        # shellcheck disable=SC2086
        "$PY" ${GEN[$point]} --out "sim_out/exp109/$point/vec" | tee -a "$summary"
    fi
    n="$(wc -l < "$vdir/vec_in.hex" | tr -d ' ')"
    runs="rtl"
    if [ -z "${RTL_ONLY:-}" ]; then
        for net in "$SYN"/*/"$point"/netlist_funcsim.v; do
            [ -f "$net" ] && runs="$runs $(basename "$(dirname "$(dirname "$net")")")"
        done
    fi
    for run in $runs; do
        dir="$vdir/$run"
        rm -rf "$dir"; mkdir -p "$dir/data"
        cp "$ROOT/data/${INIT[$point]}" "$dir/data/"
        {
            echo "\`define SIM_KERNEL ${TOP[$point]}"
            echo "\`define SIM_VEC_IN \"$WROOT/sim_out/exp109/$point/vec_in.hex\""
            echo "\`define SIM_VEC_EXP \"$WROOT/sim_out/exp109/$point/vec_exp.hex\""
            echo "\`define SIM_N_VEC $n"
            echo "\`define SIM_LAT 5"
        } > "$dir/sim_params.vh"
        (
            cd "$dir" || exit 1
            if [ "$run" != rtl ]; then
                cp -f "$GLBL" glbl.v && chmod u+w glbl.v
                "$VIVADO_BIN/xvlog.bat" "$(cygpath -m "$SYN/$run/$point/netlist_funcsim.v")" \
                    "$WROOT/tb/${TB[$point]}.v" glbl.v > xvlog.out 2>&1 || exit 1
                "$VIVADO_BIN/xelab.bat" -L unisims_ver -L secureip "${TB[$point]}" glbl -s snap > xelab.out 2>&1 || exit 1
            else
                srcs=(); for m in ${SRCS[$point]}; do srcs+=("$WROOT/rtl/$m.v"); done
                "$VIVADO_BIN/xvlog.bat" "${srcs[@]}" "$WROOT/tb/${TB[$point]}.v" > xvlog.out 2>&1 || exit 1
                "$VIVADO_BIN/xelab.bat" "${TB[$point]}" -s snap > xelab.out 2>&1 || exit 1
            fi
            "$VIVADO_BIN/xsim.bat" snap -R > sim.log 2>&1
        ) || { echo "$point/$run: TOOL FAILURE (see $dir)" | tee -a "$summary"; continue; }
        echo "$point/$run: $(grep -m1 '^RESULT' "$dir/sim.log" || echo 'NO RESULT LINE')" | tee -a "$summary"
        grep '^MISMATCH' "$dir/sim.log" | head -3 | tee -a "$summary" || true
    done
done
