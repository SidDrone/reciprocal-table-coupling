#!/usr/bin/env bash
#
# sim_ndvi_exact.sh -- Bit-exact checks of the EXP-105 NDVI kernels (rtl/ndvi_kernels.v,
# tb/tb_ndvi_kernel_exact.v) against scripts/gen_ndvi_vectors.py, in RTL and, for every
# part whose scripts/synth_ndvi_kernels.tcl run wrote it, on the routed funcsim netlist.
# Run from the repo root:  [POINTS="..."] [PARTS="..."] bash scripts/sim_ndvi_exact.sh
#
set -uo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
PY="${PY:-python}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
GLBL="$VIVADO_BIN/../data/verilog/src/glbl.v"
OUT="$ROOT/sim_out/ndvi_exact"
mkdir -p "$OUT"
summary="$OUT/summary.txt"
: > "$summary"

# point | kernel (with overrides) | latency | init file | vector-generator args
declare -A KERNEL LAT INIT GEN
KERNEL[ndvi_shared_w13]='ndvi_shared_kernel #(.ADDR_W(13), .RECIP_W(18), .RECIP_FRAC_W(17), .INIT_FILE("data/recip_lut_l2_w13_q1_17.hex"))'
LAT[ndvi_shared_w13]=5; INIT[ndvi_shared_w13]=recip_lut_l2_w13_q1_17.hex
GEN[ndvi_shared_w13]='--arch shared --addr-w 13 --frac 17 --lut data/recip_lut_l2_w13_q1_17.hex'
KERNEL[ndvi_shared_w14]='ndvi_shared_kernel #(.ADDR_W(14), .RECIP_W(19), .RECIP_FRAC_W(18), .INIT_FILE("data/recip_lut_l2_w14_q1_18.hex"))'
LAT[ndvi_shared_w14]=5; INIT[ndvi_shared_w14]=recip_lut_l2_w14_q1_18.hex
GEN[ndvi_shared_w14]='--arch shared --addr-w 14 --frac 18 --lut data/recip_lut_l2_w14_q1_18.hex'
KERNEL[ndvi_stored_w13_m6]='ndvi_stored_kernel #(.ADDR_W(13), .MANT_W(6), .INIT_FILE("data/recip_lut_l2_ss_w13_m6_h.hex"))'
LAT[ndvi_stored_w13_m6]=5; INIT[ndvi_stored_w13_m6]=recip_lut_l2_ss_w13_m6_h.hex
GEN[ndvi_stored_w13_m6]='--arch stored --addr-w 13 --mant-w 6 --lut data/recip_lut_l2_ss_w13_m6_h.hex'
KERNEL[ndvi_stored_w14_m6]='ndvi_stored_kernel #(.ADDR_W(14), .MANT_W(6), .INIT_FILE("data/recip_lut_l2_ss_w14_m6_h.hex"))'
LAT[ndvi_stored_w14_m6]=5; INIT[ndvi_stored_w14_m6]=recip_lut_l2_ss_w14_m6_h.hex
GEN[ndvi_stored_w14_m6]='--arch stored --addr-w 14 --mant-w 6 --lut data/recip_lut_l2_ss_w14_m6_h.hex'
KERNEL[ndvi_stored_w14_m7]='ndvi_stored_kernel #(.ADDR_W(14), .MANT_W(7), .INIT_FILE("data/recip_lut_l2_ss_w14_m7_h.hex"))'
LAT[ndvi_stored_w14_m7]=5; INIT[ndvi_stored_w14_m7]=recip_lut_l2_ss_w14_m7_h.hex
GEN[ndvi_stored_w14_m7]='--arch stored --addr-w 14 --mant-w 7 --lut data/recip_lut_l2_ss_w14_m7_h.hex'
KERNEL[ndvi_clz]='ndvi_clz_kernel'
LAT[ndvi_clz]=5; INIT[ndvi_clz]=recip_lut_l2_clz.hex
GEN[ndvi_clz]='--arch clz --lut data/recip_lut_l2_clz.hex'
KERNEL[ndvi_clz6]='ndvi_clz_kernel #(.SPLIT(1))'
LAT[ndvi_clz6]=6; INIT[ndvi_clz6]=recip_lut_l2_clz.hex
GEN[ndvi_clz6]='--arch clz --lut data/recip_lut_l2_clz.hex'
SRCS='ndvi_kernels recip_lut recip_lut_dist'

