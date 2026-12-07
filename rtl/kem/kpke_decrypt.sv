module kpke_decrypt #(
    parameter integer NTT_LANES = 0
) (
    input logic clk, rst,
    input logic start,
    output logic ready,
    input kyber_pkg::sec_lvl_t level,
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
    IDLE, DECODE_START, DECODE, LOAD_SECRET, LOAD_ACC,
    COMMAND, WAIT_POLY, SAVE_READ, SAVE_WRITE,
    READ_PRODUCT, SUBTRACT, ENCODE_START, ENCODE, ENCODE_DRAIN, SCRUB
  } state_t;
  typedef enum logic [1:0] {SECRET, U_POLY, V_POLY} phase_t;
  state_t state;
  phase_t phase;
  poly_op_t op;
  logic [2:0] rank;
  logic [1:0] column;
  logic [7:0] index;
  logic [4:0] output_count;
  logic [9:0] clear_index;
  logic complete_pending;
  logic [11:0] secret_ntt [0:1023], scratch [0:255];
  wire [9:0] secret_addr = {column, index};
  wire last_column = 3'(column) == rank - 1'b1;

  logic poly_ready, poly_done, read_valid, host_ready;
  logic host_valid, host_write, host_rhs;
  logic [11:0] host_data, poly_result;
  wire issue = state == COMMAND;
  wire poly_scrub = state == SCRUB && clear_index < 256;
  logic codec_ready, codec_done, codec_feed, codec_take, codec_coeff_valid;
  logic [11:0] codec_coeff, difference;
  wire decode_mode = state == DECODE_START;
  wire codec_start = state == DECODE_START || state == ENCODE_START;
  wire [3:0] codec_width = !decode_mode ? 4'd1 :
      phase == SECRET ? 4'd12 : phase == U_POLY ? (rank == 4 ? 4'd11 : 4'd10) :
      (rank == 4 ? 4'd5 : 4'd4);
  wire codec_input_valid = in_valid && (state == DECODE || state == READ_PRODUCT || state == SUBTRACT);
  wire encode_coeff = state == ENCODE;
  wire [11:0] encode_value = scratch[index];
  assign codec_take = state == DECODE ? (phase == SECRET || host_ready) :
      state == SUBTRACT && read_valid;

  poly_codec codec (
      .clk(clk), .rst(rst), .start(codec_start), .ready(codec_ready),
      .decode_mode(decode_mode), .width(codec_width),
      .coeff_in_valid(encode_coeff), .coeff_in_ready(codec_feed), .coeff_in(encode_value),
      .coeff_out_valid(codec_coeff_valid), .coeff_out_ready(codec_take), .coeff_out(codec_coeff),
      .byte_in_valid(codec_input_valid), .byte_in_ready(in_ready), .byte_in(in_byte),
      .byte_out_valid(out_valid), .byte_out_ready(out_ready), .byte_out(out_byte),
      .done(codec_done), .format_error()
  );
  mod_sub subtract_product(codec_coeff, poly_result, difference);

  always_comb begin
    host_valid = 0;
    host_write = 0;
    host_rhs = 0;
    host_data = 0;
    case (state)
      DECODE: if (phase == U_POLY) begin
        host_valid = codec_coeff_valid;
        host_write = 1;
        host_data = codec_coeff;
      end
      LOAD_SECRET: begin
        host_valid = 1;
        host_write = 1;
        host_rhs = 1;
        host_data = secret_ntt[secret_addr];
      end
      LOAD_ACC: begin
        host_valid = 1;
        host_write = 1;
        host_rhs = 1;
        host_data = scratch[index];
      end
      SAVE_READ: host_valid = 1;
      READ_PRODUCT: host_valid = codec_coeff_valid;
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

  assign ready = state == IDLE && !rst;
  assign out_last = out_valid && output_count == 31;

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= SCRUB;
      clear_index <= 0;
      complete_pending <= 0;
      output_count <= 0;
      done <= 0;
      format_error <= 0;
    end else begin
      done <= 0;
      if (out_valid && out_ready) output_count <= output_count + 1'b1;
      case (state)
        IDLE: if (start) begin
          format_error <= level == SEC_LVL_RESERVED;
          if (level == SEC_LVL_RESERVED) done <= 1;
          else begin
            rank <= 3'(level) + 3'd2;
            phase <= SECRET;
            column <= 0;
            index <= 0;
            output_count <= 0;
            state <= DECODE_START;
          end
        end
        DECODE_START: if (codec_ready) begin
          if (phase == V_POLY) state <= READ_PRODUCT;
          else state <= DECODE;
        end
        DECODE: if (codec_coeff_valid && codec_take) begin
          if (phase == SECRET) secret_ntt[secret_addr] <= codec_coeff;
          index <= index + 1'b1;
          if (index == 255) begin
            if (phase == SECRET) begin
              if (last_column) begin phase <= U_POLY; column <= 0; end
              else column <= column + 1'b1;
              state <= DECODE_START;
            end else begin op <= OP_NTT; state <= COMMAND; end
          end
        end
        LOAD_SECRET: if (host_ready) begin
          index <= index + 1'b1;
          if (index == 255) begin op <= OP_CWM; state <= COMMAND; end
        end
        LOAD_ACC: if (host_ready) begin
          index <= index + 1'b1;
          if (index == 255) begin op <= OP_ADD; state <= COMMAND; end
        end
        COMMAND: if (poly_ready) state <= WAIT_POLY;
        WAIT_POLY: if (poly_done) begin
          case (op)
            OP_NTT: state <= LOAD_SECRET;
            OP_CWM: begin
              if (column == 0) state <= SAVE_READ;
              else state <= LOAD_ACC;
            end
            OP_ADD: begin
              if (last_column) begin op <= OP_INTT; state <= COMMAND; end
              else state <= SAVE_READ;
            end
            OP_INTT: begin phase <= V_POLY; state <= DECODE_START; end
            default: state <= IDLE;
          endcase
        end
        SAVE_READ: if (host_ready) state <= SAVE_WRITE;
        SAVE_WRITE: if (read_valid) begin
          scratch[index] <= poly_result;
          index <= index + 1'b1;
          if (index == 255) begin column <= column + 1'b1; state <= DECODE_START; end
          else state <= SAVE_READ;
        end
        READ_PRODUCT: if (codec_coeff_valid && host_ready) state <= SUBTRACT;
        SUBTRACT: if (codec_coeff_valid && codec_take) begin
          scratch[index] <= difference;
          index <= index + 1'b1;
          if (index == 255) state <= ENCODE_START;
          else state <= READ_PRODUCT;
        end
        ENCODE_START: if (codec_ready) state <= ENCODE;
        ENCODE: if (codec_feed) begin
          index <= index + 1'b1;
          if (index == 255) state <= ENCODE_DRAIN;
        end
        ENCODE_DRAIN: if (codec_done) begin
          clear_index <= 0;
          complete_pending <= 1;
          state <= SCRUB;
        end
        SCRUB: begin
          secret_ntt[clear_index] <= '0;
          if (clear_index < 256) scratch[clear_index[7:0]] <= '0;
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
