#
# synth_l2_alt_kernels.tcl -- Kernel-scope CLZ and hand-written-divider L2 paths for
# the TCAS-II comparison table, routed through the same OOC flow, clock and counting
# as synth_l2_entrywidth.tcl's kernel points (xc7z020-1, 8.000 ns, default flow).
#
# Usage (from the repo root):
#   vivado -mode batch -source scripts/synth_l2_alt_kernels.tcl
#   vivado -mode batch -source scripts/synth_l2_alt_kernels.tcl -tclargs kernel_ss
# With point names as arguments, only those points run and their rows are appended
# to metrics.csv (existing rows are kept).
#
# kernel_ss (added for the design map): the stored-shift direct table
# (rtl/feature_unit_l2_ss.v), same 4096 x 18 BRAM as the adopted Q2.16 kernel.
# Every point also writes its post-route funcsim netlist (scripts/sim_l2_ss_exact.sh).
#
# Output: synth_out/l2_alt_kernels/metrics.csv (+ per-point reports). Same columns as
# synth_out/l2_entrywidth/metrics.csv, plus the Slice LUT count from the report.
#

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]
set out_root   [file join $repo_root synth_out l2_alt_kernels]
set part       xc7z020clg400-1

file mkdir $out_root
cd $repo_root
set_msg_config -id {Route 35-198} -suppress

proc count {expr} {
    if {[catch {llength [get_cells -hier -filter $expr]} r]} { return 0 }
    return $r
}

set points [list \
    kernel_clz [list feature_unit_l2_clz_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_clz.v rtl/recip_lut_dist.v] [list data/recip_lut_l2_clz.hex]] \
    kernel_div [list feature_unit_l2_div_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_div.v] {}] \
    kernel_ss  [list feature_unit_l2_ss_kernel  [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss.hex]] \
    kernel_clz6 [list feature_unit_l2_clz_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_clz.v rtl/recip_lut_dist.v] [list data/recip_lut_l2_clz.hex] {SPLIT_S3=1}]     kernel_ss6 [list feature_unit_l2_ss_kernel  [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss.hex] {SPLIT_S5=1}] \
    kernel_ss_w13 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w13.hex] {ADDR_W=13 INIT_FILE="data/recip_lut_l2_ss_w13.hex"}] \
    kernel_ss_m5 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_m5.hex] {MANT_W=5 INIT_FILE="data/recip_lut_l2_ss_m5.hex"}]     kernel_ss_m6 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_m6.hex] {MANT_W=6 INIT_FILE="data/recip_lut_l2_ss_m6.hex"}]     kernel_direct_w14 [list feature_unit_l2_kernel [list rtl/feature_unit_l2_kernel.v rtl/feature_unit_l2.v rtl/recip_lut.v] [list data/recip_lut_l2_w14_q18.hex] {ADDR_W=14 RECIP_W=20 RECIP_FRAC_W=18 INIT_FILE="data/recip_lut_l2_w14_q18.hex"}]     kernel_ss_w14_m5 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w14_m5.hex] {ADDR_W=14 MANT_W=5 INIT_FILE="data/recip_lut_l2_ss_w14_m5.hex"}]     kernel_ss_w13_m5 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w13_m5.hex] {ADDR_W=13 MANT_W=5 INIT_FILE="data/recip_lut_l2_ss_w13_m5.hex"}]     kernel_direct_w13 [list feature_unit_l2_kernel [list rtl/feature_unit_l2_kernel.v rtl/feature_unit_l2.v rtl/recip_lut.v] [list data/recip_lut_l2_w13_q17.hex] {ADDR_W=13 RECIP_W=19 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_w13_q17.hex"}] \
    kernel_ss_w13_m6 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w13_m6.hex] {ADDR_W=13 MANT_W=6 INIT_FILE="data/recip_lut_l2_ss_w13_m6.hex"}] \
    kernel_ss_w13_m7 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w13_m7.hex] {ADDR_W=13 MANT_W=7 INIT_FILE="data/recip_lut_l2_ss_w13_m7.hex"}] \
    kernel_ss_w13_m8 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w13_m8.hex] {ADDR_W=13 MANT_W=8 INIT_FILE="data/recip_lut_l2_ss_w13_m8.hex"}] \
    kernel_ss_w14_m6 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w14_m6.hex] {ADDR_W=14 MANT_W=6 INIT_FILE="data/recip_lut_l2_ss_w14_m6.hex"}] \
    kernel_ss_w14_m7 [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w14_m7.hex] {ADDR_W=14 MANT_W=7 INIT_FILE="data/recip_lut_l2_ss_w14_m7.hex"}] \
    kernel_direct_q1_17 [list feature_unit_l2_kernel [list rtl/feature_unit_l2_kernel.v rtl/feature_unit_l2.v rtl/recip_lut.v] [list data/recip_lut_l2_q1_17.hex] {ADDR_W=12 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_q1_17.hex"}] \
    kernel_direct_w13_q1_17 [list feature_unit_l2_kernel [list rtl/feature_unit_l2_kernel.v rtl/feature_unit_l2.v rtl/recip_lut.v] [list data/recip_lut_l2_w13_q1_17.hex] {ADDR_W=13 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_w13_q1_17.hex"}] \
    kernel_direct_w14_q1_18 [list feature_unit_l2_kernel [list rtl/feature_unit_l2_kernel.v rtl/feature_unit_l2.v rtl/recip_lut.v] [list data/recip_lut_l2_w14_q1_18.hex] {ADDR_W=14 RECIP_W=19 RECIP_FRAC_W=18 INIT_FILE="data/recip_lut_l2_w14_q1_18.hex"}] \
    kernel_direct_w14_q1_17 [list feature_unit_l2_kernel [list rtl/feature_unit_l2_kernel.v rtl/feature_unit_l2.v rtl/recip_lut.v] [list data/recip_lut_l2_w14_q1_17.hex] {ADDR_W=14 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_w14_q1_17.hex"}] \
    kernel_ss_m6_h [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_m6_h.hex] {ADDR_W=12 MANT_W=6 HIDDEN=1 INIT_FILE="data/recip_lut_l2_ss_m6_h.hex"}] \
    kernel_ss_m7_h [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_m7_h.hex] {ADDR_W=12 MANT_W=7 HIDDEN=1 INIT_FILE="data/recip_lut_l2_ss_m7_h.hex"}] \
    kernel_ss_w13_m5_h [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w13_m5_h.hex] {ADDR_W=13 MANT_W=5 HIDDEN=1 INIT_FILE="data/recip_lut_l2_ss_w13_m5_h.hex"}] \
    kernel_ss_w13_m6_h [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w13_m6_h.hex] {ADDR_W=13 MANT_W=6 HIDDEN=1 INIT_FILE="data/recip_lut_l2_ss_w13_m6_h.hex"}] \
    kernel_ss_w13_m7_h [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w13_m7_h.hex] {ADDR_W=13 MANT_W=7 HIDDEN=1 INIT_FILE="data/recip_lut_l2_ss_w13_m7_h.hex"}] \
    kernel_ss_w13_m8_h [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w13_m8_h.hex] {ADDR_W=13 MANT_W=8 HIDDEN=1 INIT_FILE="data/recip_lut_l2_ss_w13_m8_h.hex"}] \
    kernel_ss_w14_m5_h [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w14_m5_h.hex] {ADDR_W=14 MANT_W=5 HIDDEN=1 INIT_FILE="data/recip_lut_l2_ss_w14_m5_h.hex"}] \
    kernel_ss_w14_m6_h [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w14_m6_h.hex] {ADDR_W=14 MANT_W=6 HIDDEN=1 INIT_FILE="data/recip_lut_l2_ss_w14_m6_h.hex"}] \
    kernel_ss_w14_m7_h [list feature_unit_l2_ss_kernel [list rtl/feature_unit_l2_alt_kernels.v rtl/feature_unit_l2_ss.v rtl/recip_lut.v] [list data/recip_lut_l2_ss_w14_m7_h.hex] {ADDR_W=14 MANT_W=7 HIDDEN=1 INIT_FILE="data/recip_lut_l2_ss_w14_m7_h.hex"}] \
]
# EXP-104: kernel_direct_*q1_* = shared tables in f+1 bits (Q1.f); kernel_ss*_h = stored tables
# with the mantissa's leading 1 hidden (HIDDEN=1, (m+3)-bit word).
# EXP-095 design-map points (optional 4th element = generics): kernel_ss6 = stored-shift
# with saturation in a sixth stage; kernel_ss_w13 / kernel_direct_w13 = stored-shift vs the
# shared-point table at w = 13, delta = 3.1% (19-bit entries cross the 18-bit BRAM word);
# kernel_direct_w14 / kernel_ss_w14_m5 = the NDVI range (w = 14) at equal delta = 3.1% (EXP-099).
# kernel_ss_m6 = stored-shift, 10-bit word: equal in-range MAE to the adopted table on AAPL (EXP-098).
# kernel_ss_w13_m5 = stored-shift at the SAME delta (5-bit mantissa, 9-bit word).
# kernel_ss_w13_m6..8 / kernel_ss_w14_m6..7 = stored-shift at equal MEAN entry error to the shared
# table on the NDVI scenes (m = ceil of EXP-101 m-tilde at f = 17 / 18; EXP-103).

