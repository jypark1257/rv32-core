// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_cdecoder: expands a 16-bit RV32C instruction into its 32-bit equivalent.
// Instructions whose low two bits are 2'b11 are passed through unchanged.
// Reserved / RV64-only / floating-point encodings are flagged as illegal.

module rv32_cdecoder
(
  input  logic [31:0] instr_i,
  output logic [31:0] instr_o,
  output logic        illegal_o
);

  `include "rv32_defs.svh"

  // --- 32-bit encoders --------------------------------------------------------
  /* verilator lint_off UNUSEDSIGNAL */  // imm[0] of B/J offsets is always zero
  function automatic logic [31:0] enc_i(input logic [11:0] imm, input logic [4:0] rs1,
                                        input logic [2:0] f3, input logic [4:0] rd,
                                        input logic [6:0] opc);
    enc_i = {imm, rs1, f3, rd, opc};
  endfunction

  function automatic logic [31:0] enc_s(input logic [11:0] imm, input logic [4:0] rs2,
                                        input logic [4:0] rs1, input logic [2:0] f3,
                                        input logic [6:0] opc);
    enc_s = {imm[11:5], rs2, rs1, f3, imm[4:0], opc};
  endfunction

  function automatic logic [31:0] enc_b(input logic [12:0] imm, input logic [4:0] rs2,
                                        input logic [4:0] rs1, input logic [2:0] f3);
    enc_b = {imm[12], imm[10:5], rs2, rs1, f3, imm[4:1], imm[11], OPC_BRANCH};
  endfunction

  function automatic logic [31:0] enc_j(input logic [20:0] imm, input logic [4:0] rd);
    enc_j = {imm[20], imm[10:1], imm[11], imm[19:12], rd, OPC_JAL};
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

  function automatic logic [31:0] enc_r(input logic [6:0] f7, input logic [4:0] rs2,
                                        input logic [4:0] rs1, input logic [2:0] f3,
                                        input logic [4:0] rd);
    enc_r = {f7, rs2, rs1, f3, rd, OPC_OP};
  endfunction

  // --- field extraction -------------------------------------------------------
  logic [15:0] c;
  logic [4:0]  rd_full, rs2_full, rdp, rs1p, rs2p;
  logic [11:0] imm6_sext;     // {c[12], c[6:2]} sign-extended to 12 bits
  logic [5:0]  shamt;
  logic [11:0] addi4spn_imm, lw_imm, lwsp_imm, swsp_imm, addi16sp_imm;
  logic [20:0] j_imm;
  logic [12:0] b_imm;
  logic [19:0] lui_imm;

  assign c         = instr_i[15:0];
  assign rd_full   = c[11:7];
  assign rs2_full  = c[6:2];
  assign rdp       = {2'b01, c[4:2]};
  assign rs1p      = {2'b01, c[9:7]};
  assign rs2p      = {2'b01, c[4:2]};
  assign imm6_sext = {{6{c[12]}}, c[12], c[6:2]};
  assign shamt     = {c[12], c[6:2]};

  assign addi4spn_imm = {2'b00, c[10:7], c[12:11], c[5], c[6], 2'b00};
  assign lw_imm       = {5'b0, c[5], c[12:10], c[6], 2'b00};
  assign lwsp_imm     = {4'b0, c[3:2], c[12], c[6:4], 2'b00};
  assign swsp_imm     = {4'b0, c[8:7], c[12:9], 2'b00};
  assign addi16sp_imm = {{3{c[12]}}, c[4:3], c[5], c[2], c[6], 4'b0000};
  assign j_imm        = {{10{c[12]}}, c[8], c[10:9], c[6], c[7], c[2], c[11], c[5:3], 1'b0};
  assign b_imm        = {{5{c[12]}}, c[6:5], c[2], c[11:10], c[4:3], 1'b0};
  assign lui_imm      = {{14{c[12]}}, c[12], c[6:2]};

  always_comb begin
    instr_o   = instr_i;
    illegal_o = 1'b0;

    case (c[1:0])
      // ---------------------------------------------------------------- C0
      2'b00: begin
        case (c[15:13])
          3'b000: begin  // c.addi4spn -> addi rd', x2, nzuimm
            instr_o = enc_i(addi4spn_imm, 5'd2, 3'b000, rdp, OPC_OP_IMM);
            if (c[12:5] == 8'd0) illegal_o = 1'b1;  // includes the all-zero instruction
          end
          3'b010: instr_o = enc_i(lw_imm, rs1p, 3'b010, rdp, OPC_LOAD);          // c.lw
          3'b110: instr_o = enc_s(lw_imm, rs2p, rs1p, 3'b010, OPC_STORE);        // c.sw
          default: illegal_o = 1'b1;  // c.fld, c.flw, c.fsd, c.fsw, reserved
        endcase
      end

      // ---------------------------------------------------------------- C1
      2'b01: begin
        case (c[15:13])
          3'b000: instr_o = enc_i(imm6_sext, rd_full, 3'b000, rd_full, OPC_OP_IMM);  // c.addi / c.nop
          3'b001: instr_o = enc_j(j_imm, 5'd1);                                      // c.jal
          3'b010: instr_o = enc_i(imm6_sext, 5'd0, 3'b000, rd_full, OPC_OP_IMM);     // c.li
          3'b011: begin
            if (rd_full == 5'd2) begin  // c.addi16sp
              instr_o = enc_i(addi16sp_imm, 5'd2, 3'b000, 5'd2, OPC_OP_IMM);
              if ({c[12], c[6:2]} == 6'd0) illegal_o = 1'b1;
            end else begin              // c.lui
              instr_o = {lui_imm, rd_full, OPC_LUI};
              if ({c[12], c[6:2]} == 6'd0) illegal_o = 1'b1;
            end
          end
          3'b100: begin
            case (c[11:10])
              2'b00: begin  // c.srli
                instr_o = enc_i({7'b0000000, shamt[4:0]}, rs1p, 3'b101, rs1p, OPC_OP_IMM);
                if (shamt[5]) illegal_o = 1'b1;
              end
              2'b01: begin  // c.srai
                instr_o = enc_i({7'b0100000, shamt[4:0]}, rs1p, 3'b101, rs1p, OPC_OP_IMM);
                if (shamt[5]) illegal_o = 1'b1;
              end
              2'b10: instr_o = enc_i(imm6_sext, rs1p, 3'b111, rs1p, OPC_OP_IMM);  // c.andi
              default: begin
                if (c[12]) begin
                  illegal_o = 1'b1;  // c.subw / c.addw (RV64) and reserved
                end else begin
                  case (c[6:5])
                    2'b00: instr_o = enc_r(7'b0100000, rs2p, rs1p, 3'b000, rs1p);  // c.sub
                    2'b01: instr_o = enc_r(7'b0000000, rs2p, rs1p, 3'b100, rs1p);  // c.xor
                    2'b10: instr_o = enc_r(7'b0000000, rs2p, rs1p, 3'b110, rs1p);  // c.or
                    default: instr_o = enc_r(7'b0000000, rs2p, rs1p, 3'b111, rs1p); // c.and
                  endcase
                end
              end
            endcase
          end
          3'b101: instr_o = enc_j(j_imm, 5'd0);                          // c.j
          3'b110: instr_o = enc_b(b_imm, 5'd0, rs1p, 3'b000);            // c.beqz
          default: instr_o = enc_b(b_imm, 5'd0, rs1p, 3'b001);           // c.bnez
        endcase
      end

      // ---------------------------------------------------------------- C2
      2'b10: begin
        case (c[15:13])
          3'b000: begin  // c.slli
            instr_o = enc_i({7'b0000000, shamt[4:0]}, rd_full, 3'b001, rd_full, OPC_OP_IMM);
            if (shamt[5]) illegal_o = 1'b1;
          end
          3'b010: begin  // c.lwsp
            instr_o = enc_i(lwsp_imm, 5'd2, 3'b010, rd_full, OPC_LOAD);
            if (rd_full == 5'd0) illegal_o = 1'b1;
          end
          3'b100: begin
            if (!c[12]) begin
              if (rs2_full == 5'd0) begin  // c.jr
                instr_o = enc_i(12'd0, rd_full, 3'b000, 5'd0, OPC_JALR);
                if (rd_full == 5'd0) illegal_o = 1'b1;
              end else begin               // c.mv
                instr_o = enc_r(7'b0000000, rs2_full, 5'd0, 3'b000, rd_full);
              end
            end else begin
              if (rs2_full == 5'd0) begin
                if (rd_full == 5'd0) instr_o = 32'h0010_0073;                       // c.ebreak
                else instr_o = enc_i(12'd0, rd_full, 3'b000, 5'd1, OPC_JALR);      // c.jalr
              end else begin               // c.add
                instr_o = enc_r(7'b0000000, rs2_full, rd_full, 3'b000, rd_full);
              end
            end
          end
          3'b110: instr_o = enc_s(swsp_imm, rs2_full, 5'd2, 3'b010, OPC_STORE);  // c.swsp
          default: illegal_o = 1'b1;  // c.fldsp, c.flwsp, c.fsdsp, c.fswsp
        endcase
      end

      default: ;  // 32-bit instruction: pass through
    endcase
  end

endmodule
