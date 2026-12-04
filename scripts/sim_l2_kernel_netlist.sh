#!/usr/bin/env bash
#
# sim_l2_kernel_netlist.sh -- Simulate the routed feature_unit_l2_kernel funcsim
# netlists from scripts/synth_l2_entrywidth.tcl against the golden vectors from
# scripts/sim_l2_exact.sh (run that first). Run from the repo root.
#
set -euo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
GLBL="$VIVADO_BIN/../data/verilog/src/glbl.v"
summary="$ROOT/sim_out/l2_exact/netlist_summary.txt"
: > "$summary"

for point in q14 q16; do
    net="$ROOT/synth_out/l2_entrywidth/kernel_$point/netlist_funcsim.v"
    vec="$ROOT/sim_out/l2_exact/$point"
    dir="$vec/netlist"
    mkdir -p "$dir"
    n="$(wc -l < "$vec/vec_in.hex" | tr -d ' ')"
    (
        cd "$dir"
        cp -f "$GLBL" glbl.v && chmod u+w glbl.v
        cat > sim_params.vh <<EOF
\`define SIM_VEC_IN "$WROOT/sim_out/l2_exact/$point/vec_in.hex"
\`define SIM_VEC_EXP "$WROOT/sim_out/l2_exact/$point/vec_exp.hex"
\`define SIM_N_VEC $n
EOF
        "$VIVADO_BIN/xvlog.bat" "$(cygpath -m "$net")" "$WROOT/tb/tb_feature_unit_l2_kernel_netlist.v" glbl.v > xvlog.out 2>&1
        "$VIVADO_BIN/xelab.bat" -L unisims_ver -L secureip tb_feature_unit_l2_kernel_netlist glbl -s tb_snap > xelab.out 2>&1
        "$VIVADO_BIN/xsim.bat" tb_snap -R > sim.log 2>&1
    ) || { echo "kernel_$point: TOOL FAILURE (see $dir)" | tee -a "$summary"; continue; }
    result="$(grep -m1 '^RESULT' "$dir/sim.log" || echo 'NO RESULT LINE')"
    echo "kernel_$point: $result" | tee -a "$summary"
    grep '^MISMATCH' "$dir/sim.log" | head -5 | sed "s/^/  kernel_$point /" | tee -a "$summary" || true
done
