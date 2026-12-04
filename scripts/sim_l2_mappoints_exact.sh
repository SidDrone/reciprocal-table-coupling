#!/usr/bin/env bash
#
# sim_l2_mappoints_exact.sh -- Bit-exact checks of the EXP-095 design-map kernels
# (tb/tb_l2_kernel_exact.v against gen_l2_vectors.py golden vectors), RTL and,
# when scripts/synth_l2_alt_kernels.tcl has written it, the routed funcsim netlist:
#   ss6        : stored-shift, saturation in a sixth stage (latency 6), w = 12
#   ss_w13     : stored-shift, w = 13 (8192 x 18)
#   direct_w13 : shared-point direct table, w = 13, 19-bit Q2.17 entries
#   ss_w13_m5  : stored-shift, w = 13, 5-bit mantissa (9-bit word): equal delta to direct_w13
#   clz        : CLZ-normalized kernel (EXP-091 netlist; RTL already bit-exact, EXP-088)
#   clz6       : CLZ with the reciprocal denormalization in its own stage (latency 6)
#   ss_m5      : stored-shift, w = 12, 5-bit mantissa (9-bit word): equal delta to the adopted table
#   direct_w14 : shared-point direct table, w = 14, 20-bit Q2.18 entries (EXP-099)
#   ss_w14_m5  : stored-shift, w = 14, 5-bit mantissa (9-bit word): equal delta to direct_w14
#   ss_m6      : stored-shift, w = 12, 6-bit mantissa (10-bit word): equal in-range MAE (EXP-098)
#   ss_w13_m6..8, ss_w14_m6..7 : stored-shift at equal mean entry error on the NDVI scenes (EXP-103)
#   direct_*q1_*, ss*_h : the EXP-104 tables (Q1.f shared, hidden-1 stored)
# Run from the repo root.
#
set -uo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
PY="${PY:-python}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
GLBL="$VIVADO_BIN/../data/verilog/src/glbl.v"
OUT="$ROOT/sim_out/l2_exact/mappoints"
mkdir -p "$OUT"
summary="$OUT/summary.txt"
: > "$summary"

# point | kernel (with overrides) | latency | init file | vector-generator args | rtl sources
declare -A KERNEL LAT INIT GEN SRCS
KERNEL[ss6]='feature_unit_l2_ss_kernel #(.SPLIT_S5(1))'
LAT[ss6]=6; INIT[ss6]=recip_lut_l2_ss.hex
GEN[ss6]='--arch ss --lut data/recip_lut_l2_ss.hex'
SRCS[ss6]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w13]='feature_unit_l2_ss_kernel #(.ADDR_W(13), .INIT_FILE("data/recip_lut_l2_ss_w13.hex"))'
LAT[ss_w13]=5; INIT[ss_w13]=recip_lut_l2_ss_w13.hex
GEN[ss_w13]='--arch ss --addr-w 13 --lut data/recip_lut_l2_ss_w13.hex'
SRCS[ss_w13]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[direct_w13]='feature_unit_l2_kernel #(.ADDR_W(13), .RECIP_W(19), .RECIP_FRAC_W(17), .INIT_FILE("data/recip_lut_l2_w13_q17.hex"))'
LAT[direct_w13]=5; INIT[direct_w13]=recip_lut_l2_w13_q17.hex
GEN[direct_w13]='--frac 17 --addr-w 13 --lut data/recip_lut_l2_w13_q17.hex'
SRCS[direct_w13]='recip_lut feature_unit_l2 feature_unit_l2_kernel'

KERNEL[ss_w13_m5]='feature_unit_l2_ss_kernel #(.ADDR_W(13), .MANT_W(5), .INIT_FILE("data/recip_lut_l2_ss_w13_m5.hex"))'
LAT[ss_w13_m5]=5; INIT[ss_w13_m5]=recip_lut_l2_ss_w13_m5.hex
GEN[ss_w13_m5]='--arch ss --addr-w 13 --mant-w 5 --lut data/recip_lut_l2_ss_w13_m5.hex'
SRCS[ss_w13_m5]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'

