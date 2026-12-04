`timescale 1ns / 1ps
//
// top_bufg_wrap.v - Timing-simulation wrapper: `top` behind an explicit BUFG.
//
// Synthesized out of context, a bare `top` leaves its clock net unrouted
// (ROUTE_STATUS HIERPORT, even with HD.CLK_SRC): static timing estimates the
// clock delays, but write_sdf annotates none, so a timing simulation runs on an
// ideal zero-skew clock. With a BUFG instantiated here, the clock tree from the
// BUFG to every clock pin is routed and annotated. Ports and the L2 generics
// pass straight through. Used only by scripts/synth_top_timesim.tcl (EXP-092);
// not part of the deployed design.
//
module top_bufg_wrap #(
    parameter OBI_LEVEL        = 2,
    parameter BUF_N            = 16,
    parameter USE_STATE        = 1,
    parameter BUF_IMPL         = 0,
    parameter L2_LUT_ADDR_W    = 12,
    parameter L2_RECIP_W       = 16,
    parameter L2_RECIP_FRAC_W  = 14,
    parameter L2_LUT_INIT_FILE = "data/recip_lut.hex"
)(
    input  wire         clk,
    input  wire         rst,
    input  wire [199:0] s_axis_tdata,
    input  wire         s_axis_tvalid_async,
    output wire         s_axis_tready,
    output wire         buy_trigger,
    output wire         sell_trigger,
    output wire         hold,
    output wire         risk_ok,
    output wire [3:0]   trade_count,
    output wire [49:0]  dbg_bid_depth,
    output wire [49:0]  dbg_ask_depth,
    output wire         dbg_ingress_valid,
    output wire         dbg_feature_valid,
    output wire         dbg_buf_valid,
    output wire         dbg_bad_tick,
    output wire         dbg_bad_regime
);
    wire clk_g;
    BUFG u_bufg (.I(clk), .O(clk_g));

    top #(
        .OBI_LEVEL(OBI_LEVEL), .BUF_N(BUF_N), .USE_STATE(USE_STATE), .BUF_IMPL(BUF_IMPL),
        .L2_LUT_ADDR_W(L2_LUT_ADDR_W), .L2_RECIP_W(L2_RECIP_W),
        .L2_RECIP_FRAC_W(L2_RECIP_FRAC_W), .L2_LUT_INIT_FILE(L2_LUT_INIT_FILE)
    ) u_top (
        .clk(clk_g), .rst(rst),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid_async(s_axis_tvalid_async),
        .s_axis_tready(s_axis_tready),
        .buy_trigger(buy_trigger), .sell_trigger(sell_trigger), .hold(hold),
        .risk_ok(risk_ok), .trade_count(trade_count),
        .dbg_bid_depth(dbg_bid_depth), .dbg_ask_depth(dbg_ask_depth),
        .dbg_ingress_valid(dbg_ingress_valid), .dbg_feature_valid(dbg_feature_valid),
        .dbg_buf_valid(dbg_buf_valid), .dbg_bad_tick(dbg_bad_tick), .dbg_bad_regime(dbg_bad_regime)
    );
endmodule
