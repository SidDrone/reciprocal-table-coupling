`timescale 1ns / 1ps
//
// feature_unit_l2_alt_kernels.v -- Matching-scope kernel wrappers for the TCAS-II
// comparison table: the CLZ-normalized and hand-written-divider L2 paths with the
// same ports and scope as feature_unit_l2_kernel (depth sums in, Q2.14 out), so
// every measured row is synthesized at kernel scope through one flow
// (scripts/synth_l2_alt_kernels.tcl).
//
// Neither path clamps the denominator, so denom_clamped is tied to 0.
//

module feature_unit_l2_clz_kernel #(
    parameter SPLIT_S3 = 0          // 1: six-stage CLZ (Phase-2 item B2)
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [9:0]  bid0, bid1, bid2, bid3, bid4,
    input  wire [9:0]  ask0, ask1, ask2, ask3, ask4,
    output wire [15:0] obi_out,
    output wire        denom_clamped
);
    wire [49:0] bid_depth = {bid4, bid3, bid2, bid1, bid0};
    wire [49:0] ask_depth = {ask4, ask3, ask2, ask1, ask0};
    wire [7:0]  lut_addr;
    wire [23:0] recip_norm;
    wire        valid_out_unused;

    recip_lut_dist #(.ADDR_W(8), .DATA_W(24), .INIT_FILE("data/recip_lut_l2_clz.hex")) u_lut (
        .clk(clk), .denom(lut_addr), .recip(recip_norm)
    );

    feature_unit_l2_clz #(.DEPTH_W(10), .MANT_ADDR_W(8), .RECIP_W(24), .OBI_W(16), .USE_DSP_MULT(1),
                         .SPLIT_S3(SPLIT_S3)) u_feat (
        .clk(clk), .rst(rst), .valid_in(1'b1),
        .bid_depth(bid_depth), .ask_depth(ask_depth),
        .lut_addr_out(lut_addr), .recip_norm_in(recip_norm),
        .obi_out(obi_out), .valid_out(valid_out_unused)
    );

    assign denom_clamped = 1'b0;
endmodule

module feature_unit_l2_div_kernel (
    input  wire        clk,
    input  wire        rst,
    input  wire [9:0]  bid0, bid1, bid2, bid3, bid4,
    input  wire [9:0]  ask0, ask1, ask2, ask3, ask4,
    output wire [15:0] obi_out,
    output wire        denom_clamped
);
    wire [49:0] bid_depth = {bid4, bid3, bid2, bid1, bid0};
    wire [49:0] ask_depth = {ask4, ask3, ask2, ask1, ask0};
    wire        valid_out_unused;

    feature_unit_l2_div #(.DEPTH_W(10), .OBI_W(16)) u_feat (
        .clk(clk), .rst(rst), .valid_in(1'b1),
        .bid_depth(bid_depth), .ask_depth(ask_depth),
        .obi_out(obi_out), .valid_out(valid_out_unused)
    );

    assign denom_clamped = 1'b0;
endmodule

// Stored-shift direct table (rtl/feature_unit_l2_ss.v, scripts/gen_recip_lut_ss.py):
// one 18-bit word per entry, per-entry exponent. Defaults = the EXP-094 point (4096 x 18,
// 5 cycles). ADDR_W = 13 with data/recip_lut_l2_ss_w13.hex is the 8192-entry point;
// SPLIT_S5 = 1 moves saturation to a sixth stage (EXP-095). Clamps like the direct
// kernel, so denom_clamped is live.
module feature_unit_l2_ss_kernel #(
    parameter ADDR_W    = 12,
    parameter MANT_W    = 14,       // 5 with recip_lut_l2_ss_w13_m5.hex: the equal-delta point
    parameter SPLIT_S5  = 0,
    parameter HIDDEN    = 0,        // 1 with the *_h.hex tables (EXP-104)
    parameter INIT_FILE = "data/recip_lut_l2_ss.hex"
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [9:0]  bid0, bid1, bid2, bid3, bid4,
    input  wire [9:0]  ask0, ask1, ask2, ask3, ask4,
    output wire [15:0] obi_out,
    output wire        denom_clamped
);
    wire [49:0] bid_depth = {bid4, bid3, bid2, bid1, bid0};
    wire [49:0] ask_depth = {ask4, ask3, ask2, ask1, ask0};
    wire [ADDR_W-1:0] denom;
    wire [MANT_W+3-HIDDEN:0] entry;
    wire        valid_out_unused;

    recip_lut #(.ADDR_W(ADDR_W), .DATA_W(MANT_W + 4 - HIDDEN), .INIT_FILE(INIT_FILE)) u_lut (
        .clk(clk), .denom(denom), .recip(entry)
    );

    feature_unit_l2_ss #(.DEPTH_W(10), .LUT_ADDR_W(ADDR_W), .OBI_W(16), .MANT_W(MANT_W), .SHIFT_W(4),
                         .USE_DSP_MULT(1), .SPLIT_S5(SPLIT_S5), .HIDDEN(HIDDEN)) u_feat (
        .clk(clk), .rst(rst), .valid_in(1'b1),
        .bid_depth(bid_depth), .ask_depth(ask_depth),
        .denom_out(denom), .entry_in(entry),
        .obi_out(obi_out), .denom_clamped(denom_clamped), .valid_out(valid_out_unused)
    );
endmodule
