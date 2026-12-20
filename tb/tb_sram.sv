// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// tb_sram: behavioural single-port synchronous SRAM matching the TCM port of
// rv32_core_top (1-cycle read latency, byte write enables). Simulation only.

module tb_sram #(
  parameter int WORDS = 8192,
  parameter int AW    = $clog2(WORDS)
) (
  input  logic          clk_i,
  input  logic          req_i,
  input  logic          we_i,
  input  logic [3:0]    be_i,
  input  logic [AW-1:0] addr_i,
  input  logic [31:0]   wdata_i,
  output logic [31:0]   rdata_o
);

  logic [31:0] mem [WORDS];

  initial begin
    for (int i = 0; i < WORDS; i++) mem[i] = 32'h0;
    rdata_o = 32'h0;
  end

  always_ff @(posedge clk_i) begin
    if (req_i) begin
      if (we_i) begin
        for (int b = 0; b < 4; b++) begin
          if (be_i[b]) mem[addr_i][8*b +: 8] <= wdata_i[8*b +: 8];
        end
      end else begin
        rdata_o <= mem[addr_i];
      end
    end
  end

endmodule
