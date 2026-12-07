`timescale 1ns/1ps
module tb_mlkem_core #(parameter integer NTT_LANES = 0);
  import kyber_pkg::*;
  logic clk = 0, rst = 1;
  always #5 clk = !clk;
  logic start=0, ready, in_valid=0, in_ready, in_last=0, out_valid, out_ready=0, out_last, done, format_error;
  logic [7:0] in_byte, out_byte;
  logic [12:0] input_length;
  kem_mode_t operation;
  sec_lvl_t level;
  mlkem_core #(.NTT_LANES(NTT_LANES)) dut (.*);

  string fixture;
  int file_id, frame [0:4735], expected [0:4735];
  int set_id, op, cases, input_size, output_size, sent, received, cycles;
  int timing, valid_decap_cycles;
  bit input_accepted, error_expected;
  logic stalled;
  logic [8:0] held;
  logic [27:0] valid_decap_trace [0:149999];
  wire [27:0] control_trace = {
      dut.state, dut.decrypt.state, dut.encrypt.state,
      dut.h_in_ready, dut.h_finish_ready, dut.h_valid,
      dut.enc_in_ready, dut.enc_valid, dut.enc_done, dut.dec_in_ready, dut.dec_valid, dut.dec_done,
      in_ready, out_valid, out_last, done, ready
  };

  function automatic int token();
    int n;
    if ($fscanf(file_id, "%d", n) != 1) $fatal(1, "truncated KEM fixture");
    return n;
  endfunction

  always @(posedge clk) begin
    if (rst) stalled <= 0;
    else begin
      if (stalled && (!out_valid || {out_byte, out_last} !== held))
        $fatal(1, "KEM output changed under backpressure");
      stalled <= out_valid && !out_ready;
      held <= {out_byte, out_last};
    end
  end

  initial begin
    if (!$value$plusargs("vectors=%s", fixture)) $fatal(1, "expected +vectors");
    file_id = $fopen(fixture, "r");
    if (!file_id) $fatal(1, "cannot read fixture");
    repeat (2) @(negedge clk);
    rst = 0;
    repeat (1568) @(negedge clk);
    if (!ready || done) $fatal(1, "KEM reset scrub handshake");
    cases = 0;
    set_id = token();
    while (set_id != 9) begin
      case (set_id)
        0: level = SEC_LVL_512;
        1: level = SEC_LVL_768;
        2: level = SEC_LVL_1024;
        default: $fatal(1, "invalid vector level");
      endcase
      op = token();
      case (op)
        0: operation = MODE_KEYGEN;
        1: operation = MODE_ENCAP;
        2: operation = MODE_DECAP;
        default: $fatal(1, "invalid vector operation");
      endcase
      input_size = token();
      output_size = token();
      error_expected = 1'(token());
      timing = token();
      for (int i=0; i<input_size; i++) frame[i] = token();
      for (int i=0; i<output_size; i++) expected[i] = token();
      input_length = 13'(input_size);
      if (!ready) $fatal(1, "KEM not ready");
      start = 1;
      @(negedge clk);
      start = 0;
      sent = 0;
      received = 0;
      cycles = 0;
      input_accepted = 1;
      while (!done) begin
        if (!in_valid || input_accepted) begin
          in_valid = sent < input_size && cycles % 7 != 0;
          if (in_valid) begin in_byte = 8'(frame[sent]); in_last = sent == input_size-1; end
        end
        out_ready = cycles % 13 < 4;
        @(posedge clk);
        if (timing == 1) valid_decap_trace[cycles] = control_trace;
        if (timing == 2 && control_trace !== valid_decap_trace[cycles])
          $fatal(1, "same-key decapsulation control trace changed at cycle %0d", cycles);
        input_accepted = in_valid && in_ready;
        if (input_accepted) sent++;
        if (out_valid && out_ready) begin
          if (received >= output_size || out_byte !== 8'(expected[received]) ||
              out_last !== (received == output_size-1))
            $fatal(1, "KEM level %0d op %0d case %0d byte %0d got %h expected %h",
                   set_id, op, cases, received, out_byte, expected[received]);
          received++;
        end
        cycles++;
        if (cycles > 150000) $fatal(1, "KEM timeout in state %0d, byte counts %0d/%0d", dut.state, sent, received);
        @(negedge clk);
      end
      if ((!error_expected && sent != input_size) || received != output_size ||
          format_error !== error_expected || !ready)
        $fatal(1, "KEM completion mismatch, case %0d error %b expected %b", cases, format_error, error_expected);
      if (timing == 1) valid_decap_cycles = cycles;
      if (timing == 2 && cycles != valid_decap_cycles)
        $fatal(1, "same-key decapsulation timing changed: %0d vs %0d", valid_decap_cycles, cycles);
      out_ready = 0;
      in_valid = 0;
      in_last = 0;
      cases++;
      $display("PASS: ML-KEM-%0d op %0d case %0d, %0d exact bytes, %0d clocks",
               512+256*set_id, op, cases, received, cycles);
      set_id = token();
    end
    if (!cases) $fatal(1, "no KEM test cases");
    level = SEC_LVL_768;
    operation = MODE_KEYGEN;
    input_length = 64;
    start = 1;
    @(negedge clk);
    start = 0;
    in_valid = 1;
    in_byte = 8'h42;
    in_last = 1;
    if (!in_ready) $fatal(1, "KEM not ready for frame test");
    @(negedge clk);
    in_valid = 0;
    in_last = 0;
    repeat (1568) @(negedge clk);
    if (!done || !format_error || !ready || out_valid) $fatal(1, "early frame end not rejected");
    for (int i=0; i<1568; i++) begin
      if (dut.ek[i] !== 8'd0 || dut.ciphertext[i] !== 8'd0)
        $fatal(1, "KEM byte buffer not scrubbed at %0d", i);
      if (i < 1536 && dut.dk_pke[i] !== 8'd0)
        $fatal(1, "KEM secret key buffer not scrubbed at %0d", i);
    end
    $fclose(file_id);
    $display("PASS: %0d complete ML-KEM cases", cases);
    $finish;
  end
  for (genvar bank = 0; bank < 3; bank++) begin : scrub_check
    for (genvar half = 0; half < 2; half++) begin : parity
      always @(negedge clk) begin
        if (!rst && done)
          for (int i=0; i<128; i++) begin
            if (dut.keygen.polynomial.scalar.ram[bank].memory.parity_bank[half].mem[i] !== 12'd0 ||
                dut.decrypt.polynomial.scalar.ram[bank].memory.parity_bank[half].mem[i] !== 12'd0 ||
                dut.encrypt.polynomial.scalar.ram[bank].memory.parity_bank[half].mem[i] !== 12'd0)
              $fatal(1, "K-PKE polynomial bank %0d parity %0d not scrubbed at %0d", bank, half, i);
          end
      end
    end
  end
  if (NTT_LANES != 0) begin : check_accelerated
    for (genvar b = 0; b < 8; b++) begin : bank
      for (genvar h = 0; h < 2; h++) begin : half
        always @(negedge clk) begin
          if (!rst && done)
            for (int row=0; row<32; row++) begin
              if (dut.keygen.polynomial.accelerated.banked.banked[b].buffer[h].memory[row] !== 12'd0 ||
                  dut.encrypt.polynomial.accelerated.banked.banked[b].buffer[h].memory[row] !== 12'd0 ||
                  dut.decrypt.polynomial.accelerated.banked.banked[b].buffer[h].memory[row] !== 12'd0)
                $fatal(1, "accelerated NTT bank %0d half %0d not cleared at row %0d", b, h, row);
            end
        end
      end
    end
  end
endmodule
