import kyber_pkg::*;

module mod_red (
    input  logic [23:0] in_p,
    output logic [11:0] out_res
);

  wire [11:0] k0 = in_p[11:0];
  wire [3:0]  k1 = in_p[15:12];
  wire [3:0]  k2 = in_p[19:16];
  wire [3:0]  k3 = in_p[23:20];

  logic [11:0] t1;
  always_comb begin
    case (k1)
      4'd0:  t1 = 12'd0;
      4'd1:  t1 = 12'd767;
      4'd2:  t1 = 12'd1534;
      4'd3:  t1 = 12'd2301;
      4'd4:  t1 = 12'd3068;
      4'd5:  t1 = 12'd506;
      4'd6:  t1 = 12'd1273;
      4'd7:  t1 = 12'd2040;
      4'd8:  t1 = 12'd2807;
      4'd9:  t1 = 12'd245;
      4'd10: t1 = 12'd1012;
      4'd11: t1 = 12'd1779;
      4'd12: t1 = 12'd2546;
      4'd13: t1 = 12'd3313;
      4'd14: t1 = 12'd751;
      4'd15: t1 = 12'd1518;
    endcase
  end

  logic [11:0] t2;
  always_comb begin
    case (k2)
      4'd0:  t2 = 12'd0;
      4'd1:  t2 = 12'd2285;
      4'd2:  t2 = 12'd1241;
      4'd3:  t2 = 12'd197;
      4'd4:  t2 = 12'd2482;
      4'd5:  t2 = 12'd1438;
      4'd6:  t2 = 12'd394;
      4'd7:  t2 = 12'd2679;
      4'd8:  t2 = 12'd1635;
      4'd9:  t2 = 12'd591;
      4'd10: t2 = 12'd2876;
      4'd11: t2 = 12'd1832;
      4'd12: t2 = 12'd788;
      4'd13: t2 = 12'd3073;
      4'd14: t2 = 12'd2029;
      4'd15: t2 = 12'd985;
    endcase
  end

  logic [11:0] t3;
  always_comb begin
    case (k3)
      4'd0:  t3 = 12'd0;
      4'd1:  t3 = 12'd3270;
      4'd2:  t3 = 12'd3211;
      4'd3:  t3 = 12'd3152;
      4'd4:  t3 = 12'd3093;
      4'd5:  t3 = 12'd3034;
      4'd6:  t3 = 12'd2975;
      4'd7:  t3 = 12'd2916;
      4'd8:  t3 = 12'd2857;
      4'd9:  t3 = 12'd2798;
      4'd10: t3 = 12'd2739;
      4'd11: t3 = 12'd2680;
      4'd12: t3 = 12'd2621;
      4'd13: t3 = 12'd2562;
      4'd14: t3 = 12'd2503;
      4'd15: t3 = 12'd2444;
    endcase
  end

  logic [13:0] s1;
  assign s1 = k0 + t1 + t2 + t3;

  logic [11:0] fold_val;
  always_comb begin
    case (s1[13:12])
      2'd0: fold_val = 12'd0;
      2'd1: fold_val = 12'd767;
      2'd2: fold_val = 12'd1534;
      2'd3: fold_val = 12'd2301;
    endcase
  end

  logic [12:0] s2;
  assign s2 = s1[11:0] + fold_val;

  assign out_res = (s2 >= kyber_pkg::Q) ? (s2 - kyber_pkg::Q) : s2[11:0];

endmodule
