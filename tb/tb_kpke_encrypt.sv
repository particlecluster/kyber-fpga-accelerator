`timescale 1ns/1ps
module tb_kpke_encrypt #(parameter integer NTT_LANES = 0);
  import kyber_pkg::*;
  logic clk = 0, rst = 1;
  always #5 clk = !clk;
  logic start=0, ready, in_valid=0, in_ready, out_valid, out_ready=0, out_last, done, format_error;
  logic [7:0] in_byte, out_byte;
  logic [255:0] message, coins;
  sec_lvl_t level;
  kpke_encrypt #(.NTT_LANES(NTT_LANES)) dut (.*);

  string fixture;
  int file_id, seed, random_state, ignored;
  int ek [0:1567], ciphertext [0:1567];
  int set_id, cases, input_size, output_size, sent, received, cycles;
  bit input_accepted;
  logic stalled;
  logic [8:0] held;

  function automatic int token();
    int n;
    if ($fscanf(file_id, "%d", n) != 1) $fatal(1, "truncated encrypt fixture");
    return n;
  endfunction

  always @(posedge clk) begin
    if (rst) stalled <= 0;
    else begin
      if (stalled && (!out_valid || {out_byte, out_last} !== held))
        $fatal(1, "encrypt output changed under backpressure");
      stalled <= out_valid && !out_ready;
      held <= {out_byte, out_last};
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
        0: begin level = SEC_LVL_512; output_size = 768; end
        1: begin level = SEC_LVL_768; output_size = 1088; end
        2: begin level = SEC_LVL_1024; output_size = 1568; end
        default: $fatal(1, "invalid test level");
      endcase
      input_size = (set_id + 2)*384 + 32;
      for (int i=0; i<32; i++) message[8*i+:8] = 8'(token());
      for (int i=0; i<32; i++) coins[8*i+:8] = 8'(token());
      for (int i=0; i<input_size; i++) ek[i] = token();
      for (int i=0; i<output_size; i++) ciphertext[i] = token();
      if (!ready) $fatal(1, "encrypt not ready");
      start = 1;
      @(negedge clk);
      start = 0;
      message = '0;
      coins = '0;
      sent = 0;
      received = 0;
      cycles = 0;
      input_accepted = 1;
      while (!done) begin
        if (!in_valid || input_accepted) begin
          in_valid = sent < input_size && $urandom_range(0, 3) != 0;
          if (in_valid) in_byte = 8'(ek[sent]);
        end
        out_ready = $urandom_range(0, 3) != 0;
        @(posedge clk);
        input_accepted = in_valid && in_ready;
        if (input_accepted) sent++;
        if (out_valid && out_ready) begin
          if (received >= output_size || out_byte !== 8'(ciphertext[received]) ||
              out_last !== (received == output_size-1))
            $fatal(1, "encrypt level %0d case %0d byte %0d got %h expected %h",
                   set_id, cases, received, out_byte, ciphertext[received]);
          received++;
        end
        cycles++;
        if (cycles > 110000) $fatal(1, "encrypt timeout in state %0d, bytes in %0d out %0d",
                                    dut.state, sent, received);
        @(negedge clk);
      end
      if (sent != input_size || received != output_size || format_error || !ready)
        $fatal(1, "encrypt completion mismatch");
      out_ready = 0;
      in_valid = 0;
      cases++;
      $display("PASS: ML-KEM-%0d K-PKE Encrypt, %0d exact bytes, %0d clocks", 512+256*set_id, received, cycles);
      set_id = token();
    end
    $fclose(file_id);
    if (!cases) $fatal(1, "no encrypt test cases");
    level = SEC_LVL_RESERVED;
    start = 1;
    @(negedge clk);
    start = 0;
    if (!ready || !done || !format_error || out_valid || in_ready)
      $fatal(1, "reserved level was not rejected");
    $display("PASS: %0d K-PKE Encrypt vectors", cases);
    $finish;
  end
endmodule
