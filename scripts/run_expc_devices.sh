#!/usr/bin/env bash
#
# run_expc_devices.sh -- Experiment C (TCAS-II): direct-indexed (Q2.16) vs
# CLZ-normalized L2 across device families. Two runs per device x architecture:
#   default flow @ 8.000 ns (the 125 MHz application clock: closure, margin, cost)
#   retime  flow @ tight period (best achievable Fmax; 4.000 ns on 7-series,
#                 2.500 ns on Zynq UltraScale+)
# One fresh Vivado process per point; resumable (points already in metrics.csv
# are skipped). Run from the repo root.
#
set -uo pipefail

VIVADO="${VIVADO:-/c/AMDDesignTools/2025.2/Vivado/bin/vivado.bat}"
OUT=synth_out/expc_devices
mkdir -p "$OUT"
CSV="$OUT/metrics.csv"

declare -A TIGHT=(
    [xc7z020clg400-1]=4.000 [xc7s50csga324-1]=4.000 [xc7a100tcsg324-1]=4.000
    [xc7k70tfbg484-1]=4.000 [xczu3eg-sbva484-1-e]=2.500
)
PARTS="xc7z020clg400-1 xc7s50csga324-1 xc7a100tcsg324-1 xc7k70tfbg484-1 xczu3eg-sbva484-1-e"

for part in $PARTS; do
    for arch in direct clz; do
        for spec in "default 8.000" "retime ${TIGHT[$part]}"; do
            read -r flow period <<< "$spec"
            point="${part}_${arch}_${flow}_p${period}"
            if [ -f "$CSV" ] && grep -q "^$point," "$CSV"; then
                echo "skip $point"; continue
            fi
            echo "run  $point"
            "$VIVADO" -mode batch -nojournal -log "$OUT/$point.log" \
                -source scripts/synth_expc_point.tcl -tclargs "$part" "$arch" "$flow" "$period" > /dev/null 2>&1
            grep -m1 "^EXPC" "$OUT/$point.log" || echo "  FAILED: see $OUT/$point.log"
        done
    done
done
echo "done: $CSV"
