module poly_scalar (
    input logic clk, rst,
    input logic cmd_valid,
    output logic cmd_ready,
    input kyber_pkg::poly_op_t cmd_op,
    output logic done,
    input logic scrub_valid,
    input logic [7:0] scrub_addr,
    input logic host_valid, host_write, host_rhs,
    output logic host_ready,
    input logic [7:0] host_addr,
    input logic [11:0] host_data,
    output logic host_read_valid,
    output logic [11:0] host_result
);
  import kyber_pkg::*;
  typedef enum logic [1:0] {IDLE, FETCH, RETIRE} state_t;
  state_t state;
  poly_op_t op;
  logic bank, normalize;
  logic [7:0] width, start, index, second;
  logic [6:0] twiddle, rom_index;
  logic [8:0] next_group;
  logic [11:0] read_a [0:2], read_b [0:2];
  logic [11:0] a, b, c, d, w, tw_product, butterfly_diff, tw_input, sum_input;
  logic [11:0] sum_out, diff_out, out_a, out_b;
  logic [11:0] ac, bd, ad, bc, gamma_bd, base_a, base_b;
  logic [11:0] scale_a, scale_b, rhs_sum, rhs_diff;
  logic [23:0] p_ac, p_bd, p_ad, p_bc;
  logic elementwise;

  wire scrub = state == IDLE && scrub_valid && !rst;
  assign cmd_ready = state == IDLE && !rst && !scrub_valid;
  assign host_ready = cmd_ready && !cmd_valid;
  assign host_result = read_a[bank];
  assign elementwise = op == OP_ADD || op == OP_SUB;
  assign second = index + width;
  assign next_group = {1'b0, start} + ({1'b0, width} << 1);
  assign rom_index = op == OP_CWM ? (7'd64 + {1'b0, index[7:2]}) : twiddle;
  assign a = read_a[bank];
  assign b = read_b[bank];
  assign c = read_a[2];
  assign d = read_b[2];

  twiddle_rom rom(rom_index, w);
  mod_sub inv_diff(b, a, butterfly_diff);
  assign tw_input = op == OP_INTT ? butterfly_diff : b;
  assign sum_input = op == OP_INTT ? b : tw_product;
  mod_mul twiddle_mul(tw_input, w, tw_product);
  mod_add butterfly_sum(a, sum_input, sum_out);
  mod_sub forward_diff(a, tw_product, diff_out);

  assign p_ac = a * c;
  assign p_bd = b * d;
  assign p_ad = a * d;
  assign p_bc = b * c;
  mod_red reduce_ac(p_ac, ac);
  mod_red reduce_bd(p_bd, bd);
  mod_red reduce_ad(p_ad, ad);
  mod_red reduce_bc(p_bc, bc);
  mod_mul base_twiddle(bd, w, gamma_bd);
  mod_add base_plus(ac, gamma_bd, base_a);
  mod_add base_cross(ad, bc, base_b);
  logic [11:0] base_minus;
  mod_sub base_sub(ac, gamma_bd, base_minus);
  mod_mul inverse_scale_a(a, 12'd512, scale_a);
  mod_mul inverse_scale_b(b, 12'd512, scale_b);
  mod_add poly_sum(a, c, rhs_sum);
  mod_sub poly_diff(a, c, rhs_diff);
  always_comb begin
    out_a = sum_out;
    out_b = diff_out;
    case (op)
      OP_INTT: begin
        out_a = normalize ? scale_a : sum_out;
        out_b = normalize ? scale_b : tw_product;
      end
      OP_CWM: begin
        out_a = index[1] ? base_minus : base_a;
        out_b = base_b;
      end
      OP_ADD: out_a = rhs_sum;
      OP_SUB: out_a = rhs_diff;
      default: ;
    endcase
  end

  for (genvar i = 0; i < 3; i++) begin : ram
    wire host_access = host_ready && host_valid && (host_rhs ? i == 2 : i == int'(bank));
    wire fetch = state == FETCH && !rst && (i == int'(bank) ||
                 (i == 2 && (op == OP_CWM || elementwise)));
    wire retire = state == RETIRE && !rst && i == int'(!bank);
    coeff_ram memory (
        .clk(clk),
        .clear_read(scrub),
        .en_a(scrub || host_access || fetch || retire),
        .we_a(scrub || retire || (host_access && host_write)),
        .addr_a(scrub ? scrub_addr : (host_access ? host_addr : index)),
        .data_a(scrub ? 12'd0 : (host_access ? host_data : out_a)),
        .read_a(read_a[i]),
        .en_b((fetch || retire) && !elementwise),
        .we_b(retire),
        .addr_b(second),
        .data_b(out_b),
        .read_b(read_b[i])
    );
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= IDLE;
      bank <= 0;
      normalize <= 0;
      done <= 0;
      host_read_valid <= 0;
      op <= OP_IDLE;
    end else begin
      done <= 0;
      host_read_valid <= host_ready && host_valid && !host_write && !host_rhs;
      case (state)
        IDLE: if (cmd_valid && cmd_ready) begin
          case (cmd_op)
            OP_NTT, OP_INTT, OP_CWM, OP_ADD, OP_SUB: begin
              op <= cmd_op;
              start <= 0;
              index <= 0;
              normalize <= 0;
              if (cmd_op == OP_NTT) width <= 128;
              else if (cmd_op == OP_INTT) width <= 2;
              else width <= 1;
              twiddle <= cmd_op == OP_INTT ? 7'd127 : 7'd1;
              state <= FETCH;
            end
            default: done <= 1;
          endcase
        end
        FETCH: state <= RETIRE;
        RETIRE: begin
          state <= FETCH;
          if (normalize || op == OP_CWM || elementwise) begin
            if (index == (elementwise ? 8'd255 : 8'd254)) begin
              bank <= !bank;
              done <= 1;
              state <= IDLE;
            end else index <= index + (elementwise ? 8'd1 : 8'd2);
          end else if (index + 8'd1 == start + width) begin
            twiddle <= op == OP_INTT ? twiddle - 7'd1 : twiddle + 7'd1;
            if (next_group == 9'd256) begin
              bank <= !bank;
              index <= 0;
              start <= 0;
              if (op == OP_NTT && width == 2) begin
                done <= 1;
                state <= IDLE;
              end else if (op == OP_INTT && width == 128) begin
                normalize <= 1;
                width <= 1;
              end else width <= op == OP_INTT ? width << 1 : width >> 1;
            end else begin
              start <= next_group[7:0];
              index <= next_group[7:0];
            end
          end else index <= index + 8'd1;
        end
        default: state <= IDLE;
      endcase
    end
  end
endmodule
