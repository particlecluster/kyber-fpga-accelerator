`timescale 1ns/1ps
module tb_poly_scalar;
  import kyber_pkg::*;
  logic clk = 0;
  always #5 clk = !clk;
  logic rst = 1;
  logic cmd_valid = 0, cmd_ready, done;
  logic scrub_valid = 0;
  logic [7:0] scrub_addr = 0;
  poly_op_t cmd_op = OP_IDLE;
  logic host_valid = 0, host_write = 0, host_rhs = 0, host_ready, host_read_valid;
  logic [7:0] host_addr;
  logic [11:0] host_data, host_result;
  poly_scalar dut (.*);
  for (genvar bank = 0; bank < 3; bank++) begin : port_check
    always @(posedge clk) begin
      if (!rst && dut.ram[bank].memory.en_a && dut.ram[bank].memory.en_b &&
          dut.ram[bank].memory.bank_a == dut.ram[bank].memory.bank_b)
        $fatal(1, "two accesses in polynomial %0d targeted the same parity bank", bank);
    end
  end

  localparam int A = 0, B = 1, AT = 2, BT = 3, PRODUCT = 4, PRODUCT_NTT = 5;
  localparam int SUM = 6, DIFF = 7, FORWARD = 8, INVERSE = 15;
  logic [11:0] vector [0:21][0:255];
  string path;
  logic [11:0] fixture_word;
  int file_id, cases, current_case, stage, trace;

  always @(posedge clk) begin
    if (trace >= 0 && dut.state == dut.RETIRE && !dut.normalize) begin
      if (dut.out_a !== vector[trace + stage][dut.index] ||
          dut.out_b !== vector[trace + stage][dut.second])
        $fatal(1, "case %0d op %0d stage %0d pair (%0d,%0d) input (%0d,%0d) zeta %0d got (%0d,%0d) expected (%0d,%0d)",
               current_case, cmd_op, stage, dut.index, dut.second, dut.a, dut.b, dut.w,
               dut.out_a, dut.out_b, vector[trace + stage][dut.index], vector[trace + stage][dut.second]);
      if (dut.next_group == 256 && int'(dut.index) + 1 == int'(dut.start) + int'(dut.width))
        stage++;
    end
  end

  task automatic load(input int source, input bit rhs);
    @(negedge clk);
    host_valid = 1;
    host_write = 1;
    host_rhs = rhs;
    for (int i = 0; i < 256; i++) begin
      host_addr = 8'(i);
      host_data = vector[source][i];
      @(posedge clk);
      if (!host_ready) $fatal(1, "load not accepted");
      @(negedge clk);
    end
    host_valid = 0;
  endtask

  task automatic check(input int expected);
    @(negedge clk);
    host_valid = 1;
    host_write = 0;
    host_rhs = 0;
    for (int i = 0; i < 256; i++) begin
      host_addr = 8'(i);
      @(negedge clk);
      if (!host_read_valid || host_result !== vector[expected][i])
        $fatal(1, "case %0d array %0d index %0d got %0d expected %0d",
               current_case, expected, i, host_result, vector[expected][i]);
    end
    host_valid = 0;
  endtask

  task automatic run(input poly_op_t operation, input int trace_start = -1);
    int cycles;
    @(negedge clk);
    trace = trace_start;
    stage = 0;
    cmd_op = operation;
    cmd_valid = 1;
    @(posedge clk);
    if (!cmd_ready) $fatal(1, "command not accepted");
    @(negedge clk);
    cmd_valid = 0;
    cycles = 0;
    while (!done) begin
      if (cmd_ready || host_ready || cycles >= 2100)
        $fatal(1, "case %0d command %0d handshake or timeout", current_case, operation);
      @(negedge clk);
      cycles++;
    end
    if (trace >= 0 && stage != 7) $fatal(1, "expected seven stages, got %0d", stage);
    trace = -1;
    if (current_case == 0)
      $display("poly op %0d completed in %0d cycles", operation, cycles);
  endtask

  initial begin
    trace = -1;
    if (!$value$plusargs("vectors=%s", path) || !$value$plusargs("cases=%d", cases))
      $fatal(1, "expected +vectors and +cases");
    file_id = $fopen(path, "r");
    if (!file_id || cases <= 0) $fatal(1, "failed to open fixtures");
    repeat (2) @(negedge clk);
    rst = 0;
    for (current_case = 0; current_case < cases; current_case++) begin
      for (int p = 0; p < 22; p++)
        for (int i = 0; i < 256; i++) begin
          if ($fscanf(file_id, "%h", fixture_word) != 1)
            $fatal(1, "truncated fixture");
          vector[p][i] = fixture_word;
        end
      load(A, 0);
      run(OP_NTT, FORWARD);
      check(AT);
      run(OP_INTT, INVERSE);
      check(A);
      run(OP_NTT);
      load(BT, 1);
      run(OP_CWM);
      check(PRODUCT_NTT);
      run(OP_INTT);
      check(PRODUCT);
      load(B, 0);
      run(OP_NTT);
      check(BT);
      load(A, 0);
      load(B, 1);
      run(OP_ADD);
      check(SUM);
      load(A, 0);
      run(OP_SUB);
      check(DIFF);
    end
    $fclose(file_id);
    $display("PASS: %0d polynomial pairs, forward/inverse stage traces and schoolbook products", cases);
    $finish;
  end
endmodule
