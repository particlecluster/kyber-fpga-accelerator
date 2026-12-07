module kpke_encrypt #(
    parameter integer NTT_LANES = 0
) (
    input logic clk, rst,
    input logic start,
    output logic ready,
    input kyber_pkg::sec_lvl_t level,
    input logic [255:0] message, coins,
    input logic in_valid,
    output logic in_ready,
    input logic [7:0] in_byte,
    output logic out_valid,
    input logic out_ready,
    output logic [7:0] out_byte,
    output logic out_last,
    output logic done, format_error
);
  import kyber_pkg::*;
  typedef enum logic [4:0] {
    IDLE, DECODE_START, DECODE_PUBLIC, RECEIVE_RHO, SAMPLE_START, SAMPLE_LOAD,
    LOAD_R, LOAD_PUBLIC, LOAD_ACC, LOAD_MESSAGE, COMMAND, WAIT_POLY,
    SAVE_READ, SAVE_WRITE, ENCODE_START, ENCODE_READ, ENCODE_SEND, ENCODE_DRAIN, SCRUB
  } state_t;
  typedef enum logic [1:0] {EPHEMERAL, MATRIX, NOISE} sample_kind_t;
  typedef enum logic [1:0] {ACCUMULATE, SUM_NOISE, SUM_MESSAGE} add_kind_t;
  state_t state;
  sample_kind_t sample_kind;
  add_kind_t add_kind;
  poly_op_t op;
  logic [2:0] rank;
  logic [1:0] row, column;
  logic is_v, complete_pending;
  logic [7:0] index;
  logic [8:0] byte_index;
  logic [9:0] clear_index;
  logic [255:0] rho, coins_q, message_q;
  logic [11:0] public_ntt [0:1023], ephemeral_ntt [0:1023], accumulator [0:255];
  wire [9:0] slot_addr = {column, index};
  wire last_column = 3'(column) == rank - 1'b1;
  wire last_row = 3'(row) == rank - 1'b1;

  wire sample_start = state == SAMPLE_START;
  wire matrix_sample = sample_kind == MATRIX;
  wire sample_eta3 = sample_kind == EPHEMERAL && rank == 2;
  wire [7:0] sample_suffix = sample_kind == NOISE
      ? (is_v ? 8'(rank) << 1 : 8'(rank) + 8'(row))
      : (matrix_sample ? 8'(row) : 8'(column));
  wire [255:0] sample_seed = matrix_sample ? rho : coins_q;
  logic sample_ready, sample_valid, sample_take, sample_last;
  logic [11:0] sample_coeff;
  mlkem_sampler sampler (
      .clk(clk), .rst(rst), .start(sample_start), .ready(sample_ready),
      .uniform_mode(matrix_sample), .eta3(sample_eta3), .seed(sample_seed),
      .column_or_nonce(sample_suffix), .row(8'(column)),
      .out_valid(sample_valid), .out_ready(sample_take), .coefficient(sample_coeff), .out_last(sample_last)
  );

  logic host_valid, host_ready, host_write, host_rhs, read_valid;
  logic [11:0] host_data, poly_result;
  logic poly_ready, poly_done;
  wire issue = state == COMMAND;
  wire poly_scrub = state == SCRUB && clear_index < 256;
  assign sample_take = state == SAMPLE_LOAD && host_ready;
  always_comb begin
    host_valid = 0;
    host_write = 0;
    host_rhs = 0;
    host_data = 0;
    case (state)
      SAMPLE_LOAD: begin
        host_valid = sample_valid;
        host_write = 1;
        host_rhs = sample_kind != EPHEMERAL;
        host_data = sample_coeff;
      end
      LOAD_R: begin
        host_valid = 1;
        host_write = 1;
        host_data = ephemeral_ntt[slot_addr];
      end
      LOAD_PUBLIC, LOAD_ACC, LOAD_MESSAGE: begin
        host_valid = 1;
        host_write = 1;
        host_rhs = 1;
        case (state)
          LOAD_PUBLIC: host_data = public_ntt[slot_addr];
          LOAD_ACC: host_data = accumulator[index];
          default: host_data = message_q[index] ? 12'd1665 : 12'd0;
        endcase
      end
      SAVE_READ, ENCODE_READ: host_valid = 1;
      default: ;
    endcase
  end
  poly_engine #(.NTT_LANES(NTT_LANES)) polynomial (
      .clk(clk), .rst(rst), .cmd_valid(issue), .cmd_ready(poly_ready), .cmd_op(op),
      .scrub_valid(poly_scrub), .scrub_addr(clear_index[7:0]),
      .done(poly_done), .host_valid(host_valid), .host_write(host_write), .host_rhs(host_rhs),
      .host_ready(host_ready), .host_addr(index), .host_data(host_data),
      .host_read_valid(read_valid), .host_result(poly_result)
  );

  logic codec_ready, codec_done, codec_in_ready, codec_feed, codec_coeff_valid;
  logic [11:0] codec_coeff;
  wire codec_decode = state == DECODE_START;
  wire codec_start = codec_decode || state == ENCODE_START;
  wire decode_bytes = state == DECODE_PUBLIC;
  wire encode_coeff = state == ENCODE_SEND;
  wire codec_input = decode_bytes && in_valid;
  wire [3:0] codec_width = codec_decode ? 4'd12 :
      is_v ? (rank == 4 ? 4'd5 : 4'd4) : (rank == 4 ? 4'd11 : 4'd10);
  wire [8:0] last_v_byte = rank == 4 ? 9'd159 : 9'd127;
  poly_codec codec (
      .clk(clk), .rst(rst), .start(codec_start), .ready(codec_ready),
      .decode_mode(codec_decode), .width(codec_width),
      .coeff_in_valid(encode_coeff), .coeff_in_ready(codec_feed), .coeff_in(poly_result),
      .coeff_out_valid(codec_coeff_valid), .coeff_out_ready(decode_bytes), .coeff_out(codec_coeff),
      .byte_in_valid(codec_input), .byte_in_ready(codec_in_ready), .byte_in(in_byte),
      .byte_out_valid(out_valid), .byte_out_ready(out_ready), .byte_out(out_byte),
      .done(codec_done), .format_error()
  );

  assign ready = state == IDLE && !rst;
  assign in_ready = !rst && (state == RECEIVE_RHO || (decode_bytes && codec_in_ready));
  assign out_last = out_valid && is_v && byte_index == last_v_byte;

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= SCRUB;
      clear_index <= 0;
      complete_pending <= 0;
      rho <= '0;
      message_q <= '0;
      coins_q <= '0;
      done <= 0;
      format_error <= 0;
    end else begin
      done <= 0;
      if (out_valid && out_ready) byte_index <= byte_index + 1'b1;
      case (state)
        IDLE: if (start) begin
          format_error <= level == SEC_LVL_RESERVED;
          if (level == SEC_LVL_RESERVED) done <= 1;
          else begin
            rank <= 3'(level) + 3'd2;
            column <= 0;
            row <= 0;
            index <= 0;
            is_v <= 0;
            message_q <= message;
            coins_q <= coins;
            state <= DECODE_START;
          end
        end
        DECODE_START: if (codec_ready) state <= DECODE_PUBLIC;
        DECODE_PUBLIC: if (codec_coeff_valid) begin
          public_ntt[slot_addr] <= codec_coeff;
          index <= index + 1'b1;
          if (index == 255) begin
            if (last_column) begin
              column <= 0;
              byte_index <= 0;
              state <= RECEIVE_RHO;
            end else begin column <= column + 1'b1; state <= DECODE_START; end
          end
        end
        RECEIVE_RHO: if (in_valid) begin
          rho[8*byte_index[4:0]+:8] <= in_byte;
          byte_index <= byte_index + 1'b1;
          if (byte_index == 31) begin sample_kind <= EPHEMERAL; state <= SAMPLE_START; end
        end
        SAMPLE_START: if (sample_ready) state <= SAMPLE_LOAD;
        SAMPLE_LOAD: if (sample_valid && sample_take) begin
          index <= index + 1'b1;
          if (sample_last) begin
            case (sample_kind)
              EPHEMERAL: op <= OP_NTT;
              MATRIX: op <= OP_CWM;
              NOISE: begin op <= OP_ADD; add_kind <= SUM_NOISE; end
              default: op <= OP_IDLE;
            endcase
            state <= COMMAND;
          end
        end
        LOAD_R: if (host_ready) begin
          index <= index + 1'b1;
          if (index == 255) begin
            if (is_v) state <= LOAD_PUBLIC;
            else begin sample_kind <= MATRIX; state <= SAMPLE_START; end
          end
        end
        LOAD_PUBLIC, LOAD_ACC, LOAD_MESSAGE: if (host_ready) begin
          index <= index + 1'b1;
          if (index == 255) begin
            case (state)
              LOAD_PUBLIC: op <= OP_CWM;
              LOAD_ACC: begin op <= OP_ADD; add_kind <= ACCUMULATE; end
              default: begin op <= OP_ADD; add_kind <= SUM_MESSAGE; end
            endcase
            state <= COMMAND;
          end
        end
        COMMAND: if (poly_ready) state <= WAIT_POLY;
        WAIT_POLY: if (poly_done) begin
          case (op)
            OP_NTT: state <= SAVE_READ;
            OP_CWM: begin
              if (column == 0) state <= SAVE_READ;
              else state <= LOAD_ACC;
            end
            OP_INTT: begin sample_kind <= NOISE; state <= SAMPLE_START; end
            OP_ADD: begin
              case (add_kind)
                ACCUMULATE: begin
                  if (last_column) begin op <= OP_INTT; state <= COMMAND; end
                  else state <= SAVE_READ;
                end
                SUM_NOISE: begin
                  if (is_v) state <= LOAD_MESSAGE;
                  else state <= ENCODE_START;
                end
                default: state <= ENCODE_START;
              endcase
            end
            default: state <= IDLE;
          endcase
        end
        SAVE_READ: if (host_ready) state <= SAVE_WRITE;
        SAVE_WRITE: if (read_valid) begin
          if (sample_kind == EPHEMERAL) ephemeral_ntt[slot_addr] <= poly_result;
          else accumulator[index] <= poly_result;
          index <= index + 1'b1;
          if (index == 255) begin
            if (sample_kind == EPHEMERAL && last_column) begin
              sample_kind <= MATRIX;
              column <= 0;
              state <= LOAD_R;
            end else begin
              column <= column + 1'b1;
              if (sample_kind == EPHEMERAL) state <= SAMPLE_START;
              else state <= LOAD_R;
            end
          end else state <= SAVE_READ;
        end
        ENCODE_START: if (codec_ready) begin byte_index <= 0; state <= ENCODE_READ; end
        ENCODE_READ: if (host_ready) state <= ENCODE_SEND;
        ENCODE_SEND: if (codec_feed) begin
          index <= index + 1'b1;
          if (index == 255) state <= ENCODE_DRAIN;
          else state <= ENCODE_READ;
        end
        ENCODE_DRAIN: if (codec_done) begin
          if (is_v) begin
            rho <= '0;
            message_q <= '0;
            coins_q <= '0;
            clear_index <= 0;
            complete_pending <= 1;
            state <= SCRUB;
          end else begin
            if (last_row) is_v <= 1;
            else row <= row + 1'b1;
            column <= 0;
            state <= LOAD_R;
          end
        end
        SCRUB: begin
          public_ntt[clear_index] <= '0;
          ephemeral_ntt[clear_index] <= '0;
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
