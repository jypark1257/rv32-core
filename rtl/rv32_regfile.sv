// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_regfile: 31 x 32-bit flip-flop register file, x0 hard-wired to zero.
// Two asynchronous read ports with write-through bypass, one write port.
// The storage is intentionally not reset (area); software initialises it.

module rv32_regfile (
  input  logic        clk_i,
  input  logic [4:0]  raddr1_i,
  output logic [31:0] rdata1_o,
  input  logic [4:0]  raddr2_i,
  output logic [31:0] rdata2_o,
  input  logic        we_i,
  input  logic [4:0]  waddr_i,
  input  logic [31:0] wdata_i
);

  logic [31:0] regs [1:31];

  always_ff @(posedge clk_i) begin
    if (we_i && (waddr_i != 5'd0)) regs[waddr_i] <= wdata_i;
  end

  always_comb begin
    if (raddr1_i == 5'd0)                          rdata1_o = 32'd0;
    else if (we_i && (waddr_i == raddr1_i))        rdata1_o = wdata_i;
    else                                           rdata1_o = regs[raddr1_i];
  end

  always_comb begin
    if (raddr2_i == 5'd0)                          rdata2_o = 32'd0;
    else if (we_i && (waddr_i == raddr2_i))        rdata2_o = wdata_i;
    else                                           rdata2_o = regs[raddr2_i];
  end

endmodule
