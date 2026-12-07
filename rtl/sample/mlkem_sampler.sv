module mlkem_sampler (
    input logic clk, rst,
    input logic start,
    output logic ready,
    input logic uniform_mode, eta3,
    input logic [255:0] seed,
    input logic [7:0] column_or_nonce, row,
    output logic out_valid,
    input logic out_ready,
    output logic [11:0] coefficient,
    output logic out_last
);
  logic hash_start, hash_cancel, feed, finish, hash_in_ready, hash_finish_ready;
  logic hash_out_valid, hash_out_ready;
  logic [1:0] hash_mode;
  logic [7:0] hash_in, hash_out;

  mlkem_sampler_client client (
      .clk(clk), .rst(rst), .start(start), .ready(ready), .uniform_mode(uniform_mode),
      .eta3(eta3), .seed(seed), .column_or_nonce(column_or_nonce), .row(row),
      .out_valid(out_valid), .out_ready(out_ready), .coefficient(coefficient), .out_last(out_last),
      .hash_ready(1'b1), .hash_start(hash_start), .hash_mode(hash_mode), .hash_cancel(hash_cancel),
      .hash_feed(feed), .hash_in_ready(hash_in_ready), .hash_in(hash_in),
      .hash_finish(finish), .hash_finish_ready(hash_finish_ready),
      .hash_out_valid(hash_out_valid), .hash_out_ready(hash_out_ready), .hash_out(hash_out)
  );
  mlkem_sponge xof (
      .clk(clk), .rst(rst), .start(hash_start), .ready(),
      .mode(hash_mode), .output_bytes(16'd0), .continuous(1'b1), .cancel(hash_cancel),
      .in_valid(feed), .in_ready(hash_in_ready), .in_byte(hash_in),
      .finish(finish), .finish_ready(hash_finish_ready),
      .out_valid(hash_out_valid), .out_ready(hash_out_ready), .out_byte(hash_out),
      .out_last(), .done()
  );
endmodule

module mlkem_sampler_client (
    input logic clk, rst, start,
    output logic ready,
    input logic uniform_mode, eta3,
    input logic [255:0] seed,
    input logic [7:0] column_or_nonce, row,
    output logic out_valid,
    input logic out_ready,
    output logic [11:0] coefficient,
    output logic out_last,
    input logic hash_ready,
    output logic hash_start,
    output logic [1:0] hash_mode,
    output logic hash_cancel, hash_feed,
    input logic hash_in_ready,
    output logic [7:0] hash_in,
    output logic hash_finish,
    input logic hash_finish_ready, hash_out_valid,
    output logic hash_out_ready,
    input logic [7:0] hash_out
);
  typedef enum logic [1:0] {IDLE, FEED, FINISH, OUTPUT} state_t;
  state_t state;
  logic [271:0] message;
  logic [5:0] cursor, last_byte;
  assign ready = state == IDLE && hash_ready && !rst;
  assign hash_start = ready && start;
  assign hash_cancel = out_valid && out_ready && out_last;
  assign hash_mode = uniform_mode ? kyber_pkg::HASH_SHAKE128 : kyber_pkg::HASH_SHAKE256;
  assign hash_feed = state == FEED;
  assign hash_finish = state == FINISH;
  assign hash_in = message[8*cursor+:8];
  mlkem_sample_bits parser (
      .clk(clk), .rst(rst), .start(hash_start), .ready(),
      .uniform_mode(uniform_mode), .eta3(eta3), .in_valid(hash_out_valid),
      .in_ready(hash_out_ready), .in_byte(hash_out), .out_valid(out_valid),
      .out_ready(out_ready), .coefficient(coefficient), .out_last(out_last)
  );

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= IDLE;
      message <= '0;
    end else begin
      case (state)
        IDLE: if (hash_start) begin
          message <= {row, column_or_nonce, seed};
          cursor <= 0;
          last_byte <= uniform_mode ? 33 : 32;
          state <= FEED;
        end
        FEED: if (hash_in_ready) begin
          cursor <= cursor + 1'b1;
          if (cursor == last_byte) begin
            message <= '0;
            state <= FINISH;
          end
        end
        FINISH: if (hash_finish_ready) state <= OUTPUT;
        OUTPUT: if (hash_cancel) state <= IDLE;
      endcase
    end
  end
endmodule
