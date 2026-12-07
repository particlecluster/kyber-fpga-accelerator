`timescale 1ns/1ps
module tb_mlkem_axi #(parameter integer NTT_LANES = 0);
  logic clk=0, rst=1;
  always #5 clk = !clk;
  logic [5:0] s_axi_awaddr, s_axi_araddr;
  logic [2:0] s_axi_awprot=0, s_axi_arprot=0;
  logic s_axi_awvalid=0, s_axi_awready, s_axi_wvalid=0, s_axi_wready;
  logic [31:0] s_axi_wdata, s_axi_rdata;
  logic [3:0] s_axi_wstrb;
  logic [1:0] s_axi_bresp, s_axi_rresp;
  logic s_axi_bvalid, s_axi_bready=0, s_axi_arvalid=0, s_axi_arready, s_axi_rvalid, s_axi_rready=0;
  logic [63:0] s_axis_tdata, m_axis_tdata;
  logic [7:0] s_axis_tkeep, m_axis_tkeep;
  logic s_axis_tlast, s_axis_tvalid=0, s_axis_tready, m_axis_tlast, m_axis_tvalid, m_axis_tready=0;
  logic irq;
  mlkem_bd #(.NTT_LANES(NTT_LANES)) dut (.*);

  int input_bytes [0:4735], expected [0:4735];
  int file_id, size_in, size_out, sent, received, cycles, final_hold;
  int fixture_level, operation, format_expected, timing;
  logic [2:0] operations_tested = '0;
  bit beat_accepted;
  string fixture;
  logic [31:0] read_data;
  logic stalled;
  logic [72:0] held;

  task automatic addr_write(input logic [5:0] address);
    s_axi_awaddr = address;
    s_axi_awvalid = 1;
    do @(posedge clk); while (!s_axi_awready);
    @(negedge clk);
    s_axi_awvalid = 0;
  endtask

  task automatic data_write(input logic [31:0] data, input logic [3:0] strobe);
    s_axi_wdata = data;
    s_axi_wstrb = strobe;
    s_axi_wvalid = 1;
    do @(posedge clk); while (!s_axi_wready);
    @(negedge clk);
    s_axi_wvalid = 0;
  endtask

  task automatic reg_write(
      input logic [5:0] address, input logic [31:0] data,
      input logic [3:0] strobe, input logic [1:0] response, input bit data_first
  );
    if (data_first) begin
      data_write(data, strobe);
      repeat (3) @(negedge clk);
      addr_write(address);
    end else begin
      addr_write(address);
      repeat (3) @(negedge clk);
      data_write(data, strobe);
    end
    wait (s_axi_bvalid);
    repeat (3) begin
      @(negedge clk);
      if (s_axi_bresp !== response || !s_axi_bvalid) $fatal(1, "AXI write response at %h", address);
    end
    s_axi_bready = 1;
    @(negedge clk);
    s_axi_bready = 0;
  endtask

  task automatic reg_read(input logic [5:0] address, output logic [31:0] data);
    s_axi_araddr = address;
    s_axi_arvalid = 1;
    do @(posedge clk); while (!s_axi_arready);
    @(negedge clk);
    s_axi_arvalid = 0;
    wait (s_axi_rvalid);
    data = s_axi_rdata;
    repeat (3) begin
      @(negedge clk);
      if (!s_axi_rvalid || s_axi_rdata !== data || s_axi_rresp != 0)
        $fatal(1, "AXI read response at %h", address);
    end
    s_axi_rready = 1;
    @(negedge clk);
    s_axi_rready = 0;
  endtask

  function automatic int token();
    int n;
    if ($fscanf(file_id, "%d", n) != 1) $fatal(1, "truncated AXI fixture");
    return n;
  endfunction

  task automatic read_packet;
    operation = token();
    size_in = token();
    size_out = token();
    format_expected = token();
    timing = token();
    for (int i=0; i<size_in; i++) input_bytes[i] = token();
    for (int i=0; i<size_out; i++) expected[i] = token();
  endtask

  always @(posedge clk) begin
    if (rst) stalled <= 0;
    else begin
      if (stalled && (!m_axis_tvalid || {m_axis_tdata, m_axis_tkeep, m_axis_tlast} !== held))
        $fatal(1, "AXIS output changed under backpressure");
      stalled <= m_axis_tvalid && !m_axis_tready;
      held <= {m_axis_tdata, m_axis_tkeep, m_axis_tlast};
    end
  end

  task automatic drive_packet;
    reg_write(6'h04, 32'((size_in << 16) | operation), 4'b1101, 0, 0);
    reg_write(6'h08, 1, 4'b0001, 0, 1);
    sent = 0;
    received = 0;
    cycles = 0;
    final_hold = 0;
    beat_accepted = 1;
    while (!irq) begin
      if (!s_axis_tvalid || beat_accepted) begin
        s_axis_tvalid = sent < size_in && cycles % 7 != 0;
        if (s_axis_tvalid) begin
          for (int i=0; i<8; i++) s_axis_tdata[8*i+:8] = 8'(input_bytes[sent+i]);
          s_axis_tkeep = 8'hff;
          s_axis_tlast = sent+8 == size_in;
        end
      end
      m_axis_tready = cycles % 17 < 2;
      if (m_axis_tvalid && m_axis_tlast && final_hold < 1700) begin
        m_axis_tready = 0;
        final_hold++;
      end
      @(posedge clk);
      beat_accepted = s_axis_tvalid && s_axis_tready;
      if (beat_accepted) sent += 8;
      if (m_axis_tvalid && m_axis_tready) begin
        if (m_axis_tkeep != 8'hff || m_axis_tlast !== (received+8 == size_out))
          $fatal(1, "AXIS output framing mismatch");
        for (int i=0; i<8; i++)
          if (m_axis_tdata[8*i+:8] !== 8'(expected[received+i]))
            $fatal(1, "AXIS result mismatch at byte %0d", received+i);
        received += 8;
      end
      cycles++;
      if (cycles > 65000) $fatal(1, "AXI stream timeout");
      @(negedge clk);
    end
    if (sent != size_in || received != size_out || final_hold != 1700)
      $fatal(1, "wrong AXI stream byte counts or premature IRQ");
    reg_read(6'h0c, read_data);
    if (read_data[2:0] != 3'b010) $fatal(1, "successful transaction did not clear error");
    reg_read(6'h18, read_data);
    if (!read_data) $fatal(1, "cycle counter did not latch");
    reg_read(6'h1c, read_data);
    if (read_data != 0) $fatal(1, "unexpected cycle counter high word");
    reg_write(6'h10, 1, 4'b0001, 0, 0);
    if (irq) $fatal(1, "IRQ W1C failed after valid frame");
    $display("PASS: AXIS operation %0d, %0d exact output bytes", operation, received);
  endtask

  initial begin
    if (!$value$plusargs("vectors=%s", fixture)) $fatal(1, "expected +vectors");
    file_id = $fopen(fixture, "r");
    if (!file_id) $fatal(1, "cannot read fixture");
    repeat (2) @(negedge clk);
    rst = 0;
    repeat (1568) @(negedge clk);
    reg_read(6'h00, read_data);
    if (read_data != 32'h00010000) $fatal(1, "ABI version mismatch");
    reg_write(6'h14, 1, 4'b0001, 0, 1);
    reg_write(6'h04, 32'(64 << 16), 4'b1100, 0, 0);
    reg_write(6'h08, 1, 4'b0001, 0, 1);
    reg_write(6'h08, 1, 4'b0001, 2, 0);
    s_axis_tdata = 0;
    s_axis_tkeep = 8'h55;
    s_axis_tlast = 0;
    s_axis_tvalid = 1;
    do @(posedge clk); while (!s_axis_tready);
    @(negedge clk);
    s_axis_tvalid = 0;
    wait (irq);
    @(negedge clk);
    reg_read(6'h0c, read_data);
    if (read_data[2:0] != 3'b110 || m_axis_tvalid) $fatal(1, "bad TKEEP did not produce format error");
    reg_write(6'h10, 1, 4'b0001, 0, 0);
    if (irq) $fatal(1, "IRQ W1C failed");

    reg_write(6'h08, 1, 4'b0001, 0, 1);
    reg_write(6'h08, 2, 4'b0001, 0, 0);
    wait (irq);
    @(negedge clk);
    reg_read(6'h0c, read_data);
    if (read_data[2:0] != 3'b110 || m_axis_tvalid) $fatal(1, "abort did not terminate transaction");
    reg_write(6'h10, 1, 4'b0001, 0, 0);

    fixture_level = token();
    while (fixture_level != 9) begin
      if (fixture_level != 0) $fatal(1, "AXI fixtures require ML-KEM-512");
      read_packet();
      if (!format_expected && !operations_tested[operation]) begin
        drive_packet();
        operations_tested[operation] = 1;
      end
      fixture_level = token();
    end
    $fclose(file_id);
    if (operations_tested != 3'b111) $fatal(1, "AXI fixtures missed a KEM operation");
    $display("PASS: AXI-Lite channel ordering, IRQ, invalid frame and abort recovery");
    $finish;
  end

  initial begin
    #2500000;
    $fatal(1, "AXI bench watchdog");
  end
endmodule
