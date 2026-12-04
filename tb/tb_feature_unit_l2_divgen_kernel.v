`timescale 1ns / 1ps
//
// tb_feature_unit_l2_divgen_kernel.v - Testbench for feature_unit_l2_divgen_kernel
//
// Checks the div_gen-based L2 kernel against exact truncating division,
// obi = trunc((numer << 14) / denom), the same contract as feature_unit_l2_div.
// One new random tick per cycle (full throughput), plus directed edge vectors;
// outputs are compared KLAT = IP_LATENCY + 3 cycles after the inputs.
// denom = 0 (both sides empty) is skipped: the IP output is unspecified there.
//
// Run by scripts/sim_l2_divgen.tcl, which generates the DIV_IP simulation
// model and passes the same generics as the synthesis sweep.
//

// NETLIST runs take FRAC_MODE / IP_LATENCY from a per-point include written by
// scripts/sim_l2_divgen.sh (passing NAME=value through the xelab .bat wrapper
// on Windows splits at the '=').
`ifdef NETLIST
`include "sim_params.vh"
`else
`define SIM_FRAC_MODE  0
`define SIM_IP_LATENCY 13
`endif

module tb_feature_unit_l2_divgen_kernel;

    parameter FRAC_MODE   = `SIM_FRAC_MODE;
    parameter DIVIDEND_W  = 28;
    parameter DIVISOR_W   = 15;
    parameter FRAC_W      = 14;
    parameter LOW_FIELD_W = 16;
    parameter DOUT_W      = 48;
    parameter DIVIDEND_TW = 32;
    parameter DIVISOR_TW  = 16;
    parameter IP_LATENCY  = `SIM_IP_LATENCY;
    parameter N_RANDOM    = 20000;

    localparam KLAT       = IP_LATENCY + 3;
    localparam CLK_PERIOD = 8;

    reg        clk, rst;
    reg  [9:0] bid [0:4];
    reg  [9:0] ask [0:4];
    wire [15:0] obi_out;
    wire        denom_clamped;

    // NETLIST: the DUT is the post-synthesis funcsim netlist, which has the
    // generics baked in and no parameters of its own.
`ifdef NETLIST
    feature_unit_l2_divgen_kernel dut (
`else
    feature_unit_l2_divgen_kernel #(
        .FRAC_MODE(FRAC_MODE), .DIVIDEND_W(DIVIDEND_W), .DIVISOR_W(DIVISOR_W),
        .FRAC_W(FRAC_W), .LOW_FIELD_W(LOW_FIELD_W), .DOUT_W(DOUT_W),
        .DIVIDEND_TW(DIVIDEND_TW), .DIVISOR_TW(DIVISOR_TW)
    ) dut (
`endif
        .clk(clk), .rst(rst),
        .bid0(bid[0]), .bid1(bid[1]), .bid2(bid[2]), .bid3(bid[3]), .bid4(bid[4]),
        .ask0(ask[0]), .ask1(ask[1]), .ask2(ask[2]), .ask3(ask[3]), .ask4(ask[4]),
        .obi_out(obi_out), .denom_clamped(denom_clamped)
    );

    initial clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;

    // Expected-value pipeline: exp_q[0] is the value due this cycle.
    integer exp_q   [0:KLAT];
    reg     exp_ok  [0:KLAT];
    integer i, n, errors, checked, max_err, err, bt, at, numer, denom, expv;

    function integer exact_obi;
        input integer nm, dn;
        begin
            exact_obi = (nm * 16384) / dn;   // Verilog integer division truncates toward zero
            if (exact_obi >  32767) exact_obi =  32767;
            if (exact_obi < -32768) exact_obi = -32768;
        end
    endfunction

    task drive;
        input integer b0, b1, b2, b3, b4, a0, a1, a2, a3, a4;
        begin
            bid[0] = b0; bid[1] = b1; bid[2] = b2; bid[3] = b3; bid[4] = b4;
            ask[0] = a0; ask[1] = a1; ask[2] = a2; ask[3] = a3; ask[4] = a4;
        end
    endtask

    task step;   // push the currently driven tick, compare the one now due
        begin
            bt = bid[0] + bid[1] + bid[2] + bid[3] + bid[4];
            at = ask[0] + ask[1] + ask[2] + ask[3] + ask[4];
            numer = bt - at;
            denom = bt + at;
            exp_q[KLAT]  = (denom == 0) ? 0 : exact_obi(numer, denom);
            exp_ok[KLAT] = (denom != 0);
            @(posedge clk); #1;
            for (i = 0; i < KLAT; i = i + 1) begin
                exp_q[i]  = exp_q[i+1];
                exp_ok[i] = exp_ok[i+1];
            end
            if (exp_ok[0]) begin
                err = $signed(obi_out) - exp_q[0];
                if (err < 0) err = -err;
                if (err > max_err) max_err = err;
                if (err != 0) begin
                    errors = errors + 1;
                    if (errors <= 10)
                        $display("MISMATCH t=%0t got=%0d exp=%0d", $time, $signed(obi_out), exp_q[0]);
                end
                checked = checked + 1;
            end
        end
    endtask

    initial begin
        errors = 0; checked = 0; max_err = 0;
        for (i = 0; i <= KLAT; i = i + 1) begin exp_q[i] = 0; exp_ok[i] = 0; end
        drive(0,0,0,0,0, 0,0,0,0,0);
        rst = 1;
        // > 100 ns: the funcsim netlist holds all flops in GSR for the first 100 ns (glbl.v).
        repeat (20) @(posedge clk);
        #1 rst = 0;

        // Directed: balanced, one-sided, extremes, small denominators.
        drive(100,100,100,100,100, 100,100,100,100,100); step;
        drive(1023,1023,1023,1023,1023, 0,0,0,0,0);      step;   // +1.0
        drive(0,0,0,0,0, 1023,1023,1023,1023,1023);      step;   // -1.0
        drive(1,0,0,0,0, 0,0,0,0,0);                     step;   // denom = 1
        drive(0,0,0,0,0, 1,0,0,0,0);                     step;
        drive(2,0,0,0,0, 1,0,0,0,0);                     step;   // 1/3
        drive(1,0,0,0,0, 2,0,0,0,0);                     step;   // -1/3
        drive(1023,1023,1023,1023,1023, 1023,1023,1023,1023,1022); step;
        drive(7,0,0,0,0, 0,0,0,0,0);                     step;
        drive(0,0,0,0,0, 0,0,0,0,0);                     step;   // denom = 0, skipped

        // Random: mix of full-range and small books (small denominators stress
        // the quotient bits the most).
        for (n = 0; n < N_RANDOM; n = n + 1) begin
            if (n % 4 == 0)
                drive($urandom%8, $urandom%8, $urandom%8, $urandom%8, $urandom%8,
                      $urandom%8, $urandom%8, $urandom%8, $urandom%8, $urandom%8);
            else
                drive($urandom%1024, $urandom%1024, $urandom%1024, $urandom%1024, $urandom%1024,
                      $urandom%1024, $urandom%1024, $urandom%1024, $urandom%1024, $urandom%1024);
            step;
        end

        // Drain the pipeline.
        drive(100,0,0,0,0, 0,0,0,0,0);
        for (n = 0; n < KLAT + 2; n = n + 1) step;

        $display("RESULT FRAC_MODE=%0d IP_LATENCY=%0d checked=%0d mismatches=%0d max_abs_err_lsb=%0d",
                 FRAC_MODE, IP_LATENCY, checked, errors, max_err);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end

endmodule
