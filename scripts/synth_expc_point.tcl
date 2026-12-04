#
# synth_expc_point.tcl -- One Experiment C point: the full L2 stateful design
# (same OOC flow and primitive counting as synth_l2_widthsweep.tcl /
# synth_l2_entrywidth.tcl) for one device / architecture / flow / clock period.
# Driven by scripts/run_expc_devices.sh, one fresh Vivado process per point
# (EXP-067: mixing devices in one session black-boxed DSP48E2 on xczu3eg).
#
# Usage:
#   vivado -mode batch -source scripts/synth_expc_point.tcl -tclargs <part> <arch> <flow> <period_ns>
#     arch : direct (L2 LUT, adopted Q2.16 entries, EXP-085) | clz (CLZ-normalized, L2_IMPL=2)
#     flow : default | retime (synth_design -retiming + phys_opt_design -retime, as EXP-080)
#
# Appends one row to synth_out/expc_devices/metrics.csv.
#

lassign $argv part arch flow period
set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]
set out_root   [file join $repo_root synth_out expc_devices]
set point      "${part}_${arch}_${flow}_p${period}"
set run_dir    [file join $out_root $point]
file mkdir $out_root
file delete -force $run_dir; file mkdir $run_dir
cd $repo_root
set_msg_config -id {Route 35-198} -suppress

proc count {expr} {
    if {[catch {llength [get_cells -hier -filter $expr]} r]} { return 0 }
    return $r
}

set rtl_files {}
foreach m {cdc_sync axi_stream_slave feature_unit_l1 feature_unit_l2 feature_unit_l2_clz feature_unit_l3
           lut_regime_guard recip_lut recip_lut_dist imbalance_buffer imbalance_buffer_reg strat_algo top} {
    lappend rtl_files [file join $repo_root rtl $m.v]
}
set mem_files [list \
    [file join $repo_root data recip_lut.hex] \
    [file join $repo_root data recip_lut_l2_q16.hex] \
    [file join $repo_root data recip_lut_l2_clz.hex] \
    [file join $repo_root data recip_lut_l3.hex] \
]

set base {OBI_LEVEL=2 BUF_N=16 USE_STATE=1 BUF_IMPL=0}
switch $arch {
    direct  { set generics "$base L2_IMPL=0 L2_LUT_ADDR_W=12 L2_RECIP_W=18 L2_RECIP_FRAC_W=16 L2_LUT_INIT_FILE=\"data/recip_lut_l2_q16.hex\"" }
    clz     { set generics "$base L2_IMPL=2" }
    default { error "unknown arch $arch" }
}

set xdc [file join $run_dir clock.xdc]
set fh [open $xdc w]
puts $fh "create_clock -name pl_clk -period $period \[get_ports clk\]"
puts $fh "set_false_path -from \[get_ports rst\]"
puts $fh "set_false_path -from \[get_ports s_axis_tvalid_async\]"
puts $fh "set_false_path -from \[get_ports {s_axis_tdata\[*\]}\]"
close $fh

create_project -in_memory expc -part $part
set_param general.maxThreads 8
add_files -norecurse $rtl_files
add_files -fileset sources_1 -norecurse $mem_files
add_files -fileset constrs_1 -norecurse $xdc
update_compile_order -fileset sources_1
set_property top top [get_filesets sources_1]
set_property generic $generics [get_filesets sources_1]

if {$flow eq "retime"} {
    synth_design -top top -part $part -mode out_of_context -retiming
    opt_design
    place_design
    phys_opt_design -retime
    route_design
    phys_opt_design -retime
} else {
    synth_design -top top -part $part -mode out_of_context
    opt_design
    place_design
    phys_opt_design
    route_design
}

set util [report_utilization -return_string]
set ufh [open [file join $run_dir util_post_route.rpt] w]; puts $ufh $util; close $ufh
report_timing_summary -file [file join $run_dir timing_post_route.rpt] -delay_type max -max_paths 10

set wns [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1 -nworst 1] 0]]
set fmax [format %.1f [expr {1000.0 / ($period - double($wns))}]]
set met [expr {$wns >= 0 ? 1 : 0}]
set slice_lut NA
regexp -line {^\|\s*(?:Slice|CLB) LUTs\*?\s*\|\s*([0-9]+)} $util -> slice_lut
set lut [count {IS_PRIMITIVE && REF_NAME =~ LUT*}]
set ff  [count {IS_PRIMITIVE && (REF_NAME =~ FD* || REF_NAME =~ LD*)}]
set dsp [count {IS_PRIMITIVE && REF_NAME =~ DSP48*}]
set r18 [count {IS_PRIMITIVE && REF_NAME =~ RAMB18*}]
set r36 [count {IS_PRIMITIVE && REF_NAME =~ RAMB36*}]
set b18 [expr {$r18 + 2*$r36}]

set csv [file join $out_root metrics.csv]
set new [expr {![file exists $csv]}]
set ch [open $csv a]
if {$new} { puts $ch "point,part,arch,flow,period_ns,wns_ns,fmax_est_mhz,timing_met,slice_lut,lut_prim,ff_prim,dsp,ramb18,ramb36,bram18_equiv" }
puts $ch "$point,$part,$arch,$flow,$period,$wns,$fmax,$met,$slice_lut,$lut,$ff,$dsp,$r18,$r36,$b18"
close $ch
puts "EXPC $point: WNS=$wns Fmax~$fmax met=$met LUT=$lut FF=$ff DSP=$dsp BRAM18=$b18"
