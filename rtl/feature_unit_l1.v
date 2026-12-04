`timescale 1ns / 1ps
//
// feature_unit_l1.v — L1 OBI Feature Unit: Depth Imbalance
//
// Computes OBI = bid_total - ask_total across top-5 price levels.
// Pipeline depth: 4 cycles. Fully registered, fixed latency regardless of input.
//
// Architecture: balanced binary adder tree — two parallel trees (bid, ask),
// reducing critical path from 4 series-adder delays to 3 levels.
//
//   Stage 1: (L0+L1), (L2+L3)  — two parallel adds per side
//   Stage 2: (L0+L1+L2+L3)     — one add per side
//   Stage 3: total = prev + L4  — final sum per side
//   Stage 4: obi = bid_total - ask_total
//
// Input packing (both bid_depth and ask_depth):
//   [9:0]  = level 0, [19:10] = level 1, [29:20] = level 2,
//   [39:30] = level 3, [49:40] = level 4
//
// Depths are 10-bit (quantised at ingestion in axi_stream_slave).
// OBI output is 14-bit signed 2's complement, range [-5115, +5115].
//

module feature_unit_l1 #(
    parameter DEPTH_W = 10,   // per-level depth width post-quantisation
    parameter OBI_W   = 14    // signed output: covers -(5*1023) to +(5*1023)
)(
    input  wire                  clk,
    input  wire                  rst,         // synchronous, active high
    input  wire                  valid_in,
    input  wire [DEPTH_W*5-1:0]  bid_depth,   // 5 levels packed, L0 in LSBs
    input  wire [DEPTH_W*5-1:0]  ask_depth,
    output reg  [OBI_W-1:0]      obi_out,     // signed 2's complement
    output reg                   valid_out
);

    // -------------------------------------------------------------------------
    // Stage 1: Pairwise sums (L0+L1), (L2+L3); register L4 passthrough
    // -------------------------------------------------------------------------
    reg [DEPTH_W:0]   bid_p01_s1, bid_p23_s1;   // 11-bit: max 1023+1023=2046
    reg [DEPTH_W:0]   ask_p01_s1, ask_p23_s1;
    reg [DEPTH_W-1:0] bid_l4_s1,  ask_l4_s1;    // 10-bit passthrough
    reg               valid_s1;

    always @(posedge clk) begin
        if (rst) begin
            bid_p01_s1 <= {(DEPTH_W+1){1'b0}};
            bid_p23_s1 <= {(DEPTH_W+1){1'b0}};
            ask_p01_s1 <= {(DEPTH_W+1){1'b0}};
            ask_p23_s1 <= {(DEPTH_W+1){1'b0}};
            bid_l4_s1  <= {DEPTH_W{1'b0}};
            ask_l4_s1  <= {DEPTH_W{1'b0}};
            valid_s1   <= 1'b0;
        end else begin
            bid_p01_s1 <= bid_depth[DEPTH_W-1:0]           + bid_depth[DEPTH_W*2-1:DEPTH_W];
            bid_p23_s1 <= bid_depth[DEPTH_W*3-1:DEPTH_W*2] + bid_depth[DEPTH_W*4-1:DEPTH_W*3];
            ask_p01_s1 <= ask_depth[DEPTH_W-1:0]           + ask_depth[DEPTH_W*2-1:DEPTH_W];
            ask_p23_s1 <= ask_depth[DEPTH_W*3-1:DEPTH_W*2] + ask_depth[DEPTH_W*4-1:DEPTH_W*3];
            bid_l4_s1  <= bid_depth[DEPTH_W*5-1:DEPTH_W*4];
            ask_l4_s1  <= ask_depth[DEPTH_W*5-1:DEPTH_W*4];
            valid_s1   <= valid_in;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 2: Sum pairs — (L0+L1+L2+L3); register L4 passthrough
    // -------------------------------------------------------------------------
    reg [DEPTH_W+1:0] bid_p0123_s2, ask_p0123_s2;  // 12-bit: max 2046+2046=4092
    reg [DEPTH_W-1:0] bid_l4_s2,    ask_l4_s2;
    reg               valid_s2;

    always @(posedge clk) begin
        if (rst) begin
            bid_p0123_s2 <= {(DEPTH_W+2){1'b0}};
            ask_p0123_s2 <= {(DEPTH_W+2){1'b0}};
            bid_l4_s2    <= {DEPTH_W{1'b0}};
            ask_l4_s2    <= {DEPTH_W{1'b0}};
            valid_s2     <= 1'b0;
        end else begin
            bid_p0123_s2 <= bid_p01_s1 + bid_p23_s1;
            ask_p0123_s2 <= ask_p01_s1 + ask_p23_s1;
            bid_l4_s2    <= bid_l4_s1;
            ask_l4_s2    <= ask_l4_s1;
            valid_s2     <= valid_s1;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 3: Final sums — bid_total = L0+L1+L2+L3+L4, same for ask
    // -------------------------------------------------------------------------
    reg [DEPTH_W+2:0] bid_total_s3, ask_total_s3;  // 13-bit: max 4092+1023=5115
    reg               valid_s3;

    always @(posedge clk) begin
        if (rst) begin
            bid_total_s3 <= {(DEPTH_W+3){1'b0}};
            ask_total_s3 <= {(DEPTH_W+3){1'b0}};
            valid_s3     <= 1'b0;
        end else begin
            bid_total_s3 <= bid_p0123_s2 + bid_l4_s2;
            ask_total_s3 <= ask_p0123_s2 + ask_l4_s2;
            valid_s3     <= valid_s2;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 4: OBI = bid_total - ask_total (signed subtraction)
    // -------------------------------------------------------------------------
    // Extend 13-bit unsigned totals to 14-bit before subtracting to preserve sign.
    always @(posedge clk) begin
        if (rst) begin
            obi_out   <= {OBI_W{1'b0}};
            valid_out <= 1'b0;
        end else begin
            obi_out   <= $signed({1'b0, bid_total_s3}) - $signed({1'b0, ask_total_s3});
            valid_out <= valid_s3;
        end
    end

endmodule