KERNEL[clz]='feature_unit_l2_clz_kernel'
LAT[clz]=5; INIT[clz]=recip_lut_l2_clz.hex
GEN[clz]='--arch clz'
SRCS[clz]='recip_lut_dist feature_unit_l2_clz feature_unit_l2_alt_kernels'

KERNEL[clz6]='feature_unit_l2_clz_kernel #(.SPLIT_S3(1))'
LAT[clz6]=6; INIT[clz6]=recip_lut_l2_clz.hex
GEN[clz6]='--arch clz'
SRCS[clz6]='recip_lut_dist feature_unit_l2_clz feature_unit_l2_alt_kernels'

KERNEL[ss_m5]='feature_unit_l2_ss_kernel #(.MANT_W(5), .INIT_FILE("data/recip_lut_l2_ss_m5.hex"))'
LAT[ss_m5]=5; INIT[ss_m5]=recip_lut_l2_ss_m5.hex
GEN[ss_m5]='--arch ss --mant-w 5 --lut data/recip_lut_l2_ss_m5.hex'
SRCS[ss_m5]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'

KERNEL[ss_m6]='feature_unit_l2_ss_kernel #(.MANT_W(6), .INIT_FILE("data/recip_lut_l2_ss_m6.hex"))'
LAT[ss_m6]=5; INIT[ss_m6]=recip_lut_l2_ss_m6.hex
GEN[ss_m6]='--arch ss --mant-w 6 --lut data/recip_lut_l2_ss_m6.hex'
SRCS[ss_m6]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'

KERNEL[direct_w14]='feature_unit_l2_kernel #(.ADDR_W(14), .RECIP_W(20), .RECIP_FRAC_W(18), .INIT_FILE("data/recip_lut_l2_w14_q18.hex"))'
LAT[direct_w14]=5; INIT[direct_w14]=recip_lut_l2_w14_q18.hex
GEN[direct_w14]='--frac 18 --addr-w 14 --lut data/recip_lut_l2_w14_q18.hex'
SRCS[direct_w14]='recip_lut feature_unit_l2 feature_unit_l2_kernel'

KERNEL[ss_w14_m5]='feature_unit_l2_ss_kernel #(.ADDR_W(14), .MANT_W(5), .INIT_FILE("data/recip_lut_l2_ss_w14_m5.hex"))'
LAT[ss_w14_m5]=5; INIT[ss_w14_m5]=recip_lut_l2_ss_w14_m5.hex
GEN[ss_w14_m5]='--arch ss --addr-w 14 --mant-w 5 --lut data/recip_lut_l2_ss_w14_m5.hex'
SRCS[ss_w14_m5]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'

KERNEL[ss_w13_m6]='feature_unit_l2_ss_kernel #(.ADDR_W(13), .MANT_W(6), .INIT_FILE("data/recip_lut_l2_ss_w13_m6.hex"))'
LAT[ss_w13_m6]=5; INIT[ss_w13_m6]=recip_lut_l2_ss_w13_m6.hex
GEN[ss_w13_m6]='--arch ss --addr-w 13 --mant-w 6 --lut data/recip_lut_l2_ss_w13_m6.hex'
SRCS[ss_w13_m6]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w13_m7]='feature_unit_l2_ss_kernel #(.ADDR_W(13), .MANT_W(7), .INIT_FILE("data/recip_lut_l2_ss_w13_m7.hex"))'
LAT[ss_w13_m7]=5; INIT[ss_w13_m7]=recip_lut_l2_ss_w13_m7.hex
GEN[ss_w13_m7]='--arch ss --addr-w 13 --mant-w 7 --lut data/recip_lut_l2_ss_w13_m7.hex'
SRCS[ss_w13_m7]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w13_m8]='feature_unit_l2_ss_kernel #(.ADDR_W(13), .MANT_W(8), .INIT_FILE("data/recip_lut_l2_ss_w13_m8.hex"))'
LAT[ss_w13_m8]=5; INIT[ss_w13_m8]=recip_lut_l2_ss_w13_m8.hex
GEN[ss_w13_m8]='--arch ss --addr-w 13 --mant-w 8 --lut data/recip_lut_l2_ss_w13_m8.hex'
SRCS[ss_w13_m8]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w14_m6]='feature_unit_l2_ss_kernel #(.ADDR_W(14), .MANT_W(6), .INIT_FILE("data/recip_lut_l2_ss_w14_m6.hex"))'
LAT[ss_w14_m6]=5; INIT[ss_w14_m6]=recip_lut_l2_ss_w14_m6.hex
GEN[ss_w14_m6]='--arch ss --addr-w 14 --mant-w 6 --lut data/recip_lut_l2_ss_w14_m6.hex'
SRCS[ss_w14_m6]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w14_m7]='feature_unit_l2_ss_kernel #(.ADDR_W(14), .MANT_W(7), .INIT_FILE("data/recip_lut_l2_ss_w14_m7.hex"))'
LAT[ss_w14_m7]=5; INIT[ss_w14_m7]=recip_lut_l2_ss_w14_m7.hex
GEN[ss_w14_m7]='--arch ss --addr-w 14 --mant-w 7 --lut data/recip_lut_l2_ss_w14_m7.hex'
SRCS[ss_w14_m7]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'

