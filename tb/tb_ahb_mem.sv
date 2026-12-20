// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// tb_ahb_mem: AHB3-Lite slave model connected to the core's AHB master.
//
//   0x4000_0000  IRQ control  [15:0] -> irq_fast, [16] -> irq_external (RW)
//   0x4000_0004  console      write: print one character
//   0x6000_0000  RAM, 64 KiB
//   anything else -> two-cycle ERROR response
//
// Every data phase gets a random number of wait states in [0, max_wait].

module tb_ahb_mem #(
  parameter int RAM_WORDS = 16384
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  int          max_wait,

  input  logic [31:0] haddr_i,
  input  logic [1:0]  htrans_i,
  input  logic        hwrite_i,
  input  logic [2:0]  hsize_i,
  input  logic [31:0] hwdata_i,
  output logic [31:0] hrdata_o,
  output logic        hready_o,
  output logic        hresp_o,

  output logic [15:0] irq_fast_o,
  output logic        irq_external_o
);

  localparam logic [31:0] RAM_BASE = 32'h6000_0000;
  localparam logic [31:0] IRQ_ADDR = 32'h4000_0000;
  localparam logic [31:0] CON_ADDR = 32'h4000_0004;

  logic [31:0] ram [RAM_WORDS];
  logic [16:0] irq_q;

  initial begin
    for (int i = 0; i < RAM_WORDS; i++) ram[i] = 32'h0;
  end

  // data phase state
  logic        dp_q, dp_write_q, dp_err_q, err2_q;
  logic [31:0] dp_addr_q;
  logic [2:0]  dp_size_q;
  int          wait_q;

  function automatic logic is_ram(input logic [31:0] a);
    return (a - RAM_BASE) < (RAM_WORDS * 4);
  endfunction

  function automatic logic is_mapped(input logic [31:0] a);
    return is_ram(a) || ({a[31:2], 2'b00} == IRQ_ADDR) || ({a[31:2], 2'b00} == CON_ADDR);
  endfunction

  // response
  always_comb begin
    hready_o = 1'b1;
    hresp_o  = 1'b0;
    hrdata_o = 32'hDEAD_BEEF;
    if (dp_q) begin
      if (wait_q > 0) begin
        hready_o = 1'b0;
      end else if (dp_err_q) begin
        hresp_o  = 1'b1;
        hready_o = err2_q;
      end else begin
        if (is_ram(dp_addr_q))                         hrdata_o = ram[(dp_addr_q - RAM_BASE) >> 2];
        else if ({dp_addr_q[31:2], 2'b00} == IRQ_ADDR) hrdata_o = {15'd0, irq_q};
        else                                           hrdata_o = 32'd0;
      end
    end
  end

  logic [3:0] be;
  always_comb begin
    case (dp_size_q[1:0])
      2'd0:    be = 4'b0001 << dp_addr_q[1:0];
      2'd1:    be = dp_addr_q[1] ? 4'b1100 : 4'b0011;
      default: be = 4'b1111;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      dp_q       <= 1'b0;
      dp_write_q <= 1'b0;
      dp_err_q   <= 1'b0;
      err2_q     <= 1'b0;
      dp_addr_q  <= 32'd0;
      dp_size_q  <= 3'd0;
      wait_q     <= 0;
      irq_q      <= 17'd0;
    end else begin
      // data phase progress
      if (dp_q) begin
        if (wait_q > 0) begin
          wait_q <= wait_q - 1;
        end else if (dp_err_q && !err2_q) begin
          err2_q <= 1'b1;
        end else begin
          // completes this cycle
          dp_q   <= 1'b0;
          err2_q <= 1'b0;
          if (dp_write_q && !dp_err_q) begin
            if (is_ram(dp_addr_q)) begin
              for (int b = 0; b < 4; b++)
                if (be[b]) ram[(dp_addr_q - RAM_BASE) >> 2][8*b +: 8] <= hwdata_i[8*b +: 8];
            end else if ({dp_addr_q[31:2], 2'b00} == IRQ_ADDR) begin
              irq_q <= hwdata_i[16:0];
            end else if ({dp_addr_q[31:2], 2'b00} == CON_ADDR) begin
              $write("%c", hwdata_i[7:0]);
            end
          end
        end
      end
      // address phase
      if (hready_o && htrans_i[1]) begin
        dp_q       <= 1'b1;
        dp_write_q <= hwrite_i;
        dp_addr_q  <= haddr_i;
        dp_size_q  <= hsize_i;
        dp_err_q   <= !is_mapped(haddr_i);
        err2_q     <= 1'b0;
        wait_q     <= (max_wait > 0) ? ($urandom % (max_wait + 1)) : 0;
      end
    end
  end

  assign irq_fast_o     = irq_q[15:0];
  assign irq_external_o = irq_q[16];

endmodule
