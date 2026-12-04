`timescale 1ns / 1ps
//
// tb_feature_unit_l2_seg_exact.v - Bit-exact vector check of feature_unit_l2_seg +
// recip_lut against scripts/gen_l2_seg_vectors.py.
//
// One vector per cycle (full throughput, valid_in held high), so this also checks
// back-to-back pipelining. Outputs are matched in order on valid_out. The bench
// also measures the pipeline depth (cycles from the first valid_in to the first
// valid_out) and fails unless it is 5, the direct path's depth.
//
// sim_params.vh (written by scripts/sim_l2_seg_exact.sh) defines:
//   SIM_M, SIM_G, SIM_NSEG, SIM_FRAC, SIM_INIT_FILE, SIM_VEC_IN, SIM_VEC_EXP, SIM_N_VEC
//
`include "sim_params.vh"
`ifndef SIM_FRAC
`define SIM_FRAC 17
`endif

module tb_feature_unit_l2_seg_exact;

    localparam DEPTH_W = 10;
    localparam M       = `SIM_M;
    localparam RECIP_W = 18;
    localparam N_VEC   = `SIM_N_VEC;

    reg                    clk = 1'b0;
    reg                    rst = 1'b1;
    reg                    valid_in = 1'b0;
    reg  [DEPTH_W*5-1:0]   bid_depth = 0, ask_depth = 0;
    wire [M-1:0]           denom_out;
    wire [RECIP_W-1:0]     recip_in;
    wire [15:0]            obi_out;
    wire                   denom_coarse;
    wire                   valid_out;

    feature_unit_l2_seg #(
        .DEPTH_W(DEPTH_W), .M(M), .G(`SIM_G), .NSEG(`SIM_NSEG), .OBI_W(16),
        .RECIP_W(RECIP_W), .RECIP_FRAC_W(`SIM_FRAC), .USE_DSP_MULT(1)
    ) dut (
        .clk(clk), .rst(rst), .valid_in(valid_in),
        .bid_depth(bid_depth), .ask_depth(ask_depth),
        .denom_out(denom_out), .recip_in(recip_in),
        .obi_out(obi_out), .denom_coarse(denom_coarse), .valid_out(valid_out)
    );

    recip_lut #(.ADDR_W(M), .DATA_W(RECIP_W), .INIT_FILE(`SIM_INIT_FILE)) lut (
        .clk(clk), .denom(denom_out), .recip(recip_in)
    );

    always #4 clk = ~clk;

    reg [99:0] vec_in  [0:N_VEC-1];
    reg [16:0] vec_exp [0:N_VEC-1];

    integer sent = 0;
    integer got = 0;
    integer mismatches = 0;
    integer coarse_seen = 0;
    integer cycle = 0;
    integer first_in_cycle = -1;
    integer depth = -1;

    initial begin
        $readmemh(`SIM_VEC_IN, vec_in);
        $readmemh(`SIM_VEC_EXP, vec_exp);
        repeat (4) @(posedge clk);
        @(negedge clk) rst = 1'b0;
        while (sent < N_VEC) begin
            @(negedge clk);
            bid_depth = vec_in[sent][49:0];
            ask_depth = vec_in[sent][99:50];
            valid_in  = 1'b1;
            sent      = sent + 1;
        end
        @(negedge clk) valid_in = 1'b0;
    end

    always @(posedge clk) begin
        cycle <= cycle + 1;
        if (!rst && valid_in && first_in_cycle < 0)
            first_in_cycle <= cycle;
        if (!rst && valid_out) begin
            if (depth < 0)
                depth = cycle - first_in_cycle;
            if ({denom_coarse, obi_out} !== vec_exp[got]) begin
                mismatches = mismatches + 1;
                if (mismatches <= 10)
                    $display("MISMATCH vec %0d: got coarse=%b obi=%0d, expected coarse=%b obi=%0d",
                             got, denom_coarse, $signed(obi_out), vec_exp[got][16], $signed(vec_exp[got][15:0]));
            end
            coarse_seen = coarse_seen + denom_coarse;
            got = got + 1;
            if (got == N_VEC) begin
                $display("RESULT %s: %0d/%0d vectors checked, %0d mismatches, %0d coarse, pipeline depth %0d (M=%0d G=%0d NSEG=%0d F=%0d)",
                         (mismatches == 0 && depth == 5) ? "PASS" : "FAIL", got, N_VEC, mismatches,
                         coarse_seen, depth, M, `SIM_G, `SIM_NSEG, `SIM_FRAC);
                $finish;
            end
        end
    end

    initial begin
        #((N_VEC + 100) * 8 * 2);
        $display("RESULT FAIL: TIMEOUT after %0d/%0d outputs", got, N_VEC);
        $finish;
    end

endmodule
