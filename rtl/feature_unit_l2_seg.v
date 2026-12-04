`timescale 1ns / 1ps
//
// feature_unit_l2_seg.v - L2 OBI Feature Unit: segmented (coarse-normalized)
// reciprocal table.
//
// Candidate architecture between the two L2 division paths already in the repo:
//   feature_unit_l2     direct index, clamps d above 2^w - 1 (and gates on it)
//   feature_unit_l2_clz full leading-one normalization, 14-way barrel shifts
//
// Here the table is indexed DIRECTLY below 2^M and by a right-shifted denominator
// above it, in steps of G bits:
//
//   s     = smallest s >= 0 with (d >> G*s) < 2^M        segment, 0 .. NSEG-1
//   idx   = d >> (G*s)                                   table address, M bits
//   recip = T[idx] = round(2^F / idx)                    ONE shared table, the first
//                                                        2^M entries of the direct one
//                                                        (Q1.F in F+1 bits, T[0] = 0)
//   obi   = sat(round(numer * recip / 2^(F - 14 + G*s)))
//
// So the whole post-ingestion denominator range (DENOM_W bits) is covered with a
// 2^M-entry table and NO clamp. Segment 0 is bit-identical to the direct table;
// segments s >= 1 drop G*s low bits of d (relative error < 2^-(M-G), one-sided).
// Worst-case relative error of the reciprocal, over every d:
//
//   delta <= 2^(M - F - 1)  +  2^-(M - G)        (rounding + index truncation)
//
// With no coarse segment (M = DENOM_W) the second term vanishes and this is the
// direct table's range-precision coupling. M = 12, G = 2 is the rule's 4096 x 18
// table with its clamp replaced by one shift; M = 11, G = 3 covers the same 14-bit
// range from a 2048 x 18 table, M = 10 from a 1024 x 18 table (one RAMB18).
//
// The variable output shift is moved onto the NUMERATOR, which is idle during the
// BRAM read: numer is pre-shifted left by G*(NSEG-1-s) in stage 3, so the product
// takes one constant shift and the stage-4/5 logic is the direct path's. The
// address path is one add + one NSEG:1 mux, where the direct path has one add +
// clamp.
//
// Pipeline depth: 5 cycles, stage for stage the same as feature_unit_l2.
//   Stage 1: bid_total, ask_total registered
//   Stage 2: numer and segment registered; BRAM read issued (address from the
//            Stage 1 totals: add + segment mux)
//   Stage 3: recip arrives from BRAM; numer pre-shifted by its segment
//   Stage 4: product = numer_sh * recip + rounding constant, registered
//   Stage 5: constant shift back to Q2.14, saturate
//
// Constraints: DENOM_W = DEPTH_W + 4; M + G*(NSEG-1) >= DENOM_W; NSEG <= 8.
// For a single DSP48E1 keep 14 + G*(NSEG-1) <= 18 and RECIP_W <= 24.
//
// Both shifts are written as one constant shift per segment, selected by the
// segment (an NSEG:1 mux). The first version computed the shift amount
// arithmetically (MAX_SH - G*seg); Vivado built a 32-bit subtractor and a general
// shifter for it, which became the critical path of the m = 10 and m = 12 points
// (synth_out/l2_seg_kernels, +1.2 ns against the direct kernel's +2.4 ns).
//
// Golden model: scripts/gen_l2_seg_vectors.py. Bench: tb/tb_feature_unit_l2_seg_exact.v.
//

module feature_unit_l2_seg #(
    parameter DEPTH_W      = 10,
    parameter M            = 10,   // table address bits (direct segment covers d < 2^M)
    parameter G            = 4,    // right-shift step per segment
    parameter NSEG         = 2,    // number of segments (shifts 0, G, .., G*(NSEG-1))
    parameter OBI_W        = 16,
    parameter RECIP_W      = 18,
    parameter RECIP_FRAC_W = 17,
    parameter USE_DSP_MULT = 1
)(
    input  wire                  clk,
    input  wire                  rst,
    input  wire                  valid_in,
    input  wire [DEPTH_W*5-1:0]  bid_depth,
    input  wire [DEPTH_W*5-1:0]  ask_depth,

    // recip_lut interface (2^M x RECIP_W, synchronous read)
    output wire [M-1:0]          denom_out,
    input  wire [RECIP_W-1:0]    recip_in,

    output reg  [OBI_W-1:0]      obi_out,
    output reg                   denom_coarse,   // 1 when the tick used a segment s >= 1
    output reg                   valid_out
);

    localparam DENOM_W  = DEPTH_W + 4;            // 14 bits, max 10230
    localparam MAX_SH   = G * (NSEG - 1);         // total numerator pre-shift range
    localparam NUM_W    = 14 + MAX_SH;            // pre-shifted numerator width
    localparam PROD_W   = NUM_W + RECIP_W;
    localparam OUT_SHIFT = RECIP_FRAC_W - 14 + MAX_SH;
    localparam SEG_W    = (NSEG <= 2) ? 1 : (NSEG <= 4) ? 2 : 3;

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
    // Stage 2: numerator + segment; BRAM read in flight from Stage 1 totals
    // -------------------------------------------------------------------------
    wire [DENOM_W-1:0] denom_sum_s1 = {1'b0, bid_total_s1} + {1'b0, ask_total_s1};

    // Segment k >= 1 is entered when d reaches 2^(M + G*(k-1)): an OR over the bits
    // at and above that position. The loop unrolls to a priority chain in which the
    // highest threshold reached wins; every shift in it is a constant.
    // Zero-padded so the part-select below stays in range for any M, G, NSEG.
    wire [DENOM_W+G*NSEG+M-1:0] denom_pad_s1 = denom_sum_s1;
    reg [SEG_W-1:0] seg_s1;
    reg [M-1:0]     denom_idx_s1;
    integer         ka;

    always @* begin
        seg_s1       = {SEG_W{1'b0}};
        denom_idx_s1 = denom_sum_s1[M-1:0];
        for (ka = 1; ka < NSEG; ka = ka + 1)
            if ((denom_sum_s1 >> (M + G * (ka - 1))) != 0) begin
                seg_s1       = ka[SEG_W-1:0];
                denom_idx_s1 = denom_pad_s1[G * ka +: M];
            end
    end

    assign denom_out = denom_idx_s1;

    reg signed [13:0] numer_s2;
    reg  [SEG_W-1:0]  seg_s2;
    reg               valid_s2;

    always @(posedge clk) begin
        if (rst) begin
            numer_s2 <= 0;
            seg_s2   <= 0;
            valid_s2 <= 0;
        end else begin
            numer_s2 <= $signed({1'b0, bid_total_s1}) - $signed({1'b0, ask_total_s1});
            seg_s2   <= seg_s1;
            valid_s2 <= valid_s1;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 3: capture recip from BRAM; pre-shift the numerator by its segment
    // -------------------------------------------------------------------------
    // Segment s takes a left shift of G*(NSEG-1-s): the finest segment gets the
    // largest pre-shift, so the product needs one constant right shift.
    wire signed [NUM_W-1:0] numer_ext_s2 = {{(NUM_W-14){numer_s2[13]}}, numer_s2};
    reg  signed [NUM_W-1:0] numer_sh_s2;
    integer                 kn;

    always @* begin
        numer_sh_s2 = numer_ext_s2 <<< MAX_SH;                 // segment 0
        for (kn = 1; kn < NSEG; kn = kn + 1)
            if (seg_s2 == kn[SEG_W-1:0])
                numer_sh_s2 = numer_ext_s2 <<< (MAX_SH - G * kn);
    end

    reg signed [NUM_W-1:0] numer_s3;
    reg [RECIP_W-1:0]      recip_s3;
    reg                    coarse_s3;
    reg                    valid_s3;

    always @(posedge clk) begin
        if (rst) begin
            numer_s3  <= 0;
            recip_s3  <= 0;
            coarse_s3 <= 1'b0;
            valid_s3  <= 0;
        end else begin
            numer_s3  <= numer_sh_s2;
            recip_s3  <= recip_in;
            coarse_s3 <= (seg_s2 != 0);
            valid_s3  <= valid_s2;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 4: Register multiply result (rounding constant folded in)
    // -------------------------------------------------------------------------
    localparam signed [PROD_W-1:0] ROUND_ADD =
        (OUT_SHIFT > 0) ? ({{(PROD_W-1){1'b0}}, 1'b1} <<< (OUT_SHIFT > 0 ? OUT_SHIFT - 1 : 0))
                        : {PROD_W{1'b0}};

    wire signed [PROD_W-1:0] recip_ext_s3 = $signed({1'b0, recip_s3});
    wire signed [PROD_W-1:0] numer_ext_s3 = {{(PROD_W-NUM_W){numer_s3[NUM_W-1]}}, numer_s3};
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
    reg                     coarse_s4;
    reg                     valid_s4;

    always @(posedge clk) begin
        if (rst) begin
            product_s4 <= 0;
            coarse_s4  <= 1'b0;
            valid_s4   <= 0;
        end else begin
            product_s4 <= product_mul_s3;
            coarse_s4  <= coarse_s3;
            valid_s4   <= valid_s3;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 5: constant shift back to Q2.14, saturate, output
    // -------------------------------------------------------------------------
    wire signed [PROD_W-1:0] product_q14_s4 = product_s4 >>> OUT_SHIFT;
    wire signed [PROD_W-1:0] sat_pos = 32767;
    wire signed [PROD_W-1:0] sat_neg = -32768;
    wire signed [15:0] obi_sat = (product_q14_s4 > sat_pos) ? 16'sh7FFF :
                                 (product_q14_s4 < sat_neg) ? 16'sh8000 :
                                 product_q14_s4[15:0];

    always @(posedge clk) begin
        if (rst) begin
            obi_out      <= 0;
            denom_coarse <= 1'b0;
            valid_out    <= 0;
        end else begin
            obi_out      <= obi_sat;
            denom_coarse <= coarse_s4;
            valid_out    <= valid_s4;
        end
    end

endmodule
