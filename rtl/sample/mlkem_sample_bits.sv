module mlkem_sample_bits (
    input logic clk, rst,
    input logic start,
    output logic ready,
    input logic uniform_mode, eta3,
    input logic in_valid,
    output logic in_ready,
    input logic [7:0] in_byte,
    output logic out_valid,
    input logic out_ready,
    output logic [11:0] coefficient,
    output logic out_last
);
  localparam int Q = kyber_pkg::Q;
  logic busy, uniform_q, eta3_q;
  logic [19:0] reservoir;
  logic [4:0] bits;
  logic [7:0] index;
  logic [3:0] width;
  logic signed [3:0] difference;
  logic candidate_valid;

  assign ready = !busy && !rst;
  assign width = uniform_q ? 12 : (eta3_q ? 6 : 4);
  assign candidate_valid = busy && !rst && bits >= width;
  assign in_ready = busy && !rst && bits < width;
  assign out_valid = candidate_valid && (!uniform_q || reservoir[11:0] < Q);
  assign out_last = out_valid && index == 255;
  assign difference = eta3_q ?
      (4'(reservoir[0]) + 4'(reservoir[1]) + 4'(reservoir[2]) -
       4'(reservoir[3]) - 4'(reservoir[4]) - 4'(reservoir[5])) :
      (4'(reservoir[0]) + 4'(reservoir[1]) - 4'(reservoir[2]) - 4'(reservoir[3]));
  assign coefficient = uniform_q ? reservoir[11:0] :
      12'(difference < 0 ? Q + int'(difference) : int'(difference));

  always_ff @(posedge clk) begin
    if (rst) begin
      busy <= 0;
      reservoir <= '0;
      bits <= 0;
      index <= 0;
    end else if (ready && start) begin
      busy <= 1;
      uniform_q <= uniform_mode;
      eta3_q <= eta3;
    end else if (in_ready && in_valid) begin
      reservoir <= reservoir | (20'(in_byte) << bits);
      bits <= bits + 5'd8;
    end else if (candidate_valid && (!out_valid || out_ready)) begin
      reservoir <= reservoir >> width;
      bits <= bits - 5'(width);
      if (out_valid) index <= index + 1'b1;
      if (out_last) begin
        busy <= 0;
        reservoir <= '0;
        bits <= 0;
      end
    end
  end
endmodule
