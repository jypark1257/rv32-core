// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_core: 5-stage in-order RV32IMC_Zicsr_Zifencei pipeline (M-mode only).
//
//   IF  : rv32_fetch (ITCM prefetch buffer + RVC aligner)
//   ID  : decode, register read, load-use interlock, BTFN static prediction
//   EX  : ALU, branch resolution, AGU, CSR, MUL/DIV, trap/interrupt commit,
//         TCM / timer access issue
//   MEM : TCM / timer load data, AHB3-Lite master transfer
//   WB  : register write-back
//
// Commit point: an instruction is committed when it leaves EX. The only
// later exception is an AHB bus error, raised in MEM; while an AHB transfer
// sits in MEM, EX is held so no younger instruction has side effects yet,
// which keeps every exception precise. Forwarding sources are the EX/MEM and
// MEM/WB pipeline registers only (no memory-to-ALU path).

module rv32_core
#(
  parameter logic [31:0] RESET_PC    = 32'h0000_0000,
  parameter logic [31:0] MTVEC_RESET = 32'h0000_0000,
  parameter logic [31:0] HART_ID     = 32'd0,
  parameter logic [31:0] ITCM_BASE   = 32'h0000_0000,
  parameter int          ITCM_SIZE   = 32 * 1024,
  parameter logic [31:0] DTCM_BASE   = 32'h2000_0000,
  parameter int          DTCM_SIZE   = 32 * 1024,
  parameter logic [31:0] TIMER_BASE  = 32'hE000_0000
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        fetch_enable_i,

  // instruction fetch (ITCM)
  output logic        if_req_o,
  output logic [31:0] if_addr_o,
  input  logic        if_gnt_i,
  input  logic [31:0] itcm_rdata_i,     // shared ITCM read data
  input  logic [31:0] dtcm_rdata_i,

  // data access to the TCMs (issued in EX, never refused)
  output logic        lsu_itcm_req_o,
  output logic        lsu_dtcm_req_o,
  output logic        lsu_we_o,
  output logic [3:0]  lsu_be_o,
  output logic [31:0] lsu_addr_o,
  output logic [31:0] lsu_wdata_o,

  // built-in timer register access
  output logic [15:0] tmr_addr_o,
  output logic        tmr_word_o,
  input  logic        tmr_err_i,
  input  logic [31:0] tmr_rdata_i,
  output logic        tmr_we_o,
  output logic [31:0] tmr_wdata_o,
  input  logic [63:0] mtime_i,

  // interrupts
  input  logic        irq_software_i,
  input  logic        irq_timer_i,
  input  logic        irq_external_i,
  input  logic [15:0] irq_fast_i,

  // AHB3-Lite master (data)
  output logic [31:0] haddr_o,
  output logic [1:0]  htrans_o,
  output logic        hwrite_o,
  output logic [2:0]  hsize_o,
  output logic [2:0]  hburst_o,
  output logic [3:0]  hprot_o,
  output logic        hmastlock_o,
  output logic [31:0] hwdata_o,
  input  logic [31:0] hrdata_i,
  input  logic        hready_i,
  input  logic        hresp_i,

  output logic        core_sleep_o
);

  `include "rv32_defs.svh"

  function automatic logic in_rgn(input logic [31:0] a, input logic [31:0] base, input int size);
    in_rgn = ((a - base) < size);
  endfunction

  // ===========================================================================
  // Forward declarations of cross-stage control
  // ===========================================================================
  logic        ex_trap, mem_trap, ex_redirect, id_redirect;
  logic [31:0] ex_redirect_pc, id_redirect_pc, trap_target;
  logic        redirect;
  logic [31:0] redirect_pc;

  // ===========================================================================
  // IF
  // ===========================================================================
  logic        f_valid, f_fault;
  logic [31:0] f_instr, f_pc, f_fault_tval;
  logic        id_ready;

  rv32_fetch #(
    .RESET_PC  (RESET_PC),
    .ITCM_BASE (ITCM_BASE),
    .ITCM_SIZE (ITCM_SIZE)
  ) u_fetch (
    .clk_i          (clk_i),
    .rst_ni         (rst_ni),
    .fetch_enable_i (fetch_enable_i),
    .redirect_i     (redirect),
    .redirect_pc_i  (redirect_pc),
    .req_o          (if_req_o),
    .addr_o         (if_addr_o),
    .gnt_i          (if_gnt_i),
    .rdata_i        (itcm_rdata_i),
    .valid_o        (f_valid),
    .instr_o        (f_instr),
    .pc_o           (f_pc),
    .fault_o        (f_fault),
    .fault_tval_o   (f_fault_tval),
    .ready_i        (id_ready)
  );

  // IF/ID register
  logic        id_valid_q, id_fault_q;
  logic [31:0] id_instr_q, id_pc_q, id_fault_tval_q;

  // ===========================================================================
  // ID
  // ===========================================================================
  logic        d_compressed, d_illegal, d_uses_rs1, d_uses_rs2, d_rd_we;
  logic [4:0]  d_rs1, d_rs2, d_rd;
  logic [31:0] d_imm;
  logic [3:0]  d_alu_op;
  logic [1:0]  d_a_sel, d_b_sel, d_res_sel;
  logic [2:0]  d_funct3;
  logic        d_is_branch, d_is_jal, d_is_jalr, d_is_load, d_is_store, d_is_md;
  logic        d_is_csr, d_csr_we, d_is_ecall, d_is_ebreak, d_is_mret, d_is_wfi, d_is_fencei;

  rv32_decoder u_decoder (
    .instr_i      (id_instr_q),
    .compressed_o (d_compressed),
    .illegal_o    (d_illegal),
    .rs1_o        (d_rs1),
    .rs2_o        (d_rs2),
    .rd_o         (d_rd),
    .uses_rs1_o   (d_uses_rs1),
    .uses_rs2_o   (d_uses_rs2),
    .rd_we_o      (d_rd_we),
    .imm_o        (d_imm),
    .alu_op_o     (d_alu_op),
    .a_sel_o      (d_a_sel),
    .b_sel_o      (d_b_sel),
    .res_sel_o    (d_res_sel),
    .is_branch_o  (d_is_branch),
    .is_jal_o     (d_is_jal),
    .is_jalr_o    (d_is_jalr),
    .funct3_o     (d_funct3),
    .is_load_o    (d_is_load),
    .is_store_o   (d_is_store),
    .is_md_o      (d_is_md),
    .is_csr_o     (d_is_csr),
    .csr_we_o     (d_csr_we),
    .is_ecall_o   (d_is_ecall),
    .is_ebreak_o  (d_is_ebreak),
    .is_mret_o    (d_is_mret),
    .is_wfi_o     (d_is_wfi),
    .is_fencei_o  (d_is_fencei)
  );

  // ID exceptions (priority: fetch fault > illegal > ebreak/ecall)
  logic        id_exc;
  logic [4:0]  id_exc_cause;
  logic [31:0] id_exc_tval;
  always_comb begin
    id_exc       = 1'b1;
    id_exc_cause = EXC_ILLEGAL;
    id_exc_tval  = 32'd0;
    if (id_fault_q) begin
      id_exc_cause = EXC_INSTR_ACCESS;
      id_exc_tval  = id_fault_tval_q;
    end else if (d_illegal) begin
      id_exc_cause = EXC_ILLEGAL;
      id_exc_tval  = d_compressed ? {16'd0, id_instr_q[15:0]} : id_instr_q;
    end else if (d_is_ebreak) begin
      id_exc_cause = EXC_BREAKPOINT;
      id_exc_tval  = id_pc_q;
    end else if (d_is_ecall) begin
      id_exc_cause = EXC_ECALL_M;
      id_exc_tval  = 32'd0;
    end else begin
      id_exc = 1'b0;
    end
  end

  // register file
  logic [31:0] rf_rdata1, rf_rdata2;
  logic        wb_valid_q, wb_rd_we_q;
  logic [4:0]  wb_rd_q;
  logic [31:0] wb_wdata_q;

  rv32_regfile u_regfile (
    .clk_i    (clk_i),
    .raddr1_i (d_rs1),
    .rdata1_o (rf_rdata1),
    .raddr2_i (d_rs2),
    .rdata2_o (rf_rdata2),
    .we_i     (wb_valid_q && wb_rd_we_q),
    .waddr_i  (wb_rd_q),
    .wdata_i  (wb_wdata_q)
  );

  // ID/EX register
  logic        ex_valid_q, ex_compressed_q, ex_rd_we_q, ex_pred_taken_q;
  logic [31:0] ex_pc_q, ex_rs1_val_q, ex_rs2_val_q, ex_imm_q;
  logic [4:0]  ex_rs1_q, ex_rs2_q, ex_rd_q;
  logic [3:0]  ex_alu_op_q;
  logic [1:0]  ex_a_sel_q, ex_b_sel_q, ex_res_sel_q;
  logic [2:0]  ex_funct3_q;
  logic        ex_is_branch_q, ex_is_jalr_q, ex_is_load_q, ex_is_store_q;
  logic        ex_is_md_q, ex_is_csr_q, ex_csr_we_q, ex_is_mret_q, ex_is_wfi_q, ex_is_fencei_q;
  logic        ex_exc_q;
  logic [4:0]  ex_exc_cause_q;
  logic [31:0] ex_exc_tval_q;

  // load-use interlock: the instruction in ID needs the result of a load in EX
  logic load_use;
  assign load_use = ex_valid_q && ex_is_load_q && ex_rd_we_q &&
                    ((d_uses_rs1 && (d_rs1 == ex_rd_q)) || (d_uses_rs2 && (d_rs2 == ex_rd_q)));

  // ===========================================================================
  // EX
  // ===========================================================================
  logic        mem_valid_q, mem_rd_we_q, mem_is_load_q, mem_is_store_q, mem_ahb_q, mem_unsigned_q;
  logic [4:0]  mem_rd_q;
  logic [31:0] mem_result_q, mem_addr_q, mem_wdata_q, mem_pc_q;
  logic [1:0]  mem_size_q, mem_region_q;

  // operand forwarding (EX/MEM has priority over MEM/WB)
  logic [31:0] fwd1, fwd2;
  always_comb begin
    if (mem_valid_q && mem_rd_we_q && (mem_rd_q == ex_rs1_q))     fwd1 = mem_result_q;
    else if (wb_valid_q && wb_rd_we_q && (wb_rd_q == ex_rs1_q))   fwd1 = wb_wdata_q;
    else                                                          fwd1 = ex_rs1_val_q;
    if (mem_valid_q && mem_rd_we_q && (mem_rd_q == ex_rs2_q))     fwd2 = mem_result_q;
    else if (wb_valid_q && wb_rd_we_q && (wb_rd_q == ex_rs2_q))   fwd2 = wb_wdata_q;
    else                                                          fwd2 = ex_rs2_val_q;
  end

  // ALU
  logic [31:0] alu_a, alu_b, alu_result, ex_len;
  assign ex_len = ex_compressed_q ? 32'd2 : 32'd4;
  always_comb begin
    case (ex_a_sel_q)
      A_PC:    alu_a = ex_pc_q;
      A_ZERO:  alu_a = 32'd0;
      default: alu_a = fwd1;
    endcase
    case (ex_b_sel_q)
      B_RS2:   alu_b = fwd2;
      B_LEN:   alu_b = ex_len;
      default: alu_b = ex_imm_q;
    endcase
  end

  rv32_alu u_alu (
    .op_i     (ex_alu_op_q),
    .a_i      (alu_a),
    .b_i      (alu_b),
    .result_o (alu_result)
  );

  // branch unit
  logic        br_eq, br_lt, br_ltu, br_taken;
  logic [31:0] br_target, pc_seq, agu;
  assign br_eq     = (fwd1 == fwd2);
  assign br_lt     = ($signed(fwd1) < $signed(fwd2));
  assign br_ltu    = (fwd1 < fwd2);
  assign br_target = ex_pc_q + ex_imm_q;
  assign pc_seq    = ex_pc_q + ex_len;
  assign agu       = fwd1 + ex_imm_q;   // load/store address and JALR target

  always_comb begin
    case (ex_funct3_q)
      3'b000:  br_taken = br_eq;
      3'b001:  br_taken = !br_eq;
      3'b100:  br_taken = br_lt;
      3'b101:  br_taken = !br_lt;
      3'b110:  br_taken = br_ltu;
      default: br_taken = !br_ltu;
    endcase
  end

  // load/store unit (EX part)
  logic        ex_mem_op, ex_misaligned, ex_lsu_exc;
  logic [1:0]  ex_size, ex_region;
  logic [3:0]  ex_be;
  logic [31:0] ex_wdata;
  logic [4:0]  ex_lsu_cause;

  assign ex_mem_op = ex_is_load_q || ex_is_store_q;
  assign ex_size   = ex_funct3_q[1:0];

  always_comb begin
    if (in_rgn(agu, ITCM_BASE, ITCM_SIZE))        ex_region = RGN_ITCM;
    else if (in_rgn(agu, DTCM_BASE, DTCM_SIZE))   ex_region = RGN_DTCM;
    else if (in_rgn(agu, TIMER_BASE, 32'h1_0000)) ex_region = RGN_TIMER;
    else                                          ex_region = RGN_AHB;
  end

  always_comb begin
    case (ex_size)
      SZ_B: begin
        ex_misaligned = 1'b0;
        ex_be         = 4'b0001 << agu[1:0];
        ex_wdata      = {4{fwd2[7:0]}};
      end
      SZ_H: begin
        ex_misaligned = agu[0];
        ex_be         = agu[1] ? 4'b1100 : 4'b0011;
        ex_wdata      = {2{fwd2[15:0]}};
      end
      default: begin
        ex_misaligned = (agu[1:0] != 2'b00);
        ex_be         = 4'b1111;
        ex_wdata      = fwd2;
      end
    endcase
  end

  assign tmr_addr_o  = agu[15:0];
  assign tmr_word_o  = (ex_size == SZ_W);
  assign tmr_wdata_o = fwd2;

  always_comb begin
    ex_lsu_exc   = 1'b0;
    ex_lsu_cause = EXC_LOAD_MISALIGN;
    if (ex_mem_op) begin
      if (ex_misaligned) begin
        ex_lsu_exc   = 1'b1;
        ex_lsu_cause = ex_is_store_q ? EXC_STORE_MISALIGN : EXC_LOAD_MISALIGN;
      end else if (ex_region == RGN_TIMER && tmr_err_i) begin
        ex_lsu_exc   = 1'b1;
        ex_lsu_cause = ex_is_store_q ? EXC_STORE_ACCESS : EXC_LOAD_ACCESS;
      end
    end
  end

  // multiply / divide
  logic        md_start, md_kill, md_ack, md_busy, md_done;
  logic [31:0] md_result;

  rv32_muldiv u_muldiv (
    .clk_i    (clk_i),
    .rst_ni   (rst_ni),
    .start_i  (md_start),
    .kill_i   (md_kill),
    .ack_i    (md_ack),
    .op_i     (ex_funct3_q),
    .a_i      (fwd1),
    .b_i      (fwd2),
    .busy_o   (md_busy),
    .done_o   (md_done),
    .result_o (md_result)
  );

  // CSR file / traps
  logic [31:0] csr_rdata, mepc;
  logic        irq_req, irq_wakeup;
  logic [4:0]  irq_cause;
  logic        trap, trap_irq;
  logic [4:0]  trap_cause;
  logic [31:0] trap_pc, trap_tval;
  logic        instret;
  logic        ex_fire, ex_hold, ex_block, irq_take;
  logic        ahb_done;

  rv32_csr #(
    .HART_ID     (HART_ID),
    .MTVEC_RESET (MTVEC_RESET)
  ) u_csr (
    .clk_i          (clk_i),
    .rst_ni         (rst_ni),
    .csr_addr_i     (ex_imm_q[11:0]),
    .csr_rdata_o    (csr_rdata),
    .csr_we_i       (ex_fire && ex_is_csr_q && ex_csr_we_q),
    .csr_op_i       (ex_funct3_q[1:0]),
    .csr_wsrc_i     (ex_funct3_q[2] ? {27'd0, ex_rs1_q} : fwd1),
    .trap_i         (trap),
    .trap_irq_i     (trap_irq),
    .trap_cause_i   (trap_cause),
    .trap_pc_i      (trap_pc),
    .trap_tval_i    (trap_tval),
    .trap_target_o  (trap_target),
    .mret_i         (ex_fire && ex_is_mret_q),
    .mepc_o         (mepc),
    .instret_i      (instret),
    .mtime_i        (mtime_i),
    .irq_software_i (irq_software_i),
    .irq_timer_i    (irq_timer_i),
    .irq_external_i (irq_external_i),
    .irq_fast_i     (irq_fast_i),
    .irq_req_o      (irq_req),
    .irq_cause_o    (irq_cause),
    .irq_wakeup_o   (irq_wakeup)
  );

  // ---- EX control ----------------------------------------------------------
  // EX may not commit while an AHB transfer (which may still fault) is in MEM.
  assign ex_block = mem_valid_q && mem_ahb_q;

  logic ex_exc_any, md_wait, wfi_wait;
  assign ex_exc_any = ex_exc_q || ex_lsu_exc;
  assign irq_take   = irq_req && !ex_is_wfi_q && !md_busy;
  assign ex_trap    = ex_valid_q && !ex_block && (irq_take || ex_exc_any);
  assign md_wait    = ex_is_md_q && !md_done;
  assign wfi_wait   = ex_is_wfi_q && !irq_wakeup;
  assign ex_hold    = ex_valid_q && !ex_trap && (ex_block || md_wait || wfi_wait);
  assign ex_fire    = ex_valid_q && !ex_trap && !ex_hold;

  assign md_start = ex_valid_q && ex_is_md_q && !md_busy && !ex_block && !ex_trap;
  assign md_kill  = ex_trap || mem_trap;
  assign md_ack   = ex_fire && ex_is_md_q;

  // EX redirect (branch mispredict, JALR, MRET, FENCE.I)
  always_comb begin
    ex_redirect    = 1'b0;
    ex_redirect_pc = pc_seq;
    if (ex_fire) begin
      if (ex_is_branch_q && (br_taken != ex_pred_taken_q)) begin
        ex_redirect    = 1'b1;
        ex_redirect_pc = br_taken ? br_target : pc_seq;
      end else if (ex_is_jalr_q) begin
        ex_redirect    = 1'b1;
        ex_redirect_pc = {agu[31:1], 1'b0};
      end else if (ex_is_mret_q) begin
        ex_redirect    = 1'b1;
        ex_redirect_pc = mepc;
      end else if (ex_is_fencei_q) begin
        ex_redirect    = 1'b1;
        ex_redirect_pc = pc_seq;
      end
    end
  end

  // EX result
  logic [31:0] ex_result;
  always_comb begin
    case (ex_res_sel_q)
      RES_CSR: ex_result = csr_rdata;
      RES_MD:  ex_result = md_result;
      default: ex_result = alu_result;
    endcase
    if (ex_mem_op && ex_region == RGN_TIMER) ex_result = tmr_rdata_i;
  end

  // TCM / timer access issue (only when the instruction commits)
  assign lsu_itcm_req_o = ex_fire && ex_mem_op && (ex_region == RGN_ITCM);
  assign lsu_dtcm_req_o = ex_fire && ex_mem_op && (ex_region == RGN_DTCM);
  assign lsu_we_o       = ex_is_store_q;
  assign lsu_be_o       = ex_be;
  assign lsu_addr_o     = agu;
  assign lsu_wdata_o    = ex_wdata;
  assign tmr_we_o       = ex_fire && ex_is_store_q && (ex_region == RGN_TIMER);

  // ===========================================================================
  // MEM
  // ===========================================================================
  // AHB3-Lite master: single transfers, no pipelining of consecutive accesses
  logic ahb_data_q;   // 0: address phase pending / idle, 1: data phase
  logic ahb_addr_phase;

  assign ahb_addr_phase = mem_valid_q && mem_ahb_q && !ahb_data_q;
  assign ahb_done       = ahb_data_q && hready_i;

  assign haddr_o     = mem_addr_q;
  assign htrans_o    = ahb_addr_phase ? 2'b10 : 2'b00;  // NONSEQ : IDLE
  assign hwrite_o    = mem_is_store_q;
  assign hsize_o     = {1'b0, mem_size_q};
  assign hburst_o    = 3'b000;                           // SINGLE
  assign hprot_o     = 4'b0011;                          // privileged data access
  assign hmastlock_o = 1'b0;
  assign hwdata_o    = mem_wdata_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)                         ahb_data_q <= 1'b0;
    else if (ahb_addr_phase && hready_i) ahb_data_q <= 1'b1;
    else if (ahb_done)                   ahb_data_q <= 1'b0;
  end

  logic mem_stall;
  assign mem_stall = mem_valid_q && mem_ahb_q && !ahb_done;
  assign mem_trap  = mem_valid_q && mem_ahb_q && ahb_done && hresp_i;

  // load data alignment
  logic [31:0] ld_raw, ld_data;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] ld_shift;  // only [15:0] used for byte/halfword loads
  /* verilator lint_on UNUSEDSIGNAL */
  always_comb begin
    case (mem_region_q)
      RGN_ITCM:  ld_raw = itcm_rdata_i;
      RGN_DTCM:  ld_raw = dtcm_rdata_i;
      RGN_TIMER: ld_raw = mem_result_q;
      default:   ld_raw = hrdata_i;
    endcase
    ld_shift = ld_raw >> {mem_addr_q[1:0], 3'b000};
    case (mem_size_q)
      SZ_B:    ld_data = mem_unsigned_q ? {24'd0, ld_shift[7:0]}  : {{24{ld_shift[7]}}, ld_shift[7:0]};
      SZ_H:    ld_data = mem_unsigned_q ? {16'd0, ld_shift[15:0]} : {{16{ld_shift[15]}}, ld_shift[15:0]};
      default: ld_data = ld_raw;
    endcase
  end

  // ===========================================================================
  // Trap / redirect arbitration
  // ===========================================================================
  always_comb begin
    trap       = ex_trap || mem_trap;
    trap_irq   = 1'b0;
    trap_cause = 5'd0;
    trap_pc    = ex_pc_q;
    trap_tval  = 32'd0;
    if (mem_trap) begin
      trap_cause = mem_is_store_q ? EXC_STORE_ACCESS : EXC_LOAD_ACCESS;
      trap_pc    = mem_pc_q;
      trap_tval  = mem_addr_q;
    end else if (irq_take) begin
      trap_irq   = 1'b1;
      trap_cause = irq_cause;
    end else if (ex_exc_q) begin
      trap_cause = ex_exc_cause_q;
      trap_tval  = ex_exc_tval_q;
    end else begin
      trap_cause = ex_lsu_cause;
      trap_tval  = agu;
    end
  end

  assign redirect    = trap || ex_redirect || id_redirect;
  assign redirect_pc = trap ? trap_target : (ex_redirect ? ex_redirect_pc : id_redirect_pc);

  // retired instructions: everything that commits in EX, except AHB accesses,
  // which retire when their transfer completes without error in MEM
  assign instret = (ex_fire && !(ex_mem_op && ex_region == RGN_AHB)) ||
                   (mem_valid_q && mem_ahb_q && ahb_done && !hresp_i);

  // ===========================================================================
  // Pipeline sequencing
  // ===========================================================================
  logic flush_front;   // kill IF/ID and ID/EX contents
  logic ex_free, id_advance;

  assign flush_front = trap || ex_redirect;
  assign ex_free     = !ex_valid_q || ex_fire || ex_trap;
  assign id_advance  = id_valid_q && ex_free && !load_use && !flush_front;
  assign id_ready    = (!id_valid_q || id_advance) && !flush_front && !id_redirect;

  // BTFN static prediction: backward branches and JAL are predicted taken in ID
  logic id_pred_taken;
  assign id_pred_taken  = !id_exc && (d_is_jal || (d_is_branch && d_imm[31]));
  assign id_redirect    = id_advance && id_pred_taken;
  assign id_redirect_pc = id_pc_q + d_imm;

  // ---- IF/ID ------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      id_valid_q      <= 1'b0;
      id_fault_q      <= 1'b0;
      id_instr_q      <= 32'd0;
      id_pc_q         <= 32'd0;
      id_fault_tval_q <= 32'd0;
    end else if (flush_front || id_redirect) begin
      id_valid_q <= 1'b0;
    end else if (!id_valid_q || id_advance) begin
      id_valid_q      <= f_valid;
      id_fault_q      <= f_fault;
      id_instr_q      <= f_instr;
      id_pc_q         <= f_pc;
      id_fault_tval_q <= f_fault_tval;
    end
  end

  // ---- ID/EX ------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ex_valid_q      <= 1'b0;
      ex_compressed_q <= 1'b0;
      ex_rd_we_q      <= 1'b0;
      ex_pred_taken_q <= 1'b0;
      ex_pc_q         <= 32'd0;
      ex_rs1_val_q    <= 32'd0;
      ex_rs2_val_q    <= 32'd0;
      ex_imm_q        <= 32'd0;
      ex_rs1_q        <= 5'd0;
      ex_rs2_q        <= 5'd0;
      ex_rd_q         <= 5'd0;
      ex_alu_op_q     <= ALU_ADD;
      ex_a_sel_q      <= A_RS1;
      ex_b_sel_q      <= B_IMM;
      ex_res_sel_q    <= RES_ALU;
      ex_funct3_q     <= 3'd0;
      ex_is_branch_q  <= 1'b0;
      ex_is_jalr_q    <= 1'b0;
      ex_is_load_q    <= 1'b0;
      ex_is_store_q   <= 1'b0;
      ex_is_md_q      <= 1'b0;
      ex_is_csr_q     <= 1'b0;
      ex_csr_we_q     <= 1'b0;
      ex_is_mret_q    <= 1'b0;
      ex_is_wfi_q     <= 1'b0;
      ex_is_fencei_q  <= 1'b0;
      ex_exc_q        <= 1'b0;
      ex_exc_cause_q  <= 5'd0;
      ex_exc_tval_q   <= 32'd0;
    end else if (flush_front) begin
      ex_valid_q <= 1'b0;
    end else if (id_advance) begin
      ex_valid_q      <= 1'b1;
      ex_compressed_q <= d_compressed;
      ex_rd_we_q      <= d_rd_we && !id_exc;
      ex_pred_taken_q <= id_pred_taken;
      ex_pc_q         <= id_pc_q;
      ex_rs1_val_q    <= rf_rdata1;
      ex_rs2_val_q    <= rf_rdata2;
      ex_imm_q        <= d_imm;
      ex_rs1_q        <= d_rs1;
      ex_rs2_q        <= d_rs2;
      ex_rd_q         <= d_rd;
      ex_alu_op_q     <= d_alu_op;
      ex_a_sel_q      <= d_a_sel;
      ex_b_sel_q      <= d_b_sel;
      ex_res_sel_q    <= d_res_sel;
      ex_funct3_q     <= d_funct3;
      // side-effecting operations are suppressed for excepting instructions
      ex_is_branch_q  <= d_is_branch && !id_exc;
      ex_is_jalr_q    <= d_is_jalr   && !id_exc;
      ex_is_load_q    <= d_is_load   && !id_exc;
      ex_is_store_q   <= d_is_store  && !id_exc;
      ex_is_md_q      <= d_is_md     && !id_exc;
      ex_is_csr_q     <= d_is_csr    && !id_exc;
      ex_csr_we_q     <= d_csr_we    && !id_exc;
      ex_is_mret_q    <= d_is_mret   && !id_exc;
      ex_is_wfi_q     <= d_is_wfi    && !id_exc;
      ex_is_fencei_q  <= d_is_fencei && !id_exc;
      ex_exc_q        <= id_exc;
      ex_exc_cause_q  <= id_exc_cause;
      ex_exc_tval_q   <= id_exc_tval;
    end else if (ex_hold) begin
      // keep the instruction; track producers leaving the pipeline
      ex_rs1_val_q <= fwd1;
      ex_rs2_val_q <= fwd2;
    end else begin
      ex_valid_q <= 1'b0;
    end
  end

  // ---- EX/MEM -----------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mem_valid_q    <= 1'b0;
      mem_rd_we_q    <= 1'b0;
      mem_is_load_q  <= 1'b0;
      mem_is_store_q <= 1'b0;
      mem_ahb_q      <= 1'b0;
      mem_unsigned_q <= 1'b0;
      mem_rd_q       <= 5'd0;
      mem_result_q   <= 32'd0;
      mem_addr_q     <= 32'd0;
      mem_wdata_q    <= 32'd0;
      mem_pc_q       <= 32'd0;
      mem_size_q     <= 2'd0;
      mem_region_q   <= 2'd0;
    end else if (mem_stall) begin
      // AHB transfer in progress: hold
    end else if (ex_fire) begin
      mem_valid_q    <= 1'b1;
      mem_rd_we_q    <= ex_rd_we_q;
      mem_is_load_q  <= ex_is_load_q;
      mem_is_store_q <= ex_is_store_q;
      mem_ahb_q      <= ex_mem_op && (ex_region == RGN_AHB);
      mem_unsigned_q <= ex_funct3_q[2];
      mem_rd_q       <= ex_rd_q;
      mem_result_q   <= ex_result;
      mem_addr_q     <= agu;
      mem_wdata_q    <= ex_wdata;
      mem_pc_q       <= ex_pc_q;
      mem_size_q     <= ex_size;
      mem_region_q   <= ex_region;
    end else begin
      mem_valid_q <= 1'b0;
      mem_ahb_q   <= 1'b0;
    end
  end

  // ---- MEM/WB -----------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wb_valid_q <= 1'b0;
      wb_rd_we_q <= 1'b0;
      wb_rd_q    <= 5'd0;
      wb_wdata_q <= 32'd0;
    end else begin
      wb_valid_q <= mem_valid_q && !mem_stall && !mem_trap;
      wb_rd_we_q <= mem_rd_we_q;
      wb_rd_q    <= mem_rd_q;
      wb_wdata_q <= mem_is_load_q ? ld_data : mem_result_q;
    end
  end

  assign core_sleep_o = ex_valid_q && ex_is_wfi_q && wfi_wait && !ex_trap && !mem_valid_q;

endmodule
