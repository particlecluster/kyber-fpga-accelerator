module coeff_quantize (
    input logic [11:0] value,
    input logic [3:0] width,
    output logic [11:0] compressed, decompressed
);
  localparam int Q = kyber_pkg::Q;
  localparam logic [12:0] RECIPROCAL = 13'((1 << 24) / Q);
  wire [23:0] scaled = (24'(value) << width) + 24'(Q/2);
  wire [11:0] mask = 12'((13'd1 << width) - 1'b1);
  wire [23:0] expanded = 24'(value) * 24'(Q);
  wire [23:0] rounded = expanded + (24'd1 << (width - 1'b1));
  wire [36:0] product = 37'(scaled) * 37'(RECIPROCAL);
  wire [12:0] estimate = product[36:24];
  wire [24:0] next_multiple = (25'(estimate) + 25'd1) * 25'(Q);
  wire [12:0] quotient = estimate + 13'(25'(scaled) >= next_multiple);
  assign compressed = quotient[11:0] & mask;
  assign decompressed = 12'(rounded >> width);
endmodule
