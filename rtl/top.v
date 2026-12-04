`timescale 1ns / 1ps
//
// top.v — Parameterised Top-Level Integration
//
// Instantiates the full pipeline for one OBI complexity level.
// OBI_LEVEL parameter selects which feature unit is active:
//   OBI_LEVEL = 1 → feature_unit_l1 (14-bit integer OBI)
//   OBI_LEVEL = 2 → feature_unit_l2 + recip_lut (default),
//                   feature_unit_l2_div, or feature_unit_l2_clz
//   OBI_LEVEL = 3 → feature_unit_l3 + recip_lut (16-bit Q2.14 OBI)
//
// Three synthesis runs → three bitstreams → tested sequentially in lab.
// This gives per-level resource numbers (LUT, BRAM, DSP, Fmax) needed
// for the synthesis results table. A combined design would give aggregate
// figures and break the BRAM/DSP discontinuity story.
//
// Pipeline (stateful mode):
//   axi_stream_slave
//     → cdc_sync (TVALID)
//     → feature_unit_lX [+ recip_lut for LUT-based L2/L3]
//     → imbalance_buffer
//     → strat_algo
//
// Stateless mode bypasses imbalance_buffer:
//   axi_stream_slave → cdc_sync → feature_unit_lX [+ recip_lut] → strat_algo
//
// Pipeline depths (feature unit + optional imbalance_buffer, before strat_algo):
//   L1: 4 + 1 = 5 cycles
//   L2: 5 + 1 = 6 cycles
//   L3: 6 + 1 = 7 cycles
//
// ILA probes (connected in block design, not here):
//   obi_out, obi_sum, buy_trigger, sell_trigger, hold, trade_count, risk_ok
//
// Parameters for strat_algo thresholds:
//   L1: integer thresholds (BUY_THRESH_L1, SELL_THRESH_L1)
//   L2: Q2.14 thresholds (BUY_THRESH_L2_FP, SELL_THRESH_L2_FP)
//   L3: Q2.14 thresholds (BUY_THRESH_L3_FP, SELL_THRESH_L3_FP)
//   Data-tuned from full-file BUF_N=16 rolling-sum distributions (EXP-057).
//

module top #(
    parameter OBI_LEVEL     = 1,            // 1, 2, or 3
    parameter DEPTH_W       = 10,
    parameter N_LEVELS      = 5,
    parameter TDATA_W       = 200,
    parameter BYPASS_CDC    = 0,            // 1 = same-clock ingress path, skip TVALID synchroniser
    parameter L2_LUT_ADDR_W = 12,           // L2 direct-index reciprocal-LUT address width
    parameter L2_RECIP_W    = 16,           // L2 LUT entry width (18 = adopted Q2.16, EXP-083; 16 = board build)
    parameter L2_RECIP_FRAC_W = 14,         // L2 LUT fraction bits (= L2_RECIP_W - 2); must match L2_LUT_INIT_FILE
    parameter L2_CLZ_LUT_ADDR_W = 8,        // L2 CLZ mantissa-LUT address width
    parameter L3_LUT_ADDR_W = 14,           // L3 reciprocal-LUT address width
    parameter L2_IMPL       = 0,            // 0 = reciprocal LUT, 1 = divider, 2 = CLZ-normalised LUT
    parameter PORTABLE_MULT = 0,            // 0 = default DSP-friendly style, 1 = cross-family portable no-DSP fallback
    parameter USE_STATE     = 1,            // 1 = rolling-sum stateful path, 0 = stateless raw-feature path
    parameter BUF_IMPL      = 0,            // 0 = BRAM imbalance_buffer, 1 = register imbalance_buffer_reg
    parameter BUF_N         = 16,           // imbalance_buffer window size
    parameter L2_LUT_INIT_FILE = "data/recip_lut.hex",
    parameter L2_CLZ_LUT_INIT_FILE = "data/recip_lut_l2_clz.hex",
    parameter L3_LUT_INIT_FILE = "data/recip_lut_l3.hex",
    // L1 thresholds (integer) — unsigned bits, sign interpreted via $signed() in localparams below
    parameter [13:0] BUY_THRESH_L1  = 14'h00C8,   // +200
    parameter [13:0] SELL_THRESH_L1 = 14'h3F38,   // -200 in 14-bit 2's complement
    // L2/L3 thresholds (Q2.14) — unsigned bits, sign interpreted via $signed() in localparams below
    parameter [15:0] BUY_THRESH_L2_FP  = 16'h2880,   // +0.6328
    parameter [15:0] SELL_THRESH_L2_FP = 16'hDE80,   // -0.5234
    parameter [15:0] BUY_THRESH_L3_FP  = 16'h2980,   // +0.6484
    parameter [15:0] SELL_THRESH_L3_FP = 16'hDE00,   // -0.5312
    parameter               MAX_TRADES     = 10
)(
    input  wire        clk,
    input  wire        rst,

    // AXI-Stream slave (from PS). When BYPASS_CDC=0, TVALID is synchronised here
    // via a 2-FF chain. When BYPASS_CDC=1 (DMA path — PS and PL share FCLK_CLK0),
    // TVALID is passed through directly.
    input  wire [TDATA_W-1:0] s_axis_tdata,
    input  wire               s_axis_tvalid_async,   // raw from PS, needs CDC
    output wire               s_axis_tready,

    // Decision outputs
    output wire        buy_trigger,
    output wire        sell_trigger,
    output wire        hold,
    output wire        risk_ok,
    output wire [3:0]  trade_count,       // $clog2(MAX_TRADES+1) = 4 for MAX_TRADES=10

    // Optional bring-up/debug visibility for the actual ingress point used by
    // the core pipeline. These are primarily consumed by the PYNQ wrapper/ILA
    // flow and can be left unconnected in the canonical RTL/testbench path.
    output wire [DEPTH_W*N_LEVELS-1:0] dbg_bid_depth,
    output wire [DEPTH_W*N_LEVELS-1:0] dbg_ask_depth,
    output wire                        dbg_ingress_valid,
    output wire                        dbg_feature_valid,
    output wire                        dbg_buf_valid,
    output wire                        dbg_bad_tick,
    output wire                        dbg_bad_regime
);

    // -------------------------------------------------------------------------
    // CDC: synchronise TVALID from PS clock domain to PL clock domain.
    // The hardware-project DMA path can bypass this because AXI DMA and the
    // core both run from the same PL clock.
    // -------------------------------------------------------------------------
    wire s_axis_tvalid;
    generate
        if (BYPASS_CDC) begin : gen_no_cdc
            assign s_axis_tvalid = s_axis_tvalid_async;
        end else begin : gen_cdc
            cdc_sync cdc_tvalid (
                .dst_clk   (clk),
                .src_bit   (s_axis_tvalid_async),
                .synced_bit(s_axis_tvalid)
            );
        end
    endgenerate

    // -------------------------------------------------------------------------
    // AXI-Stream slave — ingestion + volume extraction
    // -------------------------------------------------------------------------
    wire [DEPTH_W*N_LEVELS-1:0] bid_depth, ask_depth;
    wire                         ingress_valid;

    axi_stream_slave #(
        .DEPTH_W (DEPTH_W),
        .N_LEVELS(N_LEVELS),
        .TDATA_W (TDATA_W)
    ) u_slave (
        .clk           (clk),
        .rst           (rst),
        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tready (s_axis_tready),
        .bid_depth     (bid_depth),
        .ask_depth     (ask_depth),
        .valid_out     (ingress_valid)
    );

    assign dbg_bid_depth = bid_depth;
    assign dbg_ask_depth = ask_depth;
    assign dbg_ingress_valid = ingress_valid;

    // -------------------------------------------------------------------------
    // Threshold scaling: user specifies thresholds in raw OBI units.
    // strat_algo compares against the rolling SUM (not raw OBI), so thresholds
    // must be scaled by BUF_N.
    //   L1: sum-domain threshold = BUY_THRESH_L1 * BUF_N  (fits in 20-bit SUM_W)
    //   L2: sum-domain threshold = BUY_THRESH_L2_FP * BUF_N  (fits in 22-bit SUM_W)
    //   L3: sum-domain threshold = BUY_THRESH_L3_FP * BUF_N  (fits in 22-bit SUM_W)
    // -------------------------------------------------------------------------
    localparam signed [19:0] BUY_THRESH_L1_SUM  = $signed({{6{BUY_THRESH_L1[13]}},  BUY_THRESH_L1})  * BUF_N;
    localparam signed [19:0] SELL_THRESH_L1_SUM = $signed({{6{SELL_THRESH_L1[13]}}, SELL_THRESH_L1}) * BUF_N;
    localparam signed [21:0] BUY_THRESH_L2_FP_SUM  = $signed({{6{BUY_THRESH_L2_FP[15]}},  BUY_THRESH_L2_FP})  * BUF_N;
    localparam signed [21:0] SELL_THRESH_L2_FP_SUM = $signed({{6{SELL_THRESH_L2_FP[15]}}, SELL_THRESH_L2_FP}) * BUF_N;
    localparam signed [21:0] BUY_THRESH_L3_FP_SUM  = $signed({{6{BUY_THRESH_L3_FP[15]}},  BUY_THRESH_L3_FP})  * BUF_N;
    localparam signed [21:0] SELL_THRESH_L3_FP_SUM = $signed({{6{SELL_THRESH_L3_FP[15]}}, SELL_THRESH_L3_FP}) * BUF_N;
    localparam [15:0] BUY_THRESH_FP = (OBI_LEVEL == 2) ? BUY_THRESH_L2_FP : BUY_THRESH_L3_FP;
    localparam [15:0] SELL_THRESH_FP = (OBI_LEVEL == 2) ? SELL_THRESH_L2_FP : SELL_THRESH_L3_FP;
    localparam signed [21:0] BUY_THRESH_FP_SUM = (OBI_LEVEL == 2) ? BUY_THRESH_L2_FP_SUM : BUY_THRESH_L3_FP_SUM;
    localparam signed [21:0] SELL_THRESH_FP_SUM = (OBI_LEVEL == 2) ? SELL_THRESH_L2_FP_SUM : SELL_THRESH_L3_FP_SUM;

    // -------------------------------------------------------------------------
    // Feature unit — selected by OBI_LEVEL
    // Debug/monitor wires are sign-extended to 22 bits so testbenches can
    // observe the active decision path uniformly across all modes.
    // -------------------------------------------------------------------------
    wire               feature_valid;
    wire signed [21:0] feature_obi_dbg;
    wire signed [21:0] obi_sum_dbg;
    wire signed [21:0] strat_obi_dbg;
    wire               buf_valid_dbg;
    wire               strat_valid_dbg;

    assign dbg_feature_valid = feature_valid;
    assign dbg_buf_valid = buf_valid_dbg;

    generate
        if (OBI_LEVEL == 1) begin : gen_l1

            wire signed [13:0] obi_raw;

            feature_unit_l1 #(.DEPTH_W(DEPTH_W), .OBI_W(14)) u_feat (
                .clk      (clk), .rst(rst),
                .valid_in (ingress_valid),
                .bid_depth(bid_depth), .ask_depth(ask_depth),
                .obi_out  (obi_raw),
                .valid_out(feature_valid)
            );

            assign feature_obi_dbg = {{8{obi_raw[13]}}, obi_raw};

            if (USE_STATE) begin : gen_stateful
                wire signed [19:0] obi_sum;
                wire               buf_valid;

                if (BUF_IMPL == 0) begin : gen_buf_bram
                    imbalance_buffer #(.OBI_W(14), .N(BUF_N), .SUM_W(20)) u_buf (
                        .clk      (clk), .rst(rst),
                        .obi_in   (obi_raw), .valid_in(feature_valid),
                        .obi_sum  (obi_sum), .valid_out(buf_valid)
                    );
                end else begin : gen_buf_reg
                    imbalance_buffer_reg #(.OBI_W(14), .N(BUF_N), .SUM_W(20)) u_buf (
                        .clk      (clk), .rst(rst),
                        .obi_in   (obi_raw), .valid_in(feature_valid),
                        .obi_sum  (obi_sum), .valid_out(buf_valid)
                    );
                end

                strat_algo #(
                    .OBI_W      (20),
                    .BUY_THRESH (BUY_THRESH_L1_SUM),
                    .SELL_THRESH(SELL_THRESH_L1_SUM),
                    .MAX_TRADES (MAX_TRADES)
                ) u_strat (
                    .clk        (clk), .rst(rst),
                    .obi_in     (obi_sum), .valid_in(buf_valid), .quality_ok(1'b1),
                    .buy_trigger(buy_trigger), .sell_trigger(sell_trigger),
                    .hold(hold), .risk_ok(risk_ok), .trade_count(trade_count)
                );

                assign obi_sum_dbg   = {{2{obi_sum[19]}}, obi_sum};
                assign strat_obi_dbg = {{2{obi_sum[19]}}, obi_sum};
                assign buf_valid_dbg = buf_valid;
                assign strat_valid_dbg = buf_valid;
                assign dbg_bad_tick = 1'b0;
                assign dbg_bad_regime = 1'b0;
            end else begin : gen_stateless
                strat_algo #(
                    .OBI_W      (14),
                    .BUY_THRESH (BUY_THRESH_L1),
                    .SELL_THRESH(SELL_THRESH_L1),
                    .MAX_TRADES (MAX_TRADES)
                ) u_strat (
                    .clk        (clk), .rst(rst),
                    .obi_in     (obi_raw), .valid_in(feature_valid), .quality_ok(1'b1),
                    .buy_trigger(buy_trigger), .sell_trigger(sell_trigger),
                    .hold(hold), .risk_ok(risk_ok), .trade_count(trade_count)
                );

                assign obi_sum_dbg     = 22'sd0;
                assign strat_obi_dbg   = {{8{obi_raw[13]}}, obi_raw};
                assign buf_valid_dbg   = 1'b0;
                assign strat_valid_dbg = feature_valid;
                assign dbg_bad_tick = 1'b0;
                assign dbg_bad_regime = 1'b0;
            end

        end else begin : gen_l2_l3

            wire signed [15:0] obi_raw;
            wire               feature_bad_tick;

            if (OBI_LEVEL == 2) begin : gen_l2
                if (L2_IMPL == 0) begin : gen_l2_lut
                    wire [L2_LUT_ADDR_W-1:0] denom_out_l2;
                    wire [L2_RECIP_W-1:0]    recip_in_l2;
                    wire                     denom_clamped_l2;

                    recip_lut #(
                        .ADDR_W   (L2_LUT_ADDR_W),
                        .DATA_W   (L2_RECIP_W),
                        .INIT_FILE(L2_LUT_INIT_FILE)
                    ) u_lut (
                        .clk  (clk),
                        .denom(denom_out_l2),
                        .recip(recip_in_l2)
                    );

                    feature_unit_l2 #(.DEPTH_W(DEPTH_W), .LUT_ADDR_W(L2_LUT_ADDR_W), .OBI_W(16),
                                      .RECIP_W(L2_RECIP_W), .RECIP_FRAC_W(L2_RECIP_FRAC_W),
                                      .USE_DSP_MULT(PORTABLE_MULT ? 0 : 1)) u_feat (
                        .clk      (clk), .rst(rst),
                        .valid_in (ingress_valid),
                        .bid_depth(bid_depth), .ask_depth(ask_depth),
                        .denom_out(denom_out_l2), .recip_in(recip_in_l2),
                        .obi_out  (obi_raw), .denom_clamped(denom_clamped_l2), .valid_out(feature_valid)
                    );

                    assign feature_bad_tick = denom_clamped_l2;
                end else if (L2_IMPL == 1) begin : gen_l2_div
                    feature_unit_l2_div #(.DEPTH_W(DEPTH_W), .OBI_W(16)) u_feat (
                        .clk      (clk), .rst(rst),
                        .valid_in (ingress_valid),
                        .bid_depth(bid_depth), .ask_depth(ask_depth),
                        .obi_out  (obi_raw), .valid_out(feature_valid)
                    );

                    assign feature_bad_tick = 1'b0;
                end else begin : gen_l2_clz
                    wire [L2_CLZ_LUT_ADDR_W-1:0] lut_addr_l2_clz;
                    wire [23:0]                  recip_in_l2_clz;

                    recip_lut_dist #(
                        .ADDR_W   (L2_CLZ_LUT_ADDR_W),
                        .DATA_W   (24),
                        .INIT_FILE(L2_CLZ_LUT_INIT_FILE)
                    ) u_lut (
                        .clk  (clk),
                        .denom(lut_addr_l2_clz),
                        .recip(recip_in_l2_clz)
                    );

                    feature_unit_l2_clz #(
                        .DEPTH_W     (DEPTH_W),
                        .MANT_ADDR_W (L2_CLZ_LUT_ADDR_W),
                        .RECIP_W     (24),
                        .OBI_W       (16),
                        .USE_DSP_MULT(PORTABLE_MULT ? 0 : 1)
                    ) u_feat (
                        .clk         (clk), .rst(rst),
                        .valid_in    (ingress_valid),
                        .bid_depth   (bid_depth), .ask_depth(ask_depth),
                        .lut_addr_out(lut_addr_l2_clz), .recip_norm_in(recip_in_l2_clz),
                        .obi_out     (obi_raw), .valid_out(feature_valid)
                    );

                    assign feature_bad_tick = 1'b0;
                end
            end else begin : gen_l3
                wire [L3_LUT_ADDR_W-1:0] denom_out_l3;
                wire [15:0]              recip_in_l3;
                wire                     denom_clamped_l3;

                recip_lut #(
                    .ADDR_W   (L3_LUT_ADDR_W),
                    .DATA_W   (16),
                    .INIT_FILE(L3_LUT_INIT_FILE)
                ) u_lut (
                    .clk  (clk),
                    .denom(denom_out_l3),
                    .recip(recip_in_l3)
                );

                feature_unit_l3 #(.DEPTH_W(DEPTH_W), .LUT_ADDR_W(L3_LUT_ADDR_W), .OBI_W(16), .USE_DSP_MULT(PORTABLE_MULT ? 0 : 1)) u_feat (
                    .clk      (clk), .rst(rst),
                    .valid_in (ingress_valid),
                    .bid_depth(bid_depth), .ask_depth(ask_depth),
                    .denom_out(denom_out_l3), .recip_in(recip_in_l3),
                    .obi_out  (obi_raw), .denom_clamped(denom_clamped_l3), .valid_out(feature_valid)
                );

                assign feature_bad_tick = denom_clamped_l3;
            end

            assign feature_obi_dbg = {{6{obi_raw[15]}}, obi_raw};

            if (USE_STATE) begin : gen_stateful
                wire signed [21:0] obi_sum;
                wire               buf_valid;
                wire               bad_tick_gate;
                wire               bad_regime_gate;
                wire               quality_ok;

                assign quality_ok = ~bad_regime_gate;

                if (BUF_IMPL == 0) begin : gen_buf_bram
                    imbalance_buffer #(.OBI_W(16), .N(BUF_N), .SUM_W(22)) u_buf (
                        .clk      (clk), .rst(rst),
                        .obi_in   (obi_raw), .valid_in(feature_valid),
                        .obi_sum  (obi_sum), .valid_out(buf_valid)
                    );
                end else begin : gen_buf_reg
                    imbalance_buffer_reg #(.OBI_W(16), .N(BUF_N), .SUM_W(22)) u_buf (
                        .clk      (clk), .rst(rst),
                        .obi_in   (obi_raw), .valid_in(feature_valid),
                        .obi_sum  (obi_sum), .valid_out(buf_valid)
                    );
                end

                if ((OBI_LEVEL == 3) || ((OBI_LEVEL == 2) && (L2_IMPL == 0))) begin : gen_quality_guard
                    lut_regime_guard #(.N(BUF_N)) u_guard (
                        .clk           (clk),
                        .rst           (rst),
                        .bad_tick_in   (feature_bad_tick),
                        .valid_in      (feature_valid),
                        .bad_tick_out  (bad_tick_gate),
                        .bad_regime_out(bad_regime_gate)
                    );
                end else begin : gen_quality_passthrough
                    assign bad_tick_gate   = 1'b0;
                    assign bad_regime_gate = 1'b0;
                end

                strat_algo #(
                    .OBI_W      (22),
                    .BUY_THRESH (BUY_THRESH_FP_SUM),
                    .SELL_THRESH(SELL_THRESH_FP_SUM),
                    .MAX_TRADES (MAX_TRADES)
                ) u_strat (
                    .clk        (clk), .rst(rst),
                    .obi_in     (obi_sum), .valid_in(buf_valid), .quality_ok(quality_ok),
                    .buy_trigger(buy_trigger), .sell_trigger(sell_trigger),
                    .hold(hold), .risk_ok(risk_ok), .trade_count(trade_count)
                );

                assign obi_sum_dbg     = obi_sum;
                assign strat_obi_dbg   = obi_sum;
                assign buf_valid_dbg   = buf_valid;
                assign strat_valid_dbg = buf_valid;
                assign dbg_bad_tick    = bad_tick_gate;
                assign dbg_bad_regime  = bad_regime_gate;
            end else begin : gen_stateless
                strat_algo #(
                    .OBI_W      (16),
                    .BUY_THRESH (BUY_THRESH_FP),
                    .SELL_THRESH(SELL_THRESH_FP),
                    .MAX_TRADES (MAX_TRADES)
                ) u_strat (
                    .clk        (clk), .rst(rst),
                    .obi_in     (obi_raw), .valid_in(feature_valid), .quality_ok(1'b1),
                    .buy_trigger(buy_trigger), .sell_trigger(sell_trigger),
                    .hold(hold), .risk_ok(risk_ok), .trade_count(trade_count)
                );

                assign obi_sum_dbg     = 22'sd0;
                assign strat_obi_dbg   = {{6{obi_raw[15]}}, obi_raw};
                assign buf_valid_dbg   = 1'b0;
                assign strat_valid_dbg = feature_valid;
                assign dbg_bad_tick    = 1'b0;
                assign dbg_bad_regime  = 1'b0;
            end

        end
    endgenerate

endmodule
