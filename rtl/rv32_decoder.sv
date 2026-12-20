// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_decoder: decodes a (possibly compressed) RV32IMC_Zicsr_Zifencei
// instruction into pipeline control signals. Every reserved encoding is
// reported as illegal.

module rv32_decoder
(
  input  logic [31:0] instr_i,       // raw instruction (low 16 bits valid if compressed)

  output logic        compressed_o,
  output logic        illegal_o,
  output logic [4:0]  rs1_o,
  output logic [4:0]  rs2_o,
  output logic [4:0]  rd_o,
  output logic        uses_rs1_o,
  output logic        uses_rs2_o,
  output logic        rd_we_o,       // never set for rd == x0
  output logic [31:0] imm_o,
  output logic [3:0]  alu_op_o,
  output logic [1:0]  a_sel_o,
  output logic [1:0]  b_sel_o,
  output logic [1:0]  res_sel_o,
  output logic        is_branch_o,
  output logic        is_jal_o,
  output logic        is_jalr_o,
  output logic [2:0]  funct3_o,
  output logic        is_load_o,
  output logic        is_store_o,
  output logic        is_md_o,
  output logic        is_csr_o,
  output logic        csr_we_o,
  output logic        is_ecall_o,
  output logic        is_ebreak_o,
  output logic        is_mret_o,
  output logic        is_wfi_o,
  output logic        is_fencei_o
);

  `include "rv32_defs.svh"

  logic [31:0] instr;
  logic        c_illegal;

  rv32_cdecoder u_cdec (
    .instr_i   (instr_i),
    .instr_o   (instr),
    .illegal_o (c_illegal)
  );

  logic [6:0] opcode, funct7;
  logic [2:0] funct3;
  logic [4:0] rd, rs1, rs2;
  logic [11:0] csr_addr;

  assign opcode   = instr[6:0];
  assign rd       = instr[11:7];
  assign funct3   = instr[14:12];
  assign rs1      = instr[19:15];
  assign rs2      = instr[24:20];
  assign funct7   = instr[31:25];
  assign csr_addr = instr[31:20];

  logic [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;
  assign imm_i = {{20{instr[31]}}, instr[31:20]};
  assign imm_s = {{20{instr[31]}}, instr[31:25], instr[11:7]};
  assign imm_b = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0};
  assign imm_u = {instr[31:12], 12'b0};
  assign imm_j = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};

  assign compressed_o = (instr_i[1:0] != 2'b11);
  assign rs1_o        = rs1;
  assign rs2_o        = rs2;
  assign rd_o         = rd;
  assign funct3_o     = funct3;

  logic illegal, rd_we;

  always_comb begin
    illegal     = 1'b0;
    rd_we       = 1'b0;
    uses_rs1_o  = 1'b0;
    uses_rs2_o  = 1'b0;
    imm_o       = imm_i;
    alu_op_o    = ALU_ADD;
    a_sel_o     = A_RS1;
    b_sel_o     = B_IMM;
    res_sel_o   = RES_ALU;
    is_branch_o = 1'b0;
    is_jal_o    = 1'b0;
    is_jalr_o   = 1'b0;
    is_load_o   = 1'b0;
    is_store_o  = 1'b0;
    is_md_o     = 1'b0;
    is_csr_o    = 1'b0;
    csr_we_o    = 1'b0;
    is_ecall_o  = 1'b0;
    is_ebreak_o = 1'b0;
    is_mret_o   = 1'b0;
    is_wfi_o    = 1'b0;
    is_fencei_o = 1'b0;

    case (opcode)
      OPC_LUI: begin
        rd_we   = 1'b1;
        imm_o   = imm_u;
        a_sel_o = A_ZERO;
      end

      OPC_AUIPC: begin
        rd_we   = 1'b1;
        imm_o   = imm_u;
        a_sel_o = A_PC;
      end

      OPC_JAL: begin
        rd_we    = 1'b1;
        imm_o    = imm_j;
        a_sel_o  = A_PC;
        b_sel_o  = B_LEN;
        is_jal_o = 1'b1;
      end

      OPC_JALR: begin
        rd_we      = 1'b1;
        uses_rs1_o = 1'b1;
        imm_o      = imm_i;
        a_sel_o    = A_PC;
        b_sel_o    = B_LEN;
        is_jalr_o  = 1'b1;
        if (funct3 != 3'b000) illegal = 1'b1;
      end

      OPC_BRANCH: begin
        uses_rs1_o  = 1'b1;
        uses_rs2_o  = 1'b1;
        imm_o       = imm_b;
        is_branch_o = 1'b1;
        if (funct3 == 3'b010 || funct3 == 3'b011) illegal = 1'b1;
      end

      OPC_LOAD: begin
        rd_we      = 1'b1;
        uses_rs1_o = 1'b1;
        imm_o      = imm_i;
        is_load_o  = 1'b1;
        if (funct3 == 3'b011 || funct3 == 3'b110 || funct3 == 3'b111) illegal = 1'b1;
      end

      OPC_STORE: begin
        uses_rs1_o = 1'b1;
        uses_rs2_o = 1'b1;
        imm_o      = imm_s;
        is_store_o = 1'b1;
        if (funct3[2] || funct3[1:0] == 2'b11) illegal = 1'b1;
      end

      OPC_OP_IMM: begin
        rd_we      = 1'b1;
        uses_rs1_o = 1'b1;
        imm_o      = imm_i;
        case (funct3)
          3'b000: alu_op_o = ALU_ADD;
          3'b010: alu_op_o = ALU_SLT;
          3'b011: alu_op_o = ALU_SLTU;
          3'b100: alu_op_o = ALU_XOR;
          3'b110: alu_op_o = ALU_OR;
          3'b111: alu_op_o = ALU_AND;
          3'b001: begin
            alu_op_o = ALU_SLL;
            if (funct7 != 7'b0000000) illegal = 1'b1;
          end
          default: begin  // 3'b101
            if (funct7 == 7'b0000000)      alu_op_o = ALU_SRL;
            else if (funct7 == 7'b0100000) alu_op_o = ALU_SRA;
            else                           illegal  = 1'b1;
          end
        endcase
      end

      OPC_OP: begin
        rd_we      = 1'b1;
        uses_rs1_o = 1'b1;
        uses_rs2_o = 1'b1;
        b_sel_o    = B_RS2;
        if (funct7 == 7'b0000001) begin
          is_md_o   = 1'b1;
          res_sel_o = RES_MD;
        end else if (funct7 == 7'b0000000) begin
          case (funct3)
            3'b000:  alu_op_o = ALU_ADD;
            3'b001:  alu_op_o = ALU_SLL;
            3'b010:  alu_op_o = ALU_SLT;
            3'b011:  alu_op_o = ALU_SLTU;
            3'b100:  alu_op_o = ALU_XOR;
            3'b101:  alu_op_o = ALU_SRL;
            3'b110:  alu_op_o = ALU_OR;
            default: alu_op_o = ALU_AND;
          endcase
        end else if (funct7 == 7'b0100000 && funct3 == 3'b000) begin
          alu_op_o = ALU_SUB;
        end else if (funct7 == 7'b0100000 && funct3 == 3'b101) begin
          alu_op_o = ALU_SRA;
        end else begin
          illegal = 1'b1;
        end
      end

      OPC_MISC_MEM: begin
        if (funct3 == 3'b001)      is_fencei_o = 1'b1;  // FENCE.I
        else if (funct3 != 3'b000) illegal     = 1'b1;  // FENCE is a no-op (in-order core)
      end

      OPC_SYSTEM: begin
        if (funct3 == 3'b000) begin
          case (instr)
            32'h0000_0073: is_ecall_o  = 1'b1;
            32'h0010_0073: is_ebreak_o = 1'b1;
            32'h3020_0073: is_mret_o   = 1'b1;
            32'h1050_0073: is_wfi_o    = 1'b1;
            default:       illegal     = 1'b1;
          endcase
        end else if (funct3 == 3'b100) begin
          illegal = 1'b1;
        end else begin
          // CSRRW/S/C (rs1) and CSRRWI/SI/CI (uimm in rs1 field)
          is_csr_o   = 1'b1;
          rd_we      = 1'b1;
          res_sel_o  = RES_CSR;
          uses_rs1_o = ~funct3[2];
          // CSRRW(I) always writes; CSRRS/C(I) write only when rs1/uimm != 0
          csr_we_o   = (funct3[1:0] == CSR_RW) || (rs1 != 5'd0);
          if (!csr_exists(csr_addr))                        illegal = 1'b1;
          if (csr_we_o && (csr_addr[11:10] == 2'b11))       illegal = 1'b1;  // read-only CSR
        end
      end

      default: illegal = 1'b1;
    endcase

    if (c_illegal) illegal = 1'b1;
  end

  assign illegal_o = illegal;
  assign rd_we_o   = rd_we && (rd != 5'd0) && !illegal;

endmodule
