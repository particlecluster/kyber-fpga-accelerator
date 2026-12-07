module mlkem_sponge (
    input logic clk, rst,
    input logic start,
    output logic ready,
    input logic [1:0] mode,
    input logic [15:0] output_bytes,
    input logic continuous, cancel,
    input logic in_valid,
    output logic in_ready,
    input logic [7:0] in_byte,
    input logic finish,
    output logic finish_ready,
    output logic out_valid,
    input logic out_ready,
    output logic [7:0] out_byte,
    output logic out_last,
    output logic done
);
  typedef enum logic [1:0] {IDLE, ABSORB, PERMUTE, SQUEEZE} state_t;
  state_t state, after_rounds;
  logic [1599:0] lanes, permuted;
  logic [7:0] last_pos, pos, suffix;
  logic [4:0] round_index;
  logic [15:0] remaining;
  logic unlimited;
  wire permutation_complete = round_index == 23;
  wire empty_output = state == PERMUTE && permutation_complete &&
      after_rounds == SQUEEZE && !unlimited && remaining == 0;
  wire clear_lanes = rst || cancel || (state == IDLE && start) ||
      empty_output || (state == SQUEEZE && out_ready && out_last);
  keccak_round round_datapath(lanes, round_index, permuted);
  assign ready = state == IDLE && !rst;
  assign in_ready = state == ABSORB && !finish && !rst;
  assign finish_ready = state == ABSORB && !rst;
  assign out_valid = state == SQUEEZE && !rst;
  assign out_byte = lanes[8*pos+:8];
  assign out_last = out_valid && !unlimited && remaining == 16'd1;
  for (genvar byte_number = 0; byte_number < 200; byte_number++) begin : state_byte
    wire selected = byte_number == int'(pos);
    wire last_rate_byte = byte_number == int'(last_pos);
    wire [7:0] padding = (selected ? suffix : 8'h00) ^ (last_rate_byte ? 8'h80 : 8'h00);
    always_ff @(posedge clk) begin
      if (clear_lanes) lanes[8*byte_number+:8] <= 0;
      else if (state == PERMUTE) lanes[8*byte_number+:8] <= permuted[8*byte_number+:8];
      else if (byte_number < 168 && state == ABSORB) begin
        if (finish && (selected || last_rate_byte))
          lanes[8*byte_number+:8] <= lanes[8*byte_number+:8] ^ padding;
        else if (in_valid && !finish && selected)
          lanes[8*byte_number+:8] <= lanes[8*byte_number+:8] ^ in_byte;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst || cancel) begin
      state <= IDLE;
      pos <= 0;
      done <= 0;
    end else begin
      done <= 0;
      case (state)
        IDLE: if (start) begin
          pos <= 0;
          suffix <= 8'h1f;
          remaining <= output_bytes;
          unlimited <= continuous && (mode == 0 || mode == 3);
          case (mode)
            kyber_pkg::HASH_SHAKE256: last_pos <= kyber_pkg::SHAKE256_RATE / 8 - 1;
            kyber_pkg::HASH_SHA3_256: begin
              last_pos <= kyber_pkg::SHA3_256_RATE / 8 - 1;
              suffix <= 8'h06;
              remaining <= 32;
            end
            kyber_pkg::HASH_SHA3_512: begin
              last_pos <= kyber_pkg::SHA3_512_RATE / 8 - 1;
              suffix <= 8'h06;
              remaining <= 64;
            end
            kyber_pkg::HASH_SHAKE128: last_pos <= kyber_pkg::SHAKE128_RATE / 8 - 1;
          endcase
          state <= ABSORB;
        end
        ABSORB: if (finish) begin
          state <= PERMUTE;
          after_rounds <= SQUEEZE;
          round_index <= 0;
          pos <= 0;
        end else if (in_valid) begin
          if (pos == last_pos) begin
            state <= PERMUTE;
            after_rounds <= ABSORB;
            round_index <= 0;
            pos <= 0;
          end else pos <= pos + 1'b1;
        end
        PERMUTE: begin
          round_index <= round_index + 1'b1;
          if (permutation_complete) begin
            state <= after_rounds;
            if (empty_output) begin
              done <= 1;
              state <= IDLE;
            end
          end
        end
        SQUEEZE: if (out_ready) begin
          if (!unlimited) remaining <= remaining - 1'b1;
          if (out_last) begin
            done <= 1;
            state <= IDLE;
          end else if (pos == last_pos) begin
            pos <= 0;
            round_index <= 0;
            after_rounds <= SQUEEZE;
            state <= PERMUTE;
          end else pos <= pos + 1'b1;
        end
      endcase
    end
  end
endmodule
