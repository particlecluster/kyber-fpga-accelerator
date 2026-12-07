`timescale 1ns/1ps
module tb_ntt_banked #(parameter int LANES = 4, parameter integer BRIDGED = 0);
  import kyber_pkg::*;
  logic clk = 0, rst = 1;
  always #5 clk = !clk;
  logic start=0, inverse=0, ready, done, host_valid=0, host_write=0;
  logic host_ready, host_read_valid;
  logic scrub_valid = 0;
  logic [7:0] scrub_addr = 0;
  logic [7:0] host_addr;
  logic [11:0] host_data, host_result, fixture_word;
  poly_op_t op;
  always_comb begin
    if (inverse) op = OP_INTT;
    else op = OP_NTT;
  end
  if (BRIDGED) begin : integrated_port
    poly_engine #(.NTT_LANES(LANES)) dut (
        .clk(clk), .rst(rst), .cmd_valid(start), .cmd_ready(ready), .cmd_op(op), .done(done),
        .scrub_valid(scrub_valid), .scrub_addr(scrub_addr),
        .host_valid(host_valid), .host_write(host_write), .host_rhs(1'b0), .host_ready(host_ready),
        .host_addr(host_addr), .host_data(host_data), .host_read_valid(host_read_valid), .host_result(host_result)
    );
  end else begin : resident_port
    ntt_banked #(.LANES(LANES)) dut (.*);
  end
  logic [11:0] vector [0:21][0:255];
  string path;
  int file_id, cases, current_case;
  localparam int EXPECTED_CYCLES = 7*(128/LANES+2) + (BRIDGED ? 516 : 0);

  task automatic load(input int source);
    host_valid = 1;
    host_write = 1;
    for (int i=0; i<256; i++) begin
      host_addr = 8'(i);
      host_data = vector[source][i];
      @(posedge clk);
      if (!host_ready) $fatal(1, "banked NTT load not accepted");
      @(negedge clk);
    end
    host_valid = 0;
  endtask

  task automatic check(input int expected);
    host_valid = 1;
    host_write = 0;
    for (int i=0; i<256; i++) begin
      host_addr = 8'(i);
      @(negedge clk);
      if (!host_read_valid || host_result !== vector[expected][i])
        $fatal(1, "banked NTT case %0d array %0d coefficient %0d got %0d expected %0d",
               current_case, expected, i, host_result, vector[expected][i]);
    end
    host_valid = 0;
  endtask

  task automatic transform(input bit inv);
    int cycles;
    if (!ready) $fatal(1, "banked NTT not ready");
    inverse = inv;
    start = 1;
    @(negedge clk);
    start = 0;
    cycles = 0;
    while (!done) begin
      @(negedge clk);
      cycles++;
      if (cycles > EXPECTED_CYCLES) $fatal(1, "banked NTT exceeded %0d clocks", EXPECTED_CYCLES);
    end
    if (cycles != EXPECTED_CYCLES) $fatal(1, "banked NTT expected %0d clocks, got %0d", EXPECTED_CYCLES, cycles);
  endtask

  initial begin
    if (!$value$plusargs("vectors=%s", path) || !$value$plusargs("cases=%d", cases))
      $fatal(1, "expected +vectors and +cases");
    file_id = $fopen(path, "r");
    if (!file_id || cases <= 0) $fatal(1, "failed to open banked NTT fixture");
    repeat (2) @(negedge clk);
    rst = 0;
    for (current_case=0; current_case<cases; current_case++) begin
      for (int p=0; p<22; p++)
        for (int i=0; i<256; i++) begin
          if ($fscanf(file_id, "%h", fixture_word) != 1) $fatal(1, "truncated fixture");
          vector[p][i] = fixture_word;
        end
      load(0);
      transform(0);
      check(2);
      transform(1);
      check(0);
      load(1);
      transform(0);
      check(3);
      transform(1);
      check(1);
    end
    $fclose(file_id);
    $display("PASS: banked NTT with %0d lane(s), transfer=%0d, %0d polynomial pairs, %0d clocks in each direction",
             LANES, BRIDGED, cases, EXPECTED_CYCLES);
    $finish;
  end
endmodule
