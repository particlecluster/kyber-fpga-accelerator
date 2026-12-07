`timescale 1ns/1ps
module tb_mlkem_streams;
  logic clk = 0, rst = 1;
  always #5 clk = !clk;
  logic h_start=0, h_ready, h_valid=0, h_in_ready, h_finish=0, h_finish_ready;
  logic h_out_valid, h_take=0, h_last, h_done;
  logic [1:0] h_mode;
  logic [15:0] h_size;
  logic [7:0] h_in, h_out;
  mlkem_sponge hash (
      .clk(clk), .rst(rst), .start(h_start), .ready(h_ready), .mode(h_mode),
      .output_bytes(h_size), .continuous(1'b0), .cancel(1'b0),
      .in_valid(h_valid), .in_ready(h_in_ready), .in_byte(h_in),
      .finish(h_finish), .finish_ready(h_finish_ready), .out_valid(h_out_valid),
      .out_ready(h_take), .out_byte(h_out), .out_last(h_last), .done(h_done)
  );

  logic s_start=0, s_ready, s_uniform, s_eta3, s_out_valid, s_take=0, s_last;
  logic [255:0] s_seed;
  logic [7:0] s_column, s_row;
  logic [11:0] s_out;
  mlkem_sampler sampler (
      .clk(clk), .rst(rst), .start(s_start), .ready(s_ready), .uniform_mode(s_uniform),
      .eta3(s_eta3), .seed(s_seed), .column_or_nonce(s_column), .row(s_row),
      .out_valid(s_out_valid), .out_ready(s_take), .coefficient(s_out), .out_last(s_last)
  );

  logic p_start=0, p_ready, p_valid=0, p_in_ready, p_out_valid, p_take=0, p_last;
  logic [7:0] p_in;
  logic [11:0] p_out;
  mlkem_sample_bits parser (
      .clk(clk), .rst(rst), .start(p_start), .ready(p_ready), .uniform_mode(1'b1),
      .eta3(1'b0), .in_valid(p_valid), .in_ready(p_in_ready), .in_byte(p_in),
      .out_valid(p_out_valid), .out_ready(p_take), .coefficient(p_out), .out_last(p_last)
  );

  logic c_start=0, c_ready, c_decode, c_ci_valid=0, c_ci_ready, c_co_valid, c_co_take=0;
  logic c_bi_valid=0, c_bi_ready, c_bo_valid, c_bo_take=0, c_done, c_error;
  logic [3:0] c_width;
  logic [7:0] c_bi, c_bo;
  logic [11:0] c_ci, c_co;
  poly_codec codec (
      .clk(clk), .rst(rst), .start(c_start), .ready(c_ready), .decode_mode(c_decode),
      .width(c_width), .coeff_in_valid(c_ci_valid), .coeff_in_ready(c_ci_ready),
      .coeff_in(c_ci), .coeff_out_valid(c_co_valid), .coeff_out_ready(c_co_take),
      .coeff_out(c_co), .byte_in_valid(c_bi_valid), .byte_in_ready(c_bi_ready),
      .byte_in(c_bi), .byte_out_valid(c_bo_valid), .byte_out_ready(c_bo_take),
      .byte_out(c_bo), .done(c_done), .format_error(c_error)
  );

  logic k_start=0, k_ready, k_decap, k_valid=0, k_in_ready, k_done, k_passed;
  logic k_check_ct;
  logic [1:0] k_level;
  logic [12:0] k_length, k_ct_length;
  logic [7:0] k_in;
  mlkem_key_check key_check (
      .clk(clk), .rst(rst), .start(k_start), .ready(k_ready), .decapsulation_key(k_decap),
      .level(k_level), .length(k_length), .check_ciphertext_length(k_check_ct),
      .ciphertext_length(k_ct_length), .in_valid(k_valid), .in_ready(k_in_ready),
      .in_byte(k_in), .done(k_done), .passed(k_passed)
  );

  logic [11:0] value, compressed, decompressed;
  logic [3:0] width;
  coeff_quantize quantizer(value, width, compressed, decompressed);

  int file_id, case_id, start_count [0:4], seed, random_seed, ignored;
  int input_bytes [0:4095], expected [0:4095];
  string fixture;

  function automatic int token();
    int n;
    if ($fscanf(file_id, "%d", n) != 1) $fatal(1, "truncated stream fixture");
    return n;
  endfunction

  task automatic hash_case;
    int mode, size, output_size, sent, received;
    mode = token();
    size = token();
    output_size = token();
    for (int i=0; i<size; i++) input_bytes[i] = token();
    for (int i=0; i<output_size; i++) expected[i] = token();
    h_mode = 2'(mode);
    h_size = 16'(output_size);
    if (!h_ready) $fatal(1, "hash unavailable at command");
    h_start = 1;
    @(negedge clk);
    h_start = 0;
    sent = 0;
    received = 0;
    while (!h_done) begin
      h_valid = sent < size && $urandom_range(0, 3) != 0;
      h_in = 8'(input_bytes[sent]);
      h_finish = sent == size && h_finish_ready;
      h_take = $urandom_range(0, 3) != 0;
      @(posedge clk);
      if (h_valid && h_in_ready) sent++;
      if (h_out_valid && h_take) begin
        if (received >= output_size || h_out !== 8'(expected[received]) ||
            h_last !== (received == output_size-1))
          $fatal(1, "hash case %0d mode %0d length %0d byte %0d got %h expected %h",
                 case_id, mode, size, received, h_out, expected[received]);
        received++;
      end
      @(negedge clk);
    end
    if (sent != size || received != output_size) $fatal(1, "wrong hash byte count");
    h_valid = 0;
    h_finish = 0;
    h_take = 0;
  endtask

  task automatic sample_case(input bit raw);
    int mode, size, sent, received;
    if (raw) begin
      size = token();
      for (int i=0; i<size; i++) input_bytes[i] = token();
      if (!p_ready) $fatal(1, "parser unavailable");
      p_start = 1;
    end else begin
      mode = token();
      s_column = 8'(token());
      s_row = 8'(token());
      for (int i=0; i<32; i++) s_seed[8*i+:8] = 8'(token());
      s_uniform = mode == 0;
      s_eta3 = mode == 2;
      if (!s_ready) $fatal(1, "sampler unavailable");
      s_start = 1;
    end
    for (int i=0; i<256; i++) expected[i] = token();
    @(negedge clk);
    s_start = 0;
    p_start = 0;
    sent = 0;
    received = 0;
    while (received < 256) begin
      p_valid = raw && sent < size && $urandom_range(0, 3) != 0;
      p_in = 8'(input_bytes[sent]);
      p_take = raw && $urandom_range(0, 3) != 0;
      s_take = !raw && $urandom_range(0, 3) != 0;
      @(posedge clk);
      if (raw && p_valid && p_in_ready) sent++;
      if ((raw && p_out_valid && p_take) || (!raw && s_out_valid && s_take)) begin
        if ((raw ? p_out : s_out) !== 12'(expected[received]) ||
            (raw ? p_last : s_last) !== (received == 255))
          $fatal(1, "sampler case %0d coefficient %0d got %0d expected %0d",
                 case_id, received, raw ? p_out : s_out, expected[received]);
        received++;
      end
      @(negedge clk);
    end
    if (raw && sent != size) $fatal(1, "incorrect source byte count");
    if (raw ? (!p_ready || p_out_valid) : (!s_ready || s_out_valid))
      $fatal(1, "sampler did not stop at coefficient 256");
    p_valid = 0;
    p_take = 0;
    s_take = 0;
  endtask

  task automatic codec_case;
    int size, sent, received;
    c_decode = 1'(token());
    c_width = 4'(token());
    size = 32 * int'(c_width);
    for (int i=0; i<256; i++) expected[i] = token();
    for (int i=0; i<size; i++) input_bytes[i] = token();
    if (!c_ready) $fatal(1, "codec unavailable");
    c_start = 1;
    @(negedge clk);
    c_start = 0;
    sent = 0;
    received = 0;
    while (!c_done) begin
      c_ci_valid = !c_decode && sent < 256 && $urandom_range(0, 3) != 0;
      c_bi_valid = c_decode && sent < size && $urandom_range(0, 3) != 0;
      c_ci = 12'(expected[sent]);
      c_bi = 8'(input_bytes[sent]);
      c_co_take = $urandom_range(0, 3) != 0;
      c_bo_take = $urandom_range(0, 3) != 0;
      @(posedge clk);
      if ((c_ci_valid && c_ci_ready) || (c_bi_valid && c_bi_ready)) sent++;
      if (c_co_valid && c_co_take) begin
        if (received >= 256 || c_co !== 12'(expected[received]))
          $fatal(1, "codec decode case %0d coefficient %0d", case_id, received);
        received++;
      end
      if (c_bo_valid && c_bo_take) begin
        if (received >= size || c_bo !== 8'(input_bytes[received]))
          $fatal(1, "codec encode case %0d byte %0d", case_id, received);
        received++;
      end
      @(negedge clk);
    end
    if (c_error || sent != (c_decode ? size : 256) || received != (c_decode ? 256 : size))
      $fatal(1, "codec wrong count or error");
    c_ci_valid = 0;
    c_bi_valid = 0;
    c_co_take = 0;
    c_bo_take = 0;
  endtask

  task automatic key_case;
    int size, sent, ct_size;
    bit pass_expected;
    k_decap = 1'(token());
    k_level = 2'(token());
    k_length = 13'(token());
    ct_size = token();
    k_check_ct = ct_size >= 0;
    k_ct_length = 13'(ct_size);
    size = token();
    pass_expected = 1'(token());
    for (int i=0; i<size; i++) input_bytes[i] = token();
    if (!k_ready) $fatal(1, "key checker unavailable");
    k_start = 1;
    @(negedge clk);
    k_start = 0;
    sent = 0;
    while (!k_done) begin
      k_valid = sent < size && $urandom_range(0, 3) != 0;
      k_in = 8'(input_bytes[sent]);
      @(posedge clk);
      if (k_valid && k_in_ready) sent++;
      @(negedge clk);
    end
    if (k_passed !== pass_expected || sent != size)
      $fatal(1, "key check case %0d mode %0d level %0d passed %b expected %b sent %0d/%0d",
             case_id, k_decap, k_level, k_passed, pass_expected, sent, size);
    k_valid = 0;
  endtask

  wire [4:0] valid = {h_out_valid, s_out_valid, p_out_valid, c_bo_valid, c_co_valid};
  wire [4:0] take = {h_take, s_take, p_take, c_bo_take, c_co_take};
  wire [12:0] payload [0:4];
  assign payload[0] = {1'b0, c_co};
  assign payload[1] = {5'b0, c_bo};
  assign payload[2] = {p_last, p_out};
  assign payload[3] = {s_last, s_out};
  assign payload[4] = {4'b0, h_last, h_out};
  for (genvar port = 0; port < 5; port++) begin : stability
    logic stalled;
    logic [12:0] held;
    always @(posedge clk) begin
      if (rst) stalled <= 0;
      else begin
        if (stalled && (!valid[port] || payload[port] !== held))
          $fatal(1, "output port %0d changed while stalled", port);
        stalled <= valid[port] && !take[port];
        held <= payload[port];
      end
    end
  end

  initial begin
    int kind, widths [0:4];
    case_id = 0;
    for (int i=0; i<5; i++) start_count[i] = 0;
    widths[0]=1; widths[1]=4; widths[2]=5; widths[3]=10; widths[4]=11;
    if (!$value$plusargs("vectors=%s", fixture)) $fatal(1, "expected +vectors");
    if (!$value$plusargs("seed=%d", seed)) seed = 203;
    random_seed = seed;
    ignored = $urandom(random_seed);
    file_id = $fopen(fixture, "r");
    if (!file_id) $fatal(1, "cannot open stream fixture");
    repeat (2) @(negedge clk);
    rst = 0;
    for (int w=0; w<5; w++) begin
      width = 4'(widths[w]);
      for (int i=0; i<3329; i++) begin
        value = 12'(i);
        #1;
        if (compressed !== 12'((((i << width) + 1664) / 3329) % (1 << width)))
          $fatal(1, "compress mismatch width %0d input %0d", width, i);
        if (i < (1 << width) &&
            decompressed !== 12'((i * 3329 + (1 << (width-1))) >> width))
          $fatal(1, "decompress mismatch width %0d input %0d", width, i);
      end
    end
    @(negedge clk);
    kind = token();
    while (kind != 9) begin
      start_count[kind]++;
      case (kind)
        0: hash_case();
        1: sample_case(0);
        2: sample_case(1);
        3: codec_case();
        4: key_case();
        default: $fatal(1, "unknown fixture kind %0d", kind);
      endcase
      case_id++;
      kind = token();
    end
    $fclose(file_id);
    $display("PASS: %0d hash, %0d sampler, %0d rejection, %0d codec, %0d key checks",
             start_count[0], start_count[1], start_count[2], start_count[3], start_count[4]);
    $finish;
  end
  initial begin
    #20000000;
    $fatal(1, "stream regression watchdog, case %0d", case_id);
  end
endmodule
