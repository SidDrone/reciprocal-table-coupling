`timescale 1ns / 1ps
//
// ndvi_kernels.v - NDVI = (a - b) / (a + b) as its own fixed-latency kernel (EXP-105),
// one per exponent placement. a = NIR, b = red: 16-bit unsigned Sentinel-2 L2A DN.
// numer = a - b (17-bit signed), d = a + b (17-bit). Output: signed Q2.14, saturated.
//
// Pipeline, 5 cycles at one result per cycle (6 for ndvi_clz_kernel with SPLIT = 1):
//   S1 numer, d | S2 table read (address formed from S1) | S3 entry captured |
//   S4 numer * entry (one DSP48) | S5 shift, round half up, saturate
//
// Same arithmetic contracts as the order-book kernels (golden models in
// scripts/gen_ndvi_vectors.py):
//   shared  : Q1.f table T[d] = round(2^f / d), d clamped to 2^ADDR_W - 1 and flagged;
//             out = sat((numer * T + 2^(f-15)) >> (f - 14))
//   stored  : hidden-1 table {k'[3:0], M[m-2:0]}, M = round(2^(m-1+k') / d);
//             out = sat((((numer * M) << (16 - m)) >> k') + 1) >> 1)
//   computed: s = highest set bit of d, 8-bit normalized index i, mantissa table
//             round(2^22 / (1 + i/256)); out = sat(((numer * mant) >> (s + 7)) + 1) >> 1);
//             covers every d, so it never clamps
// d = 0 (a = b = 0) gives numer = 0 and output 0 in every kernel.
//

module ndvi_shared_kernel #(
    parameter ADDR_W       = 14,
    parameter RECIP_W      = 19,     // f + 1 (Q1.f, EXP-104)
    parameter RECIP_FRAC_W = 18,
    parameter INIT_FILE    = "data/recip_lut_l2_w14_q1_18.hex"
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] a,
    input  wire [15:0] b,
    output reg  [15:0] ndvi_out,
    output reg         clamped
);
    localparam [16:0] D_MAX    = (1 << ADDR_W) - 1;
    localparam        PROD_W   = 17 + RECIP_W + 1;
    localparam        OUT_SHIFT = RECIP_FRAC_W - 14;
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
    wire              clamp_c = d_s1 > D_MAX;
    wire [ADDR_W-1:0] addr    = clamp_c ? D_MAX[ADDR_W-1:0] : d_s1[ADDR_W-1:0];

    // S2: synchronous table read
    wire [RECIP_W-1:0] recip_s2;
    recip_lut #(.ADDR_W(ADDR_W), .DATA_W(RECIP_W), .INIT_FILE(INIT_FILE)) u_lut (
        .clk(clk), .denom(addr), .recip(recip_s2)
    );
    reg signed [16:0] numer_s2;
    reg               clamp_s2;
    // S3
    reg signed [16:0]  numer_s3;
    reg [RECIP_W-1:0]  recip_s3;
    reg                clamp_s3;
    // S4
    reg signed [PROD_W-1:0] product_s4;
    reg                     clamp_s4;
    always @(posedge clk) begin
        if (rst) begin
            numer_s2 <= 0; clamp_s2 <= 1'b0;
            numer_s3 <= 0; recip_s3 <= 0; clamp_s3 <= 1'b0;
            product_s4 <= 0; clamp_s4 <= 1'b0;
        end else begin
            numer_s2 <= numer_s1; clamp_s2 <= clamp_c;
            numer_s3 <= numer_s2; recip_s3 <= recip_s2; clamp_s3 <= clamp_s2;
            product_s4 <= numer_s3 * $signed({1'b0, recip_s3}) + ROUND_ADD;
            clamp_s4 <= clamp_s3;
        end
    end

    // S5
    wire signed [PROD_W-1:0] q = product_s4 >>> OUT_SHIFT;
    always @(posedge clk) begin
        if (rst) begin ndvi_out <= 0; clamped <= 1'b0; end
        else begin
            ndvi_out <= (q > 32767) ? 16'sh7FFF : (q < -32768) ? 16'sh8000 : q[15:0];
            clamped  <= clamp_s4;
        end
    end
endmodule


module ndvi_stored_kernel #(
    parameter ADDR_W    = 14,
    parameter MANT_W    = 7,         // m; the table stores m - 1 bits (leading 1 hidden)
    parameter INIT_FILE = "data/recip_lut_l2_ss_w14_m7_h.hex"
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] a,
    input  wire [15:0] b,
    output reg  [15:0] ndvi_out,
    output reg         clamped
);
    localparam [16:0] D_MAX  = (1 << ADDR_W) - 1;
    localparam        EW     = 4 + MANT_W - 1;
    localparam        PROD_W = 17 + MANT_W + 1;
    localparam        T_W    = PROD_W + 16 - MANT_W;

    reg signed [16:0] numer_s1;
    reg        [16:0] d_s1;
    always @(posedge clk) begin
        if (rst) begin numer_s1 <= 0; d_s1 <= 0; end
        else begin
            numer_s1 <= $signed({1'b0, a}) - $signed({1'b0, b});
            d_s1     <= a + b;
        end
    end
    wire              clamp_c = d_s1 > D_MAX;
    wire [ADDR_W-1:0] addr    = clamp_c ? D_MAX[ADDR_W-1:0] : d_s1[ADDR_W-1:0];

    wire [EW-1:0] entry_s2;
    recip_lut #(.ADDR_W(ADDR_W), .DATA_W(EW), .INIT_FILE(INIT_FILE)) u_lut (
        .clk(clk), .denom(addr), .recip(entry_s2)
    );
    reg signed [16:0]   numer_s2;
    reg                 clamp_s2;
    reg signed [16:0]   numer_s3;
    reg [MANT_W-1:0]    mant_s3;
    reg [3:0]           k_s3;
    reg                 clamp_s3;
    reg signed [PROD_W-1:0] product_s4;
    reg [3:0]           k_s4;
    reg                 clamp_s4;
    always @(posedge clk) begin
        if (rst) begin
            numer_s2 <= 0; clamp_s2 <= 1'b0;
            numer_s3 <= 0; mant_s3 <= 0; k_s3 <= 0; clamp_s3 <= 1'b0;
            product_s4 <= 0; k_s4 <= 0; clamp_s4 <= 1'b0;
        end else begin
            numer_s2 <= numer_s1; clamp_s2 <= clamp_c;
            numer_s3 <= numer_s2;
            mant_s3  <= {1'b1, entry_s2[MANT_W-2:0]};
            k_s3     <= entry_s2[EW-1:MANT_W-1];
            clamp_s3 <= clamp_s2;
            product_s4 <= numer_s3 * $signed({1'b0, mant_s3});
            k_s4 <= k_s3; clamp_s4 <= clamp_s3;
        end
    end

    wire signed [T_W-1:0] t = ($signed(product_s4) <<< (16 - MANT_W)) >>> k_s4;
    wire signed [T_W-1:0] q = (t + 1) >>> 1;
    always @(posedge clk) begin
        if (rst) begin ndvi_out <= 0; clamped <= 1'b0; end
        else begin
            ndvi_out <= (q > 32767) ? 16'sh7FFF : (q < -32768) ? 16'sh8000 : q[15:0];
            clamped  <= clamp_s4;
        end
    end
endmodule


module ndvi_clz_kernel #(
    parameter SPLIT     = 0,         // 1: register s and the index before the ROM (6 cycles)
    parameter INIT_FILE = "data/recip_lut_l2_clz.hex"
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] a,
    input  wire [15:0] b,
    output reg  [15:0] ndvi_out,
    output reg         clamped
);
    localparam PROD_W = 17 + 25;

    function [4:0] highest_set_bit;
        input [16:0] v;
        integer i;
        begin
            highest_set_bit = 5'd0;
            for (i = 0; i < 17; i = i + 1)
                if (v[i]) highest_set_bit = i[4:0];
        end
    endfunction

    reg signed [16:0] numer_s1;
    reg        [16:0] d_s1;
    always @(posedge clk) begin
        if (rst) begin numer_s1 <= 0; d_s1 <= 0; end
        else begin
            numer_s1 <= $signed({1'b0, a}) - $signed({1'b0, b});
            d_s1     <= a + b;
        end
    end
    wire [4:0]  s_c   = highest_set_bit(d_s1);
    wire [16:0] up_c  = d_s1 << (5'd8 - s_c);      // used when s < 8
    wire [16:0] dn_c  = d_s1 >> (s_c - 5'd8);      // used when s >= 8
    wire [7:0]  idx_c = (s_c >= 5'd8) ? dn_c[7:0] : up_c[7:0];

    // optional split: s and index registered before the ROM
    wire [7:0]        idx_r;
    wire [4:0]        s_r;
    wire signed [16:0] numer_r;
    generate
        if (SPLIT) begin : gen_split
            reg [7:0] idx_q; reg [4:0] s_q; reg signed [16:0] numer_q;
            always @(posedge clk) begin
                if (rst) begin idx_q <= 0; s_q <= 0; numer_q <= 0; end
                else begin idx_q <= idx_c; s_q <= s_c; numer_q <= numer_s1; end
            end
            assign idx_r = idx_q; assign s_r = s_q; assign numer_r = numer_q;
        end else begin : gen_direct
            assign idx_r = idx_c; assign s_r = s_c; assign numer_r = numer_s1;
        end
    endgenerate

    wire [23:0] mant_s2;
    recip_lut_dist #(.ADDR_W(8), .DATA_W(24), .INIT_FILE(INIT_FILE)) u_lut (
        .clk(clk), .denom(idx_r), .recip(mant_s2)
    );
    reg signed [16:0] numer_s2;
    reg [4:0]         s_s2;
    reg signed [16:0] numer_s3;
    reg [23:0]        mant_s3;
    reg [4:0]         s_s3;
    reg signed [PROD_W-1:0] product_s4;
    reg [4:0]         s_s4;
    always @(posedge clk) begin
        if (rst) begin
            numer_s2 <= 0; s_s2 <= 0;
            numer_s3 <= 0; mant_s3 <= 0; s_s3 <= 0;
            product_s4 <= 0; s_s4 <= 0;
        end else begin
            numer_s2 <= numer_r; s_s2 <= s_r;
            numer_s3 <= numer_s2; mant_s3 <= mant_s2; s_s3 <= s_s2;
            product_s4 <= numer_s3 * $signed({1'b0, mant_s3});
            s_s4 <= s_s3;
        end
    end

    wire [5:0]               sh = {1'b0, s_s4} + 6'd7;
    wire signed [PROD_W-1:0] t  = product_s4 >>> sh;
    wire signed [PROD_W-1:0] q  = (t + 1) >>> 1;
    always @(posedge clk) begin
        if (rst) begin ndvi_out <= 0; clamped <= 1'b0; end
        else begin
            ndvi_out <= (q > 32767) ? 16'sh7FFF : (q < -32768) ? 16'sh8000 : q[15:0];
            clamped  <= 1'b0;
        end
    end
endmodule
