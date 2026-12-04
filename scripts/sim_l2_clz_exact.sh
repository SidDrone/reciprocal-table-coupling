#!/usr/bin/env bash
#
# sim_l2_clz_exact.sh -- Bit-exact RTL simulation of feature_unit_l2_clz +
# recip_lut_dist against the clz_safety_gap.py mirror (the model behind the CLZ
# accuracy figures in EXP-081 / EXP-088). Run from the repo root.
#
set -euo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
PY="${PY:-python}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
dir="$ROOT/sim_out/l2_exact/clz"
mkdir -p "$dir"

(cd scripts && "$PY" gen_l2_vectors.py --arch clz --out sim_out/l2_exact/clz/vec) | tee "$dir/vectors.txt"
n="$(wc -l < "$dir/vec_in.hex" | tr -d ' ')"
(
    cd "$dir"
    cat > sim_params.vh <<EOF
\`define SIM_INIT_FILE "$WROOT/data/recip_lut_l2_clz.hex"
\`define SIM_VEC_IN "$WROOT/sim_out/l2_exact/clz/vec_in.hex"
\`define SIM_VEC_EXP "$WROOT/sim_out/l2_exact/clz/vec_exp.hex"
\`define SIM_N_VEC $n
EOF
    "$VIVADO_BIN/xvlog.bat" "$WROOT/rtl/recip_lut_dist.v" "$WROOT/rtl/feature_unit_l2_clz.v" \
        "$WROOT/tb/tb_feature_unit_l2_clz_exact.v" > xvlog.out 2>&1
    "$VIVADO_BIN/xelab.bat" tb_feature_unit_l2_clz_exact -s tb_snap > xelab.out 2>&1
    "$VIVADO_BIN/xsim.bat" tb_snap -R > sim.log 2>&1
)
grep -m1 '^RESULT' "$dir/sim.log" || echo "NO RESULT LINE (see $dir)"
grep '^MISMATCH' "$dir/sim.log" | head -5 || true
