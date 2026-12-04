#
# synth_top_timesim.tcl -- Routed full L2 design (top, stateful BRAM buffer) at
# Q2.14 (board build) and Q2.16 (adopted, EXP-085), xc7z020 @ 125 MHz, with
# timing-simulation outputs: a SIMPRIMS timesim netlist plus slow- and
# fast-corner SDF. Same flow and generics as the top_q14 / top_q16 points of
# scripts/synth_l2_entrywidth.tcl, so the metrics rows double as reproduction
# checks of EXP-085.
#
# Usage (from the repo root):
#   vivado -mode batch -source scripts/synth_top_timesim.tcl
#
# Output: synth_out/top_timesim/{metrics.csv, <point>/{top_timesim.v,
#         top_slow.sdf, top_fast.sdf, timing/util reports}}
# Consumed by scripts/sim_top_timesim.sh.
#

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]
set out_root   [file join $repo_root synth_out top_timesim]
set part       xc7z020clg400-1

file mkdir $out_root
cd $repo_root
set_msg_config -id {Route 35-198} -suppress

proc count {expr} {
    if {[catch {llength [get_cells -hier -filter $expr]} r]} { return 0 }
    return $r
}

set top_rtl [list \
    [file join $repo_root rtl cdc_sync.v] \
    [file join $repo_root rtl axi_stream_slave.v] \
    [file join $repo_root rtl feature_unit_l1.v] \
    [file join $repo_root rtl feature_unit_l2.v] \
    [file join $repo_root rtl feature_unit_l2_clz.v] \
    [file join $repo_root rtl feature_unit_l3.v] \
    [file join $repo_root rtl lut_regime_guard.v] \
    [file join $repo_root rtl recip_lut.v] \
    [file join $repo_root rtl recip_lut_dist.v] \
    [file join $repo_root rtl imbalance_buffer.v] \
    [file join $repo_root rtl imbalance_buffer_reg.v] \
    [file join $repo_root rtl strat_algo.v] \
    [file join $repo_root rtl top.v] \
    [file join $repo_root rtl top_bufg_wrap.v] \
]
set mem_files [list \
    [file join $repo_root data recip_lut.hex] \
    [file join $repo_root data recip_lut_l2_q16.hex] \
    [file join $repo_root data recip_lut_l2_clz.hex] \
    [file join $repo_root data recip_lut_l3.hex] \
]

set points {
    top_q14 {OBI_LEVEL=2 BUF_N=16 USE_STATE=1 BUF_IMPL=0 L2_LUT_ADDR_W=12 L2_RECIP_W=16 L2_RECIP_FRAC_W=14 L2_LUT_INIT_FILE="data/recip_lut.hex"}
    top_q16 {OBI_LEVEL=2 BUF_N=16 USE_STATE=1 BUF_IMPL=0 L2_LUT_ADDR_W=12 L2_RECIP_W=18 L2_RECIP_FRAC_W=16 L2_LUT_INIT_FILE="data/recip_lut_l2_q16.hex"}
}

set csv [file join $out_root metrics.csv]
set ch [open $csv w]
puts $ch "point,wns_ns,whs_ns,est_fmax_mhz,timing_met,lut_prim,ff_prim,dsp,ramb18,ramb36,bram18_equiv"
close $ch

foreach {point generics} $points {
    set run_dir [file join $out_root $point]
    file delete -force $run_dir; file mkdir $run_dir

    set xdc [file join $run_dir clock_125.xdc]
    set fh [open $xdc w]
    puts $fh "create_clock -name pl_clk -period 8.000 \[get_ports clk\]"
    puts $fh "set_false_path -from \[get_ports rst\]"
    puts $fh "set_false_path -from \[get_ports s_axis_tvalid_async\]"
    puts $fh "set_false_path -from \[get_ports {s_axis_tdata\[*\]}\]"
    close $fh

    puts "\n=== $point (top) @ 125 MHz: $generics ==="
    create_project -in_memory $point -part $part
    set_param general.maxThreads 8
    add_files -norecurse $top_rtl
    add_files -fileset sources_1 -norecurse $mem_files
    add_files -fileset constrs_1 -norecurse $xdc
    update_compile_order -fileset sources_1
    # Synthesized behind top_bufg_wrap (an explicit BUFG), so the clock tree is
    # routed and write_sdf annotates it. A bare OOC `top` leaves the clock net
    # unrouted (ROUTE_STATUS HIERPORT, even with HD.CLK_SRC): STA estimates its
    # delays but the SDF carries none, and the first EXP-092 run simulated an ideal
    # zero-skew clock (spurious BRAM hold warnings).
    set_property top top_bufg_wrap [get_filesets sources_1]
    set_property generic $generics [get_filesets sources_1]

    synth_design -top top_bufg_wrap -part $part -mode out_of_context
    opt_design
    place_design
    phys_opt_design
    route_design

    report_utilization    -file [file join $run_dir util_post_route.rpt]
    report_timing_summary -file [file join $run_dir timing_post_route.rpt] -delay_type min_max -max_paths 10
    write_verilog -force -mode timesim -sdf_anno false [file join $run_dir top_timesim.v]
    write_sdf -force -process_corner slow [file join $run_dir top_slow.sdf]
    write_sdf -force -process_corner fast [file join $run_dir top_fast.sdf]

    set wns [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1 -nworst 1] 0]]
    set whs [get_property SLACK [lindex [get_timing_paths -hold  -max_paths 1 -nworst 1] 0]]
    set fmax [format %.1f [expr {1000.0 / (8.000 - double($wns))}]]
    puts "TIMESIM $point clk_g route_status: [get_property ROUTE_STATUS [get_nets -hier -filter {NAME =~ *clk_g}]]"
    set met [expr {($wns >= 0 && $whs >= 0) ? 1 : 0}]
    set lut [count {IS_PRIMITIVE && REF_NAME =~ LUT*}]
    set ff  [count {IS_PRIMITIVE && (REF_NAME =~ FD* || REF_NAME =~ LD*)}]
    set dsp [count {IS_PRIMITIVE && REF_NAME =~ DSP48*}]
    set r18 [count {IS_PRIMITIVE && REF_NAME =~ RAMB18*}]
    set r36 [count {IS_PRIMITIVE && REF_NAME =~ RAMB36*}]
    set b18 [expr {$r18 + 2*$r36}]

    set ch [open $csv a]
    puts $ch "$point,$wns,$whs,$fmax,$met,$lut,$ff,$dsp,$r18,$r36,$b18"
    close $ch
    puts "TIMESIM $point: LUT=$lut FF=$ff DSP=$dsp BRAM18=$b18 WNS=$wns WHS=$whs Fmax=$fmax met=$met"
    close_project
}

puts "\nTimesim synthesis complete. Rows in: $csv"
