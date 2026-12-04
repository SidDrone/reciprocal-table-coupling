`timescale 1ns / 1ps
//
// feature_unit_l3.v — L3 OBI Feature Unit: Weighted Multi-Level Imbalance
//
// Computes OBI = (weighted_bid_total - weighted_ask_total)
//               / (weighted_bid_total + weighted_ask_total)
//
// Weights applied per price level before summation — levels closer to
// the mid-price carry higher weight:
//   Level 0 (closest): weight 5
//   Level 1:           weight 4
//   Level 2:           weight 3
//   Level 3:           weight 2
//   Level 4 (furthest): weight 1
//
// Pipeline depth: 6 cycles (vs 4 for L1/L2).
// The extra 2 cycles come from the per-level DSP multiply stage at the front.
// This depth increase is a paper finding — documents why L3 requires deeper
// pipelining and supports the crossover analysis.
//
// DSP usage: 10 multipliers (5 levels × 2 sides). ~10 of 220 DSP48s on Zynq-7020.
// (* use_dsp = "yes" *) attribute forces DSP inference rather than LUT multiply.
//
// Output: 16-bit signed Q2.14, same format as feature_unit_l2.
// Same recip_lut interface — denom_out/recip_in ports.
//
// Denominator clamping: weighted totals can reach 15345 per side, sum up to 30690.
// Real-data study shows the weighted L3 denominator needs a wider LUT than L2:
// the active design point is now 14-bit / 16384-entry, with residual clipping
// only above denom > 16383.
//
// Stages:
//   Stage 1: Per-level DSP multiply — bid[i]*w[i], ask[i]*w[i] (10 parallel DSPs)
//   Stage 2: Pairwise sums — (w0+w1), (w2+w3) per side
//   Stage 3: Quad sum — (w0+w1+w2+w3) per side; register w4 passthrough
//   Stage 4: Final totals; denom issued to recip_lut
//   Stage 5: recip arrives; numer registered
//   Stage 6: obi = numer * recip → Q2.14 output
//

module feature_unit_l3 #(
    parameter DEPTH_W    = 10,
    parameter LUT_ADDR_W = 14,
    parameter OBI_W      = 16,   // 16-bit signed Q2.14, same as L2
    parameter USE_DSP_MULT = 1
)(
    input  wire                  clk,
    input  wire                  rst,
    input  wire                  valid_in,
    input  wire [DEPTH_W*5-1:0]  bid_depth,
    input  wire [DEPTH_W*5-1:0]  ask_depth,

    // recip_lut interface
    output wire [LUT_ADDR_W-1:0] denom_out,   // combinatorial from Stage 3 outputs
    input  wire [15:0]           recip_in,

    output reg  [OBI_W-1:0]      obi_out,
    output reg                   denom_clamped,
    output reg                   valid_out
);

    // Weights: level 0 = 5, level 1 = 4, ..., level 4 = 1
    localparam [2:0] W0 = 3'd5, W1 = 3'd4, W2 = 3'd3, W3 = 3'd2, W4 = 3'd1;

    function [12:0] weighted_depth_const;
        input [DEPTH_W-1:0] depth;
        input [2:0]         weight;
        reg   [12:0]        depth_ext;
        begin
            depth_ext = {3'b000, depth};
            case (weight)
                3'd1: weighted_depth_const = depth_ext;
                3'd2: weighted_depth_const = depth_ext << 1;
                3'd3: weighted_depth_const = (depth_ext << 1) + depth_ext;
                3'd4: weighted_depth_const = depth_ext << 2;
                3'd5: weighted_depth_const = (depth_ext << 2) + depth_ext;
                default: weighted_depth_const = 13'd0;
            endcase
        end
    endfunction

    // -------------------------------------------------------------------------
    // Stage 1: Per-level weighted multiply (10 DSPs)
    // bid[i] and ask[i] are 10-bit unsigned, weights are 3-bit → 13-bit products
    // -------------------------------------------------------------------------
    wire [DEPTH_W-1:0] bid_d0 = bid_depth[DEPTH_W*1-1:DEPTH_W*0];
    wire [DEPTH_W-1:0] bid_d1 = bid_depth[DEPTH_W*2-1:DEPTH_W*1];
    wire [DEPTH_W-1:0] bid_d2 = bid_depth[DEPTH_W*3-1:DEPTH_W*2];
    wire [DEPTH_W-1:0] bid_d3 = bid_depth[DEPTH_W*4-1:DEPTH_W*3];
    wire [DEPTH_W-1:0] bid_d4 = bid_depth[DEPTH_W*5-1:DEPTH_W*4];
    wire [DEPTH_W-1:0] ask_d0 = ask_depth[DEPTH_W*1-1:DEPTH_W*0];
    wire [DEPTH_W-1:0] ask_d1 = ask_depth[DEPTH_W*2-1:DEPTH_W*1];
    wire [DEPTH_W-1:0] ask_d2 = ask_depth[DEPTH_W*3-1:DEPTH_W*2];
    wire [DEPTH_W-1:0] ask_d3 = ask_depth[DEPTH_W*4-1:DEPTH_W*3];
    wire [DEPTH_W-1:0] ask_d4 = ask_depth[DEPTH_W*5-1:DEPTH_W*4];

    wire [12:0] bid_w0_mul, bid_w1_mul, bid_w2_mul, bid_w3_mul, bid_w4_mul;
    wire [12:0] ask_w0_mul, ask_w1_mul, ask_w2_mul, ask_w3_mul, ask_w4_mul;

    generate
        if (USE_DSP_MULT) begin : gen_stage1_dsp
            assign bid_w0_mul = bid_d0 * W0;
            assign bid_w1_mul = bid_d1 * W1;
            assign bid_w2_mul = bid_d2 * W2;
            assign bid_w3_mul = bid_d3 * W3;
            assign bid_w4_mul = bid_d4 * W4;
            assign ask_w0_mul = ask_d0 * W0;
            assign ask_w1_mul = ask_d1 * W1;
            assign ask_w2_mul = ask_d2 * W2;
            assign ask_w3_mul = ask_d3 * W3;
            assign ask_w4_mul = ask_d4 * W4;
        end else begin : gen_stage1_portable
            assign bid_w0_mul = weighted_depth_const(bid_d0, W0);
            assign bid_w1_mul = weighted_depth_const(bid_d1, W1);
            assign bid_w2_mul = weighted_depth_const(bid_d2, W2);
            assign bid_w3_mul = weighted_depth_const(bid_d3, W3);
            assign bid_w4_mul = weighted_depth_const(bid_d4, W4);
            assign ask_w0_mul = weighted_depth_const(ask_d0, W0);
            assign ask_w1_mul = weighted_depth_const(ask_d1, W1);
            assign ask_w2_mul = weighted_depth_const(ask_d2, W2);
            assign ask_w3_mul = weighted_depth_const(ask_d3, W3);
            assign ask_w4_mul = weighted_depth_const(ask_d4, W4);
        end
    endgenerate

    reg [12:0] bid_w0_s1, bid_w1_s1, bid_w2_s1, bid_w3_s1, bid_w4_s1;
    reg [12:0] ask_w0_s1, ask_w1_s1, ask_w2_s1, ask_w3_s1, ask_w4_s1;
    reg valid_s1;

    always @(posedge clk) begin
        if (rst) begin
            bid_w0_s1 <= 0; bid_w1_s1 <= 0; bid_w2_s1 <= 0;
            bid_w3_s1 <= 0; bid_w4_s1 <= 0;
            ask_w0_s1 <= 0; ask_w1_s1 <= 0; ask_w2_s1 <= 0;
            ask_w3_s1 <= 0; ask_w4_s1 <= 0;
            valid_s1  <= 0;
        end else begin
            bid_w0_s1 <= bid_w0_mul;
            bid_w1_s1 <= bid_w1_mul;
            bid_w2_s1 <= bid_w2_mul;
            bid_w3_s1 <= bid_w3_mul;
            bid_w4_s1 <= bid_w4_mul;
            ask_w0_s1 <= ask_w0_mul;
            ask_w1_s1 <= ask_w1_mul;
            ask_w2_s1 <= ask_w2_mul;
            ask_w3_s1 <= ask_w3_mul;
            ask_w4_s1 <= ask_w4_mul;
            valid_s1  <= valid_in;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 2: Pairwise sums — (w0+w1), (w2+w3); passthrough w4
    // 13-bit + 13-bit = 14-bit
    // -------------------------------------------------------------------------
    reg [13:0] bid_p01_s2, bid_p23_s2;
    reg [13:0] ask_p01_s2, ask_p23_s2;
    reg [12:0] bid_w4_s2,  ask_w4_s2;
    reg        valid_s2;

    always @(posedge clk) begin
        if (rst) begin
            bid_p01_s2 <= 0; bid_p23_s2 <= 0;
            ask_p01_s2 <= 0; ask_p23_s2 <= 0;
            bid_w4_s2  <= 0; ask_w4_s2  <= 0;
            valid_s2   <= 0;
        end else begin
            bid_p01_s2 <= bid_w0_s1 + bid_w1_s1;
            bid_p23_s2 <= bid_w2_s1 + bid_w3_s1;
            ask_p01_s2 <= ask_w0_s1 + ask_w1_s1;
            ask_p23_s2 <= ask_w2_s1 + ask_w3_s1;
            bid_w4_s2  <= bid_w4_s1;
            ask_w4_s2  <= ask_w4_s1;
            valid_s2   <= valid_s1;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 3: Quad sum — (w0+w1+w2+w3); passthrough w4
    // 14-bit + 14-bit = 15-bit
    // -------------------------------------------------------------------------
    reg [14:0] bid_p0123_s3, ask_p0123_s3;
    reg [12:0] bid_w4_s3,    ask_w4_s3;
    reg        valid_s3;

    always @(posedge clk) begin
        if (rst) begin
            bid_p0123_s3 <= 0; ask_p0123_s3 <= 0;
            bid_w4_s3    <= 0; ask_w4_s3    <= 0;
            valid_s3     <= 0;
        end else begin
            bid_p0123_s3 <= bid_p01_s2 + bid_p23_s2;
            ask_p0123_s3 <= ask_p01_s2 + ask_p23_s2;
            bid_w4_s3    <= bid_w4_s2;
            ask_w4_s3    <= ask_w4_s2;
            valid_s3     <= valid_s2;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 4: Final weighted totals; issue denom to recip_lut
    // 15-bit + 13-bit = 15-bit (max = 15345, fits in 14 bits — 2^14=16384>15345)
    // denom = bid_total + ask_total, max = 30690 → clamped to 16383 for LUT
    // -------------------------------------------------------------------------
    reg [13:0] bid_total_s4, ask_total_s4;
    reg        denom_clamped_s4;
    reg        valid_s4;

    wire [14:0] bid_total_w = bid_p0123_s3 + bid_w4_s3;
    wire [14:0] ask_total_w = ask_p0123_s3 + ask_w4_s3;
    wire [15:0] denom_w     = bid_total_w + ask_total_w;  // max 30690

    // denom_out combinatorial — same fix as L2: recip_lut must see the current
    // denom on the cycle it is computed so recip_in aligns with numer_s5 in Stage 5.
    localparam [LUT_ADDR_W-1:0] LUT_ADDR_MAX = {LUT_ADDR_W{1'b1}};

    assign denom_out = (denom_w > LUT_ADDR_MAX) ? LUT_ADDR_MAX : denom_w[LUT_ADDR_W-1:0];

    always @(posedge clk) begin
        if (rst) begin
            bid_total_s4 <= 0; ask_total_s4 <= 0; denom_clamped_s4 <= 1'b0; valid_s4 <= 0;
        end else begin
            bid_total_s4 <= bid_total_w[13:0];
            ask_total_s4 <= ask_total_w[13:0];
            denom_clamped_s4 <= (denom_w > LUT_ADDR_MAX);
            valid_s4     <= valid_s3;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 5: recip arrives; register numer for alignment
    // numer = bid_total - ask_total, 15-bit signed (max magnitude 15345)
    // -------------------------------------------------------------------------
    reg signed [14:0] numer_s5;
    reg        [15:0] recip_s5;
    reg               denom_clamped_s5;
    reg               valid_s5;

    always @(posedge clk) begin
        if (rst) begin
            numer_s5 <= 0; recip_s5 <= 0; denom_clamped_s5 <= 1'b0; valid_s5 <= 0;
        end else begin
            numer_s5 <= $signed({1'b0, bid_total_s4}) - $signed({1'b0, ask_total_s4});
            recip_s5 <= recip_in;
            denom_clamped_s5 <= denom_clamped_s4;
            valid_s5 <= valid_s4;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 6: obi = numer * recip → Q2.14 result with saturation
    //
    // Same arithmetic as L2: obi_out = numer * recip directly (no shift).
    // recip = 2^14/denom → numer * recip = (numer/denom) * 2^14 = OBI in Q2.14
    //
    // numer_s5: 15-bit signed (max ±15345 ≈ 2^13.9)
    // recip_s5: 16-bit unsigned Q2.14 (max 16384)
    // product:  31-bit signed, max = 15345 * 16384 = 251,412,480 < 2^28
    // obi_out:  product[15:0] with saturation clamp
    // -------------------------------------------------------------------------
    wire signed [30:0] recip_ext_s5 = $signed({1'b0, recip_s5});
    wire signed [30:0] numer_ext_s5 = {{16{numer_s5[14]}}, numer_s5};
    wire signed [30:0] product_l3;

    generate
        if (USE_DSP_MULT) begin : gen_product_dsp
            assign product_l3 = numer_ext_s5 * recip_ext_s5;
        end else begin : gen_product_portable
            (* use_dsp = "no" *) wire signed [30:0] portable_product = numer_ext_s5 * recip_ext_s5;
            assign product_l3 = portable_product;
        end
    endgenerate

    wire signed [30:0] sat_pos_l3 = 31'sh00007FFF;
    wire signed [30:0] sat_neg_l3 = 31'sh7FFF8000;
    wire signed [15:0] obi_sat_l3 = (product_l3 > sat_pos_l3) ? 16'sh7FFF :
                                     (product_l3 < sat_neg_l3) ? 16'sh8000 :
                                      product_l3[15:0];

    always @(posedge clk) begin
        if (rst) begin
            obi_out   <= 0;
            denom_clamped <= 1'b0;
            valid_out <= 0;
        end else begin
            obi_out   <= obi_sat_l3;
            denom_clamped <= denom_clamped_s5;
            valid_out <= valid_s5;
        end
    end

endmodule
