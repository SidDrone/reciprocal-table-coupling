#
# synth_l2_seg_kernels.tcl -- Kernel-scope routed points for the segmented reciprocal
# table (rtl/feature_unit_l2_seg.v: exponent derived from the address), through the
# same OOC flow, clock and counting as the other kernel rows of Table II
# (synth_l2_alt_kernels.tcl): xc7z020-1, 8.000 ns, default flow.
#
# SECOND RUN. Tables are Q1.17 in 18 bits (the rule's format since EXP-104), and both
# shifts in the RTL are constant per-segment muxes. The first run
# (synth_out/l2_seg_kernels, Q2.16 tables) computed the numerator shift amount
# arithmetically; Vivado built a 32-bit subtractor for it and that path set the slack
# of three points (+1.2 ns). Outputs of this run go to synth_out/l2_seg_q17/.
#
# Usage (from the repo root):
#   python scripts/gen_l2_seg_vectors.py --write-tables     ;# m = 10 / 11 Q1.17 tables
#   vivado -mode batch -source scripts/synth_l2_seg_kernels.tcl
#
# Points:
#   kernel_direct_q1_17  feature_unit_l2_kernel, the rule's shared-exponent table.
#                REPRODUCTION CHECK: must match synth_out/l2_alt_kernels/metrics.csv
#                (WNS +2.266 ns, 102 slice LUT, 165 LUT prim, 46 FF, 1 DSP, 2 RAMB36).
#   seg_m12_g2   the rule's 4096 x 18 table, clamp replaced by one 2-bit shift
#   seg_m11_g3   2048 x 18, two segments   (delta 0.77%: half the rule row's, half its BRAM)
#   seg_m11_g1   2048 x 18, four segments
#   seg_m10_g4   1024 x 18, two segments   (delta 1.47%: the rule row's, one RAMB18)
#   seg_m10_g2   1024 x 18, three segments (delta 0.46%: CLZ's worst case, one RAMB18)
#   ctl_m10_g4_q16  control: rewritten RTL, first run's Q2.16 m = 10 table (EXP-107)
#
# Also writes synth_out/l2_seg_q17/path_classes.csv: worst slack and start point to the
# DSP A inputs, DSP B inputs and BRAM address pins, after route_design (reporting only).
#
# Output: synth_out/l2_seg_q17/metrics.csv + per-point reports and funcsim netlists
# (same columns as synth_out/l2_alt_kernels/metrics.csv).
#

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]
set out_root   [file join $repo_root synth_out l2_seg_q17]
set part       xc7z020clg400-1

file mkdir $out_root
cd $repo_root
set_msg_config -id {Route 35-198} -suppress

proc count {expr} {
    if {[catch {llength [get_cells -hier -filter $expr]} r]} { return 0 }
    return $r
}

set direct_rtl [list rtl/feature_unit_l2_kernel.v rtl/feature_unit_l2.v rtl/recip_lut.v]
set seg_rtl    [list rtl/feature_unit_l2_seg_kernel.v rtl/feature_unit_l2_seg.v rtl/recip_lut.v]
set mem_files  [list data/recip_lut_l2_q1_17.hex data/recip_lut_l2_seg_m11_q1_17.hex data/recip_lut_l2_seg_m10_q1_17.hex]

foreach m $mem_files {
    if {![file exists [file join $repo_root $m]]} {
        error "$m is missing: run 'python scripts/gen_l2_seg_vectors.py --write-tables' first"
    }
}

# point -> {top-module sources generics}
set points [list \
    kernel_direct_q1_17 [list feature_unit_l2_kernel $direct_rtl {ADDR_W=12 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_q1_17.hex"}] \
    seg_m12_g2 [list feature_unit_l2_seg_kernel $seg_rtl {M=12 G=2 NSEG=2 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_q1_17.hex"}] \
    seg_m11_g3 [list feature_unit_l2_seg_kernel $seg_rtl {M=11 G=3 NSEG=2 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_seg_m11_q1_17.hex"}] \
    seg_m11_g1 [list feature_unit_l2_seg_kernel $seg_rtl {M=11 G=1 NSEG=4 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_seg_m11_q1_17.hex"}] \
    seg_m10_g4 [list feature_unit_l2_seg_kernel $seg_rtl {M=10 G=4 NSEG=2 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_seg_m10_q1_17.hex"}] \
    seg_m10_g2 [list feature_unit_l2_seg_kernel $seg_rtl {M=10 G=2 NSEG=3 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_seg_m10_q1_17.hex"}] \
    ctl_m10_g4_q16 [list feature_unit_l2_seg_kernel $seg_rtl {M=10 G=4 NSEG=2 RECIP_W=18 RECIP_FRAC_W=16 INIT_FILE="data/recip_lut_l2_seg_m10_q16.hex"}] \
]
# ctl_m10_g4_q16 (EXP-107 control): the rewritten RTL with the first run's Q2.16 table, so the
# slack change against synth_out/l2_seg_kernels/seg_m10_g4 is the recoding alone.
lappend mem_files data/recip_lut_l2_seg_m10_q16.hex

