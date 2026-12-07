module mod_mul #(
    parameter int Q      = 3329,
    parameter int QPRIME = 3327
) (
    input  logic [11:0] a,
    input  logic [11:0] b,
    output logic [11:0] prod
);
    logic [23:0] p;
    assign p = a * b;

    logic [15:0] m;
    assign m = (p[15:0] * 16'(QPRIME));

    logic [31:0] sum_val;
    assign sum_val = p + (m * 32'(Q));

    logic [15:0] t;
    assign t = sum_val[31:16];

    assign prod = (t >= Q) ? (t - Q) : t[11:0];
endmodule
