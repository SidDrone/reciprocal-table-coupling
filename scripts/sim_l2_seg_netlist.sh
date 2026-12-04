#!/usr/bin/env bash
#
# sim_l2_seg_netlist.sh -- Simulate the routed feature_unit_l2_seg_kernel funcsim
# netlists from scripts/synth_l2_seg_kernels.tcl against the golden vectors from
# scripts/sim_l2_seg_exact.sh (run both first). Run from the repo root.
# Adapted from scripts/sim_l2_kernel_netlist.sh.
#
set -euo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
GLBL="$VIVADO_BIN/../data/verilog/src/glbl.v"
summary="$ROOT/sim_out/l2_seg_q17/netlist_summary.txt"
: > "$summary"

# point:vector directory. The control (EXP-107) runs against the first run's Q2.16
# golden vectors (sim_out/l2_seg_exact/m10_g4); its outputs stay under l2_seg_q17.
for spec in seg_m12_g2:l2_seg_q17/m12_g2 seg_m11_g3:l2_seg_q17/m11_g3 seg_m11_g1:l2_seg_q17/m11_g1 \
            seg_m10_g4:l2_seg_q17/m10_g4 seg_m10_g2:l2_seg_q17/m10_g2 \
            ctl_m10_g4_q16:l2_seg_exact/m10_g4; do
    point="${spec%%:*}"
    vrel="${spec#*:}"
    net="$ROOT/synth_out/l2_seg_q17/$point/netlist_funcsim.v"
    vec="$ROOT/sim_out/$vrel"
    dir="$ROOT/sim_out/l2_seg_q17/netlist/$point"
    mkdir -p "$dir"
    n="$(wc -l < "$vec/vec_in.hex" | tr -d ' ')"
    (
        cd "$dir"
        cp -f "$GLBL" glbl.v && chmod u+w glbl.v
        cat > sim_params.vh <<EOF
\`define SIM_VEC_IN "$WROOT/sim_out/$vrel/vec_in.hex"
\`define SIM_VEC_EXP "$WROOT/sim_out/$vrel/vec_exp.hex"
\`define SIM_N_VEC $n
EOF
        "$VIVADO_BIN/xvlog.bat" "$(cygpath -m "$net")" "$WROOT/tb/tb_l2_seg_kernel_netlist.v" glbl.v > xvlog.out 2>&1
        "$VIVADO_BIN/xelab.bat" -L unisims_ver -L secureip tb_l2_seg_kernel_netlist glbl -s tb_snap > xelab.out 2>&1
        "$VIVADO_BIN/xsim.bat" tb_snap -R > sim.log 2>&1
    ) || { echo "$point: TOOL FAILURE (see $dir)" | tee -a "$summary"; continue; }
    result="$(grep -m1 '^RESULT' "$dir/sim.log" || echo 'NO RESULT LINE')"
    echo "$point: $result" | tee -a "$summary"
    grep '^MISMATCH' "$dir/sim.log" | head -5 | sed "s/^/  $point /" | tee -a "$summary" || true
done
