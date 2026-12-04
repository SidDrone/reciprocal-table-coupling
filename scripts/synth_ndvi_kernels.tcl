#
# synth_ndvi_kernels.tcl -- EXP-105: the NDVI kernels of rtl/ndvi_kernels.v, one per exponent
# placement, routed out of context at 125 MHz in the default flow on a given part, with the same
# counting as synth_l2_alt_kernels.tcl. A point whose table cannot be placed (the table is
# ram_style "block") is recorded as fit = 0 instead of aborting the run.
#
# Usage (from the repo root):
#   vivado -mode batch -source scripts/synth_ndvi_kernels.tcl -tclargs <part> [point ...]
# Output: synth_out/ndvi_kernels/metrics.csv (rows appended; part column), per-point reports
# and funcsim netlists in synth_out/ndvi_kernels/<part>/<point>/.
#

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]
set part       [lindex $argv 0]
set only       [lrange $argv 1 end]
set out_root   [file join $repo_root synth_out ndvi_kernels]
file mkdir [file join $out_root $part]
cd $repo_root
set_msg_config -id {Route 35-198} -suppress

proc count {expr} {
    if {[catch {llength [get_cells -hier -filter $expr]} r]} { return 0 }
    return $r
}

set srcs [list rtl/ndvi_kernels.v rtl/recip_lut.v rtl/recip_lut_dist.v]
set points [list \
    ndvi_shared_w13    [list ndvi_shared_kernel data/recip_lut_l2_w13_q1_17.hex {ADDR_W=13 RECIP_W=18 RECIP_FRAC_W=17 INIT_FILE="data/recip_lut_l2_w13_q1_17.hex"}] \
    ndvi_shared_w14    [list ndvi_shared_kernel data/recip_lut_l2_w14_q1_18.hex {ADDR_W=14 RECIP_W=19 RECIP_FRAC_W=18 INIT_FILE="data/recip_lut_l2_w14_q1_18.hex"}] \
    ndvi_stored_w13_m6 [list ndvi_stored_kernel data/recip_lut_l2_ss_w13_m6_h.hex {ADDR_W=13 MANT_W=6 INIT_FILE="data/recip_lut_l2_ss_w13_m6_h.hex"}] \
    ndvi_stored_w14_m6 [list ndvi_stored_kernel data/recip_lut_l2_ss_w14_m6_h.hex {ADDR_W=14 MANT_W=6 INIT_FILE="data/recip_lut_l2_ss_w14_m6_h.hex"}] \
    ndvi_stored_w14_m7 [list ndvi_stored_kernel data/recip_lut_l2_ss_w14_m7_h.hex {ADDR_W=14 MANT_W=7 INIT_FILE="data/recip_lut_l2_ss_w14_m7_h.hex"}] \
    ndvi_clz           [list ndvi_clz_kernel    data/recip_lut_l2_clz.hex {SPLIT=0}] \
    ndvi_clz6          [list ndvi_clz_kernel    data/recip_lut_l2_clz.hex {SPLIT=1}] \
]

set csv [file join $out_root metrics.csv]
if {![file exists $csv]} {
    set ch [open $csv w]
    puts $ch "part,point,top,fit,wns_ns,est_fmax_mhz,timing_met,slice_lut,lut_prim,ff_prim,dsp,ramb18,ramb36,bram18_equiv,note"
    close $ch
}

foreach {point spec} $points {
    if {[llength $only] > 0 && [lsearch -exact $only $point] < 0} { continue }
    lassign $spec top_name mem generics
    set run_dir [file join $out_root $part $point]
    file delete -force $run_dir; file mkdir $run_dir
    set xdc [file join $run_dir clock_125.xdc]
    set fh [open $xdc w]
    puts $fh "create_clock -name pl_clk -period 8.000 \[get_ports clk\]"
    puts $fh "set_false_path -from \[get_ports rst\]"
    close $fh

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
        puts "  $part $point: SYNTHESIS FAILED: $msg"
        close_project
        continue
    }
    set r18 [count {IS_PRIMITIVE && REF_NAME =~ RAMB18*}]
    set r36 [count {IS_PRIMITIVE && REF_NAME =~ RAMB36*}]
    set b18 [expr {$r18 + 2*$r36}]
    set syn_util [report_utilization -return_string]
    set ufh [open [file join $run_dir util_post_synth.rpt] w]; puts $ufh $syn_util; close $ufh

    if {[catch {opt_design; place_design; phys_opt_design; route_design} err]} {
        set msg [string map {"," ";" "\n" " "} [string range $err 0 160]]
        set ch [open $csv a]
        puts $ch "$part,$point,$top_name,0,NA,NA,0,NA,NA,NA,NA,$r18,$r36,$b18,does not fit: $msg"
        close $ch
        puts "  $part $point: DOES NOT FIT (BRAM18 needed $b18): $msg"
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
puts "\nNDVI kernel synthesis complete on $part. Rows in: $csv"
