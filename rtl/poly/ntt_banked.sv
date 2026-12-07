module ntt_banked #(
    parameter int LANES = 4
) (
    input logic clk, rst,
    input logic start, inverse,
    output logic ready, done,
    input logic scrub_valid,
    input logic [7:0] scrub_addr,
    input logic host_valid, host_write,
    output logic host_ready, host_read_valid,
    input logic [7:0] host_addr,
    input logic [11:0] host_data,
    output logic [11:0] host_result
);
  typedef enum logic [1:0] {IDLE, ISSUE, DRAIN} state_t;
  state_t state;
  logic source, inverse_q;
  logic [2:0] stage, host_read_bank;
  logic [4:0] issue_row;
  logic [1:0] issue_group;
  logic fetch_valid, result_valid;

  function automatic logic [2:0] bank_of(input logic [7:0] address);
    return address[2:0] ^ address[5:3] ^ {1'b0, address[7:6]};
  endfunction

  wire [2:0] host_bank = bank_of(host_addr);
  wire host_access = host_valid && host_ready;
  wire [7:0] distance = 8'd1 << stage;
  wire [2:0] partner = bank_of(distance);
  wire [2:0] lane_mask = partner - 1'b1;
  wire [4:0] row_delta = distance[7:3];
  wire scale = inverse_q && stage == 7;

  logic [11:0] bank_value [0:7];
  logic [2:0] left_bank [0:LANES-1], right_bank [0:LANES-1];
  logic [2:0] write_left_bank [0:LANES-1], write_right_bank [0:LANES-1];
  logic [4:0] left_row [0:LANES-1], right_row [0:LANES-1];
  logic [4:0] write_left_row [0:LANES-1], write_right_row [0:LANES-1];
  logic [11:0] write_left_value [0:LANES-1], write_right_value [0:LANES-1];

  wire scrub = state == IDLE && scrub_valid && !rst;
  assign ready = state == IDLE && !rst && !scrub_valid;
  assign host_ready = ready && !start;
  assign host_result = bank_value[host_read_bank];

  if (LANES != 1 && LANES != 2 && LANES != 4) begin : invalid_configuration
    initial $fatal(1, "LANES must be 1, 2 or 4");
  end

  for (genvar lane = 0; lane < LANES; lane++) begin : butterfly
    wire [2:0] slot = 3'(lane) + 3'(issue_group * LANES);
    wire [2:0] canonical_bank = (slot & lane_mask) | ((slot & ~lane_mask) << 1);
    wire [2:0] partner_bank = canonical_bank ^ partner;
    wire [2:0] low_index = canonical_bank ^ issue_row[2:0] ^ {1'b0, issue_row[4:3]};
    wire [7:0] canonical_index = {issue_row, low_index};
    wire [7:0] logical_left = canonical_index & ~distance;
    wire canonical_is_right = (canonical_index & distance) != 0;
    wire [7:0] group_index = logical_left >> (int'(stage) + 1);
    wire [8:0] forward_twiddle = (9'd128 >> stage) + 9'(group_index);
    wire [8:0] inverse_twiddle = (9'd256 >> stage) - 1'b1 - 9'(group_index);
    logic [6:0] twiddle_index;
    logic [11:0] w, a, b, butterfly_diff, tw_input, tw_product, sum_input;
    logic [11:0] y_sum, y_diff, y_right, result_left, result_right, scaled_left, scaled_right;

    assign a = bank_value[left_bank[lane]];
    assign b = bank_value[right_bank[lane]];
    assign tw_input = inverse_q ? butterfly_diff : b;
    assign sum_input = inverse_q ? b : tw_product;
    assign y_right = inverse_q ? tw_product : y_diff;
    twiddle_rom rom(twiddle_index, w);
    mod_sub inv_diff(b, a, butterfly_diff);
    mod_mul mul(tw_input, w, tw_product);
    mod_add add(a, sum_input, y_sum);
    mod_sub sub(a, tw_product, y_diff);
    mod_mul scale_left(result_left, 12'd512, scaled_left);
    mod_mul scale_right(result_right, 12'd512, scaled_right);
    assign write_left_value[lane] = scale ? scaled_left : result_left;
    assign write_right_value[lane] = scale ? scaled_right : result_right;

    always_ff @(posedge clk) begin
      if (state == ISSUE) begin
        left_bank[lane] <= canonical_is_right ? partner_bank : canonical_bank;
        right_bank[lane] <= canonical_is_right ? canonical_bank : partner_bank;
        left_row[lane] <= canonical_is_right ? issue_row ^ row_delta : issue_row;
        right_row[lane] <= canonical_is_right ? issue_row : issue_row ^ row_delta;
        twiddle_index <= inverse_q ? inverse_twiddle[6:0] : forward_twiddle[6:0];
      end
      if (fetch_valid) begin
        write_left_bank[lane] <= left_bank[lane];
        write_right_bank[lane] <= right_bank[lane];
        write_left_row[lane] <= left_row[lane];
        write_right_row[lane] <= right_row[lane];
        result_left <= y_sum;
        result_right <= y_right;
      end
    end
  end

  for (genvar bank = 0; bank < 8; bank++) begin : banked
    localparam logic [2:0] BANK = 3'(bank);
    wire [4:0] read_row = (BANK & partner) == 0 ? issue_row : issue_row ^ row_delta;
    logic [4:0] write_row;
    logic [11:0] write_value;
    logic bank_written;
    always @* begin
      write_row = '0;
      write_value = '0;
      bank_written = 0;
      for (int lane=0; lane<LANES; lane++) begin
        if (write_left_bank[lane] == BANK) begin
          write_row = write_left_row[lane];
          write_value = write_left_value[lane];
          bank_written = 1;
        end else if (write_right_bank[lane] == BANK) begin
          write_row = write_right_row[lane];
          write_value = write_right_value[lane];
          bank_written = 1;
        end
      end
    end

    logic [11:0] part_read [0:1];
    assign bank_value[bank] = part_read[source];
    for (genvar half = 0; half < 2; half++) begin : buffer
      logic [11:0] memory [0:31];
      always @(posedge clk) begin
        if (scrub) begin
          if (scrub_addr[2:0] == 0) memory[scrub_addr[7:3]] <= '0;
          part_read[half] <= '0;
        end else if (!rst && source == 1'(half)) begin
          if (state == ISSUE) part_read[half] <= memory[read_row];
          else if (host_access && host_bank == BANK) begin
            if (host_write) memory[host_addr[7:3]] <= host_data;
            else part_read[half] <= memory[host_addr[7:3]];
          end
        end else if (!rst && result_valid && bank_written) memory[write_row] <= write_value;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= IDLE;
      source <= 0;
      fetch_valid <= 0;
      result_valid <= 0;
      host_read_valid <= 0;
      done <= 0;
    end else begin
      fetch_valid <= state == ISSUE;
      result_valid <= fetch_valid;
      host_read_valid <= host_access && !host_write;
      if (host_access && !host_write) host_read_bank <= host_bank;
      done <= 0;
      case (state)
        IDLE: if (start && ready) begin
          inverse_q <= inverse;
          stage <= inverse ? 3'd1 : 3'd7;
          issue_row <= 0;
          issue_group <= 0;
          state <= ISSUE;
        end
        ISSUE: begin
          if (issue_group == 2'(4/LANES-1)) begin
            issue_group <= 0;
            issue_row <= issue_row + 1'b1;
            if (issue_row == 31) state <= DRAIN;
          end else issue_group <= issue_group + 1'b1;
        end
        DRAIN: if (!fetch_valid && result_valid) begin
          source <= !source;
          if ((inverse_q && stage == 7) || (!inverse_q && stage == 1)) begin
            done <= 1;
            state <= IDLE;
          end else begin
            stage <= inverse_q ? stage + 1'b1 : stage - 1'b1;
            state <= ISSUE;
          end
        end
        default: state <= IDLE;
      endcase
    end
  end
endmodule
