#!/usr/bin/env bash
#
# sim_l2_ss_exact.sh -- Bit-exact check of the stored-shift L2 kernel
# (feature_unit_l2_ss_kernel, rtl/feature_unit_l2_alt_kernels.v) against the
# gen_l2_vectors.py --arch ss golden, through tb/tb_l2_kernel_exact.v:
#   rtl      : the RTL                                   (expect 0 mismatches)
#   negctl   : the RTL against the direct Q2.16 golden   (expect many: the bench discriminates)
#   netlist  : the routed funcsim netlist from scripts/synth_l2_alt_kernels.tcl, if present
# Run from the repo root.
#
set -euo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
PY="${PY:-python}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
GLBL="$VIVADO_BIN/../data/verilog/src/glbl.v"
OUT="$ROOT/sim_out/l2_exact/ss"
NET="$ROOT/synth_out/l2_alt_kernels/kernel_ss/netlist_funcsim.v"
mkdir -p "$OUT"
summary="$OUT/summary.txt"
: > "$summary"

(cd scripts && "$PY" gen_l2_vectors.py --arch ss --lut data/recip_lut_l2_ss.hex --out sim_out/l2_exact/ss/vec) | tee -a "$summary"
if [ ! -f "$ROOT/sim_out/l2_exact/q16/vec_exp.hex" ]; then
    (cd scripts && "$PY" gen_l2_vectors.py --frac 16 --lut data/recip_lut_l2_q16.hex --out sim_out/l2_exact/q16/vec)
fi
n="$(wc -l < "$OUT/vec_in.hex" | tr -d ' ')"

runs="rtl negctl"
[ -f "$NET" ] && runs="$runs netlist"
for run in $runs; do
    dir="$OUT/$run"
    rm -rf "$dir"; mkdir -p "$dir/data"
    cp "$ROOT/data/recip_lut_l2_ss.hex" "$dir/data/"
    exp="$WROOT/sim_out/l2_exact/ss/vec_exp.hex"
    [ "$run" = negctl ] && exp="$WROOT/sim_out/l2_exact/q16/vec_exp.hex"
    cat > "$dir/sim_params.vh" <<EOF
\`define SIM_KERNEL feature_unit_l2_ss_kernel
\`define SIM_VEC_IN "$WROOT/sim_out/l2_exact/ss/vec_in.hex"
\`define SIM_VEC_EXP "$exp"
\`define SIM_N_VEC $n
EOF
    (
        cd "$dir"
        if [ "$run" = netlist ]; then
            cp -f "$GLBL" glbl.v && chmod u+w glbl.v
            "$VIVADO_BIN/xvlog.bat" "$(cygpath -m "$NET")" "$WROOT/tb/tb_l2_kernel_exact.v" glbl.v > xvlog.out 2>&1
            "$VIVADO_BIN/xelab.bat" -L unisims_ver -L secureip tb_l2_kernel_exact glbl -s snap > xelab.out 2>&1
        else
            "$VIVADO_BIN/xvlog.bat" "$WROOT/rtl/recip_lut.v" "$WROOT/rtl/feature_unit_l2_ss.v" \
                "$WROOT/rtl/feature_unit_l2_alt_kernels.v" "$WROOT/tb/tb_l2_kernel_exact.v" > xvlog.out 2>&1
            "$VIVADO_BIN/xelab.bat" tb_l2_kernel_exact -s snap > xelab.out 2>&1
        fi
        "$VIVADO_BIN/xsim.bat" snap -R > sim.log 2>&1
    ) || { echo "ss/$run: TOOL FAILURE (see $dir)" | tee -a "$summary"; continue; }
    echo "ss/$run: $(grep -m1 '^RESULT' "$dir/sim.log" || echo 'NO RESULT LINE')" | tee -a "$summary"
    [ "$run" = negctl ] || grep '^MISMATCH' "$dir/sim.log" | head -5 | tee -a "$summary" || true
done