for point in ${POINTS:-ndvi_shared_w13 ndvi_shared_w14 ndvi_stored_w13_m6 ndvi_stored_w14_m6 ndvi_stored_w14_m7 ndvi_clz ndvi_clz6}; do
    vdir="$OUT/$point"
    mkdir -p "$vdir"
    # shellcheck disable=SC2086
    (cd scripts && "$PY" gen_ndvi_vectors.py ${GEN[$point]} --out "sim_out/ndvi_exact/$point/vec") | tee -a "$summary"
    n="$(wc -l < "$vdir/vec_in.hex" | tr -d ' ')"
    runs="rtl"
    for part in ${PARTS:-xc7z020clg400-1 xc7s6cpga196-1 xc7s15cpga196-1}; do
        [ -f "$ROOT/synth_out/ndvi_kernels/$part/$point/netlist_funcsim.v" ] && runs="$runs $part"
    done
    for run in $runs; do
        dir="$vdir/$run"
        rm -rf "$dir"; mkdir -p "$dir/data"
        cp "$ROOT/data/${INIT[$point]}" "$dir/data/"
        {
            if [ "$run" != rtl ]; then echo "\`define SIM_KERNEL ${KERNEL[$point]%% *}"
            else                       echo "\`define SIM_KERNEL ${KERNEL[$point]}"; fi
            echo "\`define SIM_VEC_IN \"$WROOT/sim_out/ndvi_exact/$point/vec_in.hex\""
            echo "\`define SIM_VEC_EXP \"$WROOT/sim_out/ndvi_exact/$point/vec_exp.hex\""
            echo "\`define SIM_N_VEC $n"
            echo "\`define SIM_LAT ${LAT[$point]}"
        } > "$dir/sim_params.vh"
        (
            cd "$dir" || exit 1
            if [ "$run" != rtl ]; then
                net="$ROOT/synth_out/ndvi_kernels/$run/$point/netlist_funcsim.v"
                cp -f "$GLBL" glbl.v && chmod u+w glbl.v
                "$VIVADO_BIN/xvlog.bat" "$(cygpath -m "$net")" "$WROOT/tb/tb_ndvi_kernel_exact.v" glbl.v > xvlog.out 2>&1 || exit 1
                "$VIVADO_BIN/xelab.bat" -L unisims_ver -L secureip tb_ndvi_kernel_exact glbl -s snap > xelab.out 2>&1 || exit 1
            else
                srcs=(); for m in $SRCS; do srcs+=("$WROOT/rtl/$m.v"); done
                "$VIVADO_BIN/xvlog.bat" "${srcs[@]}" "$WROOT/tb/tb_ndvi_kernel_exact.v" > xvlog.out 2>&1 || exit 1
                "$VIVADO_BIN/xelab.bat" tb_ndvi_kernel_exact -s snap > xelab.out 2>&1 || exit 1
            fi
            "$VIVADO_BIN/xsim.bat" snap -R > sim.log 2>&1
        ) || { echo "$point/$run: TOOL FAILURE (see $dir)" | tee -a "$summary"; continue; }
        echo "$point/$run: $(grep -m1 '^RESULT' "$dir/sim.log" || echo 'NO RESULT LINE')" | tee -a "$summary"
        grep '^MISMATCH' "$dir/sim.log" | head -3 | tee -a "$summary" || true
    done
done
