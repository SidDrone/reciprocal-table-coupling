#!/usr/bin/env bash
#
# sim_l2_divgen.sh -- Simulate the div_gen kernel funcsim netlists written by
# scripts/sim_l2_divgen.tcl against exact division. Run from the repo root.
#
# VIVADO_BIN defaults to the 2025.2 install on this workstation.
#
set -euo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
ROOT="$(pwd)"
OUT="$ROOT/sim_out/tb_feature_unit_l2_divgen_kernel"
GLBL="$VIVADO_BIN/../data/verilog/src/glbl.v"
summary="$OUT/summary.txt"
: > "$summary"

for dir in "$OUT"/*/; do
    point="$(basename "$dir")"
    [ -f "$dir/netlist_funcsim.v" ] || continue
    read -r lat_arg frac_arg < "$dir/sim_args.txt"
    lat="${lat_arg#IP_LATENCY=}"
    frac="${frac_arg#FRAC_MODE=}"
    (
        cd "$dir"
        cp -f "$GLBL" glbl.v && chmod u+w glbl.v
        cp "$ROOT/tb/tb_feature_unit_l2_divgen_kernel.v" tb.v
        printf '`define SIM_FRAC_MODE %s\n`define SIM_IP_LATENCY %s\n' "$frac" "$lat" > sim_params.vh
        "$VIVADO_BIN/xvlog.bat" -d NETLIST netlist_funcsim.v tb.v glbl.v > xvlog.out 2>&1
        "$VIVADO_BIN/xelab.bat" -L unisims_ver -L secureip \
            tb_feature_unit_l2_divgen_kernel glbl -s tb_snap > xelab.out 2>&1
        "$VIVADO_BIN/xsim.bat" tb_snap -R > sim.log 2>&1
    ) || { echo "$point: TOOL FAILURE (see $dir)" | tee -a "$summary"; continue; }
    result="$(grep -m1 '^RESULT' "$dir/sim.log" || echo 'NO RESULT LINE')"
    echo "$point: $result" | tee -a "$summary"
    grep '^MISMATCH' "$dir/sim.log" | head -5 | sed "s/^/  $point /" | tee -a "$summary" || true
done
