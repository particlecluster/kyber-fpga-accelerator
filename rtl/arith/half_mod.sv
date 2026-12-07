import kyber_pkg::*;

module half_mod (
    input  logic [11:0] a,
    output logic [11:0] out_half
);

  logic [12:0] sum_odd;
  assign sum_odd = a + kyber_pkg::Q;

  assign out_half = a[0] ? sum_odd[12:1] : {1'b0, a[11:1]};

endmodule
