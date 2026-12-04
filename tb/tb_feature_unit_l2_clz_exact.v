`timescale 1ns / 1ps
//
// tb_feature_unit_l2_clz_exact.v - Bit-exact vector check of feature_unit_l2_clz
// + recip_lut_dist (wired as in top.v) against the clz_safety_gap.py mirror, via
// scripts/gen_l2_vectors.py --arch clz. One vector per cycle; outputs matched in
// order on valid_out. Only obi[15:0] is compared (the CLZ path never clamps).
//
// sim_params.vh (written by scripts/sim_l2_clz_exact.sh) defines:
//   SIM_INIT_FILE, SIM_VEC_IN, SIM_VEC_EXP, SIM_N_VEC
//
`include "sim_params.vh"

module tb_feature_unit_l2_clz_exact;

    localparam DEPTH_W     = 10;
    localparam MANT_ADDR_W = 8;
    localparam N_VEC       = `SIM_N_VEC;

    reg                    clk = 1'b0;
    reg                    rst = 1'b1;
    reg                    valid_in = 1'b0;
    reg  [DEPTH_W*5-1:0]   bid_depth = 0, ask_depth = 0;
    wire [MANT_ADDR_W-1:0] lut_addr;
    wire [23:0]            recip_norm;
    wire [15:0]            obi_out;
    wire                   valid_out;

    recip_lut_dist #(.ADDR_W(MANT_ADDR_W), .DATA_W(24), .INIT_FILE(`SIM_INIT_FILE)) lut (
        .clk(clk), .denom(lut_addr), .recip(recip_norm)
    );

    feature_unit_l2_clz #(
        .DEPTH_W(DEPTH_W), .MANT_ADDR_W(MANT_ADDR_W), .RECIP_W(24), .OBI_W(16), .USE_DSP_MULT(1)
    ) dut (
        .clk(clk), .rst(rst), .valid_in(valid_in),
        .bid_depth(bid_depth), .ask_depth(ask_depth),
        .lut_addr_out(lut_addr), .recip_norm_in(recip_norm),
        .obi_out(obi_out), .valid_out(valid_out)
    );

    always #4 clk = ~clk;

    reg [99:0] vec_in  [0:N_VEC-1];
    reg [16:0] vec_exp [0:N_VEC-1];

    integer sent = 0;
    integer got = 0;
    integer mismatches = 0;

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
        if (!rst && valid_out) begin
            if (obi_out !== vec_exp[got][15:0]) begin
                mismatches = mismatches + 1;
                if (mismatches <= 10)
                    $display("MISMATCH vec %0d: got obi=%0d, expected obi=%0d",
                             got, $signed(obi_out), $signed(vec_exp[got][15:0]));
            end
            got = got + 1;
            if (got == N_VEC) begin
                $display("RESULT %s: %0d/%0d vectors checked, %0d mismatches (CLZ)",
                         (mismatches == 0) ? "PASS" : "FAIL", got, N_VEC, mismatches);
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
