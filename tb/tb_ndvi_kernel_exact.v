`timescale 1ns / 1ps
//
// tb_ndvi_kernel_exact.v - Bit-exact check of an rtl/ndvi_kernels.v kernel (a, b in;
// ndvi_out, clamped out), RTL or post-route funcsim netlist, against the
// scripts/gen_ndvi_vectors.py golden vectors (EXP-105). Same protocol as
// tb_l2_kernel_exact.v: one vector per cycle, output checked LAT cycles later.
//
// sim_params.vh (written by scripts/sim_ndvi_exact.sh) defines SIM_KERNEL,
// SIM_VEC_IN, SIM_VEC_EXP, SIM_N_VEC, SIM_LAT.
//
`include "sim_params.vh"

module tb_ndvi_kernel_exact;

    localparam N_VEC = `SIM_N_VEC;
    localparam LAT   = `SIM_LAT;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [31:0] v = 32'd0;
    wire [15:0] ndvi_out;
    wire        clamped;

    `SIM_KERNEL dut (
        .clk(clk), .rst(rst), .a(v[15:0]), .b(v[31:16]),
        .ndvi_out(ndvi_out), .clamped(clamped)
    );

    always #4 clk = ~clk;

    reg [31:0] vec_in  [0:N_VEC-1];
    reg [16:0] vec_exp [0:N_VEC-1];

    integer cyc = 0;
    integer mismatches = 0;
    integer checked = 0;

    initial begin
        $readmemh(`SIM_VEC_IN, vec_in);
        $readmemh(`SIM_VEC_EXP, vec_exp);
        #200;                         // let glbl GSR release
        @(negedge clk) rst = 1'b0;
        for (cyc = 0; cyc < N_VEC + LAT; cyc = cyc + 1) begin
            v = (cyc < N_VEC) ? vec_in[cyc] : 32'd0;
            @(posedge clk); #1;
            if (cyc >= LAT - 1) begin
                if ({clamped, ndvi_out} !== vec_exp[cyc - (LAT - 1)]) begin
                    mismatches = mismatches + 1;
                    if (mismatches <= 10)
                        $display("MISMATCH vec %0d: got clamped=%b ndvi=%0d, expected clamped=%b ndvi=%0d",
                                 cyc - (LAT - 1), clamped, $signed(ndvi_out),
                                 vec_exp[cyc - (LAT - 1)][16], $signed(vec_exp[cyc - (LAT - 1)][15:0]));
                end
                checked = checked + 1;
            end
            @(negedge clk);
            if (checked == N_VEC) begin
                $display("RESULT %s: %0d/%0d vectors checked, %0d mismatches",
                         (mismatches == 0) ? "PASS" : "FAIL", checked, N_VEC, mismatches);
                $finish;
            end
        end
    end

endmodule
