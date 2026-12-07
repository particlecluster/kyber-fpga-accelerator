module kpke_keygen #(
    parameter integer NTT_LANES = 0
) (
    input logic clk, rst,
    input logic start,
    output logic ready,
    input kyber_pkg::sec_lvl_t level,
    input logic [255:0] d,
    output logic out_valid,
    input logic out_ready,
    output logic [7:0] out_byte,
    output logic out_secret, out_last,
    output logic done, format_error
);
  import kyber_pkg::*;
  typedef enum logic [4:0] {
    IDLE, HASH_START, HASH_FEED, HASH_FINISH, HASH_OUTPUT,
    SAMPLE_START, SAMPLE_LOAD, LOAD_SECRET,
    NTT_START, NTT_WAIT, PRODUCT_START, PRODUCT_WAIT,
    ADD_LOAD, ADD_START, ADD_WAIT, SAVE_READ, SAVE_WRITE,
    ENCODE_START, ENCODE_READ, ENCODE_SEND, ENCODE_DRAIN,
    OUTPUT_RHO, SCRUB
  } state_t;
  typedef enum logic [1:0] {SECRET, MATRIX, ERROR_POLY} phase_t;
  state_t state;
  phase_t phase;
  logic [2:0] rank;
  logic [1:0] row, column;
  logic [7:0] index;
  logic [5:0] byte_index;
  logic [9:0] clear_index;
  logic complete_pending;
  logic [255:0] seed_d, rho, sigma;
  logic [11:0] secret_ntt [0:1023], accumulator [0:255];
  wire [9:0] secret_addr = {column, index};
  wire last_column = 3'(column) == rank - 1'b1;
  wire last_row = 3'(row) == rank - 1'b1;

  logic h_ready, h_in_ready, h_finish_ready, h_valid, h_last;
  logic [7:0] h_byte;
  logic sample_start, sample_ready, sample_valid, sample_take, sample_last;
  logic [11:0] sample_coeff;
  logic sh_start, sh_cancel, sh_feed, sh_finish, sh_take;
  logic [1:0] sh_mode;
  logic [7:0] sh_byte;
  wire sample_owns_hash = state == SAMPLE_START || state == SAMPLE_LOAD;
  wire sampling_matrix = phase == MATRIX;
  wire [255:0] sample_seed = sampling_matrix ? rho : sigma;
  wire [7:0] suffix = phase == ERROR_POLY ? 8'(rank) + 8'(row) : 8'(column);
  wire [7:0] hash_d_byte = byte_index == 32 ? 8'(rank) : seed_d[8*byte_index+:8];
  wire key_hash_start = state == HASH_START;
  wire key_hash_feed = state == HASH_FEED;
  wire key_hash_finish = state == HASH_FINISH;
  wire key_hash_take = state == HASH_OUTPUT;
  wire [1:0] hash_mode = sample_owns_hash ? sh_mode : HASH_SHA3_512;
  wire hash_start = sample_owns_hash ? sh_start : key_hash_start;
  wire hash_feed = sample_owns_hash ? sh_feed : key_hash_feed;
  wire hash_finish = sample_owns_hash ? sh_finish : key_hash_finish;
  wire hash_take = sample_owns_hash ? sh_take : key_hash_take;
  wire [7:0] hash_input = sample_owns_hash ? sh_byte : hash_d_byte;

  mlkem_sponge shared_hash (
      .clk(clk), .rst(rst), .start(hash_start), .ready(h_ready),
      .mode(hash_mode), .output_bytes(16'd64), .continuous(sample_owns_hash), .cancel(sh_cancel),
      .in_valid(hash_feed), .in_ready(h_in_ready), .in_byte(hash_input),
      .finish(hash_finish), .finish_ready(h_finish_ready),
      .out_valid(h_valid), .out_ready(hash_take), .out_byte(h_byte), .out_last(h_last), .done()
  );

  wire eta3 = rank == 2;
  assign sample_start = state == SAMPLE_START;
  mlkem_sampler_client sampler (
      .clk(clk), .rst(rst), .start(sample_start), .ready(sample_ready),
      .uniform_mode(sampling_matrix), .eta3(eta3), .seed(sample_seed),
      .column_or_nonce(suffix), .row(8'(row)), .out_valid(sample_valid),
      .out_ready(sample_take), .coefficient(sample_coeff), .out_last(sample_last),
      .hash_ready(h_ready), .hash_start(sh_start), .hash_mode(sh_mode), .hash_cancel(sh_cancel),
      .hash_feed(sh_feed), .hash_in_ready(h_in_ready), .hash_in(sh_byte),
      .hash_finish(sh_finish), .hash_finish_ready(h_finish_ready),
      .hash_out_valid(h_valid && sample_owns_hash), .hash_out_ready(sh_take), .hash_out(h_byte)
  );

  poly_op_t poly_op;
  logic poly_cmd, poly_ready, poly_done, poly_host_ready, poly_read_valid;
  logic poly_access, poly_write, poly_rhs;
  logic [11:0] poly_data, poly_result;
  wire poly_scrub = state == SCRUB && clear_index < 256;
  always_comb begin
    poly_cmd = 0;
    poly_op = OP_IDLE;
    poly_access = 0;
    poly_write = 0;
    poly_rhs = 0;
    poly_data = 0;
    case (state)
      NTT_START: begin poly_cmd = 1; poly_op = OP_NTT; end
      PRODUCT_START: begin poly_cmd = 1; poly_op = OP_CWM; end
      ADD_START: begin poly_cmd = 1; poly_op = OP_ADD; end
      SAMPLE_LOAD: begin
        poly_access = sample_valid;
        poly_write = 1;
        poly_rhs = sampling_matrix;
        poly_data = sample_coeff;
      end
      LOAD_SECRET: begin
        poly_access = 1;
        poly_write = 1;
        poly_data = secret_ntt[secret_addr];
      end
      ADD_LOAD: begin
        poly_access = 1;
        poly_write = 1;
        poly_rhs = 1;
        poly_data = accumulator[index];
      end
      SAVE_READ, ENCODE_READ: poly_access = 1;
      default: ;
    endcase
  end
  assign sample_take = state == SAMPLE_LOAD && poly_host_ready;
  poly_engine #(.NTT_LANES(NTT_LANES)) polynomial (
      .clk(clk), .rst(rst), .cmd_valid(poly_cmd), .cmd_ready(poly_ready),
      .cmd_op(poly_op), .done(poly_done), .host_valid(poly_access),
      .scrub_valid(poly_scrub), .scrub_addr(clear_index[7:0]),
      .host_write(poly_write), .host_rhs(poly_rhs), .host_ready(poly_host_ready),
      .host_addr(index), .host_data(poly_data), .host_read_valid(poly_read_valid), .host_result(poly_result)
  );

  wire encode_start = state == ENCODE_START;
  wire encode_coeff = state == ENCODE_SEND;
  logic codec_ready, codec_take, codec_valid, codec_done;
  logic [7:0] codec_byte;
  poly_codec codec (
      .clk(clk), .rst(rst), .start(encode_start), .ready(codec_ready),
      .decode_mode(1'b0), .width(4'd12), .coeff_in_valid(encode_coeff),
      .coeff_in_ready(codec_take), .coeff_in(poly_result),
      .coeff_out_valid(), .coeff_out_ready(1'b0), .coeff_out(),
      .byte_in_valid(1'b0), .byte_in_ready(), .byte_in(8'd0),
      .byte_out_valid(codec_valid), .byte_out_ready(out_ready), .byte_out(codec_byte),
      .done(codec_done), .format_error()
  );
  assign ready = state == IDLE && !rst;
  assign out_valid = !rst && (codec_valid || state == OUTPUT_RHO);
  assign out_byte = state == OUTPUT_RHO ? rho[8*byte_index+:8] : codec_byte;
  assign out_secret = codec_valid && phase == SECRET;
  assign out_last = !rst && state == OUTPUT_RHO && byte_index == 31;

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= SCRUB;
      clear_index <= 0;
      seed_d <= '0;
      rho <= '0;
      sigma <= '0;
      done <= 0;
      complete_pending <= 0;
      format_error <= 0;
    end else begin
      done <= 0;
      case (state)
        IDLE: if (start) begin
          format_error <= level == SEC_LVL_RESERVED;
          if (level == SEC_LVL_RESERVED) done <= 1;
          else begin
            rank <= 3'(level) + 3'd2;
            seed_d <= d;
            byte_index <= 0;
            index <= 0;
            row <= 0;
            column <= 0;
            phase <= SECRET;
            state <= HASH_START;
          end
        end
        HASH_START: if (h_ready) state <= HASH_FEED;
        HASH_FEED: if (h_in_ready) begin
          if (byte_index == 32) begin
            seed_d <= '0;
            byte_index <= 0;
            state <= HASH_FINISH;
          end else byte_index <= byte_index + 1'b1;
        end
        HASH_FINISH: if (h_finish_ready) state <= HASH_OUTPUT;
        HASH_OUTPUT: if (h_valid) begin
          if (byte_index < 32) rho[8*byte_index+:8] <= h_byte;
          else sigma[8*byte_index[4:0]+:8] <= h_byte;
          byte_index <= byte_index + 1'b1;
          if (h_last) state <= SAMPLE_START;
        end
        SAMPLE_START: if (sample_ready) state <= SAMPLE_LOAD;
        SAMPLE_LOAD: if (sample_valid && sample_take) begin
          index <= index + 1'b1;
          if (sample_last) begin
            if (sampling_matrix) state <= PRODUCT_START;
            else state <= NTT_START;
          end
        end
        LOAD_SECRET: if (poly_host_ready) begin
          index <= index + 1'b1;
          if (index == 255) state <= SAMPLE_START;
        end
        NTT_START: if (poly_ready) state <= NTT_WAIT;
        NTT_WAIT: if (poly_done) begin
          if (phase == SECRET) state <= ENCODE_START;
          else state <= ADD_LOAD;
        end
        PRODUCT_START: if (poly_ready) state <= PRODUCT_WAIT;
        PRODUCT_WAIT: if (poly_done) begin
          if (column == 0) state <= SAVE_READ;
          else state <= ADD_LOAD;
        end
        ADD_LOAD: if (poly_host_ready) begin
          index <= index + 1'b1;
          if (index == 255) state <= ADD_START;
        end
        ADD_START: if (poly_ready) state <= ADD_WAIT;
        ADD_WAIT: if (poly_done) begin
          if (sampling_matrix) state <= SAVE_READ;
          else state <= ENCODE_START;
        end
        SAVE_READ: if (poly_host_ready) state <= SAVE_WRITE;
        SAVE_WRITE: if (poly_read_valid) begin
          accumulator[index] <= poly_result;
          index <= index + 1'b1;
          if (index == 255) begin
            if (last_column) begin phase <= ERROR_POLY; state <= SAMPLE_START; end
            else begin column <= column + 1'b1; state <= LOAD_SECRET; end
          end else state <= SAVE_READ;
        end
        ENCODE_START: if (codec_ready) state <= ENCODE_READ;
        ENCODE_READ: if (poly_host_ready) state <= ENCODE_SEND;
        ENCODE_SEND: if (codec_take) begin
          if (phase == SECRET) secret_ntt[secret_addr] <= poly_result;
          index <= index + 1'b1;
          if (index == 255) state <= ENCODE_DRAIN;
          else state <= ENCODE_READ;
        end
        ENCODE_DRAIN: if (codec_done) begin
          if (phase == SECRET && !last_column) begin
            column <= column + 1'b1;
            state <= SAMPLE_START;
          end else if (phase == ERROR_POLY && last_row) begin
            byte_index <= 0;
            state <= OUTPUT_RHO;
          end else begin
            if (phase == ERROR_POLY) row <= row + 1'b1;
            column <= 0;
            phase <= MATRIX;
            state <= LOAD_SECRET;
          end
        end
        OUTPUT_RHO: if (out_ready) begin
          byte_index <= byte_index + 1'b1;
          if (out_last) begin
            rho <= '0;
            sigma <= '0;
            clear_index <= 0;
            complete_pending <= 1;
            state <= SCRUB;
          end
        end
        SCRUB: begin
          secret_ntt[clear_index] <= '0;
          if (clear_index < 256) accumulator[clear_index[7:0]] <= '0;
          clear_index <= clear_index + 1'b1;
          if (clear_index == 1023) begin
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
