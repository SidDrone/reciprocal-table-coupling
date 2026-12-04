#
# synth_l2_divgen_sweep.tcl -- Vendor divider IP baseline for the L2 kernel
#
# Usage:
#   vivado -mode batch -source scripts/synth_l2_divgen_sweep.tcl
#   vivado -mode batch -source scripts/synth_l2_divgen_sweep.tcl -tclargs quick
#   vivado -mode batch -source scripts/synth_l2_divgen_sweep.tcl -tclargs fill
#     (fill: latencies 13-15 between the last failing and first closing
#      points of the main sweep; appends to metrics.csv, no reference row)
#   vivado -mode batch -source scripts/synth_l2_divgen_sweep.tcl -tclargs hrint
#     (hrint, Phase-2 item A3: High_Radix in the integer formulation, the same
#      contract as the valid r2_int rows; appends. Timing, latency and
#      resources only: the wrapper ignores tready, which is valid for Radix2
#      but not for High_Radix (one input per ~3 cycles, EXP-082), so these
#      rows carry no functional check.)
#
# TCAS-II experiment B (paper/tcas2/tcas2_submission_plan.md). Routes the
# matching-scope L2 kernel (rtl/feature_unit_l2_divgen_kernel.v) with the
# Xilinx Divider Generator (div_gen v5.1) at a sweep of pipeline latencies,
# on xc7z020 at 125 MHz, through the same OOC flow as
# synth_l2_kernel_compare.tcl. The adopted LUT kernel (feature_unit_l2_kernel)
# is re-routed in the same run as the reference row.
#
# The question is the strongest IP baseline: the minimum latency at which
# each div_gen algorithm still closes 125 MHz, plus its resources, against
# the 5-cycle LUT path. Automatic latency (the IP default) is included for
# context.
#
# Output: synth_out/l2_divgen_sweep/<point>/ reports + metrics.csv
#

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]
set out_root   [file join $repo_root synth_out l2_divgen_sweep]
set part       xc7z020clg400-1
set quick      [expr {[lsearch $argv quick] >= 0}]
set fill       [expr {[lsearch $argv fill] >= 0}]
set hrint      [expr {[lsearch $argv hrint] >= 0}]

# tag -> {algorithm dividend_w divisor_w remainder_type fractional_w frac_mode latencies}
# Latency "auto" = IP default (Automatic). Ranges probed 2026-10-13:
# Radix2 Manual 1..32, High_Radix (14-bit frac) Manual 4..25.
set configs [dict create \
    r2_int  [list Radix2     28 15 Remainder  0  0 {2 3 4 6 8 10 12 16 20 24 auto}] \
    r2_frac [list Radix2     14 15 Fractional 14 1 {2 3 4 6 8 10 12 16 20 24 auto}] \
    hr_frac [list High_Radix 14 15 Fractional 14 1 {4 5 6 7 8 10 12 16 20 auto}] \
]
if {$hrint} {
    set fill 1
    set configs [dict create         hr_int  [list High_Radix 28 15 Remainder  0  0 {12 14 16 18 20 auto}]     ]
} elseif {$fill} {
    set configs [dict create \
        r2_int  [list Radix2     28 15 Remainder  0  0 {13 14 15}] \
        r2_frac [list Radix2     14 15 Fractional 14 1 {13 14 15}] \
        hr_frac [list High_Radix 14 15 Fractional 14 1 {13 14 15}] \
    ]
} elseif {$quick} {
    set configs [dict create \
        r2_int  [list Radix2     28 15 Remainder  0  0 {4 auto}] \
        hr_frac [list High_Radix 14 15 Fractional 14 1 {6}] \
    ]
}

proc bytepad {w} { return [expr {(($w + 7) / 8) * 8}] }

