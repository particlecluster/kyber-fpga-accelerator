module mod_mul #(
    parameter int Q      = 3329,
    parameter int QPRIME = 3327 // -Q inverse mod 2^16
) (
    input  logic [11:0] a,
    input  logic [11:0] b,
    output logic [11:0] prod
);
    // Step 1: 12x12 multiplication -> 24-bit product
    logic [23:0] p;
    assign p = a * b;

    // Step 2: m = (p[15:0] * QPRIME) mod 2^16 -> lower 16 bits
    logic [15:0] m;
    assign m = (p[15:0] * 16'(QPRIME));

    // Step 3: Accumulate p + m * Q
    logic [31:0] sum_val;
    assign sum_val = p + (m * 32'(Q));

    // Step 4: Division by 2^16 is a free wire slice
    logic [15:0] t;
    assign t = sum_val[31:16];

    // Step 5: Final reduction (at most one subtraction since t < 2*Q)
    assign prod = (t >= Q) ? (t - Q) : t[11:0];

endmodule
