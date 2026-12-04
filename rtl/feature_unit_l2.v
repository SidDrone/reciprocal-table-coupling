`timescale 1ns / 1ps
//
// feature_unit_l2.v - L2 OBI Feature Unit: Normalised Depth Imbalance
//
// Computes OBI = (bid_total - ask_total) / (bid_total + ask_total)
// using a reciprocal BRAM LUT to avoid multi-cycle division.
//
// Output is 16-bit signed Q2.14 fixed-point, range (-1.0, +1.0).
// Result is negative when ask-heavy, positive when bid-heavy.
// 1.0 = 0x4000 = 16384. Saturates to +/-1.0 only if one book side is empty.
//
// OBI_W is 16 (not 14). Decision: Q2.14 encoding of 1.0 = 16384 requires 15 bits
// minimum. 14-bit was one bit short - the value +1.0 was unrepresentable.
// Widened to 16 for clean alignment with recip_lut output width (16-bit).
// L1 remains 14-bit - L1 OBI is a plain integer (range -5115 to +5115),
// not fixed-point. Different physical quantities, different widths by design.
//
// Pipeline depth: 5 cycles (1 more than L1).
//
//   Stage 1: Full bid_total, ask_total registered
//   Stage 2: numer = bid_total - ask_total registered; BRAM read issued from
//            combinational denom_out derived from the Stage 1 totals
//   Stage 3: recip arrives from BRAM; numer delayed for alignment
//   Stage 4: product = numer * recip registered
//   Stage 5: obi = saturate(product) - 16-bit Q2.14 output
//
// This candidate keeps L2 at 5 stages by registering complete bid_total and
// ask_total in Stage 1. denom_out is then formed combinationally from those
// registered totals, so the BRAM address path is only one add + clamp.
//
// Fixed-point arithmetic (F = RECIP_FRAC_W, entry width RECIP_W = F + 2):
//   recip   = round(2^F / denom)    - RECIP_W-bit unsigned Q2.F
//   numer   = bid_total - ask_total - 14-bit signed, range [-5115, +5115]
//   product = numer * recip         - signed, Q.F
//   obi_out = saturate(round(product / 2^(F-14))) - 16-bit Q2.14
//
// Entry width (EXP-083, 2026-10-24): a 4096 x 18 table costs the same BRAM18
// as 4096 x 16, so the adopted configuration is RECIP_W = 18 / F = 16 (top.v),
// rounded back to Q2.14 at the output (round half up, folded into the
// multiply as a constant addend). The module defaults (16 / 14) reproduce the
// board-measured build bit for bit: with F = 14 there is no shift and no
// rounding term.
//
// Dependency: recip_lut.v must be instantiated externally and its output
// connected to recip_in. The BRAM read is initiated from denom_out derived
// from the Stage 1 totals - recip_in arrives aligned with Stage 3.
//
// Ports marked *_out / *_in for the recip_lut interface allow the LUT to be
// shared across L2 instances if needed, and keeps recip_lut testable standalone.
//

module feature_unit_l2 #(
    parameter DEPTH_W    = 10,
    parameter LUT_ADDR_W = 12,
    parameter OBI_W      = 16,
    parameter RECIP_W    = 16,
    parameter RECIP_FRAC_W = 14,
    parameter USE_DSP_MULT = 1
)(
    input  wire                  clk,
    input  wire                  rst,
    input  wire                  valid_in,
    input  wire [DEPTH_W*5-1:0]  bid_depth,
    input  wire [DEPTH_W*5-1:0]  ask_depth,

    // recip_lut interface - connect to recip_lut instance in top/testbench
    output wire [LUT_ADDR_W-1:0] denom_out,
    input  wire [RECIP_W-1:0]    recip_in,

    output reg  [OBI_W-1:0]      obi_out,
    output reg                   denom_clamped,
    output reg                   valid_out
);

    // -------------------------------------------------------------------------
    // Stage 1: Complete bid_total and ask_total
    // -------------------------------------------------------------------------
    reg [DEPTH_W+2:0] bid_total_s1, ask_total_s1;  // 13-bit, max 5115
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

    // -------------------------------------------------------------------------
    // Stage 2: Compute numerator; BRAM read in flight from Stage 1 totals
    // -------------------------------------------------------------------------
    reg signed [13:0] numer_s2;
    reg               denom_clamped_s2;
    reg               valid_s2;

    localparam [LUT_ADDR_W-1:0] LUT_ADDR_MAX = {LUT_ADDR_W{1'b1}};
    wire [DEPTH_W+3:0] denom_sum_s1 = bid_total_s1 + ask_total_s1;

    // denom_out is derived combinationally from the Stage 1 totals. The BRAM
    // therefore sees only one add + clamp on this path instead of the older
    // deeper tree into the address input.
    assign denom_out = (denom_sum_s1 > LUT_ADDR_MAX) ? LUT_ADDR_MAX : denom_sum_s1[LUT_ADDR_W-1:0];

    always @(posedge clk) begin
        if (rst) begin
            numer_s2 <= 0;
            denom_clamped_s2 <= 1'b0;
            valid_s2 <= 0;
        end else begin
            numer_s2 <= $signed({1'b0, bid_total_s1}) - $signed({1'b0, ask_total_s1});
            denom_clamped_s2 <= (denom_sum_s1 > LUT_ADDR_MAX);
            valid_s2 <= valid_s1;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 3: Capture recip from BRAM + delay numer for alignment
    // -------------------------------------------------------------------------
    reg signed [13:0] numer_s3;
    reg [RECIP_W-1:0] recip_s3;
    reg               denom_clamped_s3;
    reg               valid_s3;

    always @(posedge clk) begin
        if (rst) begin
            numer_s3 <= 0;
            recip_s3 <= 0;
            denom_clamped_s3 <= 1'b0;
            valid_s3 <= 0;
        end else begin
            numer_s3 <= numer_s2;
            recip_s3 <= recip_in;
            denom_clamped_s3 <= denom_clamped_s2;
            valid_s3 <= valid_s2;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 4: Register multiply result
    // -------------------------------------------------------------------------
    // PROD_W = 14 + RECIP_W: 30 bits at the 16 / 14 default (unchanged).
    localparam PROD_W    = 14 + RECIP_W;
    localparam OUT_SHIFT = RECIP_FRAC_W - 14;
    // Round-half-up addend for the Q2.F -> Q2.14 shift; zero when F = 14.
    localparam signed [PROD_W-1:0] ROUND_ADD =
        (OUT_SHIFT > 0) ? ({{(PROD_W-1){1'b0}}, 1'b1} <<< (OUT_SHIFT > 0 ? OUT_SHIFT - 1 : 0))
                        : {PROD_W{1'b0}};

    wire signed [PROD_W-1:0] recip_ext_s3 = $signed({1'b0, recip_s3});
    wire signed [PROD_W-1:0] numer_ext_s3 = {{(PROD_W-14){numer_s3[13]}}, numer_s3};
    wire signed [PROD_W-1:0] product_mul_s3;

    generate
        if (USE_DSP_MULT) begin : gen_product_dsp
            assign product_mul_s3 = numer_ext_s3 * recip_ext_s3 + ROUND_ADD;
        end else begin : gen_product_portable
            (* use_dsp = "no" *) wire signed [PROD_W-1:0] portable_product = numer_ext_s3 * recip_ext_s3 + ROUND_ADD;
            assign product_mul_s3 = portable_product;
        end
    endgenerate

    reg signed [PROD_W-1:0] product_s4;
    reg               denom_clamped_s4;
    reg               valid_s4;

    always @(posedge clk) begin
        if (rst) begin
            product_s4 <= 0;
            denom_clamped_s4 <= 1'b0;
            valid_s4   <= 0;
        end else begin
            product_s4 <= product_mul_s3;
            denom_clamped_s4 <= denom_clamped_s3;
            valid_s4   <= valid_s3;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 5: Saturate and output
    // -------------------------------------------------------------------------
    // Arithmetic shift back to Q2.14 (a no-op at F = 14), then saturate.
    wire signed [PROD_W-1:0] product_q14_s4 = product_s4 >>> OUT_SHIFT;
    wire signed [PROD_W-1:0] sat_pos = 32767;
    wire signed [PROD_W-1:0] sat_neg = -32768;
    wire signed [15:0] obi_sat = (product_q14_s4 > sat_pos) ? 16'sh7FFF :
                                 (product_q14_s4 < sat_neg) ? 16'sh8000 :
                                 product_q14_s4[15:0];

    always @(posedge clk) begin
        if (rst) begin
            obi_out   <= 0;
            denom_clamped <= 1'b0;
            valid_out <= 0;
        end else begin
            obi_out   <= obi_sat;
            denom_clamped <= denom_clamped_s4;
            valid_out <= valid_s4;
        end
    end

endmodule
