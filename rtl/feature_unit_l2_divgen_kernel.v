`timescale 1ns / 1ps
//
// feature_unit_l2_divgen_kernel.v -- L2 kernel with the Xilinx Divider
// Generator (div_gen v5.1) in place of the reciprocal LUT + multiply
//
// Synthesis-only vendor-IP baseline (TCAS-II experiment B). Matches the scope
// of feature_unit_l2_kernel.v (Upgrade E): depth sums in, 16-bit signed Q2.14
// OBI out, no AXI ingress / buffer / strategy logic. Only the division
// implementation changes, so resource and timing deltas isolate that choice.
//
// The divider IP itself (module DIV_IP) is generated per sweep point by
// scripts/synth_l2_divgen_sweep.tcl, which also passes the field widths below.
//
// Pipeline depth: DIV_LATENCY + 3 cycles.
//   Stage 1: Full bid_total, ask_total registered (same as feature_unit_l2)
//   Stage 2: numer, denom registered; these drive the IP's AXI-Stream inputs
//   IP:      DIV_LATENCY cycles (NonBlocking, tvalid tied high)
//   Stage 3: quotient mapped to Q2.14 and saturated to 16 bits
//
// FRAC_MODE = 0: dividend = numer << 14, integer quotient is Q2.14 directly
//                (same arithmetic as feature_unit_l2_div). Verified bit-exact
//                for Radix2 (EXP-082). This is the reported formulation.
// FRAC_MODE = 1: dividend = numer, quotient is {integer, FRAC_W-bit fraction}.
//                NOT Q2.14-exact: div_gen's signed fraction is scaled
//                2^-(FRAC_W-1). Kept only so the EXP-082 sweep reproduces.
//
// Radix2 only: tready is ignored, which is valid because Radix2 with
// clocks_per_division = 1 accepts every cycle. High_Radix accepts ~1/3 of
// cycles (tready low otherwise), so this wrapper does not support it.
// LOW_FIELD_W must follow the IP's output layout (dout_layout in the Tcl).
//
// The denominator is the full post-ingestion sum (no LUT-domain clamp), so
// this path is at least as accurate as the adopted LUT; denom_clamped is 0.
//

module feature_unit_l2_divgen_kernel #(
    parameter FRAC_MODE    = 0,
    parameter DIVIDEND_W   = 28,   // IP dividend_and_quotient_width
    parameter DIVISOR_W    = 15,   // IP divisor_width (signed: 14-bit denom + sign)
    parameter FRAC_W       = 14,   // fractional bits (FRAC_MODE = 1)
    parameter LOW_FIELD_W  = 16,   // byte-padded remainder/fraction field in dout
    parameter DOUT_W       = 48,   // m_axis_dout_tdata width
    parameter DIVIDEND_TW  = 32,   // byte-padded s_axis_dividend_tdata width
    parameter DIVISOR_TW   = 16    // byte-padded s_axis_divisor_tdata width
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [9:0]  bid0,
    input  wire [9:0]  bid1,
    input  wire [9:0]  bid2,
    input  wire [9:0]  bid3,
    input  wire [9:0]  bid4,
    input  wire [9:0]  ask0,
    input  wire [9:0]  ask1,
    input  wire [9:0]  ask2,
    input  wire [9:0]  ask3,
    input  wire [9:0]  ask4,
    output reg  [15:0] obi_out,
    output wire        denom_clamped
);

    assign denom_clamped = 1'b0;

    // Stage 1: totals (13-bit, max 5115)
    reg [12:0] bid_total_s1, ask_total_s1;
    always @(posedge clk) begin
        if (rst) begin
            bid_total_s1 <= 0;
            ask_total_s1 <= 0;
        end else begin
            bid_total_s1 <= bid0 + bid1 + bid2 + bid3 + bid4;
            ask_total_s1 <= ask0 + ask1 + ask2 + ask3 + ask4;
        end
    end

    // Stage 2: numer (14-bit signed), denom (14-bit unsigned, max 10230)
    reg signed [13:0] numer_s2;
    reg        [13:0] denom_s2;
    always @(posedge clk) begin
        if (rst) begin
            numer_s2 <= 0;
            denom_s2 <= 0;
        end else begin
            numer_s2 <= $signed({1'b0, bid_total_s1}) - $signed({1'b0, ask_total_s1});
            denom_s2 <= bid_total_s1 + ask_total_s1;
        end
    end

    wire signed [DIVIDEND_W-1:0] dividend = FRAC_MODE ? $signed(numer_s2)
                                                      : ($signed(numer_s2) <<< 14);
    wire signed [DIVISOR_W-1:0]  divisor  = $signed({1'b0, denom_s2});

    wire [DIVIDEND_TW-1:0] dividend_tdata = {{(DIVIDEND_TW-DIVIDEND_W){dividend[DIVIDEND_W-1]}}, dividend};
    wire [DIVISOR_TW-1:0]  divisor_tdata  = {{(DIVISOR_TW-DIVISOR_W){1'b0}}, divisor};
    wire [DOUT_W-1:0]      dout_tdata;
    wire                   dout_tvalid_unused;

    DIV_IP u_div (
        .aclk                   (clk),
        .s_axis_divisor_tvalid  (1'b1),
        .s_axis_divisor_tdata   (divisor_tdata),
        .s_axis_dividend_tvalid (1'b1),
        .s_axis_dividend_tdata  (dividend_tdata),
        .m_axis_dout_tvalid     (dout_tvalid_unused),
        .m_axis_dout_tdata      (dout_tdata)
    );

    // Quotient sits above the byte-padded low (remainder / fraction) field.
    wire signed [DIVIDEND_W-1:0] quot = dout_tdata[LOW_FIELD_W +: DIVIDEND_W];
    wire        [FRAC_W-1:0]     frac = dout_tdata[FRAC_W-1:0];

    wire signed [DIVIDEND_W+FRAC_W:0] q214 = FRAC_MODE ? $signed({quot, frac})
                                                       : $signed(quot);

    // Stage 3: saturate to 16-bit Q2.14
    wire signed [15:0] obi_sat = (q214 >  $signed(32'sh00007FFF)) ? 16'sh7FFF :
                                 (q214 <  $signed(-32'sh00008000)) ? 16'sh8000 :
                                 q214[15:0];
    always @(posedge clk) begin
        if (rst) obi_out <= 0;
        else     obi_out <= obi_sat;
    end

endmodule
