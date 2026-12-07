module mlkem_axi #(
    parameter integer NTT_LANES = 0
) (
    input logic clk, rst,
    input logic [5:0] s_axi_awaddr,
    input logic s_axi_awvalid,
    output logic s_axi_awready,
    input logic [31:0] s_axi_wdata,
    input logic [3:0] s_axi_wstrb,
    input logic s_axi_wvalid,
    output logic s_axi_wready,
    output logic [1:0] s_axi_bresp,
    output logic s_axi_bvalid,
    input logic s_axi_bready,
    input logic [5:0] s_axi_araddr,
    input logic s_axi_arvalid,
    output logic s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0] s_axi_rresp,
    output logic s_axi_rvalid,
    input logic s_axi_rready,
    input logic [63:0] s_axis_tdata,
    input logic [7:0] s_axis_tkeep,
    input logic s_axis_tlast, s_axis_tvalid,
    output logic s_axis_tready,
    output logic [63:0] m_axis_tdata,
    output logic [7:0] m_axis_tkeep,
    output logic m_axis_tlast, m_axis_tvalid,
    input logic m_axis_tready,
    output logic irq
);
  import kyber_pkg::*;
  localparam logic [5:0] VERSION = 6'h00, CONFIG = 6'h04, COMMAND = 6'h08,
      STATUS = 6'h0c, IRQ_STATUS = 6'h10, IRQ_ENABLE = 6'h14,
      CYCLES_LOW = 6'h18, CYCLES_HIGH = 6'h1c;
  logic [31:0] config_q;
  logic [31:0] cycle_high;
  logic cycle_snapshot, irq_enable, irq_pending, job_done;
  logic axis_ready, axis_done, axis_error, start_job, abort_job;
  logic [63:0] last_cycles;
  logic aw_pending, w_pending;
  logic [5:0] write_address;
  logic [31:0] write_data;
  logic [3:0] write_strobe;
  wire write_request = aw_pending && w_pending && !s_axi_bvalid;

  kem_mode_t operation;
  sec_lvl_t level;
  always_comb begin
    case (config_q[1:0])
      0: operation = MODE_KEYGEN;
      1: operation = MODE_ENCAP;
      2: operation = MODE_DECAP;
      default: operation = MODE_RESERVED;
    endcase
    case (config_q[3:2])
      0: level = SEC_LVL_512;
      1: level = SEC_LVL_768;
      2: level = SEC_LVL_1024;
      default: level = SEC_LVL_RESERVED;
    endcase
  end

  assign s_axi_awready = !rst && !aw_pending && !s_axi_bvalid;
  assign s_axi_wready = !rst && !w_pending && !s_axi_bvalid;
  assign s_axi_arready = !rst && !s_axi_rvalid;
  assign irq = irq_pending && irq_enable;
  mlkem_axis #(.NTT_LANES(NTT_LANES)) axis (
      .clk(clk), .rst(rst), .start(start_job), .abort(abort_job), .ready(axis_ready),
      .operation(operation), .level(level), .input_length(config_q[28:16]),
      .done(axis_done), .format_error(axis_error), .last_cycles(last_cycles),
      .s_tdata(s_axis_tdata), .s_tkeep(s_axis_tkeep), .s_tlast(s_axis_tlast),
      .s_tvalid(s_axis_tvalid), .s_tready(s_axis_tready),
      .m_tdata(m_axis_tdata), .m_tkeep(m_axis_tkeep), .m_tlast(m_axis_tlast),
      .m_tvalid(m_axis_tvalid), .m_tready(m_axis_tready)
  );

  always_ff @(posedge clk) begin
    if (rst) begin
      config_q <= '0;
      cycle_snapshot <= 0;
      irq_enable <= 0;
      irq_pending <= 0;
      job_done <= 0;
      aw_pending <= 0;
      w_pending <= 0;
      s_axi_bvalid <= 0;
      s_axi_rvalid <= 0;
      start_job <= 0;
      abort_job <= 0;
    end else begin
      start_job <= 0;
      abort_job <= 0;
      if (s_axi_awvalid && s_axi_awready) begin
        write_address <= s_axi_awaddr;
        aw_pending <= 1;
      end
      if (s_axi_wvalid && s_axi_wready) begin
        write_data <= s_axi_wdata;
        write_strobe <= s_axi_wstrb;
        w_pending <= 1;
      end
      if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 0;
      if (write_request) begin
        aw_pending <= 0;
        w_pending <= 0;
        s_axi_bvalid <= 1;
        s_axi_bresp <= 2'b00;
        case (write_address)
          CONFIG: for (int i=0; i<4; i++) begin
            if (write_strobe[i]) config_q[8*i+:8] <= write_data[8*i+:8];
          end
          COMMAND: if (write_strobe[0]) begin
            if (write_data[1]) begin
              if (!axis_ready) abort_job <= 1;
            end else if (write_data[0]) begin
              if (axis_ready) begin start_job <= 1; job_done <= 0; end
              else s_axi_bresp <= 2'b10;
            end
          end
          IRQ_STATUS: if (write_strobe[0] && write_data[0]) irq_pending <= 0;
          IRQ_ENABLE: if (write_strobe[0]) irq_enable <= write_data[0];
          default: s_axi_bresp <= 2'b10;
        endcase
      end
      if (axis_done) begin
        job_done <= 1;
        irq_pending <= 1;
      end
      if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 0;
      if (s_axi_arvalid && s_axi_arready) begin
        s_axi_rvalid <= 1;
        s_axi_rresp <= 2'b00;
        case (s_axi_araddr)
          VERSION: s_axi_rdata <= 32'h00010000;
          CONFIG: s_axi_rdata <= config_q;
          STATUS: s_axi_rdata <= {29'd0, axis_error, job_done, !axis_ready || start_job};
          IRQ_STATUS: s_axi_rdata <= {31'd0, irq_pending};
          IRQ_ENABLE: s_axi_rdata <= {31'd0, irq_enable};
          CYCLES_LOW: begin
            s_axi_rdata <= last_cycles[31:0];
            cycle_high <= last_cycles[63:32];
            cycle_snapshot <= 1;
          end
          CYCLES_HIGH: begin
            s_axi_rdata <= cycle_snapshot ? cycle_high : last_cycles[63:32];
            cycle_snapshot <= 0;
          end
          default: begin s_axi_rdata <= '0; s_axi_rresp <= 2'b10; end
        endcase
      end
    end
  end
endmodule
