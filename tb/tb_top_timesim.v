`timescale 1ns / 1ps
//
// tb_top_timesim.v - Full L2 design (top) driven through the AXI ingress with
// the scripts/gen_l2_vectors.py vectors, for RTL vs post-route timing
// simulation (scripts/sim_top_timesim.sh). The same bench runs against the RTL
// (`top` with the L2 generics) and, with NETLIST defined, against the routed
// SIMPRIMS netlist with SDF back-annotation. Both runs write every change of
// the complete output-port vector to SIM_OUT; the script diffs the files.
//
// Stimulus (125 MHz, inputs driven on the falling edge):
//   paced phase:      the first SIM_N_PACED vectors with the tb_top / board
//                     protocol (one-cycle TVALID pulse, TDATA held 5 cycles)
//   full-rate phase:  the first SIM_N_FULL (default SIM_N_VEC) vectors back to
//                     back, TVALID high on 7 of 8 cycles (fixed-seed pattern)
// Order: paced first, or full-rate first with SIM_FULL_FIRST defined.
// A synchronous reset every RESET_EVERY ticks re-arms the MAX_TRADES risk
// limit so the decision path stays exercised for the whole run. Price fields
// (the upper 10 bits of each level) carry fixed-seed noise; the design must
// ignore them.
//
// Outputs are sampled 0.5 ns before each rising edge, so the netlist has the
// full clock-to-out plus routing delay available.
//
// sim_params.vh (written by the script) defines:
//   SIM_VEC_IN, SIM_N_VEC, SIM_N_PACED, SIM_OUT, optionally SIM_N_FULL and
//   SIM_FULL_FIRST, and either NETLIST or SIM_RECIP_W / SIM_RECIP_FRAC_W /
//   SIM_INIT_FILE
//
`include "sim_params.vh"

module tb_top_timesim;

    localparam N_VEC       = `SIM_N_VEC;
    localparam N_PACED     = `SIM_N_PACED;
`ifdef SIM_N_FULL
    localparam N_FULL      = `SIM_N_FULL;
`else
    localparam N_FULL      = N_VEC;
`endif
    localparam RESET_EVERY = 256;

    reg          clk = 1'b0;
    reg          rst = 1'b1;
    reg  [199:0] tdata = 200'd0;
    reg          tvalid = 1'b0;
    wire         tready, buy, sell, hold, risk_ok;
    wire [3:0]   trade_count;
    wire [49:0]  bid_d, ask_d;
    wire         ingress_v, feature_v, buf_v, bad_tick, bad_regime;