# m_axis_dout_tdata layout, from the funcsim netlists (2026-10-13):
#   Radix2:     {quotient padded to a byte, remainder/fraction padded to a byte}
#   High_Radix: {quotient, fraction} packed contiguously, padded once as a whole
# Returns {low_field_w dout_w}: the quotient starts at bit low_field_w.
proc dout_layout {alg rt dw vw fw} {
    if {$alg eq "High_Radix"} {
        set lw [expr {$rt eq "Remainder" ? $vw : $fw}]
        return [list $lw [bytepad [expr {$dw + $lw}]]]
    }
    set low [bytepad [expr {$rt eq "Remainder" ? $vw : $fw}]]
    return [list $low [expr {[bytepad $dw] + $low}]]
}

proc util_count {rpt pattern} {
    if {[regexp -line "^\\|\\s*${pattern}\\s*\\|\\s*(\[0-9.\]+)" $rpt -> n]} { return $n }
    return NA
}

proc route_and_report {run_dir top} {
    synth_design -top $top -part [get_property PART [current_project]] -mode out_of_context
    report_utilization -file [file join $run_dir util_post_synth.rpt]
    opt_design
    place_design
    phys_opt_design
    route_design
    set util [report_utilization -return_string]
    set fh [open [file join $run_dir util_post_route.rpt] w]; puts $fh $util; close $fh
    report_timing_summary -file [file join $run_dir timing_post_route.rpt] -delay_type max -max_paths 25
    report_route_status -file [file join $run_dir route_status.rpt]

    set wns NA
    set paths [get_timing_paths -setup -max_paths 1 -nworst 1]
    if {[llength $paths] > 0} { set wns [get_property SLACK [lindex $paths 0]] }
    set fmax NA
    if {$wns ne "NA"} { set fmax [format %.1f [expr {1000.0 / (8.000 - double($wns))}]] }

    return [list \
        [util_count $util "Slice LUTs\\*?"] \
        [util_count $util "Slice Registers"] \
        [util_count $util "DSPs"] \
        [util_count $util "Block RAM Tile"] \
        $wns $fmax]
}

proc write_xdc {run_dir} {
    set xdc [file join $run_dir clock_125.xdc]
    set fh [open $xdc w]
    puts $fh "create_clock -name kernel_clk -period 8.000 \[get_ports clk\]"
    puts $fh "set_false_path -from \[get_ports rst\]"
    close $fh
    return $xdc
}

file mkdir $out_root
cd $repo_root
set done_points {}
if {$fill} {
    # Resumable: skip points already recorded.
    set fh [open [file join $out_root metrics.csv] r]
    foreach line [split [read $fh] "\n"] { lappend done_points [lindex [split $line ,] 0] }
    close $fh
    set csv [open [file join $out_root metrics.csv] a]
} else {
    set csv [open [file join $out_root metrics.csv] w]
    puts $csv "point,algorithm,formulation,ip_latency,kernel_latency_cycles,kernel_latency_ns,lut,ff,dsp,bram_tiles,wns_ns,fmax_mhz,closes_125"
}
flush $csv

# --- reference: adopted reciprocal-LUT kernel (5 cycles) ---------------------
if {!$fill} {
set run_dir [file join $out_root ref_lut_kernel]
file delete -force $run_dir; file mkdir $run_dir
create_project -in_memory ref -part $part
add_files -norecurse [list [file join $repo_root rtl feature_unit_l2_kernel.v] \
                           [file join $repo_root rtl feature_unit_l2.v] \
                           [file join $repo_root rtl recip_lut.v]]
add_files -norecurse [file join $repo_root data recip_lut.hex]
add_files -fileset constrs_1 -norecurse [write_xdc $run_dir]
lassign [route_and_report $run_dir feature_unit_l2_kernel] lut ff dsp bram wns fmax
puts $csv "ref_lut_kernel,reciprocal_lut,lut12_mult,NA,5,40,$lut,$ff,$dsp,$bram,$wns,$fmax,[expr {$wns ne {NA} && $wns >= 0}]"
flush $csv
close_project
}

