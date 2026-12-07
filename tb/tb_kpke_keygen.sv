`timescale 1ns/1ps
module tb_kpke_keygen #(parameter integer NTT_LANES = 0);
  import kyber_pkg::*;
  logic clk = 0, rst = 1;
  always #5 clk = !clk;
  logic start=0, ready, out_valid, out_ready=0, out_secret, out_last, done, format_error;
  logic [7:0] out_byte;
  logic [255:0] d;
  sec_lvl_t level;
  kpke_keygen #(.NTT_LANES(NTT_LANES)) dut (.*);

  string fixture;
  int file_id;
  int expected [0:3103];
  int seed, random_state, ignored;
  int set_id, cases, secret_bytes, total, received, cycles;
  logic stalled;
  logic [9:0] held;

  function automatic int token();
    int n;
    if ($fscanf(file_id, "%d", n) != 1) $fatal(1, "truncated keygen fixture");
    return n;
  endfunction

  always @(posedge clk) begin
    if (rst) stalled <= 0;
    else begin
      if (stalled && (!out_valid || {out_byte, out_secret, out_last} !== held))
        $fatal(1, "keygen output changed under backpressure");
      stalled <= out_valid && !out_ready;
      held <= {out_byte, out_secret, out_last};
    end
  end

  initial begin
    if (!$value$plusargs("vectors=%s", fixture)) $fatal(1, "expected +vectors");
    if (!$value$plusargs("seed=%d", seed)) seed = 203;
    random_state = seed;
    ignored = $urandom(random_state);
    file_id = $fopen(fixture, "r");
    if (!file_id) $fatal(1, "cannot read fixture");
    repeat (2) @(negedge clk);
    rst = 0;
    repeat (1024) @(negedge clk);
    if (!ready || done) $fatal(1, "reset scrub handshake");
    cases = 0;
    set_id = token();
    while (set_id != 9) begin
      case (set_id)
        0: level = SEC_LVL_512;
        1: level = SEC_LVL_768;
        2: level = SEC_LVL_1024;
        default: $fatal(1, "invalid test level");
      endcase
      secret_bytes = 384 * (set_id + 2);
      total = 2 * secret_bytes + 32;
      for (int i=0; i<32; i++) d[8*i+:8] = 8'(token());
      for (int i=0; i<total; i++) expected[i] = token();
      if (!ready) $fatal(1, "keygen not ready");
      start = 1;
      @(negedge clk);
      start = 0;
      d = '0;
      received = 0;
      cycles = 0;
      while (!done) begin
        out_ready = $urandom_range(0, 3) != 0;
        @(posedge clk);
        if (out_valid && out_ready) begin
          if (received >= total || out_byte !== 8'(expected[received]) ||
              out_secret !== (received < secret_bytes) || out_last !== (received == total-1))
            $fatal(1, "K-PKE level %0d case %0d byte %0d got %h expected %h",
                   set_id, cases, received, out_byte, expected[received]);
          received++;
        end
        cycles++;
        if (cycles > 100000) $fatal(1, "keygen timeout in state %0d with %0d bytes out", dut.state, received);
        @(negedge clk);
      end
      if (received != total || format_error || !ready) $fatal(1, "keygen completion mismatch");
      out_ready = 0;
      cases++;
      $display("PASS: ML-KEM-%0d K-PKE KeyGen, %0d exact bytes, %0d clocks",
               512+256*set_id, received, cycles);
      set_id = token();
    end
    $fclose(file_id);
    if (!cases) $fatal(1, "no test cases");
    level = SEC_LVL_RESERVED;
    start = 1;
    @(negedge clk);
    start = 0;
    if (!ready || !done || !format_error || out_valid)
      $fatal(1, "reserved level was not rejected");
    level = SEC_LVL_768;
    start = 1;
    @(negedge clk);
    start = 0;
    repeat (20) @(negedge clk);
    rst = 1;
    @(negedge clk);
    rst = 0;
    repeat (1024) @(negedge clk);
    if (!ready || done || format_error || out_valid)
      $fatal(1, "reset during active keygen left a pending response");
    $display("PASS: %0d K-PKE KeyGen vectors", cases);
    $finish;
  end
endmodule
