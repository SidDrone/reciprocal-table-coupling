`timescale 1ns / 1ps
//
// imbalance_buffer_reg.v -- Stage 3: Register-Based Rolling OBI Buffer
//
// Functional twin of imbalance_buffer.v, but uses explicit registers/shift
// storage instead of BRAM. This supports the "register vs BRAM" architecture
// comparison while preserving the same 1-cycle interface latency:
//   valid_in at cycle N -> valid_out/obi_sum update at cycle N+1
//
// Parameters:
//   OBI_W -- OBI sample width (14 for L1, 16 for L2/L3)
//   N     -- window size
//   SUM_W -- accumulator width
//

module imbalance_buffer_reg #(
    parameter OBI_W = 16,
    parameter N     = 16,
    parameter SUM_W = OBI_W + 6
)(
    input  wire                    clk,
    input  wire                    rst,
    input  wire signed [OBI_W-1:0] obi_in,
    input  wire                    valid_in,

    output reg  signed [SUM_W-1:0] obi_sum,
    output reg                     valid_out
);

    reg signed [OBI_W-1:0] buf_mem [0:N-1];
    reg signed [OBI_W-1:0] obi_in_r;
    reg                    valid_r;

    integer i;

    // Stage A: align input/valid with the Stage B buffer update.
    always @(posedge clk) begin
        if (rst) begin
            obi_in_r <= 0;
            valid_r  <= 1'b0;
        end else if (valid_in) begin
            obi_in_r <= obi_in;
            valid_r  <= 1'b1;
        end else begin
            valid_r  <= 1'b0;
        end
    end

    // Stage B: update rolling window and sum.
    always @(posedge clk) begin
        if (rst) begin
            obi_sum   <= 0;
            valid_out <= 1'b0;
            for (i = 0; i < N; i = i + 1)
                buf_mem[i] <= 0;
        end else if (valid_r) begin
            obi_sum   <= obi_sum - buf_mem[N-1] + obi_in_r;
            valid_out <= 1'b1;

            for (i = N-1; i > 0; i = i - 1)
                buf_mem[i] <= buf_mem[i-1];
            buf_mem[0] <= obi_in_r;
        end else begin
            valid_out <= 1'b0;
        end
    end

endmodule
