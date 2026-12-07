module keccak_round (
    input wire [1599:0] in_state,
    input wire [4:0] round_index,
    output wire [1599:0] out_state
);
  function automatic logic [63:0] constant_for_round(input logic [4:0] round_number);
    case (round_number)
      0: constant_for_round = 64'h0000000000000001;
      1: constant_for_round = 64'h0000000000008082;
      2: constant_for_round = 64'h800000000000808a;
      3: constant_for_round = 64'h8000000080008000;
      4: constant_for_round = 64'h000000000000808b;
      5: constant_for_round = 64'h0000000080000001;
      6: constant_for_round = 64'h8000000080008081;
      7: constant_for_round = 64'h8000000000008009;
      8: constant_for_round = 64'h000000000000008a;
      9: constant_for_round = 64'h0000000000000088;
      10: constant_for_round = 64'h0000000080008009;
      11: constant_for_round = 64'h000000008000000a;
      12: constant_for_round = 64'h000000008000808b;
      13: constant_for_round = 64'h800000000000008b;
      14: constant_for_round = 64'h8000000000008089;
      15: constant_for_round = 64'h8000000000008003;
      16: constant_for_round = 64'h8000000000008002;
      17: constant_for_round = 64'h8000000000000080;
      18: constant_for_round = 64'h000000000000800a;
      19: constant_for_round = 64'h800000008000000a;
      20: constant_for_round = 64'h8000000080008081;
      21: constant_for_round = 64'h8000000000008080;
      22: constant_for_round = 64'h0000000080000001;
      23: constant_for_round = 64'h8000000080008008;
      default: constant_for_round = 0;
    endcase
  endfunction

  function automatic integer rotation(input integer lane);
    case (lane)
      0: rotation = 0;
      1: rotation = 1;
      2: rotation = 62;
      3: rotation = 28;
      4: rotation = 27;
      5: rotation = 36;
      6: rotation = 44;
      7: rotation = 6;
      8: rotation = 55;
      9: rotation = 20;
      10: rotation = 3;
      11: rotation = 10;
      12: rotation = 43;
      13: rotation = 25;
      14: rotation = 39;
      15: rotation = 41;
      16: rotation = 45;
      17: rotation = 15;
      18: rotation = 21;
      19: rotation = 8;
      20: rotation = 18;
      21: rotation = 2;
      22: rotation = 61;
      23: rotation = 56;
      24: rotation = 14;
      default: rotation = 0;
    endcase
  endfunction

  wire [63:0] a [0:24], b [0:24], parity [0:4], delta [0:4];
  for (genvar x = 0; x < 5; x++) begin : column
    assign parity[x] = a[x] ^ a[x+5] ^ a[x+10] ^ a[x+15] ^ a[x+20];
    assign delta[x] = parity[(x+4)%5] ^ {parity[(x+1)%5][62:0], parity[(x+1)%5][63]};
    for (genvar y = 0; y < 5; y++) begin : row
      localparam int LANE = x + 5*y;
      localparam int SHIFT = rotation(LANE);
      wire [63:0] mixed = a[LANE] ^ delta[x];
      wire [63:0] chi = b[LANE] ^ (~b[(x+1)%5+5*y] & b[(x+2)%5+5*y]);
      assign a[LANE] = in_state[64*LANE+:64];
      assign b[y+5*((2*x+3*y)%5)] = (mixed << SHIFT) | (mixed >> (64-SHIFT));
      assign out_state[64*LANE+:64] = LANE == 0 ? chi ^ constant_for_round(round_index) : chi;
    end
  end
endmodule
