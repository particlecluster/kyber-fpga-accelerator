module mod_add #(
    parameter int Q = 3329
) (
    input  logic [11:0] a,
    input  logic [11:0] b,
    output logic [11:0] sum
);
    logic [12:0] sum_raw;

    assign sum_raw = a + b;
    assign sum     = (sum_raw >= Q) ? (sum_raw - Q) : sum_raw[11:0];
endmodule
