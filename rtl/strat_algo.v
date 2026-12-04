`timescale 1ns / 1ps
//
// strat_algo.v — Strategy Decision Core
//
// Receives OBI output from the active feature unit and compares against
// configurable thresholds to produce buy/sell/hold decisions with
// hardware-enforced risk gating.
//
// Parameterised for both L1 (integer OBI) and L2/L3 (Q2.14 fixed-point OBI):
//   OBI_W = 14, IS_FIXED_POINT = 0  → L1 integer thresholds
//   OBI_W = 16, IS_FIXED_POINT = 1  → L2/L3 Q2.14 thresholds
//
// Threshold examples:
//   L1: BUY_THRESH = 200  (buy when bid_total - ask_total > 200)
//   L2/L3: BUY_THRESH = 16'h2000 (buy when OBI > 0.5 in Q2.14)
//
// Same-cycle risk gating (critical — see code_strategy.md):
//   Gate condition is (trade_count_reg < MAX_TRADES) evaluated inline.
//   Do NOT use risk_ok wire as the gate — that introduces a 1-cycle lag,
//   causing MAX_TRADES+1 executions. Inline evaluation is atomic.
//
// risk_ok output is retained for ILA/VIO monitoring only.
//
// Pipeline: 1 registered output stage. Total added latency = 1 cycle.
// (Feature unit latency: L1/L2 = 4 cycles, L3 = 6 cycles — not included here)
//

module strat_algo #(
    parameter        OBI_W        = 16,           // 14 for L1, 16 for L2/L3
    parameter [21:0] BUY_THRESH   = 22'h002000,   // sum-domain; default +0.5 Q2.14 unscaled
    parameter [21:0] SELL_THRESH  = 22'h3FE000,   // sum-domain; default -0.5 Q2.14 unscaled
    parameter        MAX_TRADES   = 10            // risk limit
)(
    input  wire                  clk,
    input  wire                  rst,          // synchronous, active high
    input  wire signed [OBI_W-1:0] obi_in,
    input  wire                  valid_in,
    input  wire                  quality_ok,

    output reg                   buy_trigger,
    output reg                   sell_trigger,
    output reg                   hold,
    output wire                  risk_ok,      // monitoring only — not used as gate
    output reg [$clog2(MAX_TRADES+1)-1:0] trade_count
);

    // -------------------------------------------------------------------------
    // Risk gate — inline evaluation, not risk_ok wire (see header)
    // -------------------------------------------------------------------------
    assign risk_ok = (trade_count < MAX_TRADES);

    always @(posedge clk) begin
        if (rst) begin
            buy_trigger  <= 1'b0;
            sell_trigger <= 1'b0;
            hold         <= 1'b0;
            trade_count  <= 0;
        end else if (valid_in && !quality_ok && (trade_count < MAX_TRADES)) begin
            buy_trigger  <= 1'b0;
            sell_trigger <= 1'b0;
            hold         <= 1'b1;
        end else if (valid_in && (trade_count < MAX_TRADES)) begin
            // Buy zone: OBI above buy threshold
            if ($signed(obi_in) > $signed(BUY_THRESH[OBI_W-1:0])) begin
                buy_trigger  <= 1'b1;
                sell_trigger <= 1'b0;
                hold         <= 1'b0;
                trade_count  <= trade_count + 1;
            end
            // Sell zone: OBI below sell threshold
            else if ($signed(obi_in) < $signed(SELL_THRESH[OBI_W-1:0])) begin
                buy_trigger  <= 1'b0;
                sell_trigger <= 1'b1;
                hold         <= 1'b0;
                trade_count  <= trade_count + 1;
            end
            // Hold zone
            else begin
                buy_trigger  <= 1'b0;
                sell_trigger <= 1'b0;
                hold         <= 1'b1;
            end
        end else begin
            buy_trigger  <= 1'b0;
            sell_trigger <= 1'b0;
            hold         <= 1'b0;
        end
    end

endmodule
