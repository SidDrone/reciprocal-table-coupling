#
# synth_exp109.tcl -- EXP-109 hardware builds, flow hygiene as fixed in STATUS.md: OOC, 8.000 ns,
# default flow (synth -> opt -> place -> phys_opt -> route), no directives, no seeds, no retiming,
# no constraint changes, one run per point, every point reported. Same counting as
# synth_ndvi_kernels.tcl / synth_l2_seg_kernels.tcl; a point whose table cannot be placed is
# recorded as fit = 0.
#
# Points:
#   ndvi_seg                 segmented NDVI kernel (rtl/ndvi_seg_kernel.v) on xc7z020, xc7s6, xc7s15
#   clz_post                 after-multiply CLZ order-book kernel, 128 x 8 ROM, on xc7z020
#   ref_ndvi_stored_w14_m7   reproduction check, xc7s6: must match synth_out/ndvi_kernels/metrics.csv
#   ref_kernel_direct_q1_17  reproduction check, xc7z020: must match synth_out/l2_seg_q17/metrics.csv
#
# Usage (from the repo root):  vivado -mode batch -source scripts/synth_exp109.tcl [-tclargs point ...]
# Output: synth_out/exp109/metrics.csv, per-run reports and funcsim netlists in
#         synth_out/exp109/<part>/<point>/.
#
set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]
set out_root   [file join $repo_root synth_out exp109]
set only       $argv
file mkdir $out_root
cd $repo_root
set_msg_config -id {Route 35-198} -suppress

proc count {expr} {
    if {[catch {llength [get_cells -hier -filter $expr]} r]} { return 0 }
    return $r
}

set z7  xc7z020clg400-1
set s6  xc7s6cpga196-1
set s15 xc7s15cpga196-1

# point -> {parts top sources memory-file generics}
set points [list \
    ndvi_seg [list [list $z7 $s6 $s15] ndvi_seg_kernel \
        {rtl/ndvi_seg_kernel.v rtl/recip_lut.v} data/recip_lut_l2_seg_m10_q1_17.hex \
        {K=10 G=2 NSEG=5 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_seg_m10_q1_17.hex"}] \
    clz_post [list [list $z7] feature_unit_l2_clz_post_kernel \
        {rtl/feature_unit_l2_clz_post_kernel.v rtl/recip_lut_dist.v} data/recip_lut_l2_clz_post_128x8.hex \
        {MANT_ADDR_W=7 MANT_W=8 INIT_FILE="data/recip_lut_l2_clz_post_128x8.hex"}] \
    ref_ndvi_stored_w14_m7 [list [list $s6] ndvi_stored_kernel \
        {rtl/ndvi_kernels.v rtl/recip_lut.v rtl/recip_lut_dist.v} data/recip_lut_l2_ss_w14_m7_h.hex \
        {ADDR_W=14 MANT_W=7 INIT_FILE="data/recip_lut_l2_ss_w14_m7_h.hex"}] \
    ref_kernel_direct_q1_17 [list [list $z7] feature_unit_l2_kernel \
        {rtl/feature_unit_l2_kernel.v rtl/feature_unit_l2.v rtl/recip_lut.v} data/recip_lut_l2_q1_17.hex \
        {ADDR_W=12 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_q1_17.hex"}] \
]

set csv [file join $out_root metrics.csv]
if {![file exists $csv]} {
    set ch [open $csv w]
    puts $ch "part,point,top,fit,wns_ns,est_fmax_mhz,timing_met,slice_lut,lut_prim,ff_prim,dsp,ramb18,ramb36,bram18_equiv,note"
    close $ch
}

foreach {point spec} $points {
    if {[llength $only] > 0 && [lsearch -exact $only $point] < 0} { continue }
    lassign $spec parts top_name srcs mem generics
    foreach part $parts {
        set run_dir [file join $out_root $part $point]
        file delete -force $run_dir; file mkdir $run_dir
        set xdc [file join $run_dir clock_125.xdc]
        set fh [open $xdc w]
        puts $fh "create_clock -name pl_clk -period 8.000 \[get_ports clk\]"
        puts $fh "set_false_path -from \[get_ports rst\]"
        close $fh

        puts "\n=== $part $point ($top_name) @ 125 MHz: $generics ==="
        create_project -in_memory $point -part $part
        set_param general.maxThreads 8
        foreach s $srcs { add_files -norecurse [file join $repo_root $s] }
        add_files -fileset sources_1 -norecurse [file join $repo_root $mem]
        add_files -fileset constrs_1 -norecurse $xdc
        update_compile_order -fileset sources_1
        set_property top $top_name [get_filesets sources_1]
        set_property generic $generics [get_filesets sources_1]

        if {[catch {synth_design -top $top_name -part $part -mode out_of_context} err]} {
            set msg [string map {"," ";" "\n" " "} [string range $err 0 160]]
            set ch [open $csv a]
            puts $ch "$part,$point,$top_name,0,NA,NA,0,NA,NA,NA,NA,NA,NA,NA,synthesis failed: $msg"
            close $ch
            close_project
            continue
        }
        set r18 [count {IS_PRIMITIVE && REF_NAME =~ RAMB18*}]
        set r36 [count {IS_PRIMITIVE && REF_NAME =~ RAMB36*}]
        set b18 [expr {$r18 + 2*$r36}]
        if {[catch {opt_design; place_design; phys_opt_design; route_design} err]} {
            set msg [string map {"," ";" "\n" " "} [string range $err 0 160]]
            set ch [open $csv a]
            puts $ch "$part,$point,$top_name,0,NA,NA,0,NA,NA,NA,NA,$r18,$r36,$b18,does not fit: $msg"
            close $ch
            close_project
            continue
        }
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
        puts $ch "$part,$point,$top_name,1,$wns,$fmax,$met,$slice_lut,$lut,$ff,$dsp,$r18,$r36,$b18,"
        close $ch
        puts "  $part $point: SliceLUT=$slice_lut FF=$ff DSP=$dsp BRAM18=$b18 WNS=$wns Fmax=$fmax met=$met"
        close_project
    }
}
puts "\nEXP-109 builds complete. Rows in: $csv"
