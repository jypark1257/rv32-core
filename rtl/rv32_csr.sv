// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_csr: machine-mode CSR file, trap entry/return and interrupt selection.
//
// Implemented (M-mode only):
//   mstatus(MIE/MPIE, MPP=M fixed), mstatush, misa(RO), mie, mip(RO), mtvec
//   (direct/vectored), mscratch, mepc, mcause, mtval, mcountinhibit(CY/IR),
//   mcycle(h), minstret(h), cycle/time/instret(h) (RO shadows),
//   mvendorid/marchid/mimpid/mhartid/mconfigptr (RO),
//   tselect/tdata1-3 (no triggers: read zero), PMP / HPM CSRs (read zero).
// Interrupts: MEI(11) > MSI(3) > MTI(7) > fast IRQ 16..31 (lower index first).

module rv32_csr
#(
  parameter logic [31:0] HART_ID     = 32'd0,
  parameter logic [31:0] MTVEC_RESET = 32'd0,
  parameter logic [31:0] MIMPID      = 32'd0
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // CSR instruction access (EX stage)
  input  logic [11:0] csr_addr_i,
  output logic [31:0] csr_rdata_o,
  input  logic        csr_we_i,      // commit a write (instruction fires)
  input  logic [1:0]  csr_op_i,
  input  logic [31:0] csr_wsrc_i,    // rs1 value or zero-extended uimm

  // Trap entry
  input  logic        trap_i,
  input  logic        trap_irq_i,    // 1: interrupt, 0: exception
  input  logic [4:0]  trap_cause_i,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic [31:0] trap_pc_i,       // bit 0 is always zero
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic [31:0] trap_tval_i,
  output logic [31:0] trap_target_o, // valid together with trap_i

  // MRET
  input  logic        mret_i,
  output logic [31:0] mepc_o,

  // Counters
  input  logic        instret_i,     // one instruction retired this cycle
  input  logic [63:0] mtime_i,

  // Interrupts
  input  logic        irq_software_i,
  input  logic        irq_timer_i,
  input  logic        irq_external_i,
  input  logic [15:0] irq_fast_i,
  output logic        irq_req_o,     // an enabled interrupt should be taken
  output logic [4:0]  irq_cause_o,
  output logic        irq_wakeup_o   // (mip & mie) != 0, ignores mstatus.MIE (for WFI)
);

  `include "rv32_defs.svh"

  // ---- state ----------------------------------------------------------------
  logic        mie_q, mpie_q;          // mstatus.MIE / MPIE
  logic [31:0] mie_reg_q;              // mie (bits 3, 7, 11, 31:16 implemented)
  logic [31:0] mtvec_q;
  logic [31:0] mscratch_q, mepc_q, mtval_q;
  logic        mcause_irq_q;
  logic [4:0]  mcause_code_q;
  logic [63:0] mcycle_q, minstret_q;
  logic        inhibit_cy_q, inhibit_ir_q;

  localparam logic [31:0] MIE_MASK = 32'hFFFF_0888;

  logic [31:0] mip;
  assign mip = {irq_fast_i, 4'b0, irq_external_i, 3'b0, irq_timer_i, 3'b0, irq_software_i, 3'b0};

  logic [31:0] mstatus;
  assign mstatus = {19'b0, 2'b11, 3'b0, mpie_q, 3'b0, mie_q, 3'b0};

  // ---- read -----------------------------------------------------------------
  always_comb begin
    csr_rdata_o = 32'd0;
    case (csr_addr_i)
      CSR_MSTATUS:       csr_rdata_o = mstatus;
      CSR_MISA:          csr_rdata_o = MISA_VALUE;
      CSR_MIE:           csr_rdata_o = mie_reg_q;
      CSR_MTVEC:         csr_rdata_o = mtvec_q;
      CSR_MCOUNTINHIBIT: csr_rdata_o = {29'b0, inhibit_ir_q, 1'b0, inhibit_cy_q};
      CSR_MSCRATCH:      csr_rdata_o = mscratch_q;
      CSR_MEPC:          csr_rdata_o = mepc_q;
      CSR_MCAUSE:        csr_rdata_o = {mcause_irq_q, 26'b0, mcause_code_q};
      CSR_MTVAL:         csr_rdata_o = mtval_q;
      CSR_MIP:           csr_rdata_o = mip;
      CSR_MCYCLE,   CSR_CYCLE:    csr_rdata_o = mcycle_q[31:0];
      CSR_MCYCLEH,  CSR_CYCLEH:   csr_rdata_o = mcycle_q[63:32];
      CSR_MINSTRET, CSR_INSTRET:  csr_rdata_o = minstret_q[31:0];
      CSR_MINSTRETH,CSR_INSTRETH: csr_rdata_o = minstret_q[63:32];
      CSR_TIME:          csr_rdata_o = mtime_i[31:0];
      CSR_TIMEH:         csr_rdata_o = mtime_i[63:32];
      CSR_MIMPID:        csr_rdata_o = MIMPID;
      CSR_MHARTID:       csr_rdata_o = HART_ID;
      default:           csr_rdata_o = 32'd0;  // read-only-zero CSRs
    endcase
  end

  // ---- write data -------------------------------------------------------------
  logic [31:0] wdata;
  always_comb begin
    case (csr_op_i)
      CSR_RS:  wdata = csr_rdata_o | csr_wsrc_i;
      CSR_RC:  wdata = csr_rdata_o & ~csr_wsrc_i;
      default: wdata = csr_wsrc_i;
    endcase
  end

  logic wr;
  assign wr = csr_we_i && !trap_i;

  // ---- interrupts -------------------------------------------------------------
  logic [31:0] pending;
  assign pending      = mip & mie_reg_q;
  assign irq_wakeup_o = |pending;
  assign irq_req_o    = mie_q && (|pending);

  always_comb begin
    irq_cause_o = 5'd0;
    if (pending[11])      irq_cause_o = IRQ_M_EXT;
    else if (pending[3])  irq_cause_o = IRQ_M_SOFT;
    else if (pending[7])  irq_cause_o = IRQ_M_TIMER;
    else begin
      for (int i = 31; i >= 16; i--) begin
        if (pending[i]) irq_cause_o = i[4:0];
      end
    end
  end

  // ---- trap target ------------------------------------------------------------
  always_comb begin
    if (trap_irq_i && mtvec_q[0]) trap_target_o = {mtvec_q[31:2], 2'b00} + {25'b0, trap_cause_i, 2'b00};
    else                          trap_target_o = {mtvec_q[31:2], 2'b00};
  end

  assign mepc_o = mepc_q;

  // ---- sequential ---------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mie_q         <= 1'b0;
      mpie_q        <= 1'b0;
      mie_reg_q     <= 32'd0;
      mtvec_q       <= {MTVEC_RESET[31:2], 1'b0, MTVEC_RESET[0]};
      mscratch_q    <= 32'd0;
      mepc_q        <= 32'd0;
      mtval_q       <= 32'd0;
      mcause_irq_q  <= 1'b0;
      mcause_code_q <= 5'd0;
      mcycle_q      <= 64'd0;
      minstret_q    <= 64'd0;
      inhibit_cy_q  <= 1'b0;
      inhibit_ir_q  <= 1'b0;
    end else begin
      // free-running counters; a CSR write to either half replaces the increment
      if (wr && csr_addr_i == CSR_MCYCLE)         mcycle_q   <= {mcycle_q[63:32], wdata};
      else if (wr && csr_addr_i == CSR_MCYCLEH)   mcycle_q   <= {wdata, mcycle_q[31:0]};
      else if (!inhibit_cy_q)                     mcycle_q   <= mcycle_q + 64'd1;

      if (wr && csr_addr_i == CSR_MINSTRET)       minstret_q <= {minstret_q[63:32], wdata};
      else if (wr && csr_addr_i == CSR_MINSTRETH) minstret_q <= {wdata, minstret_q[31:0]};
      else if (!inhibit_ir_q && instret_i)        minstret_q <= minstret_q + 64'd1;

      if (trap_i) begin
        mepc_q        <= {trap_pc_i[31:1], 1'b0};
        mcause_irq_q  <= trap_irq_i;
        mcause_code_q <= trap_cause_i;
        mtval_q       <= trap_tval_i;
        mpie_q        <= mie_q;
        mie_q         <= 1'b0;
      end else if (mret_i) begin
        mie_q  <= mpie_q;
        mpie_q <= 1'b1;
      end

      if (wr) begin
        case (csr_addr_i)
          CSR_MSTATUS: begin
            mie_q  <= wdata[3];
            mpie_q <= wdata[7];
          end
          CSR_MIE:           mie_reg_q <= wdata & MIE_MASK;
          CSR_MTVEC:         mtvec_q   <= {wdata[31:2], 1'b0, wdata[0]};
          CSR_MCOUNTINHIBIT: begin
            inhibit_cy_q <= wdata[0];
            inhibit_ir_q <= wdata[2];
          end
          CSR_MSCRATCH:  mscratch_q <= wdata;
          CSR_MEPC:      mepc_q     <= {wdata[31:1], 1'b0};
          CSR_MCAUSE: begin
            mcause_irq_q  <= wdata[31];
            mcause_code_q <= wdata[4:0];
          end
          CSR_MTVAL:     mtval_q <= wdata;
          default: ;
        endcase
      end
    end
  end

endmodule
