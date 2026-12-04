`timescale 1ns / 1ps
//
// lut_regime_guard.v -- Exact rolling bad-tick window for LUT-clamp gating
//
// Tracks whether any of the last N valid feature ticks hit a LUT-denominator
// clamp condition. The update rule is exact: each valid tick shifts one new
// bad_tick bit into the window and evicts the oldest bit, mirroring the
// rolling-history semantics used by imbalance_buffer.
//
// Timing alignment:
// - valid_in / bad_tick_in correspond to the feature-unit output cadence
// - bad_tick_out / bad_regime_out are delayed by one cycle so they align with
//   imbalance_buffer valid_out / obi_sum in the stateful path
//

module lut_regime_guard #(
    parameter N = 16
)(
    input  wire clk,
    input  wire rst,
    input  wire bad_tick_in,
    input  wire valid_in,

    output reg  bad_tick_out,
    output reg  bad_regime_out
);

    reg [N-1:0] bad_hist;
    reg [$clog2(N+1)-1:0] bad_count;
    reg                   pending_bad_tick;
    reg                   pending_bad_regime;
    reg                   valid_d;

    wire oldest_bad = bad_hist[N-1];
    wire [$clog2(N+1)-1:0] bad_count_sub =
        bad_count - (oldest_bad ? {{($clog2(N+1)-1){1'b0}}, 1'b1} : {($clog2(N+1)){1'b0}});
    wire [$clog2(N+1)-1:0] bad_count_next =
        bad_count_sub + (bad_tick_in ? {{($clog2(N+1)-1){1'b0}}, 1'b1} : {($clog2(N+1)){1'b0}});

    always @(posedge clk) begin
        if (rst) begin
            bad_hist            <= {N{1'b0}};
            bad_count           <= {($clog2(N+1)){1'b0}};
            pending_bad_tick    <= 1'b0;
            pending_bad_regime  <= 1'b0;
            valid_d             <= 1'b0;
            bad_tick_out        <= 1'b0;
            bad_regime_out      <= 1'b0;
        end else begin
            bad_tick_out   <= valid_d ? pending_bad_tick : 1'b0;
            bad_regime_out <= valid_d ? pending_bad_regime : 1'b0;
            valid_d        <= valid_in;

            if (valid_in) begin
                bad_hist           <= {bad_hist[N-2:0], bad_tick_in};
                bad_count          <= bad_count_next;
                pending_bad_tick   <= bad_tick_in;
                pending_bad_regime <= (bad_count_next != {($clog2(N+1)){1'b0}});
            end else begin
                pending_bad_tick   <= 1'b0;
                pending_bad_regime <= 1'b0;
            end
        end
    end

endmodule
