module mlkem_core #(
    parameter integer NTT_LANES = 0
) (
    input logic clk, rst,
    input logic start,
    output logic ready,
    input kyber_pkg::kem_mode_t operation,
    input kyber_pkg::sec_lvl_t level,
    input logic [12:0] input_length,
    input logic in_valid,
    output logic in_ready,
    input logic [7:0] in_byte,
    input logic in_last,
    output logic out_valid,
    input logic out_ready,
    output logic [7:0] out_byte,
    output logic out_last,
    output logic done, format_error
);
  import kyber_pkg::*;
  typedef enum logic [4:0] {
    IDLE, RECEIVE, KEYGEN_START, KEYGEN_RUN,
    HASH_START, HASH_FEED, HASH_FINISH, HASH_READ,
    DECRYPT_START, DECRYPT_RUN, ENCRYPT_START, ENCRYPT_RUN,
    SEND, SCRUB
  } state_t;
  typedef enum logic [1:0] {HASH_EK, DERIVE, FALLBACK} hash_job_t;
  state_t state;
  hash_job_t hash_job;
  kem_mode_t op;
  sec_lvl_t level_q;
  logic [12:0] pke_size, ek_size, ct_size, frame_size, index;
  logic [12:0] expected_pke, expected_ct, expected_input, output_size;
  logic [12:0] child_input, child_output;
  logic [10:0] clear_index;
  logic [1:0] byte_phase;
  logic [7:0] previous;
  logic mismatch, complete_pending;
  logic [255:0] d, z, message, ek_hash, candidate, coins, fallback_secret, result_secret;
  logic [7:0] ek [0:1567], dk_pke [0:1535], ciphertext [0:1567];

  always_comb begin
    case (level)
      SEC_LVL_512: begin expected_pke = 768; expected_ct = 768; end
      SEC_LVL_768: begin expected_pke = 1152; expected_ct = 1088; end
      SEC_LVL_1024: begin expected_pke = 1536; expected_ct = 1568; end
      default: begin expected_pke = 0; expected_ct = 0; end
    endcase
    case (operation)
      MODE_KEYGEN: expected_input = 64;
      MODE_ENCAP: expected_input = expected_pke + 64;
      MODE_DECAP: expected_input = 2*expected_pke + 96 + expected_ct;
      default: expected_input = 0;
    endcase
    case (op)
      MODE_KEYGEN: output_size = ek_size + pke_size + ek_size + 64;
      MODE_ENCAP: output_size = ct_size + 32;
      default: output_size = 32;
    endcase
  end
  wire [12:0] dk_hash_start = pke_size + ek_size;
  wire [12:0] dk_z_start = dk_hash_start + 32;
  wire [12:0] dk_end = dk_z_start + 32;
  wire [12:0] output_hash_start = ek_size + dk_hash_start;
  wire [12:0] output_z_start = output_hash_start + 32;
  wire [12:0] second_ek_start = ek_size + pke_size;
  wire [11:0] even_coeff = {in_byte[3:0], previous};
  wire [11:0] odd_coeff = {in_byte, previous[7:4]};

  wire kg_start = state == KEYGEN_START;
  wire kg_take = state == KEYGEN_RUN;
  logic kg_ready, kg_valid, kg_secret, kg_done;
  logic [7:0] kg_byte;
  kpke_keygen #(.NTT_LANES(NTT_LANES)) keygen (
      .clk(clk), .rst(rst), .start(kg_start), .ready(kg_ready), .level(level_q), .d(d),
      .out_valid(kg_valid), .out_ready(kg_take), .out_byte(kg_byte), .out_secret(kg_secret),
      .out_last(), .done(kg_done), .format_error()
  );

  wire dec_start = state == DECRYPT_START;
  wire dec_active = state == DECRYPT_RUN;
  wire dec_feed = dec_active && child_input < pke_size + ct_size;
  wire [7:0] dec_input = child_input < pke_size ? dk_pke[child_input[10:0]] :
      ciphertext[11'(child_input-pke_size)];
  logic dec_ready, dec_in_ready, dec_valid, dec_done;
  logic [7:0] dec_byte;
  kpke_decrypt #(.NTT_LANES(NTT_LANES)) decrypt (
      .clk(clk), .rst(rst), .start(dec_start), .ready(dec_ready), .level(level_q),
      .in_valid(dec_feed), .in_ready(dec_in_ready), .in_byte(dec_input),
      .out_valid(dec_valid), .out_ready(dec_active), .out_byte(dec_byte),
      .out_last(), .done(dec_done), .format_error()
  );

  wire enc_start = state == ENCRYPT_START;
  wire enc_active = state == ENCRYPT_RUN;
  wire enc_feed = enc_active && child_input < ek_size;
  logic enc_ready, enc_in_ready, enc_valid, enc_done;
  logic [7:0] enc_byte;
  kpke_encrypt #(.NTT_LANES(NTT_LANES)) encrypt (
      .clk(clk), .rst(rst), .start(enc_start), .ready(enc_ready), .level(level_q),
      .message(message), .coins(coins),
      .in_valid(enc_feed), .in_ready(enc_in_ready), .in_byte(ek[child_input[10:0]]),
      .out_valid(enc_valid), .out_ready(enc_active), .out_byte(enc_byte),
      .out_last(), .done(enc_done), .format_error()
  );

  wire hash_start = state == HASH_START;
  wire hash_feed = state == HASH_FEED;
  wire hash_finish = state == HASH_FINISH;
  wire hash_take = state == HASH_READ;
  wire [1:0] hash_mode = hash_job == HASH_EK ? HASH_SHA3_256 :
      hash_job == DERIVE ? HASH_SHA3_512 : HASH_SHAKE256;
  wire [12:0] hash_length = hash_job == HASH_EK ? ek_size :
      hash_job == DERIVE ? 13'd64 : ct_size + 32;
  logic [7:0] hash_input;
  logic h_ready, h_in_ready, h_finish_ready, h_valid, h_last;
  logic [7:0] h_byte;
  wire hash_diff = h_byte != ek_hash[8*index[4:0]+:8];
  always_comb begin
    case (hash_job)
      HASH_EK: hash_input = ek[index[10:0]];
      DERIVE: hash_input = index < 32 ? message[8*index[4:0]+:8] : ek_hash[8*index[4:0]+:8];
      default: hash_input = index < 32 ? z[8*index[4:0]+:8] : ciphertext[11'(index-32)];
    endcase
  end
  mlkem_sponge sponge (
      .clk(clk), .rst(rst), .start(hash_start), .ready(h_ready), .mode(hash_mode),
      .output_bytes(16'd32), .continuous(1'b0), .cancel(1'b0),
      .in_valid(hash_feed), .in_ready(h_in_ready), .in_byte(hash_input),
      .finish(hash_finish), .finish_ready(h_finish_ready),
      .out_valid(h_valid), .out_ready(hash_take), .out_byte(h_byte), .out_last(h_last), .done()
  );

  assign ready = state == IDLE && !rst;
  assign in_ready = state == RECEIVE && !rst;
  assign out_valid = state == SEND && !rst;
  assign out_last = out_valid && index == output_size-1;
  always_comb begin
    case (op)
      MODE_KEYGEN: begin
        if (index < ek_size) out_byte = ek[index[10:0]];
        else if (index < second_ek_start) out_byte = dk_pke[11'(index-ek_size)];
        else if (index < output_hash_start) out_byte = ek[11'(index-second_ek_start)];
        else if (index < output_z_start) out_byte = ek_hash[8*(index-output_hash_start)+:8];
        else out_byte = z[8*(index-output_z_start)+:8];
      end
      MODE_ENCAP: out_byte = index < ct_size ? ciphertext[index[10:0]] :
          result_secret[8*(index-ct_size)+:8];
      default: out_byte = result_secret[8*index[4:0]+:8];
    endcase
  end

  task automatic begin_scrub;
    begin
      d <= '0;
      z <= '0;
      message <= '0;
      ek_hash <= '0;
      candidate <= '0;
      coins <= '0;
      fallback_secret <= '0;
      result_secret <= '0;
      previous <= '0;
      mismatch <= 0;
      clear_index <= 0;
      state <= SCRUB;
    end
  endtask

  always_ff @(posedge clk) begin
    if (rst) begin
      begin_scrub();
      complete_pending <= 0;
      done <= 0;
      format_error <= 0;
    end else begin
      done <= 0;
      case (state)
        IDLE: if (start) begin
          format_error <= 0;
          complete_pending <= 1;
          if (level == SEC_LVL_RESERVED || expected_input == 0 || input_length != expected_input) begin
            format_error <= 1;
            begin_scrub();
          end else begin
            level_q <= level;
            op <= operation;
            pke_size <= expected_pke;
            ek_size <= expected_pke + 32;
            ct_size <= expected_ct;
            frame_size <= expected_input;
            byte_phase <= 0;
            index <= 0;
            state <= RECEIVE;
          end
        end
        RECEIVE: if (in_valid) begin
          if (in_last != (index == frame_size-1)) begin
            format_error <= 1;
            begin_scrub();
          end else begin
            index <= index + 1'b1;
            case (op)
              MODE_KEYGEN: begin
                if (index < 32) d[8*index[4:0]+:8] <= in_byte;
                else z[8*index[4:0]+:8] <= in_byte;
              end
              MODE_ENCAP: begin
                if (index < ek_size) ek[index[10:0]] <= in_byte;
                else message[8*index[4:0]+:8] <= in_byte;
                if (index < pke_size) begin
                  previous <= in_byte;
                  byte_phase <= byte_phase == 2 ? 0 : byte_phase + 1'b1;
                  if ((byte_phase == 1 && even_coeff >= Q) || (byte_phase == 2 && odd_coeff >= Q))
                    mismatch <= 1;
                end
              end
              MODE_DECAP: begin
                if (index < pke_size) dk_pke[index[10:0]] <= in_byte;
                else if (index < dk_hash_start) ek[11'(index-pke_size)] <= in_byte;
                else if (index < dk_z_start) ek_hash[8*index[4:0]+:8] <= in_byte;
                else if (index < dk_end) z[8*index[4:0]+:8] <= in_byte;
                else ciphertext[11'(index-dk_end)] <= in_byte;
              end
              default: ;
            endcase
            if (in_last) begin
              if (op == MODE_KEYGEN) state <= KEYGEN_START;
              else if (op == MODE_ENCAP && mismatch) begin
                format_error <= 1;
                begin_scrub();
              end else begin
                hash_job <= HASH_EK;
                state <= HASH_START;
              end
            end
          end
        end
        KEYGEN_START: if (kg_ready) begin
          child_output <= 0;
          state <= KEYGEN_RUN;
        end
        KEYGEN_RUN: begin
          if (kg_valid) begin
            if (kg_secret) dk_pke[child_output[10:0]] <= kg_byte;
            else ek[11'(child_output-pke_size)] <= kg_byte;
            child_output <= child_output + 1'b1;
          end
          if (kg_done) begin hash_job <= HASH_EK; state <= HASH_START; end
        end
        HASH_START: if (h_ready) begin index <= 0; state <= HASH_FEED; end
        HASH_FEED: if (h_in_ready) begin
          index <= index + 1'b1;
          if (index == hash_length-1) state <= HASH_FINISH;
        end
        HASH_FINISH: if (h_finish_ready) begin index <= 0; state <= HASH_READ; end
        HASH_READ: if (h_valid) begin
          index <= index + 1'b1;
          case (hash_job)
            HASH_EK: begin
              if (op == MODE_DECAP) mismatch <= mismatch || hash_diff;
              else ek_hash[8*index[4:0]+:8] <= h_byte;
              if (h_last) begin
                if (op == MODE_KEYGEN) begin index <= 0; state <= SEND; end
                else if (op == MODE_ENCAP) begin hash_job <= DERIVE; state <= HASH_START; end
                else if (mismatch || hash_diff) begin format_error <= 1; begin_scrub(); end
                else state <= DECRYPT_START;
              end
            end
            DERIVE: begin
              if (index < 32) candidate[8*index[4:0]+:8] <= h_byte;
              else coins[8*index[4:0]+:8] <= h_byte;
              if (h_last) begin
                if (op == MODE_DECAP) begin hash_job <= FALLBACK; state <= HASH_START; end
                else state <= ENCRYPT_START;
              end
            end
            FALLBACK: begin
              fallback_secret[8*index[4:0]+:8] <= h_byte;
              if (h_last) state <= ENCRYPT_START;
            end
            default: state <= IDLE;
          endcase
        end
        DECRYPT_START: if (dec_ready) begin
          child_input <= 0;
          child_output <= 0;
          state <= DECRYPT_RUN;
        end
        DECRYPT_RUN: begin
          if (dec_feed && dec_in_ready) child_input <= child_input + 1'b1;
          if (dec_valid) begin
            message[8*child_output[4:0]+:8] <= dec_byte;
            child_output <= child_output + 1'b1;
          end
          if (dec_done) begin hash_job <= DERIVE; state <= HASH_START; end
        end
        ENCRYPT_START: if (enc_ready) begin
          child_input <= 0;
          child_output <= 0;
          mismatch <= 0;
          state <= ENCRYPT_RUN;
        end
        ENCRYPT_RUN: begin
          if (enc_feed && enc_in_ready) child_input <= child_input + 1'b1;
          if (enc_valid) begin
            if (op == MODE_ENCAP) ciphertext[child_output[10:0]] <= enc_byte;
            else mismatch <= mismatch || enc_byte != ciphertext[child_output[10:0]];
            child_output <= child_output + 1'b1;
          end
          if (enc_done) begin
            result_secret <= (candidate & {256{!mismatch}}) | (fallback_secret & {256{mismatch}});
            index <= 0;
            state <= SEND;
          end
        end
        SEND: if (out_ready) begin
          index <= index + 1'b1;
          if (out_last) begin_scrub();
        end
        SCRUB: begin
          ek[clear_index] <= '0;
          ciphertext[clear_index] <= '0;
          if (clear_index < 1536) dk_pke[clear_index] <= '0;
          clear_index <= clear_index + 1'b1;
          if (clear_index == 1567) begin
            done <= complete_pending;
            complete_pending <= 0;
            state <= IDLE;
          end
        end
        default: state <= IDLE;
      endcase
    end
  end
endmodule
