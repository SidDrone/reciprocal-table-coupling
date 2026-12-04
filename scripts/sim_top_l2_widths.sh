#!/usr/bin/env bash
#
# sim_top_l2_widths.sh -- End-to-end tb_top at the board-measured Q2.14 L2 build
# (tb_top_l2) and the adopted Q2.16 build (tb_top_l2_q16, EXP-085). Compares the
# cycle at which every pipeline event fires (ingress, feature, buffer, decision,
# gate), ignoring the OBI values, to show the entry width changes no stage.
# Run from the repo root.
#
set -euo pipefail

VIVADO_BIN="${VIVADO_BIN:-/c/AMDDesignTools/2025.2/Vivado/bin}"
ROOT="$(pwd)"
WROOT="$(cygpath -m "$ROOT" 2>/dev/null || echo "$ROOT")"
OUT="$ROOT/sim_out/top_l2_widths"
rm -rf "$OUT"; mkdir -p "$OUT/data"
cp data/recip_lut.hex data/recip_lut_l2_q16.hex data/recip_lut_l2_clz.hex data/recip_lut_l3.hex "$OUT/data/"

RTL="cdc_sync axi_stream_slave feature_unit_l1 feature_unit_l2 feature_unit_l2_clz feature_unit_l2_div
     feature_unit_l3 lut_regime_guard recip_lut recip_lut_dist imbalance_buffer imbalance_buffer_reg
     strat_algo top"
srcs=()
for m in $RTL; do srcs+=("$WROOT/rtl/$m.v"); done
srcs+=("$WROOT/tb/tb_top.v")

cd "$OUT"
"$VIVADO_BIN/xvlog.bat" "${srcs[@]}" > xvlog.out 2>&1
for tb in tb_top_l2 tb_top_l2_q16; do
    "$VIVADO_BIN/xelab.bat" "$tb" -s "${tb}_snap" > "xelab_$tb.out" 2>&1
    "$VIVADO_BIN/xsim.bat" "${tb}_snap" -R > "$tb.log" 2>&1
    # event timeline without values: "[cycle N] <event>"; BUY/SELL/HOLD -> DECISION,
    # since the decision *kind* legitimately differs where the arithmetic differs
    grep -o '^\[cycle [0-9]*\] [A-Za-z_]*' "$tb.log" | sed -E 's/ (BUY|SELL|HOLD)$/ DECISION/' > "$tb.events" || true
    echo "$tb: $(wc -l < "$tb.events") events, $(grep -c '^PASS' "$tb.log" || true) PASS, $(grep -c '^FAIL' "$tb.log" || true) FAIL"
done

# Absolute timelines differ by whole ticks wherever a decision lands on a different
# tick (TC1 buys at tick 10 at Q2.14, tick 11 at Q2.16), so compare per-tick stage
# latencies: each event against the latest strictly-earlier event of the previous stage.
"${PY:-python}" - tb_top_l2.events tb_top_l2_q16.events <<'EOF'
import collections, re, sys
stages = [("ingress_valid", "feature_valid"), ("feature_valid", "buf_valid"), ("buf_valid", "DECISION")]
res = {}
for path in sys.argv[1:]:
    ev = collections.defaultdict(list)
    for line in open(path):
        m = re.match(r"\[cycle (\d+)\] (\w+)", line)
        if m:
            ev[m.group(2)].append(int(m.group(1)))
    hist = {}
    for a, b in stages:
        hist[f"{a}->{b}"] = collections.Counter(c - max(x for x in ev[a] if x < c)
                                                for c in ev[b] if any(x < c for x in ev[a]))
    res[path] = hist
    print(path, {k: dict(v) for k, v in hist.items()})
a, b = res.values()
same = all(set(a[k]) == set(b[k]) for k in a)
print("RESULT", "PASS: identical per-tick stage latencies at Q2.14 and Q2.16" if same else "DIFF: stage latencies differ")
EOF
