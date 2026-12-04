`timescale 1ns / 1ps
//
// axi_stream_slave.v — AXI-Stream Slave: Order Book Snapshot Ingestion
//
// Receives a top-5 bid/ask order book snapshot from the PS AXI-Stream master.
// Outputs structured, quantised depth vectors to the PL feature pipeline.
//
// Input packet format (PS sends one transaction per tick):
//   Total width: 200 bits = 5 bid levels + 5 ask levels, each 20 bits wide.
//   Each level: [19:10] = price (10-bit, unused by feature units)
//               [9:0]   = volume (10-bit, already quantised at PS side)
//
//   Bit layout (LSB first):
//   [19:0]   = bid level 0 (closest to mid)
//   [39:20]  = bid level 1
//   [59:40]  = bid level 2
//   [79:60]  = bid level 3
//   [99:80]  = bid level 4
//   [119:100] = ask level 0
//   [139:120] = ask level 1
//   [159:140] = ask level 2
//   [179:160] = ask level 3
//   [199:180] = ask level 4
//
// Volume quantisation:
//   Raw volumes from the order book can be large. PS-side Python (axi_tx.py)
//   quantises to 10 bits before transmission: quant_vol = min(raw_vol, 1023).
//   This module extracts the pre-quantised 10-bit volumes directly.
//   The quantisation decision is documented in Section 3 as an explicit
//   precision-resource tradeoff (bounds the recip_lut denominator to 10 bits).
//
// AXI-Stream handshake:
//   Standard TVALID/TREADY handshake. This module asserts TREADY when it can
//   accept data. A transfer occurs when both TVALID and TREADY are high on a
//   rising clock edge.
//
//   TDATA width: 200 bits (parameterised as TDATA_W).
//   No TLAST, TKEEP, TSTRB — single-beat transactions only (one tick = one beat).
//
// Output:
//   bid_depth, ask_depth: 50-bit packed vectors (5 × 10-bit depths).
//   valid_out: asserted for one cycle when a new snapshot has been captured.
//   Outputs are registered — stable for at least one cycle after valid_out.
//
// CDC note:
//   TVALID from PS crosses into PL clock domain. Instantiate cdc_sync on
//   TVALID in the block design / top.v before connecting to this module.
//   This module assumes all inputs are already in the PL clock domain.
//

module axi_stream_slave #(
    parameter DEPTH_W  = 10,            // bits per depth level (post-quantisation)
    parameter N_LEVELS = 5,             // number of price levels per side
    parameter TDATA_W  = 200            // total AXI-Stream data width
)(
    input  wire                  clk,
    input  wire                  rst,       // synchronous, active high

    // AXI-Stream slave interface (PL clock domain — CDC applied upstream)
    input  wire [TDATA_W-1:0]    s_axis_tdata,
    input  wire                  s_axis_tvalid,
    output reg                   s_axis_tready,

    // Output to feature pipeline
    output reg  [DEPTH_W*N_LEVELS-1:0] bid_depth,  // 50-bit packed
    output reg  [DEPTH_W*N_LEVELS-1:0] ask_depth,  // 50-bit packed
    output reg                         valid_out
);

    // Level stride: each level occupies 20 bits (10 price + 10 volume)
    localparam LEVEL_W = 20;
    localparam VOL_OFF = 0;   // volume in [9:0] of each level field

    // -------------------------------------------------------------------------
    // TREADY — always ready to accept in this design.
    // The pipeline is always running; no backpressure to PS.
    // If a tick arrives while we're processing, it overwrites — PS controls
    // tick rate and must not send faster than pipeline can absorb.
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) s_axis_tready <= 1'b0;
        else     s_axis_tready <= 1'b1;
    end

    // -------------------------------------------------------------------------
    // Capture snapshot on valid transfer (tvalid & tready)
    // Extract 10-bit volumes from each level field; ignore price bits.
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            bid_depth <= {(DEPTH_W*N_LEVELS){1'b0}};
            ask_depth <= {(DEPTH_W*N_LEVELS){1'b0}};
            valid_out <= 1'b0;
        end else if (s_axis_tvalid && s_axis_tready) begin
            // Bid levels — bits [99:0], 5 × 20-bit fields, volume in [9:0] of each
            bid_depth[DEPTH_W*1-1:DEPTH_W*0] <= s_axis_tdata[LEVEL_W*0 + VOL_OFF +: DEPTH_W];
            bid_depth[DEPTH_W*2-1:DEPTH_W*1] <= s_axis_tdata[LEVEL_W*1 + VOL_OFF +: DEPTH_W];
            bid_depth[DEPTH_W*3-1:DEPTH_W*2] <= s_axis_tdata[LEVEL_W*2 + VOL_OFF +: DEPTH_W];
            bid_depth[DEPTH_W*4-1:DEPTH_W*3] <= s_axis_tdata[LEVEL_W*3 + VOL_OFF +: DEPTH_W];
            bid_depth[DEPTH_W*5-1:DEPTH_W*4] <= s_axis_tdata[LEVEL_W*4 + VOL_OFF +: DEPTH_W];
            // Ask levels — bits [199:100], same layout offset by 5 levels
            ask_depth[DEPTH_W*1-1:DEPTH_W*0] <= s_axis_tdata[LEVEL_W*5 + VOL_OFF +: DEPTH_W];
            ask_depth[DEPTH_W*2-1:DEPTH_W*1] <= s_axis_tdata[LEVEL_W*6 + VOL_OFF +: DEPTH_W];
            ask_depth[DEPTH_W*3-1:DEPTH_W*2] <= s_axis_tdata[LEVEL_W*7 + VOL_OFF +: DEPTH_W];
            ask_depth[DEPTH_W*4-1:DEPTH_W*3] <= s_axis_tdata[LEVEL_W*8 + VOL_OFF +: DEPTH_W];
            ask_depth[DEPTH_W*5-1:DEPTH_W*4] <= s_axis_tdata[LEVEL_W*9 + VOL_OFF +: DEPTH_W];
            valid_out <= 1'b1;
        end else begin
            valid_out <= 1'b0;
        end
    end

endmodule
