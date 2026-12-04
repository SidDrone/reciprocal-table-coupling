#!/usr/bin/env bash
#
# sim_top_timesim.sh -- Post-route timing simulation of the full L2 design
# (top) at Q2.14 and Q2.16, against RTL, at 125 MHz. Needs the netlists and SDF
# from scripts/synth_top_timesim.tcl and the vectors from scripts/sim_l2_exact.sh.
#
# Per width: one RTL run, then the routed SIMPRIMS netlist with the slow-corner
# SDF (max delays: setup) and with the fast-corner SDF (min delays: hold). Each
# run logs every change of the full output-port vector (tb/tb_top_timesim.v);
# PASS = netlist log identical to RTL log (same values on the same cycles) AND
# no timing-check violations outside the documented hard-block artifact class
# (see run_stage). Stage latencies come from the paced phase.
#
# LIMITATION (EXP-092): xsim applies the SDF's cell and clock-net delays but not
# the INTERCONNECT delays into RAMB/DSP bus pins (DIADI, ADDRARDADDR, B, ...).
# Paths ending at a hard-block input are therefore optimistic here: this
# simulation shows functional equivalence of the routed design under the
# annotated delays; timing sign-off is static timing analysis.
#
# Stages (STAGE=smoke|full|all, default all):
#   smoke : 20,000 full-rate + 2,000 paced vectors (~minutes); gates the full stage
#   full  : every vector in both phases (1.94M cycles; ~35 min per netlist run)
# The full-rate phase runs first in both stages, so problems surface early, and
# the four netlist runs of a stage run in parallel. Run from the repo root.
#
set -uo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
STAGE="${STAGE:-all}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
GLBL="$VIVADO_BIN/../data/verilog/src/glbl.v"
OUT="$ROOT/sim_out/top_timesim"
mkdir -p "$OUT"

RTL="cdc_sync axi_stream_slave feature_unit_l1 feature_unit_l2 feature_unit_l2_clz feature_unit_l2_div
     feature_unit_l3 lut_regime_guard recip_lut recip_lut_dist imbalance_buffer imbalance_buffer_reg
     strat_algo top"
declare -A RW=([q14]=16 [q16]=18) RF=([q14]=14 [q16]=16) INIT=([q14]=recip_lut.hex [q16]=recip_lut_l2_q16.hex)

params() {  # point run n_full n_paced -> sim_params.vh on stdout
    local point=$1 run=$2 nfull=$3 npaced=$4
    local vec="$ROOT/sim_out/l2_exact/$point/vec_in.hex"
    echo "\`define SIM_VEC_IN \"$(cygpath -m "$vec")\""
    echo "\`define SIM_N_VEC $(wc -l < "$vec" | tr -d ' ')"
    echo "\`define SIM_N_PACED $npaced"
    echo "\`define SIM_N_FULL $nfull"
    echo "\`define SIM_FULL_FIRST"
    echo "\`define SIM_OUT \"out.txt\""
    if [ "$run" = rtl ]; then
        echo "\`define SIM_RECIP_W ${RW[$point]}"
        echo "\`define SIM_RECIP_FRAC_W ${RF[$point]}"
        echo "\`define SIM_INIT_FILE \"data/${INIT[$point]}\""
    else
        echo "\`define NETLIST"
    fi
}

one_run() {  # dir point run : compile + simulate in dir (sim_params.vh already there)
    local dir=$1 point=$2 run=$3
    local syn="$ROOT/synth_out/top_timesim/top_$point"
    cd "$dir" || return 1
    if [ "$run" = rtl ]; then
        mkdir -p data && cp "$ROOT"/data/recip_lut*.hex data/
        local srcs=(); for m in $RTL; do srcs+=("$WROOT/rtl/$m.v"); done
        "$VIVADO_BIN/xvlog.bat" "${srcs[@]}" "$WROOT/tb/tb_top_timesim.v" > xvlog.out 2>&1 || return 1
        "$VIVADO_BIN/xelab.bat" tb_top_timesim -s snap > xelab.out 2>&1 || return 1
    else
        cp -f "$GLBL" glbl.v && chmod u+w glbl.v
        # SDF option via an options file: cmd (xelab.bat) splits arguments on '=',
        # and MSYS would rewrite the /tb_top_timesim/dut scope as a path
        if [ "$run" = slow ]; then echo "-maxdelay -sdfmax /tb_top_timesim/dut=$(cygpath -m "$syn/top_slow.sdf")" > sdf_opts.txt
        else                       echo "-mindelay -sdfmin /tb_top_timesim/dut=$(cygpath -m "$syn/top_fast.sdf")" > sdf_opts.txt; fi
        "$VIVADO_BIN/xvlog.bat" "$(cygpath -m "$syn/top_timesim.v")" "$WROOT/tb/tb_top_timesim.v" glbl.v > xvlog.out 2>&1 || return 1
        "$VIVADO_BIN/xelab.bat" -L simprims_ver -L secureip -transport_int_delays \
            -pulse_r 0 -pulse_int_r 0 -pulse_e 0 -pulse_int_e 0 -f sdf_opts.txt \
            tb_top_timesim glbl -s snap > xelab.out 2>&1 || return 1
    fi
    "$VIVADO_BIN/xsim.bat" snap -R > sim.log 2>&1
}

