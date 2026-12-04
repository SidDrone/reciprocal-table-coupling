`timescale 1ns / 1ps
//
// feature_unit_l2_ss.v - L2 OBI, direct-indexed stored-shift reciprocal table
//
// Same pipeline, ports and table geometry (4096 x 18, one BRAM read) as
// feature_unit_l2.v, but each entry carries its own exponent instead of a
// shared fixed point (scripts/gen_recip_lut_ss.py):
//
//   entry[d] = {k'[3:0], M[m-1:0]},  M = round(2^(m - 1 + k') / d), M >= 2^(m-1)
//   obi      = round_half_up(numer * M * 2^(15 - m - k'))   (Q2.14, saturated)
// with m = MANT_W (default 14, the EXP-094 point: obi = round(numer * M * 2^(1-k'))).
// HIDDEN = 1 (EXP-104): the table omits M's leading 1 (always set), so the entry is
// {k'[3:0], M[m-2:0]} and the 1 is re-inserted at S3; same arithmetic.
//
// The relative entry error is <= 2^-14 for every d, independent of the
// address range, so precision no longer couples to range; the cost is the 4
// exponent bits in the word and a variable right shift (0..15) before the
// output register. Design-map point (TCAS-II pending item 3); not a deployed
// configuration.
//
// Pipeline depth: 5 cycles, stage for stage as feature_unit_l2:
//   S1 depth totals | S2 numer, BRAM address | S3 entry captured |
//   S4 numer * M (DSP) | S5 shift by k', round, saturate
//
// Rounding: t = (numer * M) << (16 - m), s = t >>> k', obi = (s + 1) >>> 1, which is
// floor(numer * M * 2^(15-m-k') + 1/2) exactly (round half up, as feature_unit_l2).
//
module feature_unit_l2_ss #(
    parameter DEPTH_W    = 10,
    parameter LUT_ADDR_W = 12,
    parameter OBI_W      = 16,
    parameter MANT_W     = 14,
    parameter SHIFT_W    = 4,
    parameter USE_DSP_MULT = 1,
    parameter SPLIT_S5   = 0,    // 1: shift/round and saturate in separate stages (latency 6)
    parameter HIDDEN     = 0     // 1: entry omits the mantissa's leading 1 (EXP-104)
)(
    input  wire                        clk,
    input  wire                        rst,
    input  wire                        valid_in,
    input  wire [DEPTH_W*5-1:0]        bid_depth,
    input  wire [DEPTH_W*5-1:0]        ask_depth,
    output wire [LUT_ADDR_W-1:0]       denom_out,
    input  wire [SHIFT_W+MANT_W-HIDDEN-1:0] entry_in,
    output reg  [OBI_W-1:0]            obi_out,
    output reg                         denom_clamped,
    output reg                         valid_out
);

    // ---- Stage 1: depth totals ----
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

    // ---- Stage 2: numerator; clamped BRAM address from the S1 totals ----
    reg signed [13:0] numer_s2;
    reg               denom_clamped_s2;
    reg               valid_s2;
    localparam [LUT_ADDR_W-1:0] LUT_ADDR_MAX = {LUT_ADDR_W{1'b1}};
    wire [DEPTH_W+3:0] denom_sum_s1 = bid_total_s1 + ask_total_s1;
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

    // ---- Stage 3: capture the entry; delay numer ----
    localparam STORED_W = MANT_W - HIDDEN;
    wire [MANT_W-1:0] mant_in;
    generate
        if (HIDDEN) begin : gen_hidden_one
            assign mant_in = {1'b1, entry_in[STORED_W-1:0]};
        end else begin : gen_full_mant
            assign mant_in = entry_in[MANT_W-1:0];
        end
    endgenerate
    reg signed [13:0]        numer_s3;
    reg [MANT_W-1:0]         mant_s3;
    reg [SHIFT_W-1:0]        kshift_s3;
    reg                      denom_clamped_s3;
    reg                      valid_s3;
    always @(posedge clk) begin
        if (rst) begin
            numer_s3 <= 0;
            mant_s3 <= 0;
            kshift_s3 <= 0;
            denom_clamped_s3 <= 1'b0;
            valid_s3 <= 0;
        end else begin
            numer_s3 <= numer_s2;
            mant_s3 <= mant_in;
            kshift_s3 <= entry_in[SHIFT_W+STORED_W-1:STORED_W];
            denom_clamped_s3 <= denom_clamped_s2;
            valid_s3 <= valid_s2;
        end
    end

    // ---- Stage 4: numer * M; exponent travels alongside ----
    localparam PROD_W = 14 + MANT_W + 1;     // signed x unsigned
    wire signed [PROD_W-1:0] mant_ext_s3  = $signed({1'b0, mant_s3});
    wire signed [PROD_W-1:0] numer_ext_s3 = {{(PROD_W-14){numer_s3[13]}}, numer_s3};
    wire signed [PROD_W-1:0] product_mul_s3;
    generate
        if (USE_DSP_MULT) begin : gen_product_dsp
            assign product_mul_s3 = numer_ext_s3 * mant_ext_s3;
        end else begin : gen_product_portable
            (* use_dsp = "no" *) wire signed [PROD_W-1:0] portable_product = numer_ext_s3 * mant_ext_s3;
            assign product_mul_s3 = portable_product;
        end
    endgenerate

    reg signed [PROD_W-1:0] product_s4;
    reg [SHIFT_W-1:0]       kshift_s4;
    reg                     denom_clamped_s4;
    reg                     valid_s4;
    always @(posedge clk) begin
        if (rst) begin
            product_s4 <= 0;
            kshift_s4 <= 0;
            denom_clamped_s4 <= 1'b0;
            valid_s4   <= 0;
        end else begin
            product_s4 <= product_mul_s3;
            kshift_s4 <= kshift_s3;
            denom_clamped_s4 <= denom_clamped_s3;
            valid_s4   <= valid_s3;
        end
    end

    // ---- Stage 5: variable shift by k', round half up, saturate ----
    // SPLIT_S5 = 1 registers the shifted, rounded value first and saturates in a
    // sixth stage (latency 6): the design-map test of whether the stored-shift
    // table's Fmax penalty is structural or only where the shifter sits (EXP-095).
    // General mantissa width m: obi = round(numer * M * 2^(15 - m - k')); with one
    // guard bit, t = product << (16 - m), then >>> k', +1, >>> 1. m = 14 gives << 2.
    localparam PRE = 16 - MANT_W;
    localparam T_W = PROD_W + PRE;
    wire signed [T_W-1:0] t_s4 = {product_s4, {PRE{1'b0}}};
    wire signed [T_W-1:0] s_s4 = t_s4 >>> kshift_s4;
    wire signed [T_W-1:0] r_s4 = (s_s4 + 1) >>> 1;
    wire signed [T_W-1:0] sat_pos = 32767;
    wire signed [T_W-1:0] sat_neg = -32768;

    reg signed [T_W-1:0] r_q;
    reg                  denom_clamped_q;
    reg                  valid_q;
    generate
        if (SPLIT_S5) begin : gen_split
            always @(posedge clk) begin
                if (rst) begin
                    r_q <= 0;
                    denom_clamped_q <= 1'b0;
                    valid_q <= 0;
                end else begin
                    r_q <= r_s4;
                    denom_clamped_q <= denom_clamped_s4;
                    valid_q <= valid_s4;
                end
            end
        end else begin : gen_single
            always @(*) begin
                r_q = r_s4;
                denom_clamped_q = denom_clamped_s4;
                valid_q = valid_s4;
            end
        end
    endgenerate

    wire signed [15:0] obi_sat = (r_q > sat_pos) ? 16'sh7FFF :
                                 (r_q < sat_neg) ? 16'sh8000 :
                                 r_q[15:0];
    always @(posedge clk) begin
        if (rst) begin
            obi_out   <= 0;
            denom_clamped <= 1'b0;
            valid_out <= 0;
        end else begin
            obi_out   <= obi_sat;
            denom_clamped <= denom_clamped_q;
            valid_out <= valid_q;
        end
    end

endmodule