set csv [file join $out_root metrics.csv]
if {[llength $argv] == 0} {
    set ch [open $csv w]
    puts $ch "point,top,wns_ns,est_fmax_mhz,timing_met,slice_lut,lut_prim,ff_prim,dsp,ramb18,ramb36,bram18_equiv"
    close $ch
}

foreach {point spec} $points {
    if {[llength $argv] > 0 && [lsearch -exact $argv $point] < 0} { continue }
    lassign $spec top_name srcs mems generics
    set run_dir [file join $out_root $point]
    file delete -force $run_dir; file mkdir $run_dir
    set xdc [file join $run_dir clock_125.xdc]
    set fh [open $xdc w]
    puts $fh "create_clock -name pl_clk -period 8.000 \[get_ports clk\]"
    puts $fh "set_false_path -from \[get_ports rst\]"
    close $fh

    create_project -in_memory $point -part $part
    set_param general.maxThreads 8
    foreach s $srcs { add_files -norecurse [file join $repo_root $s] }
    foreach m $mems { add_files -fileset sources_1 -norecurse [file join $repo_root $m] }
    add_files -fileset constrs_1 -norecurse $xdc
    update_compile_order -fileset sources_1
    set_property top $top_name [get_filesets sources_1]
    if {$generics ne ""} { set_property generic $generics [get_filesets sources_1] }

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
    puts "  $point: SliceLUT=$slice_lut FF=$ff DSP=$dsp BRAM18=$b18 WNS=$wns Fmax=$fmax met=$met"
    close_project
}
puts "\nAlt-kernel synthesis complete. Rows in: $csv"
