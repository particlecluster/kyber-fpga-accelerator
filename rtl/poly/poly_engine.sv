module poly_engine #(
    parameter integer NTT_LANES = 0
) (
    input logic clk, rst,
    input logic cmd_valid,
    output logic cmd_ready,
    input kyber_pkg::poly_op_t cmd_op,
    output logic done,
    input logic scrub_valid,
    input logic [7:0] scrub_addr,
    input logic host_valid, host_write, host_rhs,
    output logic host_ready,
    input logic [7:0] host_addr,
    input logic [11:0] host_data,
    output logic host_read_valid,
    output logic [11:0] host_result
);
  import kyber_pkg::*;
  typedef enum logic [2:0] {IDLE, LOAD, START_NTT, WAIT_NTT, STORE} state_t;
  logic scalar_cmd, scalar_ready, scalar_done;
  logic scalar_valid, scalar_write, scalar_rhs, scalar_host_ready, scalar_read;
  logic [7:0] scalar_addr;
  logic [11:0] scalar_input, scalar_value;

  poly_scalar scalar (
      .clk(clk), .rst(rst), .cmd_valid(scalar_cmd), .cmd_ready(scalar_ready),
      .cmd_op(cmd_op), .done(scalar_done), .scrub_valid(scrub_valid), .scrub_addr(scrub_addr),
      .host_valid(scalar_valid), .host_write(scalar_write), .host_rhs(scalar_rhs),
      .host_ready(scalar_host_ready), .host_addr(scalar_addr), .host_data(scalar_input),
      .host_read_valid(scalar_read), .host_result(scalar_value)
  );
  assign host_result = scalar_value;

  if (NTT_LANES == 0) begin : scalar_only
    assign scalar_cmd = cmd_valid;
    assign cmd_ready = scalar_ready;
    assign done = scalar_done;
    assign scalar_valid = host_valid;
    assign scalar_write = host_write;
    assign scalar_rhs = host_rhs;
    assign scalar_addr = host_addr;
    assign scalar_input = host_data;
    assign host_ready = scalar_host_ready;
    assign host_read_valid = scalar_read;
  end else begin : accelerated
    state_t state;
    logic [8:0] issued, retired;
    logic inverse, transform_done;
    logic banked_start, banked_ready, banked_done;
    logic banked_valid, banked_write, banked_host_ready, banked_read;
    logic [7:0] banked_addr;
    logic [11:0] banked_value;
    wire transform_command = cmd_op == OP_NTT || cmd_op == OP_INTT;

    ntt_banked #(.LANES(NTT_LANES)) banked (
        .clk(clk), .rst(rst), .start(banked_start), .inverse(inverse),
        .ready(banked_ready), .done(banked_done), .scrub_valid(scrub_valid), .scrub_addr(scrub_addr),
        .host_valid(banked_valid), .host_write(banked_write), .host_ready(banked_host_ready),
        .host_addr(banked_addr), .host_data(scalar_value), .host_read_valid(banked_read),
        .host_result(banked_value)
    );

    assign cmd_ready = state == IDLE && scalar_ready && banked_ready;
    assign scalar_cmd = state == IDLE && cmd_valid && !transform_command;
    assign host_ready = state == IDLE && scalar_host_ready && !cmd_valid;
    assign host_read_valid = state == IDLE && scalar_read;
    assign done = scalar_done || transform_done;
    assign banked_start = state == START_NTT;
    assign banked_write = state == LOAD;
    assign banked_valid = state == LOAD ? scalar_read : state == STORE && issued < 256;
    assign banked_addr = state == LOAD ? retired[7:0] : issued[7:0];
    assign scalar_valid = state == IDLE ? host_valid && host_ready :
        state == LOAD ? issued < 256 : state == STORE && banked_read;
    assign scalar_write = state == IDLE ? host_write : state == STORE;
    assign scalar_rhs = state == IDLE && host_rhs;
    assign scalar_addr = state == IDLE ? host_addr : state == LOAD ? issued[7:0] : retired[7:0];
    assign scalar_input = state == IDLE ? host_data : banked_value;

    always_ff @(posedge clk) begin
      if (rst) begin
        state <= IDLE;
        transform_done <= 0;
      end else begin
        transform_done <= 0;
        case (state)
          IDLE: if (cmd_valid && cmd_ready && transform_command) begin
            issued <= 0;
            retired <= 0;
            inverse <= cmd_op == OP_INTT;
            state <= LOAD;
          end
          LOAD: begin
            if (scalar_valid && scalar_host_ready) issued <= issued + 1'b1;
            if (banked_valid && banked_host_ready) begin
              retired <= retired + 1'b1;
              if (retired == 255) state <= START_NTT;
            end
          end
          START_NTT: if (banked_ready) state <= WAIT_NTT;
          WAIT_NTT: if (banked_done) begin
            issued <= 0;
            retired <= 0;
            state <= STORE;
          end
          STORE: begin
            if (banked_valid && banked_host_ready) issued <= issued + 1'b1;
            if (scalar_valid && scalar_host_ready) begin
              retired <= retired + 1'b1;
              if (retired == 255) begin
                transform_done <= 1;
                state <= IDLE;
              end
            end
          end
          default: state <= IDLE;
        endcase
      end
    end
  end
endmodule