# EXP-104: shared tables in f+1 bits (Q1.f) and stored tables with a hidden leading 1.
KERNEL[direct_q1_17]='feature_unit_l2_kernel #(.ADDR_W(12), .RECIP_W(18), .RECIP_FRAC_W(17), .INIT_FILE("data/recip_lut_l2_q1_17.hex"))'
LAT[direct_q1_17]=5; INIT[direct_q1_17]=recip_lut_l2_q1_17.hex
GEN[direct_q1_17]='--frac 17 --addr-w 12 --lut data/recip_lut_l2_q1_17.hex'
SRCS[direct_q1_17]='recip_lut feature_unit_l2 feature_unit_l2_kernel'
KERNEL[direct_w13_q1_17]='feature_unit_l2_kernel #(.ADDR_W(13), .RECIP_W(18), .RECIP_FRAC_W(17), .INIT_FILE("data/recip_lut_l2_w13_q1_17.hex"))'
LAT[direct_w13_q1_17]=5; INIT[direct_w13_q1_17]=recip_lut_l2_w13_q1_17.hex
GEN[direct_w13_q1_17]='--frac 17 --addr-w 13 --lut data/recip_lut_l2_w13_q1_17.hex'
SRCS[direct_w13_q1_17]='recip_lut feature_unit_l2 feature_unit_l2_kernel'
KERNEL[direct_w14_q1_18]='feature_unit_l2_kernel #(.ADDR_W(14), .RECIP_W(19), .RECIP_FRAC_W(18), .INIT_FILE("data/recip_lut_l2_w14_q1_18.hex"))'
LAT[direct_w14_q1_18]=5; INIT[direct_w14_q1_18]=recip_lut_l2_w14_q1_18.hex
GEN[direct_w14_q1_18]='--frac 18 --addr-w 14 --lut data/recip_lut_l2_w14_q1_18.hex'
SRCS[direct_w14_q1_18]='recip_lut feature_unit_l2 feature_unit_l2_kernel'
KERNEL[direct_w14_q1_17]='feature_unit_l2_kernel #(.ADDR_W(14), .RECIP_W(18), .RECIP_FRAC_W(17), .INIT_FILE("data/recip_lut_l2_w14_q1_17.hex"))'
LAT[direct_w14_q1_17]=5; INIT[direct_w14_q1_17]=recip_lut_l2_w14_q1_17.hex
GEN[direct_w14_q1_17]='--frac 17 --addr-w 14 --lut data/recip_lut_l2_w14_q1_17.hex'
SRCS[direct_w14_q1_17]='recip_lut feature_unit_l2 feature_unit_l2_kernel'
KERNEL[ss_m6_h]='feature_unit_l2_ss_kernel #(.ADDR_W(12), .MANT_W(6), .HIDDEN(1), .INIT_FILE("data/recip_lut_l2_ss_m6_h.hex"))'
LAT[ss_m6_h]=5; INIT[ss_m6_h]=recip_lut_l2_ss_m6_h.hex
GEN[ss_m6_h]='--arch ss --addr-w 12 --mant-w 6 --hidden --lut data/recip_lut_l2_ss_m6_h.hex'
SRCS[ss_m6_h]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_m7_h]='feature_unit_l2_ss_kernel #(.ADDR_W(12), .MANT_W(7), .HIDDEN(1), .INIT_FILE("data/recip_lut_l2_ss_m7_h.hex"))'
LAT[ss_m7_h]=5; INIT[ss_m7_h]=recip_lut_l2_ss_m7_h.hex
GEN[ss_m7_h]='--arch ss --addr-w 12 --mant-w 7 --hidden --lut data/recip_lut_l2_ss_m7_h.hex'
SRCS[ss_m7_h]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w13_m5_h]='feature_unit_l2_ss_kernel #(.ADDR_W(13), .MANT_W(5), .HIDDEN(1), .INIT_FILE("data/recip_lut_l2_ss_w13_m5_h.hex"))'
LAT[ss_w13_m5_h]=5; INIT[ss_w13_m5_h]=recip_lut_l2_ss_w13_m5_h.hex
GEN[ss_w13_m5_h]='--arch ss --addr-w 13 --mant-w 5 --hidden --lut data/recip_lut_l2_ss_w13_m5_h.hex'
SRCS[ss_w13_m5_h]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w13_m6_h]='feature_unit_l2_ss_kernel #(.ADDR_W(13), .MANT_W(6), .HIDDEN(1), .INIT_FILE("data/recip_lut_l2_ss_w13_m6_h.hex"))'
LAT[ss_w13_m6_h]=5; INIT[ss_w13_m6_h]=recip_lut_l2_ss_w13_m6_h.hex
GEN[ss_w13_m6_h]='--arch ss --addr-w 13 --mant-w 6 --hidden --lut data/recip_lut_l2_ss_w13_m6_h.hex'
SRCS[ss_w13_m6_h]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w13_m7_h]='feature_unit_l2_ss_kernel #(.ADDR_W(13), .MANT_W(7), .HIDDEN(1), .INIT_FILE("data/recip_lut_l2_ss_w13_m7_h.hex"))'
LAT[ss_w13_m7_h]=5; INIT[ss_w13_m7_h]=recip_lut_l2_ss_w13_m7_h.hex
GEN[ss_w13_m7_h]='--arch ss --addr-w 13 --mant-w 7 --hidden --lut data/recip_lut_l2_ss_w13_m7_h.hex'
SRCS[ss_w13_m7_h]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w13_m8_h]='feature_unit_l2_ss_kernel #(.ADDR_W(13), .MANT_W(8), .HIDDEN(1), .INIT_FILE("data/recip_lut_l2_ss_w13_m8_h.hex"))'
LAT[ss_w13_m8_h]=5; INIT[ss_w13_m8_h]=recip_lut_l2_ss_w13_m8_h.hex
GEN[ss_w13_m8_h]='--arch ss --addr-w 13 --mant-w 8 --hidden --lut data/recip_lut_l2_ss_w13_m8_h.hex'
SRCS[ss_w13_m8_h]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w14_m5_h]='feature_unit_l2_ss_kernel #(.ADDR_W(14), .MANT_W(5), .HIDDEN(1), .INIT_FILE("data/recip_lut_l2_ss_w14_m5_h.hex"))'
LAT[ss_w14_m5_h]=5; INIT[ss_w14_m5_h]=recip_lut_l2_ss_w14_m5_h.hex
GEN[ss_w14_m5_h]='--arch ss --addr-w 14 --mant-w 5 --hidden --lut data/recip_lut_l2_ss_w14_m5_h.hex'
SRCS[ss_w14_m5_h]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w14_m6_h]='feature_unit_l2_ss_kernel #(.ADDR_W(14), .MANT_W(6), .HIDDEN(1), .INIT_FILE("data/recip_lut_l2_ss_w14_m6_h.hex"))'
LAT[ss_w14_m6_h]=5; INIT[ss_w14_m6_h]=recip_lut_l2_ss_w14_m6_h.hex
GEN[ss_w14_m6_h]='--arch ss --addr-w 14 --mant-w 6 --hidden --lut data/recip_lut_l2_ss_w14_m6_h.hex'
SRCS[ss_w14_m6_h]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'
KERNEL[ss_w14_m7_h]='feature_unit_l2_ss_kernel #(.ADDR_W(14), .MANT_W(7), .HIDDEN(1), .INIT_FILE("data/recip_lut_l2_ss_w14_m7_h.hex"))'
LAT[ss_w14_m7_h]=5; INIT[ss_w14_m7_h]=recip_lut_l2_ss_w14_m7_h.hex
GEN[ss_w14_m7_h]='--arch ss --addr-w 14 --mant-w 7 --hidden --lut data/recip_lut_l2_ss_w14_m7_h.hex'
SRCS[ss_w14_m7_h]='recip_lut feature_unit_l2_ss feature_unit_l2_alt_kernels'

