`timescale 1ns / 1ps
import kyber_pkg::*;

module tb_mod_arith;

  logic [11:0] a;
  logic [11:0] b;
  logic [23:0] prod_24;

  logic [11:0] sum_out;
  logic [11:0] diff_out;
  logic [11:0] mont_mul_out;
  logic [11:0] red_out;
  logic [11:0] half_out;

  mod_add u_add (
      .a(a),
      .b(b),
      .sum(sum_out)
  );

  mod_sub u_sub (
      .a(a),
      .b(b),
      .diff(diff_out)
  );

  mod_mul u_mont_mul (
      .a(a),
      .b(b),
      .prod(mont_mul_out)
  );

  mod_red u_mod_red (
      .in_p(prod_24),
      .out_res(red_out)
  );

  half_mod u_half_mod (
      .a(a),
      .out_half(half_out)
  );

  int err_count = 0;
  int test_count = 0;
  int seed;
  int seed_state;
  int unused_seed_sample;

  function automatic int gold_add(int x, int y);
    return (x + y) % kyber_pkg::Q;
  endfunction

  function automatic int gold_sub(int x, int y);
    int res = (x - y) % kyber_pkg::Q;
    if (res < 0) res += kyber_pkg::Q;
    return res;
  endfunction

  function automatic int gold_mont(int x, int y);
    longint p = longint'(x) * longint'(y);
    return int'((p * 169) % kyber_pkg::Q);
  endfunction

  function automatic int gold_mul(longint p);
    return int'(p % kyber_pkg::Q);
  endfunction

  function automatic int gold_half(int x);
    return (x * 1665) % kyber_pkg::Q;
  endfunction

  task automatic check_vectors(int in_a, int in_b);
    a = in_a[11:0];
    b = in_b[11:0];
    prod_24 = 24'(in_a * in_b);
    #1;

    if (sum_out !== gold_add(in_a, in_b)) begin
      $display("[FAIL][ADD] a=%0d b=%0d -> got=%0d exp=%0d", in_a, in_b, sum_out, gold_add(in_a, in_b));
      err_count++;
    end

    if (diff_out !== gold_sub(in_a, in_b)) begin
      $display("[FAIL][SUB] a=%0d b=%0d -> got=%0d exp=%0d", in_a, in_b, diff_out, gold_sub(in_a, in_b));
      err_count++;
    end

    if (mont_mul_out !== gold_mont(in_a, in_b)) begin
      $display("[FAIL][MONT_MUL] a=%0d b=%0d -> got=%0d exp=%0d", in_a, in_b, mont_mul_out, gold_mont(in_a, in_b));
      err_count++;
    end

    if (red_out !== gold_mul(in_a * in_b)) begin
      $display("[FAIL][MOD_RED] a=%0d b=%0d p=%0d -> got=%0d exp=%0d", in_a, in_b, prod_24, red_out, gold_mul(in_a * in_b));
      err_count++;
    end

    if (half_out !== gold_half(in_a)) begin
      $display("[FAIL][HALF_MOD] a=%0d -> got=%0d exp=%0d", in_a, half_out, gold_half(in_a));
      err_count++;
    end

    test_count++;
  endtask

  task automatic check_reducer(input logic [23:0] product);
    prod_24 = product;
    #1;
    if (red_out !== gold_mul(longint'(product)))
      $fatal(1, "reducer input %h got %0d expected %0d", product, red_out, gold_mul(longint'(product)));
  endtask

  initial begin
    if (!$value$plusargs("seed=%d", seed)) seed = 203;
    seed_state = seed;
    unused_seed_sample = $urandom(seed_state);
    $display("Arithmetic seed %0d", seed);
    if (RES_2_12 != (1 << 12) % Q || RES_2_16 != (1 << 16) % Q ||
        RES_2_20 != (1 << 20) % Q)
      $fatal(1, "incorrect positional residue");
    $display("==================================================================");
    $display(" Starting Verification of ML-KEM Modular Arithmetic Primitives   ");
    $display("==================================================================");

    check_vectors(0, 0);
    check_vectors(0, 3328);
    check_vectors(3328, 0);
    check_vectors(3328, 3328);
    check_vectors(1, 1);
    check_vectors(3328, 1);
    check_vectors(1, 3328);
    check_vectors(1664, 1665);
    check_vectors(17, 1175);

    for (int i = 0; i < 5000; i++) begin
      int rand_a, rand_b;
      rand_a = $urandom_range(0, 3328);
      rand_b = $urandom_range(0, 3328);
      check_vectors(rand_a, rand_b);
    end
    if ($test$plusargs("exhaustive"))
      for (int i = 0; i < Q; i++)
        for (int j = 0; j < Q; j++)
          check_vectors(i, j);

    for (int i = 0; i < Q; i++) begin
      a = 12'(i);
      #1;
      if (half_out !== gold_half(i)) $fatal(1, "half_mod mismatch at %0d", i);
    end
    for (int i = 0; i < 24; i++) begin
      check_reducer(24'd1 << i);
      check_reducer((24'd1 << i) - 1'b1);
    end
    check_reducer(24'hffffff);
    for (int i = 0; i < 5000; i++) check_reducer(24'($urandom));
    $display("PASS: %0d half_mod inputs and 5049 independent reducer inputs", Q);

    $display("------------------------------------------------------------------");
    if (err_count == 0) begin
      $display("[SUCCESS] All %0d test vectors PASSED with 0 errors!", test_count);
      $display("           - mod_add   : VERIFIED");
      $display("           - mod_sub   : VERIFIED");
      $display("           - mod_mul   : VERIFIED (Montgomery)");
      $display("           - mod_red   : VERIFIED (MUX-based 24-bit)");
      $display("           - half_mod  : VERIFIED (Divide-by-2)");
    end else begin
      $fatal(1, "[FAILURE] Verification FAILED with %0d errors out of %0d tests.", err_count, test_count);
    end
    $display("==================================================================");
    $finish;
  end

endmodule
