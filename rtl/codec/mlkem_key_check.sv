module mlkem_key_check (
    input logic clk, rst,
    input logic start,
    output logic ready,
    input logic decapsulation_key,
    input logic [1:0] level,
    input logic [12:0] length,
    input logic check_ciphertext_length,
    input logic [12:0] ciphertext_length,
    input logic in_valid,
    output logic in_ready,
    input logic [7:0] in_byte,
    output logic done, passed
);
  localparam int Q = kyber_pkg::Q;
  typedef enum logic [2:0] {IDLE, RECEIVE, FINISH, DIGEST} state_t;
  state_t state;
  logic decap, mismatch;
  logic [12:0] position, key_size, pke_size, hash_end;
  logic [1:0] byte_phase;
  logic [7:0] previous;
  logic [255:0] expected_hash;
  logic hash_in_ready, hash_finish_ready, hash_out_valid, hash_last;
  logic [7:0] hash_byte;
  logic [12:0] expected_pke_size, expected_size, expected_ciphertext;
  logic hash_range, begin_hash, feed_hash, finish_hash, valid_lengths;
  wire [11:0] even_coeff = {in_byte[3:0], previous};
  wire [11:0] odd_coeff = {in_byte, previous[7:4]};

  always_comb begin
    case (level)
      0: begin expected_pke_size = 768; expected_ciphertext = 768; end
      1: begin expected_pke_size = 1152; expected_ciphertext = 1088; end
      2: begin expected_pke_size = 1536; expected_ciphertext = 1568; end
      default: begin expected_pke_size = 0; expected_ciphertext = 0; end
    endcase
  end
  assign expected_size = decapsulation_key ? 2*expected_pke_size + 96 : expected_pke_size + 32;
  assign valid_lengths = level != 3 && length == expected_size &&
      (!decapsulation_key || !check_ciphertext_length || ciphertext_length == expected_ciphertext);
  assign ready = state == IDLE && !rst;
  assign hash_range = decap && position >= pke_size && position < hash_end;
  assign in_ready = state == RECEIVE && !rst && (!hash_range || hash_in_ready);
  assign begin_hash = ready && start && decapsulation_key && valid_lengths;
  assign feed_hash = state == RECEIVE && hash_range && in_valid;
  assign finish_hash = state == FINISH;

  mlkem_sponge sponge (
      .clk(clk), .rst(rst), .start(begin_hash), .ready(), .mode(2'd1),
      .output_bytes(16'd32), .continuous(1'b0), .cancel(1'b0),
      .in_valid(feed_hash), .in_ready(hash_in_ready), .in_byte(in_byte),
      .finish(finish_hash), .finish_ready(hash_finish_ready),
      .out_valid(hash_out_valid), .out_ready(1'b1), .out_byte(hash_byte),
      .out_last(hash_last), .done()
  );

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= IDLE;
      done <= 0;
      passed <= 0;
      previous <= '0;
      expected_hash <= '0;
    end else begin
      done <= 0;
      case (state)
        IDLE: if (start) begin
          passed <= 0;
          mismatch <= 0;
          expected_hash <= '0;
          position <= 0;
          byte_phase <= 0;
          pke_size <= expected_pke_size;
          key_size <= expected_size;
          hash_end <= expected_size - 64;
          decap <= decapsulation_key;
          if (!valid_lengths) done <= 1;
          else state <= RECEIVE;
        end
        RECEIVE: if (in_valid && in_ready) begin
          position <= position + 1'b1;
          if (!decap && position < pke_size) begin
            previous <= in_byte;
            byte_phase <= byte_phase == 2 ? 0 : byte_phase + 1'b1;
            if ((byte_phase == 1 && even_coeff >= Q) || (byte_phase == 2 && odd_coeff >= Q))
              mismatch <= 1;
          end
          if (decap && position >= hash_end && position < hash_end + 32)
            expected_hash <= {in_byte, expected_hash[255:8]};
          if (position == key_size-1) begin
            previous <= '0;
            if (decap) state <= FINISH;
            else begin passed <= !mismatch; done <= 1; state <= IDLE; end
          end
        end
        FINISH: if (hash_finish_ready) state <= DIGEST;
        DIGEST: if (hash_out_valid) begin
          expected_hash <= {8'b0, expected_hash[255:8]};
          mismatch <= mismatch || hash_byte != expected_hash[7:0];
          if (hash_last) begin
            passed <= !mismatch && hash_byte == expected_hash[7:0];
            done <= 1;
            state <= IDLE;
          end
        end
        default: state <= IDLE;
      endcase
    end
  end
endmodule