for point in ${POINTS:-ss6 ss_w13 direct_w13 ss_w13_m5 clz clz6 ss_m5 ss_m6 direct_w14 ss_w14_m5}; do
    vdir="$OUT/$point"
    mkdir -p "$vdir"
    # shellcheck disable=SC2086
    (cd scripts && "$PY" gen_l2_vectors.py ${GEN[$point]} --out "sim_out/l2_exact/mappoints/$point/vec") | tee -a "$summary"
    n="$(wc -l < "$vdir/vec_in.hex" | tr -d ' ')"
    net="$ROOT/synth_out/l2_alt_kernels/kernel_$point/netlist_funcsim.v"
    runs="rtl"; [ -f "$net" ] && runs="rtl netlist"
    for run in $runs; do
        dir="$vdir/$run"
        rm -rf "$dir"; mkdir -p "$dir/data"
        cp "$ROOT/data/${INIT[$point]}" "$dir/data/"
        {
            if [ "$run" = netlist ]; then echo "\`define SIM_KERNEL ${KERNEL[$point]%% *}"
            else                          echo "\`define SIM_KERNEL ${KERNEL[$point]}"; fi
            echo "\`define SIM_VEC_IN \"$WROOT/sim_out/l2_exact/mappoints/$point/vec_in.hex\""
            echo "\`define SIM_VEC_EXP \"$WROOT/sim_out/l2_exact/mappoints/$point/vec_exp.hex\""
            echo "\`define SIM_N_VEC $n"
            echo "\`define SIM_LAT ${LAT[$point]}"
        } > "$dir/sim_params.vh"
        (
            cd "$dir" || exit 1
            if [ "$run" = netlist ]; then
                cp -f "$GLBL" glbl.v && chmod u+w glbl.v
                "$VIVADO_BIN/xvlog.bat" "$(cygpath -m "$net")" "$WROOT/tb/tb_l2_kernel_exact.v" glbl.v > xvlog.out 2>&1 || exit 1
                "$VIVADO_BIN/xelab.bat" -L unisims_ver -L secureip tb_l2_kernel_exact glbl -s snap > xelab.out 2>&1 || exit 1
            else
                srcs=(); for m in ${SRCS[$point]}; do srcs+=("$WROOT/rtl/$m.v"); done
                "$VIVADO_BIN/xvlog.bat" "${srcs[@]}" "$WROOT/tb/tb_l2_kernel_exact.v" > xvlog.out 2>&1 || exit 1
                "$VIVADO_BIN/xelab.bat" tb_l2_kernel_exact -s snap > xelab.out 2>&1 || exit 1
            fi
            "$VIVADO_BIN/xsim.bat" snap -R > sim.log 2>&1
        ) || { echo "$point/$run: TOOL FAILURE (see $dir)" | tee -a "$summary"; continue; }
        echo "$point/$run: $(grep -m1 '^RESULT' "$dir/sim.log" || echo 'NO RESULT LINE')" | tee -a "$summary"
        grep '^MISMATCH' "$dir/sim.log" | head -3 | tee -a "$summary" || true
    done
done
