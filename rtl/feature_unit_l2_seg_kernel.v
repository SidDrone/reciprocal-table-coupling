`timescale 1ns / 1ps
//
// feature_unit_l2_seg_kernel.v -- Matching-scope kernel wrapper for the segmented
// reciprocal table (rtl/feature_unit_l2_seg.v): same ports and scope as
// feature_unit_l2_kernel (depth sums in, Q2.14 out), so it routes through the same
// out-of-context flow as the direct, CLZ, divider and div_gen kernel rows
// (scripts/synth_l2_seg_kernels.tcl).
//
// The segmented path never clamps the denominator, so denom_clamped is tied to 0;
// denom_coarse reports the ticks served from a shifted (coarse) segment.
//

module feature_unit_l2_seg_kernel #(
    parameter M            = 11,
    parameter G            = 3,
    parameter NSEG         = 2,
    parameter RECIP_W      = 18,
    parameter RECIP_FRAC_W = 17,
    parameter INIT_FILE    = "data/recip_lut_l2_seg_m11_q1_17.hex"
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
    output wire        denom_clamped,
    output wire        denom_coarse
);

    wire [49:0] bid_depth = {bid4, bid3, bid2, bid1, bid0};
    wire [49:0] ask_depth = {ask4, ask3, ask2, ask1, ask0};

    wire [M-1:0]       denom;
    wire [RECIP_W-1:0] recip;
    wire               valid_out_unused;

    recip_lut #(
        .ADDR_W(M),
        .DATA_W(RECIP_W),
        .INIT_FILE(INIT_FILE)
    ) u_recip_lut (
        .clk(clk),
        .denom(denom),
        .recip(recip)
    );

    feature_unit_l2_seg #(
        .DEPTH_W(10),
        .M(M),
        .G(G),
        .NSEG(NSEG),
        .OBI_W(16),
        .RECIP_W(RECIP_W),
        .RECIP_FRAC_W(RECIP_FRAC_W),
        .USE_DSP_MULT(1)
    ) u_feature_unit_l2_seg (
        .clk(clk),
        .rst(rst),
        .valid_in(1'b1),
        .bid_depth(bid_depth),
        .ask_depth(ask_depth),
        .denom_out(denom),
        .recip_in(recip),
        .obi_out(obi_out),
        .denom_coarse(denom_coarse),
        .valid_out(valid_out_unused)
    );

    assign denom_clamped = 1'b0;

endmodule
