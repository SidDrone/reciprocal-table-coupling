`timescale 1ns / 1ps
//
// ndvi_seg_kernel.v - NDVI = (a - b) / (a + b) with a SEGMENTED reciprocal table (EXP-109a):
// the fourth exponent placement on the NDVI kernel of rtl/ndvi_kernels.v (EXP-105), same
// ports, pipeline and output contract. a = NIR, b = red (16-bit Sentinel-2 L2A DN);
// numer = a - b (17-bit signed), d = a + b (17-bit). Output: signed Q2.14, saturated.
//
// Segmented table (as rtl/feature_unit_l2_seg.v, EXP-107): the first 2^K entries of the
// Q1.17 direct table; d is indexed directly below 2^K and by d >> G*s above it, with
// s the first segment where that index is below 2^K. The shift goes to the numerator as a
// constant per-segment shift, so the product carries the exponent:
//   s   = smallest s >= 0 with (d >> G*s) < 2^K
//   out = sat(((numer << (MAX_SH - G*s)) * T[d >> G*s] + 2^(OUT_SHIFT-1)) >> OUT_SHIFT)
//   MAX_SH = G*(NSEG-1), OUT_SHIFT = (RECIP_FRAC_W - 14) + MAX_SH
// K = 10, G = 2, NSEG = 5 covers d < 2^18, so every 17-bit d: the kernel never clamps
// (clamped is tied to 0, as in ndvi_clz_kernel).
//
// Pipeline, 5 cycles at one result per cycle:
//   S1 numer, d | S2 table read (segment and address from S1) | S3 entry and shifted
//   numerator captured | S4 numer * entry (one DSP48) | S5 shift, round half up, saturate
// Golden model: scripts/gen_ndvi_vectors.py --arch seg.
//

module ndvi_seg_kernel #(
    parameter K            = 10,
    parameter G            = 2,
    parameter NSEG         = 5,
    parameter RECIP_W      = 18,     // f + 1 (Q1.17)
    parameter RECIP_FRAC_W = 17,
    parameter INIT_FILE    = "data/recip_lut_l2_seg_m10_q1_17.hex"
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] a,
    input  wire [15:0] b,
    output reg  [15:0] ndvi_out,
    output reg         clamped
);
    localparam MAX_SH    = G * (NSEG - 1);
    localparam NUM_W     = 17 + MAX_SH;
    localparam PROD_W    = NUM_W + RECIP_W + 1;
    localparam OUT_SHIFT = (RECIP_FRAC_W - 14) + MAX_SH;
    localparam SEG_W     = (NSEG <= 2) ? 1 : (NSEG <= 4) ? 2 : 3;
    localparam signed [PROD_W-1:0] ROUND_ADD = {{(PROD_W-1){1'b0}}, 1'b1} <<< (OUT_SHIFT - 1);

    // S1
    reg signed [16:0] numer_s1;
    reg        [16:0] d_s1;
    always @(posedge clk) begin
        if (rst) begin numer_s1 <= 0; d_s1 <= 0; end
        else begin
            numer_s1 <= $signed({1'b0, a}) - $signed({1'b0, b});
            d_s1     <= a + b;
        end
    end

    // segment and table address from S1 (constant shifts only)
    wire [17+G*NSEG+K:0] d_pad = d_s1;
    reg  [SEG_W-1:0]     seg_c;
    reg  [K-1:0]         addr_c;
    integer ka;
    always @* begin
        seg_c  = {SEG_W{1'b0}};
        addr_c = d_s1[K-1:0];
        for (ka = 1; ka < NSEG; ka = ka + 1)
            if ((d_s1 >> (K + G * (ka - 1))) != 0) begin
                seg_c  = ka[SEG_W-1:0];
                addr_c = d_pad[G * ka +: K];
            end
    end

    // S2: synchronous table read
    wire [RECIP_W-1:0] recip_s2;
    recip_lut #(.ADDR_W(K), .DATA_W(RECIP_W), .INIT_FILE(INIT_FILE)) u_lut (
        .clk(clk), .denom(addr_c), .recip(recip_s2)
    );
    reg signed [16:0] numer_s2;
    reg [SEG_W-1:0]   seg_s2;
    always @(posedge clk) begin
        if (rst) begin numer_s2 <= 0; seg_s2 <= 0; end
        else begin numer_s2 <= numer_s1; seg_s2 <= seg_c; end
    end

    // numerator shifted by the per-segment constant MAX_SH - G*s
    wire signed [NUM_W-1:0] numer_ext = {{(NUM_W-17){numer_s2[16]}}, numer_s2};
    reg  signed [NUM_W-1:0] numer_sh;
    integer kn;
    always @* begin
        numer_sh = numer_ext <<< MAX_SH;
        for (kn = 1; kn < NSEG; kn = kn + 1)
            if (seg_s2 == kn[SEG_W-1:0])
                numer_sh = numer_ext <<< (MAX_SH - G * kn);
    end

    // S3, S4
    reg signed [NUM_W-1:0]  numer_s3;
    reg [RECIP_W-1:0]       recip_s3;
    reg signed [PROD_W-1:0] product_s4;
    always @(posedge clk) begin
        if (rst) begin
            numer_s3 <= 0; recip_s3 <= 0; product_s4 <= 0;
        end else begin
            numer_s3   <= numer_sh;
            recip_s3   <= recip_s2;
            product_s4 <= numer_s3 * $signed({1'b0, recip_s3}) + ROUND_ADD;
        end
    end

    // S5
    wire signed [PROD_W-1:0] q = product_s4 >>> OUT_SHIFT;
    always @(posedge clk) begin
        if (rst) begin ndvi_out <= 0; clamped <= 1'b0; end
        else begin
            ndvi_out <= (q > 32767) ? 16'sh7FFF : (q < -32768) ? 16'sh8000 : q[15:0];
            clamped  <= 1'b0;
        end
    end
endmodule
