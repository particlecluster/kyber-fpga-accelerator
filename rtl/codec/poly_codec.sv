module poly_codec (
    input logic clk, rst,
    input logic start,
    output logic ready,
    input logic decode_mode,
    input logic [3:0] width,
    input logic coeff_in_valid,
    output logic coeff_in_ready,
    input logic [11:0] coeff_in,
    output logic coeff_out_valid,
    input logic coeff_out_ready,
    output logic [11:0] coeff_out,
    input logic byte_in_valid,
    output logic byte_in_ready,
    input logic [7:0] byte_in,
    output logic byte_out_valid,
    input logic byte_out_ready,
    output logic [7:0] byte_out,
    output logic done, format_error
);
  localparam int Q = kyber_pkg::Q;
  logic active, decode_q;
  logic [3:0] width_q;
  logic [8:0] count;
  logic [19:0] reservoir;
  logic [4:0] bits;
  logic [11:0] mask, packed_coeff, raw_coeff, compressed, decompressed, quantize_input;

  assign ready = !active && !rst;
  assign mask = 12'((13'd1 << width_q) - 1'b1);
  assign raw_coeff = reservoir[11:0] & mask;
  assign quantize_input = decode_q ? raw_coeff : coeff_in;
  coeff_quantize quantizer(quantize_input, width_q, compressed, decompressed);
  assign packed_coeff = width_q == 12 ? coeff_in : compressed;
  assign coeff_out = width_q == 12 ? (raw_coeff >= Q ? raw_coeff - 12'(Q) : raw_coeff) : decompressed;
  assign byte_out = reservoir[7:0];
  assign coeff_in_ready = active && !rst && !decode_q && count < 256 && bits < 8;
  assign byte_out_valid = active && !rst && !decode_q && bits >= 8;
  assign byte_in_ready = active && !rst && decode_q && bits < width_q;
  assign coeff_out_valid = active && !rst && decode_q && bits >= width_q;

  always_ff @(posedge clk) begin
    if (rst) begin
      active <= 0;
      done <= 0;
      format_error <= 0;
      reservoir <= '0;
      bits <= 0;
    end else begin
      done <= 0;
      if (start && ready) begin
        decode_q <= decode_mode;
        width_q <= width;
        count <= 0;
        bits <= 0;
        reservoir <= '0;
        format_error <= 0;
        case (width)
          1, 4, 5, 10, 11, 12: active <= 1;
          default: begin format_error <= 1; done <= 1; end
        endcase
      end else if (coeff_in_ready && coeff_in_valid) begin
        reservoir <= reservoir | (20'(packed_coeff) << bits);
        bits <= bits + 5'(width_q);
        count <= count + 1'b1;
        if (coeff_in >= Q) format_error <= 1;
      end else if (byte_out_valid && byte_out_ready) begin
        reservoir <= reservoir >> 8;
        bits <= bits - 5'd8;
        if (count == 256 && bits == 8) begin active <= 0; done <= 1; end
      end else if (byte_in_ready && byte_in_valid) begin
        reservoir <= reservoir | (20'(byte_in) << bits);
        bits <= bits + 5'd8;
      end else if (coeff_out_valid && coeff_out_ready) begin
        reservoir <= reservoir >> width_q;
        bits <= bits - 5'(width_q);
        count <= count + 1'b1;
        if (count == 255) begin active <= 0; done <= 1; end
      end
    end
  end
endmodule