`ifdef NETLIST
    top_bufg_wrap dut (                       // the netlist's top: `top` behind a BUFG
`else
    top #(
        .OBI_LEVEL(2), .BUF_N(16), .USE_STATE(1), .BUF_IMPL(0), .L2_LUT_ADDR_W(12),
        .L2_RECIP_W(`SIM_RECIP_W), .L2_RECIP_FRAC_W(`SIM_RECIP_FRAC_W),
        .L2_LUT_INIT_FILE(`SIM_INIT_FILE)
    ) dut (
`endif
        .clk(clk), .rst(rst),
        .s_axis_tdata(tdata), .s_axis_tvalid_async(tvalid), .s_axis_tready(tready),
        .buy_trigger(buy), .sell_trigger(sell), .hold(hold), .risk_ok(risk_ok),
        .trade_count(trade_count),
        .dbg_bid_depth(bid_d), .dbg_ask_depth(ask_d),
        .dbg_ingress_valid(ingress_v), .dbg_feature_valid(feature_v), .dbg_buf_valid(buf_v),
        .dbg_bad_tick(bad_tick), .dbg_bad_regime(bad_regime)
    );

    always #4 clk = ~clk;

    reg [99:0] vec_in [0:N_VEC-1];

    // ---- output log: every change of the full port vector, with its cycle ----
    integer cyc = 0;
    integer fout;
    integer n_buy = 0, n_sell = 0, n_hold = 0, n_bad = 0;
    reg [113:0] cur, prev;
    initial prev = {114{1'b1}};

    always @(posedge clk) begin
        cyc = cyc + 1;
        #7.5;
        cur = {tready, ingress_v, feature_v, buf_v, bad_tick, bad_regime,
               buy, sell, hold, risk_ok, trade_count, bid_d, ask_d};
        if (cur !== prev) begin
            $fwrite(fout, "%0d %h\n", cyc, cur);
            prev = cur;
        end
        n_buy  = n_buy  + (buy  === 1'b1);
        n_sell = n_sell + (sell === 1'b1);
        n_hold = n_hold + (hold === 1'b1);
        n_bad  = n_bad  + (bad_regime === 1'b1);
    end

`ifdef PROBE_BUF_DIA
    // Diagnostic (EXP-092): timestamps of one buffer-BRAM data bit at the source
    // flip-flop, at the BRAM pin, and inside the RAMB18E1 model's timing-check
    // copies, plus the BRAM clock.
    `define UBUF dut.u_top.\gen_l2_l3.gen_stateful.gen_buf_bram.u_buf
    // window around the first reported violation (fast corner: t = 500.6 ns)
    `define PWIN ($realtime > 495.0 && $realtime < 509.0)
    initial $timeformat(-12, 0, " ps", 14);
    always @(`UBUF .obi_in_r[11])                  if (`PWIN) $display("PROBE ff_q     %t", $realtime);
    always @(`UBUF .buf_mem_reg.DIADI[11])         if (`PWIN) $display("PROBE pin      %t", $realtime);
    always @(`UBUF .buf_mem_reg.DIADI_delay[11])   if (`PWIN) $display("PROBE chk_dly  %t", $realtime);
    always @(posedge `UBUF .buf_mem_reg.CLKARDCLK) if (`PWIN) $display("PROBE bram_clk %t", $realtime);
    always @(posedge `UBUF .buf_mem_reg.CLKARDCLK_delay) if (`PWIN) $display("PROBE clk_dly  %t", $realtime);
    // same question for a DSP input pin and a reciprocal-table BRAM address pin
    `define UFEAT dut.u_top.\gen_l2_l3.gen_l2.gen_l2_lut.u_feat
    `define ULUT  dut.u_top.\gen_l2_l3.gen_l2.gen_l2_lut.u_lut
    always @(`UFEAT .B[3])                         if (1) $display("PROBE dsp_net  %t", $realtime);
    always @(`UFEAT .product_s4_reg.B[3])          if (1) $display("PROBE dsp_pin  %t", $realtime);
    always @(`ULUT .sel[0])                        if (1) $display("PROBE addr_net %t", $realtime);
    always @(`ULUT .recip_reg_0.ADDRARDADDR[3])    if (1) $display("PROBE addr_pin %t", $realtime);
`endif

    // ---- stimulus ----
    integer seed = 32'h5eed;
    integer i, l;

    task pack;
        input [99:0] v;
        begin
            for (l = 0; l < 10; l = l + 1) begin
                tdata[20*l +: 10]      = v[10*l +: 10];
                tdata[20*l + 10 +: 10] = $random(seed);
            end
        end
    endtask

    task do_reset;
        begin
            @(negedge clk);
            rst = 1'b1; tvalid = 1'b0; tdata = 200'd0;
            repeat (4) @(negedge clk);
            rst = 1'b0;
        end
    endtask

    task phase_paced;
        begin
            do_reset;
            for (i = 0; i < N_PACED; i = i + 1) begin
                if (i > 0 && i % RESET_EVERY == 0) do_reset;
                @(negedge clk);
                pack(vec_in[i]);
                tvalid = 1'b1;
                @(negedge clk);
                tvalid = 1'b0;
                repeat (3) @(negedge clk);
                tdata = 200'd0;
            end
            $display("PHASE paced done at cycle %0d (%0d paced ticks)", cyc, N_PACED);
        end
    endtask

    task phase_full;
        begin
            do_reset;
            for (i = 0; i < N_FULL; i = i + 1) begin
                if (i > 0 && i % RESET_EVERY == 0) do_reset;
                @(negedge clk);
                pack(vec_in[i]);
                tvalid = (($random(seed) & 7) != 0);
            end
            @(negedge clk);
            tvalid = 1'b0; tdata = 200'd0;
            repeat (40) @(negedge clk);
            $display("PHASE full done at cycle %0d (%0d full-rate vectors)", cyc, N_FULL);
        end
    endtask

    initial begin
        fout = $fopen(`SIM_OUT, "w");
        $readmemh(`SIM_VEC_IN, vec_in);
        #200;                                 // glbl GSR releases at 100 ns
`ifdef SIM_FULL_FIRST
        phase_full;                           // harder phase first: problems surface early
        phase_paced;
`else
        phase_paced;
        phase_full;
`endif

        $display("DONE cycles=%0d buy=%0d sell=%0d hold=%0d bad_regime_cycles=%0d",
                 cyc, n_buy, n_sell, n_hold, n_bad);
        $fclose(fout);
        $finish;
    end

endmodule
