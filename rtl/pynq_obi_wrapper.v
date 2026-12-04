`timescale 1ns / 1ps
//
// pynq_obi_wrapper.v -- Board-facing wrapper for PYNQ-Z2 Vivado projects
//
// Purpose:
// - present a standard 256-bit AXI-Stream sink to AXI DMA MM2S
// - adapt active-low BD reset to the core's active-high reset
// - keep the existing parameterised top.v unchanged for the main RTL flow
// - expose a small set of ingress/debug signals for first-pass ILA bring-up
//
// This wrapper is intentionally on the hardware-project path only. The core
// synthesis sweeps still target top.v directly so the paper's RTL/resource
// characterisation stays anchored to the canonical core.
//

module pynq_obi_wrapper #(
    parameter OBI_LEVEL     = 1,
    parameter DEPTH_W       = 10,
    parameter N_LEVELS      = 5,
    parameter AXIS_TDATA_W  = 256,
    parameter CORE_TDATA_W  = 200,
    parameter BYPASS_CDC    = 1,
    parameter L2_LUT_ADDR_W = 12,
    parameter L2_CLZ_LUT_ADDR_W = 8,
    parameter L3_LUT_ADDR_W = 14,
    parameter L2_IMPL       = 0,
    parameter PORTABLE_MULT = 0,
    parameter USE_STATE     = 1,
    parameter BUF_IMPL      = 0,
    parameter BUF_N         = 16,
    parameter L2_LUT_INIT_FILE = "data/recip_lut.hex",
    parameter L2_CLZ_LUT_INIT_FILE = "data/recip_lut_l2_clz.hex",
    parameter L3_LUT_INIT_FILE = "data/recip_lut_l3.hex",
    parameter [13:0] BUY_THRESH_L1  = 14'h00C8,
    parameter [13:0] SELL_THRESH_L1 = 14'h3F38,
    parameter [15:0] BUY_THRESH_L2_FP  = 16'h2880,
    parameter [15:0] SELL_THRESH_L2_FP = 16'hDE80,
    parameter [15:0] BUY_THRESH_L3_FP  = 16'h2980,
    parameter [15:0] SELL_THRESH_L3_FP = 16'hDE00,
    parameter MAX_TRADES = 10
)(
    input  wire                  aclk,
    input  wire                  aresetn,

    input  wire [AXIS_TDATA_W-1:0] s_axis_tdata,
    input  wire [(AXIS_TDATA_W/8)-1:0] s_axis_tkeep,
    input  wire                    s_axis_tlast,
    input  wire                    s_axis_tvalid,
    output wire                    s_axis_tready,

    output wire        buy_trigger,
    output wire        sell_trigger,
    output wire        hold,
    output wire        risk_ok,
    output wire [3:0]  trade_count,

    // Lightweight bring-up probes for initial ILA sessions.
    output wire [DEPTH_W*N_LEVELS-1:0] dbg_bid_depth,
    output wire [DEPTH_W*N_LEVELS-1:0] dbg_ask_depth,
    output wire                        dbg_ingress_valid,
    output wire                        dbg_feature_valid,
    output wire                        dbg_buf_valid,
    output wire                        dbg_bad_tick,
    output wire                        dbg_bad_regime,
    output wire                        dbg_axis_handshake,
    output wire signed [13:0]          dbg_l1_obi
);

    wire rst = ~aresetn;
    wire [CORE_TDATA_W-1:0] core_tdata = s_axis_tdata[CORE_TDATA_W-1:0];

    top #(
        .OBI_LEVEL(OBI_LEVEL),
        .DEPTH_W(DEPTH_W),
        .N_LEVELS(N_LEVELS),
        .TDATA_W(CORE_TDATA_W),
        .BYPASS_CDC(BYPASS_CDC),
        .L2_LUT_ADDR_W(L2_LUT_ADDR_W),
        .L2_CLZ_LUT_ADDR_W(L2_CLZ_LUT_ADDR_W),
        .L3_LUT_ADDR_W(L3_LUT_ADDR_W),
        .L2_IMPL(L2_IMPL),
        .PORTABLE_MULT(PORTABLE_MULT),
        .USE_STATE(USE_STATE),
        .BUF_IMPL(BUF_IMPL),
        .BUF_N(BUF_N),
        .L2_LUT_INIT_FILE(L2_LUT_INIT_FILE),
        .L2_CLZ_LUT_INIT_FILE(L2_CLZ_LUT_INIT_FILE),
        .L3_LUT_INIT_FILE(L3_LUT_INIT_FILE),
        .BUY_THRESH_L1(BUY_THRESH_L1),
        .SELL_THRESH_L1(SELL_THRESH_L1),
        .BUY_THRESH_L2_FP(BUY_THRESH_L2_FP),
        .SELL_THRESH_L2_FP(SELL_THRESH_L2_FP),
        .BUY_THRESH_L3_FP(BUY_THRESH_L3_FP),
        .SELL_THRESH_L3_FP(SELL_THRESH_L3_FP),
        .MAX_TRADES(MAX_TRADES)
    ) u_top (
        .clk(aclk),
        .rst(rst),
        .s_axis_tdata(core_tdata),
        .s_axis_tvalid_async(s_axis_tvalid),
        .s_axis_tready(s_axis_tready),
        .buy_trigger(buy_trigger),
        .sell_trigger(sell_trigger),
        .hold(hold),
        .risk_ok(risk_ok),
        .trade_count(trade_count),
        .dbg_bid_depth(dbg_bid_depth),
        .dbg_ask_depth(dbg_ask_depth),
        .dbg_ingress_valid(dbg_ingress_valid),
        .dbg_feature_valid(dbg_feature_valid),
        .dbg_buf_valid(dbg_buf_valid),
        .dbg_bad_tick(dbg_bad_tick),
        .dbg_bad_regime(dbg_bad_regime)
    );

    assign dbg_axis_handshake = s_axis_tvalid & s_axis_tready;

    // L1-specific arithmetic check for the first hardware bring-up. This is
    // derived from the actual core ingress point so the ILA sees the same
    // depths the pipeline consumed.
    wire [DEPTH_W-1:0] bid0 = dbg_bid_depth[DEPTH_W*1-1:DEPTH_W*0];
    wire [DEPTH_W-1:0] bid1 = dbg_bid_depth[DEPTH_W*2-1:DEPTH_W*1];
    wire [DEPTH_W-1:0] bid2 = dbg_bid_depth[DEPTH_W*3-1:DEPTH_W*2];
    wire [DEPTH_W-1:0] bid3 = dbg_bid_depth[DEPTH_W*4-1:DEPTH_W*3];
    wire [DEPTH_W-1:0] bid4 = dbg_bid_depth[DEPTH_W*5-1:DEPTH_W*4];
    wire [DEPTH_W-1:0] ask0 = dbg_ask_depth[DEPTH_W*1-1:DEPTH_W*0];
    wire [DEPTH_W-1:0] ask1 = dbg_ask_depth[DEPTH_W*2-1:DEPTH_W*1];
    wire [DEPTH_W-1:0] ask2 = dbg_ask_depth[DEPTH_W*3-1:DEPTH_W*2];
    wire [DEPTH_W-1:0] ask3 = dbg_ask_depth[DEPTH_W*4-1:DEPTH_W*3];
    wire [DEPTH_W-1:0] ask4 = dbg_ask_depth[DEPTH_W*5-1:DEPTH_W*4];

    wire signed [13:0] bid_sum_dbg = $signed({1'b0, bid0}) + $signed({1'b0, bid1}) + $signed({1'b0, bid2}) +
                                     $signed({1'b0, bid3}) + $signed({1'b0, bid4});
    wire signed [13:0] ask_sum_dbg = $signed({1'b0, ask0}) + $signed({1'b0, ask1}) + $signed({1'b0, ask2}) +
                                     $signed({1'b0, ask3}) + $signed({1'b0, ask4});
    assign dbg_l1_obi = bid_sum_dbg - ask_sum_dbg;

endmodule
