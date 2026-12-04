`timescale 1ns / 1ps
//
// feature_unit_l2_div.v - L2 OBI Feature Unit: Divider Variant
//
// Synthesis-only comparison path for L2. Computes:
//   OBI = (bid_total - ask_total) / (bid_total + ask_total)
// directly with a behavioural divider rather than the reciprocal LUT.
//
// Output encoding matches feature_unit_l2: 16-bit signed Q2.14.
// This keeps the arithmetic contract stable so the architecture comparison
// isolates the implementation choice rather than changing the metric.
//
// Pipeline depth: 5 cycles.
//   Stage 1: Full bid_total, ask_total registered
//   Stage 2: numer and denom registered
//   Stage 3: scaled divide ((numer << 14) / denom) registered
//   Stage 4: quotient delayed / isolated from output stage
//   Stage 5: saturate to 16-bit signed Q2.14
//
// Notes:
// - denom is never clamped in this path; it uses the full post-ingestion sum.
// - This module exists to compare resource/timing/cycle implications against
//   the adopted reciprocal-LUT baseline. It is not the default design.
//

module feature_unit_l2_div #(
    parameter DEPTH_W = 10,
    parameter OBI_W   = 16
)(
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 valid_in,
    input  wire [DEPTH_W*5-1:0] bid_depth,
    input  wire [DEPTH_W*5-1:0] ask_depth,

    output reg  [OBI_W-1:0]     obi_out,
    output reg                  valid_out
);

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

    reg signed [13:0] numer_s2;
    reg [13:0]        denom_s2;
    reg               valid_s2;

    always @(posedge clk) begin
        if (rst) begin
            numer_s2 <= 0;
            denom_s2 <= 0;
            valid_s2 <= 0;
        end else begin
            numer_s2 <= $signed({1'b0, bid_total_s1}) - $signed({1'b0, ask_total_s1});
            denom_s2 <= bid_total_s1 + ask_total_s1;
            valid_s2 <= valid_s1;
        end
    end

    reg signed [27:0] quotient_s3;
    reg               valid_s3;

    wire signed [27:0] scaled_numer_s2 = $signed({{14{numer_s2[13]}}, numer_s2}) <<< 14;
    wire signed [27:0] quotient_next_s3 =
        (denom_s2 == 0) ? 28'sd0 : (scaled_numer_s2 / $signed({14'd0, denom_s2}));

    always @(posedge clk) begin
        if (rst) begin
            quotient_s3 <= 0;
            valid_s3    <= 0;
        end else begin
            quotient_s3 <= quotient_next_s3;
            valid_s3    <= valid_s2;
        end
    end

    reg signed [27:0] quotient_s4;
    reg               valid_s4;

    always @(posedge clk) begin
        if (rst) begin
            quotient_s4 <= 0;
            valid_s4    <= 0;
        end else begin
            quotient_s4 <= quotient_s3;
            valid_s4    <= valid_s3;
        end
    end

    wire signed [27:0] sat_pos = 28'sd32767;
    wire signed [27:0] sat_neg = -28'sd32768;
    wire signed [15:0] obi_sat = (quotient_s4 > sat_pos) ? 16'sh7FFF :
                                 (quotient_s4 < sat_neg) ? 16'sh8000 :
                                 quotient_s4[15:0];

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
