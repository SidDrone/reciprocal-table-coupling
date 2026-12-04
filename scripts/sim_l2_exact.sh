#!/usr/bin/env bash
#
# sim_l2_exact.sh -- Bit-exact RTL simulation of feature_unit_l2 + recip_lut at
# both entry widths (16/14 = board-measured build, 18/16 = adopted, EXP-083)
# against golden vectors from scripts/gen_l2_vectors.py. Run from the repo root.
#
set -euo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
PY="${PY:-python}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
OUT="$ROOT/sim_out/l2_exact"
mkdir -p "$OUT"
summary="$OUT/summary.txt"
: > "$summary"

run_point() {
    local name="$1" recip_w="$2" frac="$3" lut="$4"
    local dir="$OUT/$name"
    mkdir -p "$dir"
    "$PY" scripts/gen_l2_vectors.py --frac "$frac" --lut "$lut" --out "sim_out/l2_exact/$name/vec" | tee "$dir/vectors.txt"
    local n
    n="$(wc -l < "$dir/vec_in.hex" | tr -d ' ')"
    (
        cd "$dir"
        cat > sim_params.vh <<EOF
\`define SIM_RECIP_W $recip_w
\`define SIM_RECIP_FRAC_W $frac
\`define SIM_INIT_FILE "$WROOT/$lut"
\`define SIM_VEC_IN "$WROOT/sim_out/l2_exact/$name/vec_in.hex"
\`define SIM_VEC_EXP "$WROOT/sim_out/l2_exact/$name/vec_exp.hex"
\`define SIM_N_VEC $n
EOF
        "$VIVADO_BIN/xvlog.bat" "$WROOT/rtl/recip_lut.v" "$WROOT/rtl/feature_unit_l2.v" \
            "$WROOT/tb/tb_feature_unit_l2_exact.v" > xvlog.out 2>&1
        "$VIVADO_BIN/xelab.bat" tb_feature_unit_l2_exact -s tb_snap > xelab.out 2>&1
        "$VIVADO_BIN/xsim.bat" tb_snap -R > sim.log 2>&1
    ) || { echo "$name: TOOL FAILURE (see $dir)" | tee -a "$summary"; return; }
    local result
    result="$(grep -m1 '^RESULT' "$dir/sim.log" || echo 'NO RESULT LINE')"
    echo "$name: $result" | tee -a "$summary"
    grep '^MISMATCH' "$dir/sim.log" | head -5 | sed "s/^/  $name /" | tee -a "$summary" || true
}

run_point q14 16 14 data/recip_lut.hex
run_point q16 18 16 data/recip_lut_l2_q16.hex
