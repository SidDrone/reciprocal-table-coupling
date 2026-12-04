`timescale 1ns / 1ps
//
// feature_unit_l2_clz.v - L2 OBI Feature Unit: CLZ-Normalised Reciprocal
//
// Side-architecture experiment for Upgrade 3 / F.
//
// Computes the same L2 metric as feature_unit_l2:
//   OBI = (bid_total - ask_total) / (bid_total + ask_total)
//
// The direct-index 12-bit reciprocal table is replaced with:
//   1. leading-one detection on the denominator
//   2. mantissa-indexed reciprocal lookup on a small 8-bit table
//   3. reciprocal reconstruction by right shift
//
// Output encoding remains 16-bit signed Q2.14 so the downstream controller,
// thresholds, and software cross-checks stay stable across L2 variants.
//
// Pipeline depth: 5 cycles.
//   Stage 1: Full bid_total and ask_total registered
//   Stage 2: numer + shift amount registered; mantissa LUT read issued
//   Stage 3: normalised reciprocal captured from distributed ROM
//   Stage 4: reconstructed reciprocal multiplied by numer
//   Stage 5: saturated signed Q2.14 output
//
// Unlike the direct-index LUT baseline, this path covers the full post-
// ingestion denominator range without denominator clamping, so it does not
// drive the regime-quality guard.
//

module feature_unit_l2_clz #(
    parameter DEPTH_W      = 10,
    parameter MANT_ADDR_W  = 8,
    parameter RECIP_W      = 24,
    parameter RECIP_FRAC_W = 22,
    parameter OBI_W        = 16,
    parameter USE_DSP_MULT = 1,
    // 1: register the rounded, denormalized reciprocal before the multiply (latency 6).
    // Phase-2 item B2: the CLZ counterpart of feature_unit_l2_ss's SPLIT_S5; the
    // default-flow critical path runs shift_amt_s3 -> round/shift -> DSP A input.
    parameter SPLIT_S3     = 0
)(
    input  wire                  clk,
    input  wire                  rst,
    input  wire                  valid_in,
    input  wire [DEPTH_W*5-1:0]  bid_depth,
    input  wire [DEPTH_W*5-1:0]  ask_depth,

    output wire [MANT_ADDR_W-1:0] lut_addr_out,
    input  wire [RECIP_W-1:0]     recip_norm_in,

    output reg  [OBI_W-1:0]       obi_out,
    output reg                    valid_out
);

    localparam DENOM_W = DEPTH_W + 4;
    localparam OUT_FRAC_W = 14;
    localparam RECIP_SHIFT_W = RECIP_FRAC_W - OUT_FRAC_W;
    localparam PROD_W = RECIP_W + 14;

    function [3:0] highest_set_bit;
        input [DENOM_W-1:0] value;
        integer i;
        begin
            highest_set_bit = 4'd0;
            for (i = 0; i < DENOM_W; i = i + 1)
                if (value[i])
                    highest_set_bit = i[3:0];
        end
    endfunction

    function [MANT_ADDR_W:0] normalise_denom;
        input [DENOM_W-1:0] value;
        input [3:0]         shift_amt;
        reg   [DENOM_W+MANT_ADDR_W-1:0] shifted;
        begin
            shifted = {DENOM_W+MANT_ADDR_W{1'b0}};
            if (value == 0) begin
                normalise_denom = {(MANT_ADDR_W+1){1'b0}};
            end else if (shift_amt >= MANT_ADDR_W) begin
                shifted = value >> (shift_amt - MANT_ADDR_W);
                normalise_denom = shifted[MANT_ADDR_W:0];
            end else begin
                shifted = value << (MANT_ADDR_W - shift_amt);
                normalise_denom = shifted[MANT_ADDR_W:0];
            end
        end
    endfunction

    // ---------------------------------------------------------------------
    // Stage 1: Full bid_total and ask_total
    // ---------------------------------------------------------------------
    reg [DEPTH_W+2:0] bid_total_s1, ask_total_s1;
    reg               valid_s1;

    always @(posedge clk) begin
        if (rst) begin
            bid_total_s1 <= 0;
            ask_total_s1 <= 0;
            valid_s1     <= 0;
        end else begin
            bid_total_s1 <=
                bid_depth[DEPTH_W-1:0] +
                bid_depth[DEPTH_W*2-1:DEPTH_W] +
                bid_depth[DEPTH_W*3-1:DEPTH_W*2] +
                bid_depth[DEPTH_W*4-1:DEPTH_W*3] +
                bid_depth[DEPTH_W*5-1:DEPTH_W*4];
            ask_total_s1 <=
                ask_depth[DEPTH_W-1:0] +
                ask_depth[DEPTH_W*2-1:DEPTH_W] +
                ask_depth[DEPTH_W*3-1:DEPTH_W*2] +
                ask_depth[DEPTH_W*4-1:DEPTH_W*3] +
                ask_depth[DEPTH_W*5-1:DEPTH_W*4];
            valid_s1     <= valid_in;
        end
    end

    wire [DENOM_W-1:0] denom_sum_s1 = {1'b0, bid_total_s1} + {1'b0, ask_total_s1};
    wire [3:0]         shift_amt_s1 = highest_set_bit(denom_sum_s1);
    wire [MANT_ADDR_W:0] denom_norm_s1 = normalise_denom(denom_sum_s1, shift_amt_s1);

    assign lut_addr_out = (denom_sum_s1 == 0) ? {MANT_ADDR_W{1'b0}} : denom_norm_s1[MANT_ADDR_W-1:0];

    // ---------------------------------------------------------------------
    // Stage 2: Numerator + shift amount registered; ROM read in flight
    // ---------------------------------------------------------------------
    reg signed [13:0] numer_s2;
    reg        [3:0]  shift_amt_s2;
    reg               denom_zero_s2;
    reg               valid_s2;

    always @(posedge clk) begin
        if (rst) begin
            numer_s2     <= 0;
            shift_amt_s2 <= 0;
            denom_zero_s2 <= 1'b0;
            valid_s2     <= 0;
        end else begin
            numer_s2      <= $signed({1'b0, bid_total_s1}) - $signed({1'b0, ask_total_s1});
            shift_amt_s2  <= shift_amt_s1;
            denom_zero_s2 <= (denom_sum_s1 == 0);
            valid_s2      <= valid_s1;
        end
    end

    // ---------------------------------------------------------------------
    // Stage 3: Capture normalised reciprocal and align controls
    // ---------------------------------------------------------------------
    reg signed [13:0] numer_s3;
    reg        [3:0]  shift_amt_s3;
    reg        [RECIP_W-1:0] recip_norm_s3;
    reg               denom_zero_s3;
    reg               valid_s3;

    always @(posedge clk) begin
        if (rst) begin
            numer_s3      <= 0;
            shift_amt_s3  <= 0;
            recip_norm_s3 <= 0;
            denom_zero_s3 <= 1'b0;
            valid_s3      <= 0;
        end else begin
            numer_s3      <= numer_s2;
            shift_amt_s3  <= shift_amt_s2;
            recip_norm_s3 <= recip_norm_in;
            denom_zero_s3 <= denom_zero_s2;
            valid_s3      <= valid_s2;
        end
    end

    // ---------------------------------------------------------------------
    // Stage 4: Reconstruct reciprocal and multiply
    // ---------------------------------------------------------------------
    wire [RECIP_W:0] recip_round_s3 =
        {1'b0, recip_norm_s3} +
        ((shift_amt_s3 == 0) ? {(RECIP_W+1){1'b0}} : (({{RECIP_W{1'b0}}, 1'b1}) << (shift_amt_s3 - 1)));
    wire [RECIP_W-1:0] recip_s3 = denom_zero_s3 ? {RECIP_W{1'b0}} : (recip_round_s3 >> shift_amt_s3);
    // Optional extra stage between the reciprocal denormalization and the multiply.
    reg        [RECIP_W-1:0] recip_m;
    reg signed [13:0]        numer_m;
    reg                      valid_m;
    generate
        if (SPLIT_S3) begin : gen_split_s3
            always @(posedge clk) begin
                if (rst) begin
                    recip_m <= 0;
                    numer_m <= 0;
                    valid_m <= 0;
                end else begin
                    recip_m <= recip_s3;
                    numer_m <= numer_s3;
                    valid_m <= valid_s3;
                end
            end
        end else begin : gen_no_split_s3
            always @(*) begin
                recip_m = recip_s3;
                numer_m = numer_s3;
                valid_m = valid_s3;
            end
        end
    endgenerate
    wire signed [PROD_W-1:0] recip_ext_s3 = $signed({1'b0, recip_m});
    wire signed [PROD_W-1:0] numer_ext_s3 = {{(PROD_W-14){numer_m[13]}}, numer_m};
    wire signed [PROD_W-1:0] product_mul_s3;

    generate
        if (USE_DSP_MULT) begin : gen_product_dsp
            assign product_mul_s3 = numer_ext_s3 * recip_ext_s3;
        end else begin : gen_product_portable
            (* use_dsp = "no" *) wire signed [PROD_W-1:0] portable_product = numer_ext_s3 * recip_ext_s3;
            assign product_mul_s3 = portable_product;
        end
    endgenerate

    reg signed [PROD_W-1:0] product_s4;
    reg               valid_s4;

    always @(posedge clk) begin
        if (rst) begin
            product_s4 <= 0;
            valid_s4   <= 0;
        end else begin
            product_s4 <= product_mul_s3;
            valid_s4   <= valid_m;
        end
    end

    // ---------------------------------------------------------------------
    // Stage 5: Saturate and output
    // ---------------------------------------------------------------------
    wire signed [PROD_W-1:0] product_round_bias =
        (RECIP_SHIFT_W == 0) ? {PROD_W{1'b0}} :
        (product_s4 >= 0) ? ($signed({{(PROD_W-1){1'b0}}, 1'b1}) <<< (RECIP_SHIFT_W - 1)) :
                            -($signed({{(PROD_W-1){1'b0}}, 1'b1}) <<< (RECIP_SHIFT_W - 1));
    wire signed [PROD_W-1:0] product_q14_s4 =
        (RECIP_SHIFT_W == 0) ? product_s4 : ((product_s4 + product_round_bias) >>> RECIP_SHIFT_W);
    wire signed [PROD_W-1:0] sat_pos = 32767;
    wire signed [PROD_W-1:0] sat_neg = -32768;
    wire signed [15:0] obi_sat = (product_q14_s4 > sat_pos) ? 16'sh7FFF :
                                 (product_q14_s4 < sat_neg) ? 16'sh8000 :
                                 product_q14_s4[15:0];

    always @(posedge clk) begin
        if (rst) begin
            obi_out   <= 0;
            valid_out <= 0;
        end else begin
            obi_out   <= obi_sat;
            valid_out <= valid_s4;
        end
    end

endmodule
