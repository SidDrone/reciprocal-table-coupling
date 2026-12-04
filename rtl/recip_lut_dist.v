`timescale 1ns / 1ps
//
// recip_lut_dist.v - Small Distributed Reciprocal LUT
//
// Purpose:
// - side-architecture support for the CLZ-normalised L2 experiment
// - keep the mantissa-indexed table small enough to map into LUTRAM /
//   distributed ROM rather than the BRAM-backed direct-index table
//
// Fixed-point format matches recip_lut.v:
//   output = round(2^14 / m)
// where m is the normalised mantissa represented by the LUT address.
//
// Read latency: 1 cycle (synchronous ROM read).
//

module recip_lut_dist #(
    parameter ADDR_W = 8,
    parameter DATA_W = 16,
    parameter INIT_FILE = "data/recip_lut_l2_clz.hex"
)(
    input  wire              clk,
    input  wire [ADDR_W-1:0] denom,
    output reg  [DATA_W-1:0] recip
);

    (* ram_style = "distributed" *)
    reg [DATA_W-1:0] mem [0:(1<<ADDR_W)-1];

    initial begin
        $readmemh(INIT_FILE, mem);
    end

    always @(posedge clk) begin
        recip <= mem[denom];
    end

endmodule
