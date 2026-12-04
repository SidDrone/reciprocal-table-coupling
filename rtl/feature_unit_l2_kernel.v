`timescale 1ns / 1ps
//
// feature_unit_l2_kernel.v -- Matching-scope RTL wrapper for Upgrade E
//
// Wraps the adopted hand-written L2 feature kernel with its reciprocal BRAM so
// it can be compared directly against the HLS-generated kernel RTL on the same
// xc7z020 / 125 MHz target. This intentionally excludes the surrounding AXI
// ingress, buffer, and strategy logic.
//

module feature_unit_l2_kernel #(
    // 16 / 14 / recip_lut.hex = board-measured build (reproduces Upgrade E).
    // 18 / 16 / recip_lut_l2_q16.hex = adopted entry width (EXP-083).
    parameter RECIP_W      = 16,
    parameter RECIP_FRAC_W = 14,
    parameter INIT_FILE    = "data/recip_lut.hex",
    // 12 = every existing build. 13 with RECIP_W 19 / RECIP_FRAC_W 17 /
    // recip_lut_l2_w13_q17.hex = the shared-point design-map point (EXP-095).
    parameter ADDR_W       = 12
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [9:0]  bid0,
    input  wire [9:0]  bid1,
    input  wire [9:0]  bid2,
    input  wire [9:0]  bid3,
    input  wire [9:0]  bid4,
    input  wire [9:0]  ask0,
    input  wire [9:0]  ask1,
    input  wire [9:0]  ask2,
    input  wire [9:0]  ask3,
    input  wire [9:0]  ask4,
    output wire [15:0] obi_out,
    output wire        denom_clamped
);

    wire [49:0] bid_depth = {bid4, bid3, bid2, bid1, bid0};
    wire [49:0] ask_depth = {ask4, ask3, ask2, ask1, ask0};

    wire [ADDR_W-1:0] denom;
    wire [RECIP_W-1:0] recip;
    wire        valid_out_unused;

    recip_lut #(
        .ADDR_W(ADDR_W),
        .DATA_W(RECIP_W),
        .INIT_FILE(INIT_FILE)
    ) u_recip_lut (
        .clk(clk),
        .denom(denom),
        .recip(recip)
    );

    feature_unit_l2 #(
        .DEPTH_W(10),
        .LUT_ADDR_W(ADDR_W),
        .OBI_W(16),
        .RECIP_W(RECIP_W),
        .RECIP_FRAC_W(RECIP_FRAC_W),
        .USE_DSP_MULT(1)
    ) u_feature_unit_l2 (
        .clk(clk),
        .rst(rst),
        .valid_in(1'b1),
        .bid_depth(bid_depth),
        .ask_depth(ask_depth),
        .denom_out(denom),
        .recip_in(recip),
        .obi_out(obi_out),
        .denom_clamped(denom_clamped),
        .valid_out(valid_out_unused)
    );

endmodule
