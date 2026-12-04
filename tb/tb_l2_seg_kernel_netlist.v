`timescale 1ns / 1ps
//
// tb_l2_seg_kernel_netlist.v - Post-route funcsim check of feature_unit_l2_seg_kernel
// (written by scripts/synth_l2_seg_kernels.tcl) against the
// scripts/gen_l2_seg_vectors.py golden vectors. Same as tb_l2_kernel_exact.v except
// that the golden bit 16 is denom_coarse (not denom_clamped), and denom_clamped,
// tied 0 in the segmented kernel, must stay 0.
//
// sim_params.vh (written by scripts/sim_l2_seg_netlist.sh) defines:
//   SIM_VEC_IN, SIM_VEC_EXP, SIM_N_VEC
//
`include "sim_params.vh"

module tb_l2_seg_kernel_netlist;

    localparam N_VEC = `SIM_N_VEC;
    localparam LAT   = 5;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [99:0] v = 100'd0;
    wire [15:0] obi_out;
    wire        denom_clamped;
    wire        denom_coarse;

    feature_unit_l2_seg_kernel dut (
        .clk(clk), .rst(rst),
        .bid0(v[9:0]),   .bid1(v[19:10]), .bid2(v[29:20]), .bid3(v[39:30]), .bid4(v[49:40]),
        .ask0(v[59:50]), .ask1(v[69:60]), .ask2(v[79:70]), .ask3(v[89:80]), .ask4(v[99:90]),
        .obi_out(obi_out), .denom_clamped(denom_clamped), .denom_coarse(denom_coarse)
    );

    always #4 clk = ~clk;

    reg [99:0] vec_in  [0:N_VEC-1];
    reg [16:0] vec_exp [0:N_VEC-1];

    integer cyc = 0;
    integer mismatches = 0;
    integer checked = 0;
    integer coarse_seen = 0;

    initial begin
        $readmemh(`SIM_VEC_IN, vec_in);
        $readmemh(`SIM_VEC_EXP, vec_exp);
        #200;                         // let glbl GSR release
        @(negedge clk) rst = 1'b0;
        for (cyc = 0; cyc < N_VEC + LAT; cyc = cyc + 1) begin
            v = (cyc < N_VEC) ? vec_in[cyc] : 100'd0;
            @(posedge clk); #1;
            // after this edge, the output holds the result for vector cyc - (LAT - 1)
            if (cyc >= LAT - 1) begin
                if ({denom_coarse, obi_out} !== vec_exp[cyc - (LAT - 1)] || denom_clamped !== 1'b0) begin
                    mismatches = mismatches + 1;
                    if (mismatches <= 10)
                        $display("MISMATCH vec %0d: got coarse=%b clamped=%b obi=%0d, expected coarse=%b obi=%0d",
                                 cyc - (LAT - 1), denom_coarse, denom_clamped, $signed(obi_out),
                                 vec_exp[cyc - (LAT - 1)][16], $signed(vec_exp[cyc - (LAT - 1)][15:0]));
                end
                coarse_seen = coarse_seen + denom_coarse;
                checked = checked + 1;
            end
            @(negedge clk);
            if (checked == N_VEC) begin
                $display("RESULT %s: %0d/%0d vectors checked on the routed netlist, %0d mismatches, %0d coarse",
                         (mismatches == 0) ? "PASS" : "FAIL", checked, N_VEC, mismatches, coarse_seen);
                $finish;
            end
        end
    end

endmodule
