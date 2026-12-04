`timescale 1ns / 1ps
//
// feature_unit_l2_clz_post_kernel.v - Order-book imbalance kernel with a COMPUTED exponent
// that shifts AFTER the multiply (EXP-109b): the arithmetic of the NDVI CLZ kernel
// (rtl/ndvi_kernels.v, EXP-105) with a small mantissa table sized to the rule's accuracy.
// Same ports and scope as feature_unit_l2_seg_kernel (depth levels in, Q2.14 out), so it
// routes through the same out-of-context flow as the other Table II kernel rows.
//
// (The Table II CLZ row, rtl/feature_unit_l2_clz.v, reconstructs a 24-bit reciprocal BEFORE
// the multiply: 2 DSPs. This kernel keeps the exponent out of the table and the multiply.)
//
//   d = sum(bid) + sum(ask) (14-bit), numer = sum(bid) - sum(ask)
//   s = index of the highest set bit of d; i = the 7 bits below the leading one
//   M[i] = min(255, round(2^8 / (1 + (i + 0.5)/2^7)))   128 x 8 distributed ROM
//   p = numer * M (one DSP48); t = (p << 7) >>> s; out = sat((t + 1) >>> 1)
// No clamp: every d is normalized, so denom_clamped and denom_coarse are tied to 0.
//
// Pipeline, 5 cycles at one result per cycle:
//   S1 level sums | S2 ROM read (d, s and index from S1), numer | S3 capture |
//   S4 numer * M (one DSP48) | S5 shift by s, round half up, saturate
// Golden model: scripts/gen_l2_clz_post_vectors.py.
//

module feature_unit_l2_clz_post_kernel #(
    parameter MANT_ADDR_W = 7,
    parameter MANT_W      = 8,
    parameter INIT_FILE   = "data/recip_lut_l2_clz_post_128x8.hex"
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
    output reg  [15:0] obi_out,
    output wire        denom_clamped,
    output wire        denom_coarse
);
    localparam DENOM_W = 14;
    localparam PROD_W  = 14 + MANT_W + 1;
    localparam PRE     = 15 - MANT_W;
    localparam T_W     = PROD_W + PRE;

    function [3:0] highest_set_bit;
        input [DENOM_W-1:0] v;
        integer i;
        begin
            highest_set_bit = 4'd0;
            for (i = 0; i < DENOM_W; i = i + 1)
                if (v[i]) highest_set_bit = i[3:0];
        end
    endfunction

    // S1: level sums
    reg [12:0] bid_total_s1, ask_total_s1;
    always @(posedge clk) begin
        if (rst) begin bid_total_s1 <= 0; ask_total_s1 <= 0; end
        else begin
            bid_total_s1 <= bid0 + bid1 + bid2 + bid3 + bid4;
            ask_total_s1 <= ask0 + ask1 + ask2 + ask3 + ask4;
        end
    end

    // d, s and the normalized index from S1
    wire [DENOM_W-1:0]     d_c   = {1'b0, bid_total_s1} + {1'b0, ask_total_s1};
    wire [3:0]             s_c   = highest_set_bit(d_c);
    wire [DENOM_W-1:0]     up_c  = d_c << (MANT_ADDR_W - s_c);   // used when s < 7
    wire [DENOM_W-1:0]     dn_c  = d_c >> (s_c - MANT_ADDR_W);   // used when s >= 7
    wire [MANT_ADDR_W-1:0] idx_c = (s_c >= MANT_ADDR_W) ? dn_c[MANT_ADDR_W-1:0] : up_c[MANT_ADDR_W-1:0];

    // S2: synchronous ROM read
    wire [MANT_W-1:0] mant_s2;
    recip_lut_dist #(.ADDR_W(MANT_ADDR_W), .DATA_W(MANT_W), .INIT_FILE(INIT_FILE)) u_lut (
        .clk(clk), .denom(idx_c), .recip(mant_s2)
    );

    reg signed [13:0]       numer_s2, numer_s3;
    reg [3:0]               s_s2, s_s3, s_s4;
    reg [MANT_W-1:0]        mant_s3;
    reg signed [PROD_W-1:0] product_s4;
    always @(posedge clk) begin
        if (rst) begin
            numer_s2 <= 0; s_s2 <= 0;
            numer_s3 <= 0; mant_s3 <= 0; s_s3 <= 0;
            product_s4 <= 0; s_s4 <= 0;
        end else begin
            numer_s2   <= $signed({1'b0, bid_total_s1}) - $signed({1'b0, ask_total_s1});
            s_s2       <= s_c;
            numer_s3   <= numer_s2; mant_s3 <= mant_s2; s_s3 <= s_s2;
            product_s4 <= numer_s3 * $signed({1'b0, mant_s3});
            s_s4       <= s_s3;
        end
    end

    // S5
    wire signed [T_W-1:0] t = ($signed(product_s4) <<< PRE) >>> s_s4;
    wire signed [T_W-1:0] q = (t + 1) >>> 1;
    always @(posedge clk) begin
        if (rst) obi_out <= 0;
        else     obi_out <= (q > 32767) ? 16'sh7FFF : (q < -32768) ? 16'sh8000 : q[15:0];
    end

    assign denom_clamped = 1'b0;
    assign denom_coarse  = 1'b0;
endmodule