# Worst setup slack and start point per endpoint class (reporting only, after route_design):
# DSP A / B data inputs and BRAM address pins.
proc worst_to {pins} {
    if {[llength $pins] == 0} { return [list NA NA] }
    set p [lindex [get_timing_paths -setup -max_paths 1 -nworst 1 -to $pins] 0]
    if {$p eq ""} { return [list NA NA] }
    return [list [get_property SLACK $p] [get_property STARTPOINT_PIN $p]]
}
set pcsv [file join $out_root path_classes.csv]
set ch [open $pcsv w]
puts $ch "point,wns_ns,dsp_a_slack,dsp_a_from,dsp_b_slack,dsp_b_from,bram_addr_slack,bram_addr_from"
close $ch

set csv [file join $out_root metrics.csv]
set ch [open $csv w]
puts $ch "point,top,wns_ns,est_fmax_mhz,timing_met,slice_lut,lut_prim,ff_prim,dsp,ramb18,ramb36,bram18_equiv"
close $ch

foreach {point spec} $points {
    lassign $spec top_name srcs generics
    set run_dir [file join $out_root $point]
    file delete -force $run_dir; file mkdir $run_dir
    set xdc [file join $run_dir clock_125.xdc]
    set fh [open $xdc w]
    puts $fh "create_clock -name pl_clk -period 8.000 \[get_ports clk\]"
    puts $fh "set_false_path -from \[get_ports rst\]"
    close $fh

    puts "\n=== $point ($top_name) @ 125 MHz: $generics ==="
    create_project -in_memory $point -part $part
    set_param general.maxThreads 8
    foreach s $srcs { add_files -norecurse [file join $repo_root $s] }
    foreach m $mem_files { add_files -fileset sources_1 -norecurse [file join $repo_root $m] }
    add_files -fileset constrs_1 -norecurse $xdc
    update_compile_order -fileset sources_1
    set_property top $top_name [get_filesets sources_1]
    set_property generic $generics [get_filesets sources_1]

    synth_design -top $top_name -part $part -mode out_of_context
    opt_design
    place_design
    phys_opt_design
    route_design

    set util [report_utilization -return_string]
    set ufh [open [file join $run_dir util_post_route.rpt] w]; puts $ufh $util; close $ufh
    report_timing_summary -file [file join $run_dir timing_post_route.rpt] -delay_type max -max_paths 10
    write_verilog -force -mode funcsim [file join $run_dir netlist_funcsim.v]

    set wns [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1 -nworst 1] 0]]
    set fmax [format %.1f [expr {1000.0 / (8.000 - double($wns))}]]
    set met [expr {$wns >= 0 ? 1 : 0}]
    set slice_lut NA
    regexp -line {^\|\s*Slice LUTs\*?\s*\|\s*([0-9]+)} $util -> slice_lut
    set lut [count {IS_PRIMITIVE && REF_NAME =~ LUT*}]
    set ff  [count {IS_PRIMITIVE && (REF_NAME =~ FD* || REF_NAME =~ LD*)}]
    set dsp [count {IS_PRIMITIVE && REF_NAME =~ DSP48*}]
    set r18 [count {IS_PRIMITIVE && REF_NAME =~ RAMB18*}]
    set r36 [count {IS_PRIMITIVE && REF_NAME =~ RAMB36*}]
    set b18 [expr {$r18 + 2*$r36}]

    set ch [open $csv a]
    puts $ch "$point,$top_name,$wns,$fmax,$met,$slice_lut,$lut,$ff,$dsp,$r18,$r36,$b18"
    close $ch
    puts "  $point: SliceLUT=$slice_lut FF=$ff DSP=$dsp BRAM18=$b18 WNS=$wns ns Fmax=$fmax MHz met=$met"

    set dsp_cells  [get_cells -hier -filter {IS_PRIMITIVE && REF_NAME =~ DSP48*}]
    set bram_cells [get_cells -hier -filter {IS_PRIMITIVE && REF_NAME =~ RAMB*}]
    lassign [worst_to [get_pins -quiet -of_objects $dsp_cells -filter {REF_PIN_NAME =~ A[*]}]] sa fa
    lassign [worst_to [get_pins -quiet -of_objects $dsp_cells -filter {REF_PIN_NAME =~ B[*]}]] sb fb
    lassign [worst_to [get_pins -quiet -of_objects $bram_cells -filter {REF_PIN_NAME =~ ADDR*}]] sr fr
    set ch [open $pcsv a]
    puts $ch "$point,$wns,$sa,$fa,$sb,$fb,$sr,$fr"
    close $ch
    close_project
}

puts "\nSegmented-kernel synthesis complete. Rows in: $csv"
puts "Check first: kernel_direct_q1_17 must reproduce synth_out/l2_alt_kernels/metrics.csv (WNS +2.266, 102 slice LUT, 165 LUT prim, 46 FF, 1 DSP, 2 RAMB36)."
