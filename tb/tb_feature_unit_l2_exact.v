`timescale 1ns / 1ps
//
// tb_feature_unit_l2_exact.v - Bit-exact vector check of feature_unit_l2 +
// recip_lut at a given entry width, against scripts/gen_l2_vectors.py.
//
// One vector per cycle (full throughput, valid_in held high), so this also
// checks back-to-back pipelining. Outputs are matched in order on valid_out.
//
// sim_params.vh (written by scripts/sim_l2_exact.sh) defines:
//   SIM_RECIP_W, SIM_RECIP_FRAC_W, SIM_INIT_FILE, SIM_VEC_IN, SIM_VEC_EXP, SIM_N_VEC
//
`include "sim_params.vh"

module tb_feature_unit_l2_exact;

    localparam DEPTH_W    = 10;
    localparam LUT_ADDR_W = 12;
    localparam RECIP_W    = `SIM_RECIP_W;
    localparam N_VEC      = `SIM_N_VEC;

    reg                    clk = 1'b0;
    reg                    rst = 1'b1;
    reg                    valid_in = 1'b0;
    reg  [DEPTH_W*5-1:0]   bid_depth = 0, ask_depth = 0;
    wire [LUT_ADDR_W-1:0]  denom_out;
    wire [RECIP_W-1:0]     recip_in;
    wire [15:0]            obi_out;
    wire                   denom_clamped;
    wire                   valid_out;

    feature_unit_l2 #(
        .DEPTH_W(DEPTH_W), .LUT_ADDR_W(LUT_ADDR_W), .OBI_W(16),
        .RECIP_W(RECIP_W), .RECIP_FRAC_W(`SIM_RECIP_FRAC_W), .USE_DSP_MULT(1)
    ) dut (
        .clk(clk), .rst(rst), .valid_in(valid_in),
        .bid_depth(bid_depth), .ask_depth(ask_depth),
        .denom_out(denom_out), .recip_in(recip_in),
        .obi_out(obi_out), .denom_clamped(denom_clamped), .valid_out(valid_out)
    );

    recip_lut #(.ADDR_W(LUT_ADDR_W), .DATA_W(RECIP_W), .INIT_FILE(`SIM_INIT_FILE)) lut (
        .clk(clk), .denom(denom_out), .recip(recip_in)
    );

    always #4 clk = ~clk;

    reg [99:0] vec_in  [0:N_VEC-1];
    reg [16:0] vec_exp [0:N_VEC-1];

    integer sent = 0;
    integer got = 0;
    integer mismatches = 0;
    integer clamped_seen = 0;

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
            if ({denom_clamped, obi_out} !== vec_exp[got]) begin
                mismatches = mismatches + 1;
                if (mismatches <= 10)
                    $display("MISMATCH vec %0d: got clamped=%b obi=%0d, expected clamped=%b obi=%0d",
                             got, denom_clamped, $signed(obi_out), vec_exp[got][16], $signed(vec_exp[got][15:0]));
            end
            clamped_seen = clamped_seen + denom_clamped;
            got = got + 1;
            if (got == N_VEC) begin
                $display("RESULT %s: %0d/%0d vectors checked, %0d mismatches, %0d clamped (RECIP_W=%0d)",
                         (mismatches == 0) ? "PASS" : "FAIL", got, N_VEC, mismatches, clamped_seen, RECIP_W);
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
