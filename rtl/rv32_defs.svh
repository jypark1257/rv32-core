// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_defs.svh: shared constants for the rv32-core pipeline.
// Included inside each module body (plain include instead of a package so
// that Verilator, Icarus Verilog and Yosys all accept the sources).

  /* verilator lint_off UNUSEDPARAM */
  // ---------------------------------------------------------------------------
  // Opcodes (instr[6:0])
  // ---------------------------------------------------------------------------
  localparam logic [6:0] OPC_LOAD     = 7'b0000011;
  localparam logic [6:0] OPC_MISC_MEM = 7'b0001111;
  localparam logic [6:0] OPC_OP_IMM   = 7'b0010011;
  localparam logic [6:0] OPC_AUIPC    = 7'b0010111;
  localparam logic [6:0] OPC_STORE    = 7'b0100011;
  localparam logic [6:0] OPC_OP       = 7'b0110011;
  localparam logic [6:0] OPC_LUI      = 7'b0110111;
  localparam logic [6:0] OPC_BRANCH   = 7'b1100011;
  localparam logic [6:0] OPC_JALR     = 7'b1100111;
  localparam logic [6:0] OPC_JAL      = 7'b1101111;
  localparam logic [6:0] OPC_SYSTEM   = 7'b1110011;

  // ---------------------------------------------------------------------------
  // ALU operations
  // ---------------------------------------------------------------------------
  localparam logic [3:0] ALU_ADD  = 4'd0;
  localparam logic [3:0] ALU_SUB  = 4'd1;
  localparam logic [3:0] ALU_SLL  = 4'd2;
  localparam logic [3:0] ALU_SLT  = 4'd3;
  localparam logic [3:0] ALU_SLTU = 4'd4;
  localparam logic [3:0] ALU_XOR  = 4'd5;
  localparam logic [3:0] ALU_SRL  = 4'd6;
  localparam logic [3:0] ALU_SRA  = 4'd7;
  localparam logic [3:0] ALU_OR   = 4'd8;
  localparam logic [3:0] ALU_AND  = 4'd9;

  // ALU operand A select
  localparam logic [1:0] A_RS1  = 2'd0;
  localparam logic [1:0] A_PC   = 2'd1;
  localparam logic [1:0] A_ZERO = 2'd2;

  // ALU operand B select
  localparam logic [1:0] B_RS2 = 2'd0;
  localparam logic [1:0] B_IMM = 2'd1;
  localparam logic [1:0] B_LEN = 2'd2;  // 2 or 4 (instruction length), for JAL/JALR link

  // EX result select
  localparam logic [1:0] RES_ALU = 2'd0;
  localparam logic [1:0] RES_CSR = 2'd1;
  localparam logic [1:0] RES_MD  = 2'd2;

  // CSR operations (funct3[1:0])
  localparam logic [1:0] CSR_RW = 2'b01;
  localparam logic [1:0] CSR_RS = 2'b10;
  localparam logic [1:0] CSR_RC = 2'b11;

  // Load/store size (funct3[1:0])
  localparam logic [1:0] SZ_B = 2'd0;
  localparam logic [1:0] SZ_H = 2'd1;
  localparam logic [1:0] SZ_W = 2'd2;

  // Data access regions (decoded in EX)
  localparam logic [1:0] RGN_ITCM  = 2'd0;
  localparam logic [1:0] RGN_DTCM  = 2'd1;
  localparam logic [1:0] RGN_TIMER = 2'd2;
  localparam logic [1:0] RGN_AHB   = 2'd3;

  // ---------------------------------------------------------------------------
  // Exception causes (mcause, interrupt bit clear)
  // ---------------------------------------------------------------------------
  localparam logic [4:0] EXC_INSTR_ACCESS  = 5'd1;
  localparam logic [4:0] EXC_ILLEGAL       = 5'd2;
  localparam logic [4:0] EXC_BREAKPOINT    = 5'd3;
  localparam logic [4:0] EXC_LOAD_MISALIGN = 5'd4;
  localparam logic [4:0] EXC_LOAD_ACCESS   = 5'd5;
  localparam logic [4:0] EXC_STORE_MISALIGN= 5'd6;
  localparam logic [4:0] EXC_STORE_ACCESS  = 5'd7;
  localparam logic [4:0] EXC_ECALL_M       = 5'd11;

  // Interrupt causes (mcause, interrupt bit set)
  localparam logic [4:0] IRQ_M_SOFT  = 5'd3;
  localparam logic [4:0] IRQ_M_TIMER = 5'd7;
  localparam logic [4:0] IRQ_M_EXT   = 5'd11;
  // fast interrupts: 16 .. 31

  // ---------------------------------------------------------------------------
  // CSR addresses
  // ---------------------------------------------------------------------------
  localparam logic [11:0] CSR_MSTATUS       = 12'h300;
  localparam logic [11:0] CSR_MISA          = 12'h301;
  localparam logic [11:0] CSR_MIE           = 12'h304;
  localparam logic [11:0] CSR_MTVEC         = 12'h305;
  localparam logic [11:0] CSR_MSTATUSH      = 12'h310;
  localparam logic [11:0] CSR_MCOUNTINHIBIT = 12'h320;
  localparam logic [11:0] CSR_MSCRATCH      = 12'h340;
  localparam logic [11:0] CSR_MEPC          = 12'h341;
  localparam logic [11:0] CSR_MCAUSE        = 12'h342;
  localparam logic [11:0] CSR_MTVAL         = 12'h343;
  localparam logic [11:0] CSR_MIP           = 12'h344;
  localparam logic [11:0] CSR_TSELECT       = 12'h7A0;
  localparam logic [11:0] CSR_TDATA1        = 12'h7A1;
  localparam logic [11:0] CSR_TDATA2        = 12'h7A2;
  localparam logic [11:0] CSR_TDATA3        = 12'h7A3;
  localparam logic [11:0] CSR_MCYCLE        = 12'hB00;
  localparam logic [11:0] CSR_MINSTRET      = 12'hB02;
  localparam logic [11:0] CSR_MCYCLEH       = 12'hB80;
  localparam logic [11:0] CSR_MINSTRETH     = 12'hB82;
  localparam logic [11:0] CSR_CYCLE         = 12'hC00;
  localparam logic [11:0] CSR_TIME          = 12'hC01;
  localparam logic [11:0] CSR_INSTRET       = 12'hC02;
  localparam logic [11:0] CSR_CYCLEH        = 12'hC80;
  localparam logic [11:0] CSR_TIMEH         = 12'hC81;
  localparam logic [11:0] CSR_INSTRETH      = 12'hC82;
  localparam logic [11:0] CSR_MVENDORID     = 12'hF11;
  localparam logic [11:0] CSR_MARCHID       = 12'hF12;
  localparam logic [11:0] CSR_MIMPID        = 12'hF13;
  localparam logic [11:0] CSR_MHARTID       = 12'hF14;
  localparam logic [11:0] CSR_MCONFIGPTR    = 12'hF15;

  // misa: MXL=1 (RV32), extensions C, I, M
  localparam logic [31:0] MISA_VALUE = (32'd1 << 30) | (32'd1 << 12) | (32'd1 << 8) | (32'd1 << 2);

  // Does the CSR address exist in this implementation?
  function automatic logic csr_exists(input logic [11:0] a);
    csr_exists = 1'b0;
    case (a)
      CSR_MSTATUS, CSR_MISA, CSR_MIE, CSR_MTVEC, CSR_MSTATUSH, CSR_MCOUNTINHIBIT,
      CSR_MSCRATCH, CSR_MEPC, CSR_MCAUSE, CSR_MTVAL, CSR_MIP,
      CSR_TSELECT, CSR_TDATA1, CSR_TDATA2, CSR_TDATA3,
      CSR_MCYCLE, CSR_MINSTRET, CSR_MCYCLEH, CSR_MINSTRETH,
      CSR_CYCLE, CSR_TIME, CSR_INSTRET, CSR_CYCLEH, CSR_TIMEH, CSR_INSTRETH,
      CSR_MVENDORID, CSR_MARCHID, CSR_MIMPID, CSR_MHARTID, CSR_MCONFIGPTR: csr_exists = 1'b1;
      default: csr_exists = 1'b0;
    endcase
    // pmpcfg0-15 (0x3A0-0x3AF), pmpaddr0-63 (0x3B0-0x3EF): read-only zero (0 PMP entries)
    if (a >= 12'h3A0 && a <= 12'h3EF) csr_exists = 1'b1;
    // mhpmevent3-31 (0x323-0x33F): read-only zero
    if (a >= 12'h323 && a <= 12'h33F) csr_exists = 1'b1;
    // mhpmcounter3-31(h) (0xB03-0xB1F, 0xB83-0xB9F): read-only zero
    if ((a >= 12'hB03 && a <= 12'hB1F) || (a >= 12'hB83 && a <= 12'hB9F)) csr_exists = 1'b1;
    // hpmcounter3-31(h) (0xC03-0xC1F, 0xC83-0xC9F): read-only zero
    if ((a >= 12'hC03 && a <= 12'hC1F) || (a >= 12'hC83 && a <= 12'hC9F)) csr_exists = 1'b1;
  endfunction
  /* verilator lint_on UNUSEDPARAM */
