#
# synth_l2_entrywidth.tcl -- L2 reciprocal-LUT entry width: 16-bit Q2.14 (board
# build) vs 18-bit Q2.16 (adopted, EXP-083), xc7z020 @ 125 MHz.
#
# Usage (from the repo root):
#   vivado -mode batch -source scripts/synth_l2_entrywidth.tcl
#
# Four routed out-of-context points, each flow matched to an earlier run so the
# Q2.14 rows double as reproduction checks of the parameterised RTL:
#   kernel_q14 / kernel_q16 : feature_unit_l2_kernel, the EXP-082 reference flow
#                             (Q2.14 should reproduce 101 LUT / 46 FF / 1 DSP /
#                             2 BRAM tiles, WNS +2.315 ns)
#   top_q14 / top_q16       : full L2 stateful BRAM design, the EXP-078 width-sweep
#                             flow (Q2.14 should reproduce the w12 row: 282 LUT /
#                             242 FF / 1 DSP / 5 BRAM18, WNS +1.973 ns)
#
# Output: synth_out/l2_entrywidth/metrics.csv + per-point reports.
#

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]
set out_root   [file join $repo_root synth_out l2_entrywidth]
set part       xc7z020clg400-1

file mkdir $out_root
cd $repo_root
set_msg_config -id {Route 35-198} -suppress

proc count {expr} {
    if {[catch {llength [get_cells -hier -filter $expr]} r]} { return 0 }
    return $r
}

proc write_xdc {run_dir is_top} {
    set xdc [file join $run_dir clock_125.xdc]
    set fh [open $xdc w]
    puts $fh "create_clock -name pl_clk -period 8.000 \[get_ports clk\]"
    puts $fh "set_false_path -from \[get_ports rst\]"
    if {$is_top} {
        puts $fh "set_false_path -from \[get_ports s_axis_tvalid_async\]"
        puts $fh "set_false_path -from \[get_ports {s_axis_tdata\[*\]}\]"
    }
    close $fh
    return $xdc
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
]
set kernel_rtl [list \
    [file join $repo_root rtl feature_unit_l2_kernel.v] \
    [file join $repo_root rtl feature_unit_l2.v] \
    [file join $repo_root rtl recip_lut.v] \
]
set mem_files [list \
    [file join $repo_root data recip_lut.hex] \
    [file join $repo_root data recip_lut_l2_q16.hex] \
    [file join $repo_root data recip_lut_l2_clz.hex] \
    [file join $repo_root data recip_lut_l3.hex] \
]

# point -> {top-module is_top generics}
set points {
    kernel_q14 {feature_unit_l2_kernel 0 {RECIP_W=16 RECIP_FRAC_W=14 INIT_FILE="data/recip_lut.hex"}}
    kernel_q16 {feature_unit_l2_kernel 0 {RECIP_W=18 RECIP_FRAC_W=16 INIT_FILE="data/recip_lut_l2_q16.hex"}}
    top_q14    {top 1 {OBI_LEVEL=2 BUF_N=16 USE_STATE=1 BUF_IMPL=0 L2_LUT_ADDR_W=12 L2_RECIP_W=16 L2_RECIP_FRAC_W=14 L2_LUT_INIT_FILE="data/recip_lut.hex"}}
    top_q16    {top 1 {OBI_LEVEL=2 BUF_N=16 USE_STATE=1 BUF_IMPL=0 L2_LUT_ADDR_W=12 L2_RECIP_W=18 L2_RECIP_FRAC_W=16 L2_LUT_INIT_FILE="data/recip_lut_l2_q16.hex"}}
}

set csv [file join $out_root metrics.csv]
set ch [open $csv w]
puts $ch "point,top,wns_ns,est_fmax_mhz,timing_met,lut_prim,ff_prim,dsp,ramb18,ramb36,bram18_equiv"
close $ch

foreach {point spec} $points {
    lassign $spec top_name is_top generics
    set run_dir [file join $out_root $point]
    file delete -force $run_dir; file mkdir $run_dir

    puts "\n=== $point ($top_name) @ 125 MHz: $generics ==="
    create_project -in_memory $point -part $part
    set_param general.maxThreads 8
    add_files -norecurse [expr {$is_top ? $top_rtl : $kernel_rtl}]
    add_files -fileset sources_1 -norecurse $mem_files
    add_files -fileset constrs_1 -norecurse [write_xdc $run_dir $is_top]
    update_compile_order -fileset sources_1
    set_property top $top_name [get_filesets sources_1]
    set_property generic $generics [get_filesets sources_1]

    synth_design -top $top_name -part $part -mode out_of_context
    opt_design
    place_design
    phys_opt_design
    route_design

    report_utilization    -file [file join $run_dir util_post_route.rpt]
    report_timing_summary -file [file join $run_dir timing_post_route.rpt] -delay_type max -max_paths 10
    write_verilog -force -mode funcsim [file join $run_dir netlist_funcsim.v]

    set wns [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1 -nworst 1] 0]]
    set fmax [format %.1f [expr {1000.0 / (8.000 - double($wns))}]]
    set met [expr {$wns >= 0 ? 1 : 0}]
    set lut [count {IS_PRIMITIVE && REF_NAME =~ LUT*}]
    set ff  [count {IS_PRIMITIVE && (REF_NAME =~ FD* || REF_NAME =~ LD*)}]
    set dsp [count {IS_PRIMITIVE && REF_NAME =~ DSP48*}]
    set r18 [count {IS_PRIMITIVE && REF_NAME =~ RAMB18*}]
    set r36 [count {IS_PRIMITIVE && REF_NAME =~ RAMB36*}]
    set b18 [expr {$r18 + 2*$r36}]

    set ch [open $csv a]
    puts $ch "$point,$top_name,$wns,$fmax,$met,$lut,$ff,$dsp,$r18,$r36,$b18"
    close $ch
    puts "  $point: LUT=$lut FF=$ff DSP=$dsp BRAM18=$b18 WNS=$wns ns Fmax=$fmax MHz met=$met"
    close_project
}

puts "\nEntry-width synthesis complete. Rows in: $csv"