latencies() {  # out.txt sim.log point : stage latencies over the paced phase
    local lo hi
    lo="$(grep -m1 '^PHASE full' "$2" | sed -E 's/.*cycle ([0-9]+).*/\1/')"
    hi="$(grep -m1 '^PHASE paced' "$2" | sed -E 's/.*cycle ([0-9]+).*/\1/')"
    "${PY:-python}" - "$1" "$lo" "$hi" "$3" <<'EOF'
import collections, sys
path, lo, hi, point = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
bits = {"ingress": 112, "feature": 111, "buf": 110, "buy": 107, "sell": 106, "hold": 105}
rises = collections.defaultdict(list)
prev = 0
for line in open(path):
    c, h = line.split()
    c, v = int(c), int(h, 16)
    if lo < c <= hi:
        for name, b in bits.items():
            if (v >> b) & 1 and not (prev >> b) & 1:
                rises[name].append(c)
    prev = v
rises["decision"] = sorted(rises["buy"] + rises["sell"] + rises["hold"])
out = {}
for a, b in (("ingress", "feature"), ("feature", "buf"), ("buf", "decision")):
    src, h, j = rises[a], collections.Counter(), 0
    for c in rises[b]:
        while j + 1 < len(src) and src[j + 1] < c:
            j += 1
        if src and src[j] < c:
            h[c - src[j]] += 1
    out[f"{a}->{b}"] = dict(h)
print(f"{point} paced-phase stage latencies (netlist, slow corner), cycles: {out}")
EOF
}

run_stage() {  # name n_full n_paced -> 0 if every check passed
    local name=$1 nfull=$2 npaced=$3 ok=0
    local sdir="$OUT/$name" summary="$OUT/$name/summary.txt"
    rm -rf "$sdir"; mkdir -p "$sdir"; : > "$summary"
    echo "== stage $name: full-rate $nfull, paced $npaced ==" | tee -a "$summary"
    for point in q14 q16; do
        mkdir -p "$sdir/$point/rtl"
        params "$point" rtl "$nfull" "$npaced" > "$sdir/$point/rtl/sim_params.vh"
        ( one_run "$sdir/$point/rtl" "$point" rtl ) || { echo "$point/rtl: TOOL FAILURE" | tee -a "$summary"; ok=1; }
    done
    local pids=()
    for point in q14 q16; do
        for run in slow fast; do
            mkdir -p "$sdir/$point/$run"
            params "$point" "$run" "$nfull" "$npaced" > "$sdir/$point/$run/sim_params.vh"
            ( one_run "$sdir/$point/$run" "$point" "$run" ) &
            pids+=($!)
        done
    done
    for p in "${pids[@]}"; do wait "$p" || ok=1; done
    for point in q14 q16; do
        for run in rtl slow fast; do
            local d="$sdir/$point/$run"
            # Hard-block setup/hold checks are a known artifact class (EXP-092): xsim
            # silently drops SDF INTERCONNECT delays into RAMB/DSP bus pins, so their
            # data arrives early in simulation. Counted and reported, not gated; any
            # other timing violation fails the stage.
            local viol hb other
            viol="$(grep -c 'Timing violation' "$d/sim.log" 2>/dev/null || true)"
            hb="$(grep 'Timing violation' "$d/sim.log" 2>/dev/null | grep -cE '/(RAMB18E1|RAMB36E1|DSP48E1)\.v".*\$setuphold' || true)"
            other=$(( ${viol:-0} - ${hb:-0} ))
            echo "$point/$run: $(grep -m1 '^DONE' "$d/sim.log" 2>/dev/null || echo 'NO DONE LINE'); timing violations: ${viol:-n/a} (hard-block artifact class: ${hb:-0}; other: $other)" | tee -a "$summary"
            grep -q '^DONE' "$d/sim.log" 2>/dev/null || ok=1
            [ "$other" = 0 ] || ok=1
            if [ "$run" != rtl ]; then
                if cmp -s "$sdir/$point/rtl/out.txt" "$d/out.txt"; then
                    echo "$point/$run vs rtl: IDENTICAL" | tee -a "$summary"
                else
                    echo "$point/$run vs rtl: DIFFER" | tee -a "$summary"; ok=1
                    diff "$sdir/$point/rtl/out.txt" "$d/out.txt" 2>&1 | head -6 | tee -a "$summary"
                fi
            fi
        done
        latencies "$sdir/$point/slow/out.txt" "$sdir/$point/slow/sim.log" "$point" | tee -a "$summary"
    done
    echo "stage $name: $([ $ok = 0 ] && echo PASS || echo FAIL)" | tee -a "$summary"
    return $ok
}

nvec="$(wc -l < "$ROOT/sim_out/l2_exact/q16/vec_in.hex" | tr -d ' ')"
if [ "$STAGE" = smoke ] || [ "$STAGE" = all ]; then
    run_stage smoke 20000 2000 || { echo "smoke stage FAILED: full stage not started"; exit 1; }
fi
if [ "$STAGE" = full ] || [ "$STAGE" = all ]; then
    run_stage full "$nvec" "$nvec" || exit 1
fi
