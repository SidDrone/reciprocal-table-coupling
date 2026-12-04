`timescale 1ns / 1ps
//
// cdc_sync.v — Two-Stage Flip-Flop Synchroniser
//
// Synchronises a single-bit signal crossing from one clock domain to another.
// Standard 2FF metastability mitigation — mandatory for any signal crossing
// a clock domain boundary at an IEEE venue.
//
// Usage in this design:
//   AXI-Stream valid/ready signals cross from PS clock domain to PL clock domain.
//   Instantiate one cdc_sync per signal crossing the boundary.
//
// Properties:
//   - 2-cycle latency in the destination domain
//   - Does NOT handle multi-bit buses — each bit needs its own instance,
//     or use a proper CDC FIFO for multi-bit data paths
//   - Appropriate for slowly-changing control signals (valid, ready)
//   - Not appropriate for high-speed data — data path uses AXI-Stream
//     protocol guarantees, only handshake signals need synchronisation
//

module cdc_sync (
    input  wire dst_clk,    // destination clock domain
    input  wire src_bit,    // asynchronous input from source domain
    output wire synced_bit  // synchronised output in dst_clk domain
);

    (* ASYNC_REG = "TRUE" *) reg stage1;
    (* ASYNC_REG = "TRUE" *) reg stage2;

    always @(posedge dst_clk) begin
        stage1 <= src_bit;
        stage2 <= stage1;
    end

    assign synced_bit = stage2;

endmodule