# --- div_gen sweep ------------------------------------------------------------
dict for {tag cfg} $configs {
    lassign $cfg alg dw vw rt fw frac_mode lats
    foreach L $lats {
        set point "${tag}_L$L"
        if {[lsearch -exact $done_points $point] >= 0} { puts "skip $point (done)"; continue }
        set run_dir [file join $out_root $point]
        file delete -force $run_dir; file mkdir $run_dir
        puts "\n=== POINT: $point ==="

        create_project -in_memory $point -part $part
        set_property target_language Verilog [current_project]
        set ip_dir [file join $run_dir ip]
        file mkdir $ip_dir
        create_ip -name div_gen -vendor xilinx.com -library ip -module_name DIV_IP -dir $ip_dir
        set ip [get_ips DIV_IP]
        set d [list CONFIG.algorithm_type $alg CONFIG.dividend_and_quotient_width $dw \
                    CONFIG.divisor_width $vw CONFIG.operand_sign Signed \
                    CONFIG.remainder_type $rt CONFIG.FlowControl NonBlocking \
                    CONFIG.OptimizeGoal Performance CONFIG.clocks_per_division 1]
        if {$fw > 0} { lappend d CONFIG.fractional_width $fw }
        if {$L eq "auto"} {
            lappend d CONFIG.latency_configuration Automatic
        } else {
            lappend d CONFIG.latency_configuration Manual CONFIG.latency $L
        }
        set_property -dict $d $ip
        set ip_lat [get_property CONFIG.latency $ip]
        lassign [dout_layout $alg $rt $dw $vw [get_property CONFIG.fractional_width $ip]] low_w dout_w

        set xci [get_files -of_objects [get_filesets sources_1] *.xci]
        set_property generate_synth_checkpoint false $xci
        generate_target all $xci

        # Cross-check the assumed dout layout against the generated wrapper.
        set gen_w NA
        foreach f [glob -nocomplain -directory [file join $ip_dir DIV_IP] -types f -tails *.v *.vhd synth/*.v synth/*.vhd] {
            set fh [open [file join $ip_dir DIV_IP $f] r]; set src [read $fh]; close $fh
            if {[regexp {m_axis_dout_tdata[^;]*?\[\s*(\d+)\s*:\s*0\s*\]} $src -> hi] ||
                [regexp {\[\s*(\d+)\s*:\s*0\s*\]\s*m_axis_dout_tdata} $src -> hi] ||
                [regexp -nocase {m_axis_dout_tdata\s*:\s*out\s+std_logic_vector\s*\(\s*(\d+)\s+downto\s+0\s*\)} $src -> hi]} {
                set gen_w [expr {$hi + 1}]; break
            }
        }
        if {$gen_w ne "NA" && $gen_w != $dout_w} {
            error "$point: dout width $gen_w from IP, layout assumed $dout_w"
        }
        puts "$point: ip_latency=$ip_lat dout_w=$dout_w (ip says $gen_w)"

        add_files -norecurse [file join $repo_root rtl feature_unit_l2_divgen_kernel.v]
        add_files -fileset constrs_1 -norecurse [write_xdc $run_dir]
        set_property generic [list FRAC_MODE=$frac_mode DIVIDEND_W=$dw DIVISOR_W=$vw \
            FRAC_W=[expr {$fw > 0 ? $fw : 14}] LOW_FIELD_W=$low_w DOUT_W=$dout_w \
            DIVIDEND_TW=[bytepad $dw] DIVISOR_TW=[bytepad $vw]] [get_filesets sources_1]

        if {[catch {lassign [route_and_report $run_dir feature_unit_l2_divgen_kernel] lut ff dsp bram wns fmax} err]} {
            puts "POINT FAILED $point: $err"
            puts $csv "$point,$alg,[expr {$frac_mode ? {frac} : {int_shift14}}],$ip_lat,NA,NA,NA,NA,NA,NA,NA,NA,FAILED"
        } else {
            set k_lat [expr {$ip_lat + 3}]
            puts $csv "$point,$alg,[expr {$frac_mode ? {frac} : {int_shift14}}],$ip_lat,$k_lat,[expr {$k_lat * 8}],$lut,$ff,$dsp,$bram,$wns,$fmax,[expr {$wns ne {NA} && $wns >= 0}]"
        }
        flush $csv
        close_project
        file delete -force $ip_dir
    }
}
close $csv
puts "div_gen sweep complete: [file join $out_root metrics.csv]"
