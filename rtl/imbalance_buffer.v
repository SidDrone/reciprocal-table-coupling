`timescale 1ns / 1ps
//
// imbalance_buffer.v — Stage 3: BRAM Circular Buffer for OBI History
//
// Maintains a rolling window of N OBI samples in BRAM.
// Outputs the windowed sum of OBI values — this is the statistic
// strat_algo compares against thresholds, not raw single-tick OBI.
//
// Using a sum (not mean) avoids a divide in hardware and is equivalent
// for threshold comparison — threshold is simply scaled by N.
//
// Read latency: 1 cycle (synchronous BRAM read) — absorbed as Stage 3.
// Write occurs on the same cycle as read (write-first mode not needed —
// we read the oldest sample being evicted, not the one just written).
//
// Pipeline addition: +1 cycle to all levels.
//   L1/L2: 4 + 1 = 5 cycles total
//   L3:    6 + 1 = 7 cycles total
//
// Parameters:
//   OBI_W   — OBI sample width (14 for L1, 16 for L2/L3)
//   DEPTH_W — accumulator width: OBI_W + log2(N) to prevent overflow
//   N       — window size (8, 16, 32, or 64 — swept in synthesis)
//
// (* ram_style = "block" *) forces BRAM inference.
// At N=64, OBI_W=16: 64 × 16-bit = 1 KB — well within one BRAM18.
//
// Circular buffer implementation:
//   write_ptr advances each valid cycle (mod N)
//   read_ptr = write_ptr (reads oldest sample — will be overwritten this cycle)
//   sum updated: sum = sum - evicted_sample + new_sample
//   evicted_sample arrives 1 cycle after read_ptr is issued (BRAM latency)
//   new_sample registered for alignment with evicted_sample
//

module imbalance_buffer #(
    parameter OBI_W   = 16,                      // input sample width
    parameter N       = 16,                      // window size
    parameter SUM_W   = OBI_W + 6               // sum width: OBI_W + log2(64) = OBI_W+6
)(
    input  wire                  clk,
    input  wire                  rst,
    input  wire signed [OBI_W-1:0] obi_in,
    input  wire                  valid_in,

    output reg  signed [SUM_W-1:0] obi_sum,     // rolling sum over N samples
    output reg                     valid_out
);

    // -------------------------------------------------------------------------
    // BRAM circular buffer — N entries × OBI_W bits
    // -------------------------------------------------------------------------
    (* ram_style = "block" *)
    reg signed [OBI_W-1:0] buf_mem [0:N-1];

    reg [$clog2(N)-1:0] write_ptr;

    // fill_ctr: counts N→0 after reset. While >0, BRAM holds stale data from
    // before reset — force evicted=0 so sum ramps up correctly from 0.
    // After N valid cycles the buffer is fully refreshed; switch to normal mode.
    reg [$clog2(N):0] fill_ctr;

    // -------------------------------------------------------------------------
    // Stage A: Issue read for oldest sample (= current write_ptr position,
    //          which is about to be overwritten). Register obi_in for alignment.
    // -------------------------------------------------------------------------
    reg signed [OBI_W-1:0] obi_in_r;
    reg                     valid_r;

    always @(posedge clk) begin
        if (rst) begin
            obi_in_r  <= 0;
            valid_r   <= 0;
            write_ptr <= 0;
        end else if (valid_in) begin
            obi_in_r  <= obi_in;
            valid_r   <= 1'b1;
            write_ptr <= (write_ptr == N-1) ? 0 : write_ptr + 1;
        end else begin
            valid_r  <= 1'b0;
        end
    end

    // BRAM read — 1-cycle latency
    reg signed [OBI_W-1:0] evicted;
    always @(posedge clk) begin
        evicted <= buf_mem[write_ptr];   // read oldest (synchronous)
    end

    // Mask stale BRAM reads during fill phase
    wire signed [OBI_W-1:0] evicted_use = (fill_ctr > 0) ? {OBI_W{1'b0}} : evicted;

    // BRAM write — write new sample to the slot just read
    always @(posedge clk) begin
        if (valid_r) begin
            buf_mem[(write_ptr == 0) ? N-1 : write_ptr-1] <= obi_in_r;
        end
    end

    // -------------------------------------------------------------------------
    // Stage B: Update rolling sum — sum = sum - evicted + new_sample
    // evicted and obi_in_r are now aligned (both 1 cycle delayed from valid_in)
    // -------------------------------------------------------------------------
    // Initialise sum to 0 — first N ticks fill the buffer with zeros,
    // so sum ramps up correctly without a separate fill-phase flag.

    always @(posedge clk) begin
        if (rst) begin
            fill_ctr  <= N;
            obi_sum   <= 0;
            valid_out <= 0;
        end else if (valid_r) begin
            if (fill_ctr > 0) fill_ctr <= fill_ctr - 1;
            obi_sum   <= obi_sum - evicted_use + obi_in_r;
            valid_out <= 1'b1;
        end else begin
            valid_out <= 1'b0;
        end
    end

    // Initialise BRAM to zero (simulation — synthesis uses default 0)
    integer i;
    initial begin
        for (i = 0; i < N; i = i+1)
            buf_mem[i] = 0;
    end

endmodule
