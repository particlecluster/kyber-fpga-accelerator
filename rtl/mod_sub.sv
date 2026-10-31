module mod_sub #(
    parameter int Q = 3329
) (
    input  logic [11:0] a,
    input  logic [11:0] b,
    output logic [11:0] diff
);
    logic signed [12:0] diff_raw;

    assign diff_raw = $signed({1'b0, a}) - $signed({1'b0, b});
    assign diff     = (diff_raw < 0) ? (diff_raw + Q) : diff_raw[11:0];

endmodule