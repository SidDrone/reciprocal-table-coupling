#!/usr/bin/env bash
#
# sim_l2_seg_exact.sh -- Bit-exact RTL simulation of feature_unit_l2_seg + recip_lut
# (segmented reciprocal table) against golden vectors from
# scripts/gen_l2_seg_vectors.py. Run from the repo root.
#
# Second run (Q1.17 tables, the rule's format since EXP-104; shifts coded as constant
# per-segment muxes). Outputs go to sim_out/l2_seg_q17/. The first run (Q2.16 tables,
# arithmetic shift amount) is recorded in sim_out/l2_seg_exact/seg_sims.log.
#
# Simulator: Vivado xsim by default (same flow as sim_l2_exact.sh); set SIM=iverilog
# to use Icarus Verilog instead (used automatically when Vivado is not found).
#
set -euo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
PY="${PY:-python}"
command -v "$PY" >/dev/null 2>&1 || PY=python3
SIM="${SIM:-}"
if [ -z "$SIM" ]; then
    if [ -x "$VIVADO_BIN/xvlog.bat" ] || [ -x "$VIVADO_BIN/xvlog" ]; then SIM=xsim; else SIM=iverilog; fi
fi
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
OUT="$ROOT/sim_out/l2_seg_q17"
FRAC=17
mkdir -p "$OUT"
summary="$OUT/summary.txt"
: > "$summary"
echo "simulator: $SIM" | tee -a "$summary"

"$PY" scripts/gen_l2_seg_vectors.py --write-tables --frac "$FRAC" | tee -a "$summary"

run_point() {
    local name="$1" m="$2" g="$3" nseg="$4" lut="$5"
    local dir="$OUT/$name"
    mkdir -p "$dir"
    "$PY" scripts/gen_l2_seg_vectors.py --m "$m" --g "$g" --nseg "$nseg" --frac "$FRAC" \
        --out "sim_out/l2_seg_q17/$name/vec" | tee "$dir/vectors.txt"
    local n
    n="$(wc -l < "$dir/vec_in.hex" | tr -d ' ')"
    (
        cd "$dir"
        cat > sim_params.vh <<EOF
\`define SIM_M $m
\`define SIM_G $g
\`define SIM_NSEG $nseg
\`define SIM_FRAC $FRAC
\`define SIM_INIT_FILE "$WROOT/$lut"
\`define SIM_VEC_IN "$WROOT/sim_out/l2_seg_q17/$name/vec_in.hex"
\`define SIM_VEC_EXP "$WROOT/sim_out/l2_seg_q17/$name/vec_exp.hex"
\`define SIM_N_VEC $n
EOF
        if [ "$SIM" = iverilog ]; then
            iverilog -g2005 -I . -o tb_snap.vvp -s tb_feature_unit_l2_seg_exact \
                "$ROOT/rtl/recip_lut.v" "$ROOT/rtl/feature_unit_l2_seg.v" \
                "$ROOT/tb/tb_feature_unit_l2_seg_exact.v" > compile.out 2>&1
            vvp -n tb_snap.vvp > sim.log 2>&1
        else
            "$VIVADO_BIN/xvlog.bat" "$WROOT/rtl/recip_lut.v" "$WROOT/rtl/feature_unit_l2_seg.v" \
                "$WROOT/tb/tb_feature_unit_l2_seg_exact.v" > xvlog.out 2>&1
            "$VIVADO_BIN/xelab.bat" tb_feature_unit_l2_seg_exact -s tb_snap > xelab.out 2>&1
            "$VIVADO_BIN/xsim.bat" tb_snap -R > sim.log 2>&1
        fi
    ) || { echo "$name: TOOL FAILURE (see $dir)" | tee -a "$summary"; return; }
    local result
    result="$(grep -m1 '^RESULT' "$dir/sim.log" || echo 'NO RESULT LINE')"
    echo "$name: $result" | tee -a "$summary"
    grep '^MISMATCH' "$dir/sim.log" | head -5 | sed "s/^/  $name /" | tee -a "$summary" || true
}

#         name     M  G NSEG  table
run_point m12_g2  12  2  2    data/recip_lut_l2_q1_17.hex
run_point m11_g3  11  3  2    data/recip_lut_l2_seg_m11_q1_17.hex
run_point m11_g1  11  1  4    data/recip_lut_l2_seg_m11_q1_17.hex
run_point m10_g4  10  4  2    data/recip_lut_l2_seg_m10_q1_17.hex
run_point m10_g2  10  2  3    data/recip_lut_l2_seg_m10_q1_17.hex
