`timescale 1ns / 1ps
//
// tb_top.v — End-to-end testbenches for top.v
//
// Structure:
//   tb_top_core #(OBI_LEVEL=1/2/3, USE_STATE=0/1) contains the shared stimulus
//   and checks.
//   Wrapper modules instantiate the desired level explicitly:
//     - tb_top    -> OBI_LEVEL=1
//     - tb_top_l2 -> OBI_LEVEL=2
//     - tb_top_l3 -> OBI_LEVEL=3
//     - tb_top_stateless / tb_top_l2_stateless / tb_top_l3_stateless
//       -> stateless mode variants
//
// Test philosophy:
//   - Real top-level DUT
//   - CDC-aware single-tick AXI stimulus
//   - Empirical monitoring of ingress_valid, feature_valid, buf_valid,
//     obi_sum, and buy/sell/hold
//   - First-pass correctness checks with fork/join timeouts
//
// Tests:
//   TC1: bid-heavy stream -> eventual buy_trigger
//   TC2: ask-heavy stream -> eventual sell_trigger
//   TC3: balanced book -> hold
//   TC4: reset mid-pipeline -> no stale trigger leaks through
//
// Important level-specific note:
//   L1: one max-imbalance tick is enough to cross the integer sum threshold.
//   L2/L3: buy/sell tests intentionally use strong but non-clamped packets so
//   the ordinary decision path stays in-regime. L2 needs 10 ticks and L3 needs
//   12 before the rolling sum crosses the tuned defaults.
//   Early HOLD decisions are valid during accumulation and are not treated
//   as failures.
//

module tb_top_core #(
    parameter OBI_LEVEL = 1,
    parameter USE_STATE = 1,
    parameter BUF_IMPL  = 0,
    parameter L2_IMPL   = 0,
    // L2 reciprocal entry width (EXP-085): defaults = board-measured Q2.14 build
    parameter L2_RECIP_W      = 16,
    parameter L2_RECIP_FRAC_W = 14,
    parameter L2_LUT_INIT_FILE = "data/recip_lut.hex"
);

    localparam DEPTH_W        = 10;
    localparam N_LEVELS       = 5;
    localparam TDATA_W        = 200;
    localparam BUF_N          = 16;
    localparam CLK_PERIOD     = 8;
    localparam TIMEOUT_CYCLES = 120;
    // L2 needs 11 ticks for every implementation. PKT_BUY is a one-sided book
    // (d = 2500, exact OBI = 1.0 = 16384/tick), so 10 ticks sum to 163840, below
    // the 16 x 0x2880 = 165888 threshold. The Q2.14 LUT used to pass at 10 only
    // because round(16384/2500) = 7 overstates the tick by 6.8% (17500); the exact
    // divider / CLZ paths and the Q2.16 LUT (16250) need 11 (EXP-087).
    localparam BUYSELL_TICKS  =
        (!USE_STATE || (OBI_LEVEL == 1)) ? 1 :
        (OBI_LEVEL == 2) ? 11 :
        12;

    localparam [19:0] LVL_ZERO = 20'h00000;
    localparam [19:0] LVL_MAX  = {10'd0, 10'd1023};
    localparam [19:0] LVL_CLAMP_ASK = {10'd0, 10'd400};
    localparam [19:0] LVL_STRONG = {10'd0, 10'd500};
    localparam [19:0] LVL_BAL  = {10'd0, 10'd100};

    // ask levels live in the upper 100 bits; bid levels live in the lower 100 bits
    localparam [TDATA_W-1:0] PKT_MAX_BID = {{5{LVL_ZERO}}, {5{LVL_MAX}}};
    localparam [TDATA_W-1:0] PKT_MAX_ASK = {{5{LVL_MAX}},  {5{LVL_ZERO}}};
    localparam [TDATA_W-1:0] PKT_CLAMP_BID = {{5{LVL_CLAMP_ASK}}, {5{LVL_MAX}}};
    localparam [TDATA_W-1:0] PKT_STRONG_BID = {{5{LVL_ZERO}}, {5{LVL_STRONG}}};
    localparam [TDATA_W-1:0] PKT_STRONG_ASK = {{5{LVL_STRONG}},  {5{LVL_ZERO}}};
    localparam [TDATA_W-1:0] PKT_BAL     = {{5{LVL_BAL}},  {5{LVL_BAL}}};
    localparam [TDATA_W-1:0] PKT_BUY =
        (!USE_STATE || (OBI_LEVEL == 1)) ? PKT_MAX_BID : PKT_STRONG_BID;
    localparam [TDATA_W-1:0] PKT_SELL =
        (!USE_STATE || (OBI_LEVEL == 1)) ? PKT_MAX_ASK : PKT_STRONG_ASK;

    reg                clk;
    reg                rst;
    reg  [TDATA_W-1:0] s_axis_tdata;
    reg                s_axis_tvalid_async;
    wire               s_axis_tready;
    wire               buy_trigger;
    wire               sell_trigger;
    wire               hold;
    wire               risk_ok;
    wire [3:0]         trade_count;
    wire               dbg_bad_tick;
    wire               dbg_bad_regime;

    integer cycle_count;
    integer saw_bad_tick;
    integer saw_bad_regime;
    integer saw_hold;

    top #(
        .OBI_LEVEL(OBI_LEVEL),
        .USE_STATE(USE_STATE),
        .BUF_IMPL (BUF_IMPL),
        .L2_IMPL  (L2_IMPL),
        .L2_RECIP_W      (L2_RECIP_W),
        .L2_RECIP_FRAC_W (L2_RECIP_FRAC_W),
        .L2_LUT_INIT_FILE(L2_LUT_INIT_FILE),
        .DEPTH_W  (DEPTH_W),
        .N_LEVELS (N_LEVELS),
        .TDATA_W  (TDATA_W),
        .BUF_N    (BUF_N)
    ) dut (
        .clk                (clk),
        .rst                (rst),
        .s_axis_tdata       (s_axis_tdata),
        .s_axis_tvalid_async(s_axis_tvalid_async),
        .s_axis_tready      (s_axis_tready),
        .buy_trigger        (buy_trigger),
        .sell_trigger       (sell_trigger),
        .hold               (hold),
        .risk_ok            (risk_ok),
        .trade_count        (trade_count),
        .dbg_bad_tick       (dbg_bad_tick),
        .dbg_bad_regime     (dbg_bad_regime)
    );

    initial clk = 1'b0;
    always #(CLK_PERIOD/2) clk = ~clk;

    initial cycle_count = 0;
    always @(posedge clk) cycle_count = cycle_count + 1;

    task do_reset;
        begin
            @(negedge clk);
            rst                 = 1'b1;
            s_axis_tvalid_async = 1'b0;
            s_axis_tdata        = {TDATA_W{1'b0}};
            repeat(4) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;
            @(posedge clk); #1;
            if (s_axis_tready !== 1'b1)
                $display("FAIL RESET: tready=%b after reset release (expected 1)", s_axis_tready);
        end
    endtask

    task send_tick;
        input [TDATA_W-1:0] pkt;
        begin
            wait (s_axis_tready === 1'b1);
            @(negedge clk);
            s_axis_tdata        = pkt;
            s_axis_tvalid_async = 1'b1;
            @(negedge clk);
            s_axis_tvalid_async = 1'b0;
            // TVALID crosses a 2FF synchronizer in top.v, but TDATA does not.
            // Keep TDATA stable long enough for the synchronized valid pulse to
            // reach axi_stream_slave and complete the capture.
            repeat(3) @(negedge clk);
            s_axis_tdata = {TDATA_W{1'b0}};
        end
    endtask

    task send_ticks;
        input [TDATA_W-1:0] pkt;
        input integer       count;
        integer             i;
        begin
            for (i = 0; i < count; i = i + 1)
                send_tick(pkt);
        end
    endtask

    always @(posedge clk) begin
        #1;
        if (dut.ingress_valid)
            $display("[cycle %0d] ingress_valid", cycle_count);
        if (dut.feature_valid)
            $display("[cycle %0d] feature_valid", cycle_count);
        if (USE_STATE && dut.buf_valid_dbg)
            $display("[cycle %0d] buf_valid obi_sum=%0d", cycle_count, $signed(dut.obi_sum_dbg));
        if (!USE_STATE && dut.strat_valid_dbg)
            $display("[cycle %0d] strat_valid obi=%0d", cycle_count, $signed(dut.strat_obi_dbg));
        if (dbg_bad_tick)
            $display("[cycle %0d] bad_tick", cycle_count);
        if (dbg_bad_regime)
            $display("[cycle %0d] bad_regime", cycle_count);
        if (buy_trigger)
            $display("[cycle %0d] BUY  obi=%0d trade_count=%0d risk_ok=%b",
                     cycle_count, $signed(dut.strat_obi_dbg), trade_count, risk_ok);
        if (sell_trigger)
            $display("[cycle %0d] SELL obi=%0d trade_count=%0d risk_ok=%b",
                     cycle_count, $signed(dut.strat_obi_dbg), trade_count, risk_ok);
        if (hold)
            $display("[cycle %0d] HOLD obi=%0d trade_count=%0d risk_ok=%b",
                     cycle_count, $signed(dut.strat_obi_dbg), trade_count, risk_ok);
    end

    initial begin
        rst                 = 1'b1;
        s_axis_tdata        = {TDATA_W{1'b0}};
        s_axis_tvalid_async = 1'b0;

        do_reset();

        // -----------------------------------------------------------------
        // TC1: bid-heavy stream -> eventual buy
        // Stateful L2/L3 need repeated stress ticks to cross the tuned sum thresholds.
        // -----------------------------------------------------------------
        $display("TC1: bid-heavy stream -> expect eventual BUY");
        send_ticks(PKT_BUY, BUYSELL_TICKS);

        begin : tc1_check
            fork : tc1_fork
                begin
                    forever begin
                        @(posedge clk); #1;
                        if (buy_trigger) begin
                            $display("PASS TC1: buy_trigger asserted at cycle %0d", cycle_count);
                            disable tc1_fork;
                        end
                        if (sell_trigger) begin
                            $display("FAIL TC1: wrong decision buy=%b sell=%b hold=%b at cycle %0d",
                                     buy_trigger, sell_trigger, hold, cycle_count);
                            disable tc1_fork;
                        end
                    end
                end
                begin
                    repeat(TIMEOUT_CYCLES) @(posedge clk);
                    $display("FAIL TC1: TIMEOUT waiting for buy_trigger");
                    disable tc1_fork;
                end
            join
        end

        // -----------------------------------------------------------------
        // TC2: ask-heavy stream -> eventual sell
        // -----------------------------------------------------------------
        do_reset();
        $display("TC2: ask-heavy stream -> expect eventual SELL");
        send_ticks(PKT_SELL, BUYSELL_TICKS);

        begin : tc2_check
            fork : tc2_fork
                begin
                    forever begin
                        @(posedge clk); #1;
                        if (sell_trigger) begin
                            $display("PASS TC2: sell_trigger asserted at cycle %0d", cycle_count);
                            disable tc2_fork;
                        end
                        if (buy_trigger) begin
                            $display("FAIL TC2: wrong decision buy=%b sell=%b hold=%b at cycle %0d",
                                     buy_trigger, sell_trigger, hold, cycle_count);
                            disable tc2_fork;
                        end
                    end
                end
                begin
                    repeat(TIMEOUT_CYCLES) @(posedge clk);
                    $display("FAIL TC2: TIMEOUT waiting for sell_trigger");
                    disable tc2_fork;
                end
            join
        end

        // -----------------------------------------------------------------
        // TC3: balanced book -> hold
        // -----------------------------------------------------------------
        do_reset();
        $display("TC3: balanced book -> expect HOLD");
        send_tick(PKT_BAL);

        begin : tc3_check
            fork : tc3_fork
                begin
                    forever begin
                        @(posedge clk); #1;
                        if (hold) begin
                            $display("PASS TC3: hold asserted at cycle %0d", cycle_count);
                            disable tc3_fork;
                        end
                        if (buy_trigger || sell_trigger) begin
                            $display("FAIL TC3: wrong decision buy=%b sell=%b hold=%b at cycle %0d",
                                     buy_trigger, sell_trigger, hold, cycle_count);
                            disable tc3_fork;
                        end
                    end
                end
                begin
                    repeat(TIMEOUT_CYCLES) @(posedge clk);
                    $display("FAIL TC3: TIMEOUT waiting for hold");
                    disable tc3_fork;
                end
            join
        end

        // -----------------------------------------------------------------
        // TC4: reset mid-pipeline -> no stale trigger
        // -----------------------------------------------------------------
        do_reset();
        $display("TC4: reset mid-pipeline -> expect no stale trigger");
        send_tick(PKT_BUY);
        repeat(3) @(posedge clk);
        @(negedge clk);
        rst                 = 1'b1;
        s_axis_tvalid_async = 1'b0;
        s_axis_tdata        = {TDATA_W{1'b0}};
        repeat(4) @(posedge clk);
        @(negedge clk);
        rst = 1'b0;
        @(posedge clk); #1;

        begin : tc4_check
            fork : tc4_fork
                begin
                    repeat(30) begin
                        @(posedge clk); #1;
                        if (buy_trigger || sell_trigger || hold) begin
                            $display("FAIL TC4: stale trigger after reset buy=%b sell=%b hold=%b cycle=%0d",
                                     buy_trigger, sell_trigger, hold, cycle_count);
                            disable tc4_fork;
                        end
                    end
                    $display("PASS TC4: reset flushed in-flight tick, no stale trigger observed");
                    disable tc4_fork;
                end
                begin
                    repeat(TIMEOUT_CYCLES) @(posedge clk);
                    $display("FAIL TC4: TIMEOUT during reset-flush check");
                    disable tc4_fork;
                end
            join
        end

        // -----------------------------------------------------------------
        // TC5: clamp-driven regime guard -> HOLD suppression, no trades
        // Only applies to the adopted stateful L2/L3 LUT paths.
        // -----------------------------------------------------------------
        if (USE_STATE && ((OBI_LEVEL == 3) || ((OBI_LEVEL == 2) && (L2_IMPL == 0)))) begin
            do_reset();
            saw_bad_tick   = 0;
            saw_bad_regime = 0;
            saw_hold       = 0;

            $display("TC5: clamped-denominator stream -> expect gated HOLD, no BUY/SELL");
            send_ticks(PKT_CLAMP_BID, BUYSELL_TICKS);

            repeat(TIMEOUT_CYCLES) begin
                @(posedge clk); #1;
                if (dbg_bad_tick)
                    saw_bad_tick = 1;
                if (dbg_bad_regime)
                    saw_bad_regime = 1;
                if (hold && saw_bad_regime)
                    saw_hold = 1;
                if (buy_trigger || sell_trigger) begin
                    $display("FAIL TC5: regime-guarded stream leaked trade buy=%b sell=%b cycle=%0d",
                             buy_trigger, sell_trigger, cycle_count);
                    $finish;
                end
            end

            if (!saw_bad_tick)
                $display("FAIL TC5: never observed dbg_bad_tick");
            else if (!saw_bad_regime)
                $display("FAIL TC5: never observed dbg_bad_regime");
            else if (!saw_hold)
                $display("FAIL TC5: no gated HOLD observed while dbg_bad_regime=1");
            else if (trade_count !== 0)
                $display("FAIL TC5: trade_count=%0d (expected 0 under regime guard)", trade_count);
            else
                $display("PASS TC5: clamp window raised regime guard and suppressed trades");
        end

        $display("Testbench complete.");
        $finish;
    end

    initial begin
        #100000;
        $display("TIMEOUT");
        $finish;
    end

endmodule

module tb_top;
    tb_top_core #(.OBI_LEVEL(1), .USE_STATE(1), .BUF_IMPL(0)) core();
endmodule

module tb_top_l2;
    tb_top_core #(.OBI_LEVEL(2), .USE_STATE(1), .BUF_IMPL(0), .L2_IMPL(0)) core();
endmodule

// Adopted 18-bit Q2.16 L2 entries (EXP-085). Override the table path with
// -d TB_L2_Q16_INIT=\"<abs path>\" when not simulating from the repo root.
`ifndef TB_L2_Q16_INIT
`define TB_L2_Q16_INIT "data/recip_lut_l2_q16.hex"
`endif
module tb_top_l2_q16;
    tb_top_core #(.OBI_LEVEL(2), .USE_STATE(1), .BUF_IMPL(0), .L2_IMPL(0),
                  .L2_RECIP_W(18), .L2_RECIP_FRAC_W(16),
                  .L2_LUT_INIT_FILE(`TB_L2_Q16_INIT)) core();
endmodule

module tb_top_l2_div;
    tb_top_core #(.OBI_LEVEL(2), .USE_STATE(1), .BUF_IMPL(0), .L2_IMPL(1)) core();
endmodule

module tb_top_l2_clz;
    tb_top_core #(.OBI_LEVEL(2), .USE_STATE(1), .BUF_IMPL(0), .L2_IMPL(2)) core();
endmodule

module tb_top_l3;
    tb_top_core #(.OBI_LEVEL(3), .USE_STATE(1), .BUF_IMPL(0)) core();
endmodule

module tb_top_reg;
    tb_top_core #(.OBI_LEVEL(1), .USE_STATE(1), .BUF_IMPL(1)) core();
endmodule

module tb_top_l2_reg;
    tb_top_core #(.OBI_LEVEL(2), .USE_STATE(1), .BUF_IMPL(1), .L2_IMPL(0)) core();
endmodule

module tb_top_l2_clz_reg;
    tb_top_core #(.OBI_LEVEL(2), .USE_STATE(1), .BUF_IMPL(1), .L2_IMPL(2)) core();
endmodule

module tb_top_l3_reg;
    tb_top_core #(.OBI_LEVEL(3), .USE_STATE(1), .BUF_IMPL(1)) core();
endmodule

module tb_top_stateless;
    tb_top_core #(.OBI_LEVEL(1), .USE_STATE(0), .BUF_IMPL(0)) core();
endmodule

module tb_top_l2_stateless;
    tb_top_core #(.OBI_LEVEL(2), .USE_STATE(0), .BUF_IMPL(0), .L2_IMPL(0)) core();
endmodule

module tb_top_l2_clz_stateless;
    tb_top_core #(.OBI_LEVEL(2), .USE_STATE(0), .BUF_IMPL(0), .L2_IMPL(2)) core();
endmodule

module tb_top_l3_stateless;
    tb_top_core #(.OBI_LEVEL(3), .USE_STATE(0), .BUF_IMPL(0)) core();
endmodule
