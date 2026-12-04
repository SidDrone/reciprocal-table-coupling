#
# sim_l2_divgen.tcl -- Functional check of the div_gen L2 kernel (experiment B)
#
# Usage (from the repo root):
#   vivado -mode batch -source scripts/sim_l2_divgen.tcl
#   then: bash scripts/sim_l2_divgen.sh
#
# Synthesizes feature_unit_l2_divgen_kernel at the minimum closing latency of
# each formulation in synth_l2_divgen_sweep.tcl (same IP configuration) and
# writes a post-synthesis funcsim netlist per point. sim_l2_divgen.sh then
# simulates each netlist against exact truncating division
# (tb/tb_feature_unit_l2_divgen_kernel.v). Simulating the netlist checks the
# exact logic that was routed in the sweep, and sidesteps the IP's VHDL-only
# behavioral model.
#
# Output: sim_out/tb_feature_unit_l2_divgen_kernel/<point>/
#

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]
set out_root   [file join $repo_root sim_out tb_feature_unit_l2_divgen_kernel]
set part       xc7z020clg400-1

proc bytepad {w} { return [expr {(($w + 7) / 8) * 8}] }

# m_axis_dout_tdata layout, from the funcsim netlists (2026-10-13):
#   Radix2:     {quotient padded to a byte, remainder/fraction padded to a byte}
#   High_Radix: {quotient, fraction} packed contiguously, padded once as a whole
# Returns {low_field_w dout_w}: the quotient starts at bit low_field_w.
proc dout_layout {alg rt dw vw fw} {
    if {$alg eq "High_Radix"} {
        return [list $fw [bytepad [expr {$dw + $fw}]]]
    }
    set low [bytepad [expr {$rt eq "Remainder" ? $vw : $fw}]]
    return [list $low [expr {[bytepad $dw] + $low}]]
}

# point -> {algorithm dividend_w divisor_w remainder_type fractional_w frac_mode latency}
# Only the integer formulation (dividend = numer << 14) is checked: the fractional
# formulations were dropped 2026-10-13 (div_gen's signed fraction is scaled 2^-13,
# one bit short of Q2.14; see STATUS.md EXP-082).
set points [dict create \
    r2_int_L13  [list Radix2     28 15 Remainder  0  0 13] \
    hr_int_L14  [list High_Radix 28 15 Fractional 1  0 14] \
]

file mkdir $out_root

dict for {point cfg} $points {
    lassign $cfg alg dw vw rt fw frac_mode L
    set run_dir [file join $out_root $point]
    file delete -force $run_dir
    file mkdir $run_dir

    create_project -in_memory $point -part $part
    set_property target_language Verilog [current_project]
    set ip_dir [file join $run_dir ip]
    file mkdir $ip_dir
    create_ip -name div_gen -vendor xilinx.com -library ip -module_name DIV_IP -dir $ip_dir
    set ip [get_ips DIV_IP]
    set d [list CONFIG.algorithm_type $alg CONFIG.dividend_and_quotient_width $dw \
                CONFIG.divisor_width $vw CONFIG.operand_sign Signed \
                CONFIG.remainder_type $rt CONFIG.FlowControl NonBlocking \
                CONFIG.OptimizeGoal Performance CONFIG.clocks_per_division 1 \
                CONFIG.latency_configuration Manual CONFIG.latency $L]
    if {$fw > 0} { lappend d CONFIG.fractional_width $fw }
    set_property -dict $d $ip
    set xci [get_files -of_objects [get_filesets sources_1] *.xci]
    set_property generate_synth_checkpoint false $xci
    generate_target all $xci

    lassign [dout_layout $alg $rt $dw $vw $fw] low_w dout_w

    add_files -norecurse [file join $repo_root rtl feature_unit_l2_divgen_kernel.v]
    set_property generic [list FRAC_MODE=$frac_mode DIVIDEND_W=$dw DIVISOR_W=$vw \
        FRAC_W=[expr {$fw > 0 ? $fw : 14}] LOW_FIELD_W=$low_w DOUT_W=$dout_w \
        DIVIDEND_TW=[bytepad $dw] DIVISOR_TW=[bytepad $vw]] [get_filesets sources_1]

    synth_design -top feature_unit_l2_divgen_kernel -part $part -mode out_of_context
    write_verilog -force -mode funcsim [file join $run_dir netlist_funcsim.v]

    set fh [open [file join $run_dir sim_args.txt] w]
    puts $fh "IP_LATENCY=$L FRAC_MODE=$frac_mode"
    close $fh
    close_project
    file delete -force $ip_dir
    puts "$point: netlist written"
}
