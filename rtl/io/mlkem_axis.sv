module mlkem_axis #(
    parameter integer NTT_LANES = 0
) (
    input logic clk, rst,
    input logic start, abort,
    output logic ready,
    input kyber_pkg::kem_mode_t operation,
    input kyber_pkg::sec_lvl_t level,
    input logic [12:0] input_length,
    output logic done, format_error,
    output logic [63:0] last_cycles,
    input logic [63:0] s_tdata,
    input logic [7:0] s_tkeep,
    input logic s_tlast, s_tvalid,
    output logic s_tready,
    output logic [63:0] m_tdata,
    output logic [7:0] m_tkeep,
    output logic m_tlast, m_tvalid,
    input logic m_tready
);
  typedef enum logic [1:0] {IDLE, RUN, RECOVER} state_t;
  state_t state;
  logic core_ready, core_done, core_error, core_in_ready, core_out_valid, core_out_last;
  logic [7:0] core_out_byte;
  logic [63:0] rx_data, cycles;
  logic [3:0] rx_remaining, rx_width;
  logic rx_last, input_finished, core_completed;
  logic [12:0] expected_length, accepted_bytes;
  logic [2:0] tx_index;
  wire [13:0] after_beat = {1'b0, accepted_bytes} + 14'(rx_width);
  wire receive_beat = s_tready && s_tvalid;
  wire bad_frame = receive_beat && (rx_width == 0 || after_beat > 14'(expected_length) ||
      s_tlast != (after_beat == 14'(expected_length)) || (!s_tlast && rx_width != 8));
  wire reset_core = rst || (state == RUN && (abort || bad_frame));
  wire begin_job = start && ready;
  wire core_in_valid = state == RUN && rx_remaining != 0 && !reset_core;
  wire core_in_last = rx_last && rx_remaining == 1;
  wire core_out_ready = state == RUN && !m_tvalid && !reset_core;

  assign s_tready = state == RUN && !rst && !abort && rx_remaining == 0 && !input_finished;
  assign ready = state == IDLE && core_ready && !rst;

  always_comb begin
    case (s_tkeep)
      8'h01: rx_width = 1;
      8'h03: rx_width = 2;
      8'h07: rx_width = 3;
      8'h0f: rx_width = 4;
      8'h1f: rx_width = 5;
      8'h3f: rx_width = 6;
      8'h7f: rx_width = 7;
      8'hff: rx_width = 8;
      default: rx_width = 0;
    endcase
  end

  mlkem_core #(.NTT_LANES(NTT_LANES)) core (
      .clk(clk), .rst(reset_core), .start(begin_job), .ready(core_ready), .operation(operation),
      .level(level), .input_length(input_length), .in_valid(core_in_valid), .in_ready(core_in_ready),
      .in_byte(rx_data[7:0]), .in_last(core_in_last), .out_valid(core_out_valid), .out_ready(core_out_ready),
      .out_byte(core_out_byte), .out_last(core_out_last), .done(core_done), .format_error(core_error)
  );

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= IDLE;
      rx_remaining <= 0;
      rx_data <= '0;
      m_tvalid <= 0;
      m_tkeep <= 0;
      m_tlast <= 0;
      m_tdata <= '0;
      tx_index <= 0;
      done <= 0;
      format_error <= 0;
      last_cycles <= 0;
    end else begin
      done <= 0;
      case (state)
        IDLE: if (begin_job) begin
          expected_length <= input_length;
          accepted_bytes <= 0;
          input_finished <= 0;
          core_completed <= 0;
          format_error <= 0;
          cycles <= 0;
          state <= RUN;
        end
        RUN: begin
          cycles <= cycles + 1'b1;
          if (abort || bad_frame) begin
            rx_remaining <= 0;
            rx_data <= '0;
            m_tvalid <= 0;
            m_tlast <= 0;
            m_tkeep <= 0;
            m_tdata <= '0;
            tx_index <= 0;
            format_error <= 1;
            state <= RECOVER;
          end else begin
            if (receive_beat) begin
              rx_remaining <= rx_width;
              rx_data <= s_tdata;
              rx_last <= s_tlast;
              accepted_bytes <= after_beat[12:0];
              input_finished <= s_tlast;
            end else if (core_in_valid && core_in_ready) begin
              rx_remaining <= rx_remaining - 1'b1;
              rx_data <= rx_data >> 8;
            end
            if (m_tvalid && m_tready) begin
              m_tvalid <= 0;
              m_tkeep <= 0;
              m_tlast <= 0;
              m_tdata <= '0;
            end
            if (core_out_valid && core_out_ready) begin
              m_tdata[8*tx_index+:8] <= core_out_byte;
              m_tkeep[tx_index] <= 1;
              tx_index <= tx_index + 1'b1;
              if (tx_index == 7 || core_out_last) begin
                m_tvalid <= 1;
                m_tlast <= core_out_last;
                tx_index <= 0;
              end
            end
            if (core_done) begin
              core_completed <= 1;
              format_error <= core_error;
              rx_remaining <= 0;
              rx_data <= '0;
              input_finished <= 1;
            end
            if (core_completed && !m_tvalid) begin
              last_cycles <= cycles;
              done <= 1;
              state <= IDLE;
            end
          end
        end
        RECOVER: begin
          cycles <= cycles + 1'b1;
          if (core_ready) begin
            last_cycles <= cycles;
            done <= 1;
            state <= IDLE;
          end
        end
        default: state <= IDLE;
      endcase
    end
  end
endmodule
