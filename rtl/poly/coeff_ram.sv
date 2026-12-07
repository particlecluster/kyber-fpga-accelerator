module coeff_ram (
    input logic clk,
    input logic clear_read,
    input logic en_a, we_a,
    input logic [7:0] addr_a,
    input logic [11:0] data_a,
    output logic [11:0] read_a,
    input logic en_b, we_b,
    input logic [7:0] addr_b,
    input logic [11:0] data_b,
    output logic [11:0] read_b
);
  wire bank_a = ^addr_a;
  wire bank_b = ^addr_b;
  wire [11:0] read_word [0:1];
  for (genvar bank = 0; bank < 2; bank++) begin : parity_bank
    logic [11:0] mem [0:127];
    wire select_a = en_a && bank_a == 1'(bank);
    wire select_b = en_b && bank_b == 1'(bank);
    wire [6:0] address = select_b ? addr_b[7:1] : addr_a[7:1];
    wire write_enable = select_b ? we_b : select_a && we_a;
    wire [11:0] data = select_b ? data_b : data_a;
    assign read_word[bank] = mem[address];
    always @(posedge clk) begin
      if (write_enable) mem[address] <= data;
    end
  end

  always @(posedge clk) begin
    if (clear_read) read_a <= '0;
    else if (en_a && !we_a) read_a <= read_word[bank_a];
  end

  always @(posedge clk) begin
    if (clear_read) read_b <= '0;
    else if (en_b && !we_b) read_b <= read_word[bank_b];
  end
endmodule
