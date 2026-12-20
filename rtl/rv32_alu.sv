// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_alu: integer ALU (RV32I arithmetic/logic/shift/compare).

module rv32_alu
(
  input  logic [3:0]  op_i,
  input  logic [31:0] a_i,
  input  logic [31:0] b_i,
  output logic [31:0] result_o
);

  `include "rv32_defs.svh"

  logic [32:0] diff;  // a - b with borrow, used by SUB/SLT/SLTU
  logic        lt_signed, lt_unsigned;
  logic [4:0]  shamt;

  assign diff        = {1'b0, a_i} - {1'b0, b_i};
  assign lt_unsigned = diff[32];
  assign lt_signed   = (a_i[31] ^ b_i[31]) ? a_i[31] : diff[31];
  assign shamt       = b_i[4:0];

  always_comb begin
    case (op_i)
      ALU_ADD:  result_o = a_i + b_i;
      ALU_SUB:  result_o = diff[31:0];
      ALU_SLL:  result_o = a_i << shamt;
      ALU_SLT:  result_o = {31'b0, lt_signed};
      ALU_SLTU: result_o = {31'b0, lt_unsigned};
      ALU_XOR:  result_o = a_i ^ b_i;
      ALU_SRL:  result_o = a_i >> shamt;
      ALU_SRA:  result_o = $unsigned($signed(a_i) >>> shamt);
      ALU_OR:   result_o = a_i | b_i;
      ALU_AND:  result_o = a_i & b_i;
      default:  result_o = a_i + b_i;
    endcase
  end

endmodule
