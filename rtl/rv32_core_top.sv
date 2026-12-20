// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_core_top: integration of the rv32 pipeline with
//   * ITCM / DTCM SRAM ports (SRAM macros live outside, generic interface)
//   * AHB3-Lite master (all data accesses outside TCM / timer)
//   * AHB3-Lite slave (external access to ITCM / DTCM, core has priority)
//   * built-in machine timer / software interrupt (CLINT-compatible)
//
// Default memory map (Cortex-M style, all parameters):
//   0x0000_0000 ITCM 32 KiB (reset vector)
//   0x2000_0000 DTCM 32 KiB
//   0xE000_0000 timer (64 KiB region)
//   anything else -> AHB master
//
// TCM SRAM port: synchronous, 1-cycle read latency, active-high signals.
//   req  : access this cycle
//   we   : 1 = write (bytes selected by be), 0 = read (rdata valid next cycle)
//   addr : word address
//   rdata must hold the data read in the previous request cycle.

module rv32_core_top #(
  parameter logic [31:0] ITCM_BASE      = 32'h0000_0000,
  parameter int          ITCM_SIZE      = 32 * 1024,     // bytes, power of two
  parameter logic [31:0] DTCM_BASE      = 32'h2000_0000,
  parameter int          DTCM_SIZE      = 32 * 1024,     // bytes, power of two
  parameter logic [31:0] TIMER_BASE     = 32'hE000_0000,  // 64 KiB aligned
  parameter logic [31:0] RESET_PC       = ITCM_BASE,
  parameter logic [31:0] MTVEC_RESET    = ITCM_BASE,
  parameter logic [31:0] HART_ID        = 32'd0,
  parameter logic [31:0] TIMER_PRESCALE = 32'd0,          // mtime tick = clk / (N + 1)
  // derived, do not override
  parameter int          ITCM_AW        = $clog2(ITCM_SIZE) - 2,
  parameter int          DTCM_AW        = $clog2(DTCM_SIZE) - 2
) (
  input  logic               clk_i,
  input  logic               rst_ni,          // asynchronous assert, synchronous de-assert (SoC)
  input  logic               fetch_enable_i,  // hold low to keep the core from fetching (loader)

  // interrupts (synchronous to clk_i, level sensitive)
  input  logic               irq_external_i,
  input  logic [15:0]        irq_fast_i,
  output logic               core_sleep_o,    // WFI: core waits for an interrupt

  // ITCM SRAM
  output logic               itcm_req_o,
  output logic               itcm_we_o,
  output logic [3:0]         itcm_be_o,
  output logic [ITCM_AW-1:0] itcm_addr_o,
  output logic [31:0]        itcm_wdata_o,
  input  logic [31:0]        itcm_rdata_i,

  // DTCM SRAM
  output logic               dtcm_req_o,
  output logic               dtcm_we_o,
  output logic [3:0]         dtcm_be_o,
  output logic [DTCM_AW-1:0] dtcm_addr_o,
  output logic [31:0]        dtcm_wdata_o,
  input  logic [31:0]        dtcm_rdata_i,

  // AHB3-Lite master
  output logic [31:0]        m_haddr_o,
  output logic [1:0]         m_htrans_o,
  output logic               m_hwrite_o,
  output logic [2:0]         m_hsize_o,
  output logic [2:0]         m_hburst_o,
  output logic [3:0]         m_hprot_o,
  output logic               m_hmastlock_o,
  output logic [31:0]        m_hwdata_o,
  input  logic [31:0]        m_hrdata_i,
  input  logic               m_hready_i,
  input  logic               m_hresp_i,

  // AHB3-Lite slave (TCM access)
  input  logic               s_hsel_i,
  input  logic [31:0]        s_haddr_i,
  input  logic [1:0]         s_htrans_i,
  input  logic               s_hwrite_i,
  input  logic [2:0]         s_hsize_i,
  input  logic [31:0]        s_hwdata_i,
  input  logic               s_hready_i,
  output logic               s_hreadyout_o,
  output logic               s_hresp_o,
  output logic [31:0]        s_hrdata_o
);

  // ---- core -------------------------------------------------------------------
  logic        if_req, if_gnt;
  /* verilator lint_off UNUSEDSIGNAL */  // only the TCM word-address bits are used
  logic [31:0] if_addr;
  logic        lsu_itcm_req, lsu_dtcm_req, lsu_we;
  logic [3:0]  lsu_be;
  logic [31:0] lsu_addr, lsu_wdata;
  /* verilator lint_on UNUSEDSIGNAL */
  logic [15:0] tmr_addr;
  logic        tmr_word, tmr_err, tmr_we;
  logic [31:0] tmr_rdata, tmr_wdata;
  logic [63:0] mtime;
  logic        irq_timer, irq_software;

  rv32_core #(
    .RESET_PC    (RESET_PC),
    .MTVEC_RESET (MTVEC_RESET),
    .HART_ID     (HART_ID),
    .ITCM_BASE   (ITCM_BASE),
    .ITCM_SIZE   (ITCM_SIZE),
    .DTCM_BASE   (DTCM_BASE),
    .DTCM_SIZE   (DTCM_SIZE),
    .TIMER_BASE  (TIMER_BASE)
  ) u_core (
    .clk_i          (clk_i),
    .rst_ni         (rst_ni),
    .fetch_enable_i (fetch_enable_i),
    .if_req_o       (if_req),
    .if_addr_o      (if_addr),
    .if_gnt_i       (if_gnt),
    .itcm_rdata_i   (itcm_rdata_i),
    .dtcm_rdata_i   (dtcm_rdata_i),
    .lsu_itcm_req_o (lsu_itcm_req),
    .lsu_dtcm_req_o (lsu_dtcm_req),
    .lsu_we_o       (lsu_we),
    .lsu_be_o       (lsu_be),
    .lsu_addr_o     (lsu_addr),
    .lsu_wdata_o    (lsu_wdata),
    .tmr_addr_o     (tmr_addr),
    .tmr_word_o     (tmr_word),
    .tmr_err_i      (tmr_err),
    .tmr_rdata_i    (tmr_rdata),
    .tmr_we_o       (tmr_we),
    .tmr_wdata_o    (tmr_wdata),
    .mtime_i        (mtime),
    .irq_software_i (irq_software),
    .irq_timer_i    (irq_timer),
    .irq_external_i (irq_external_i),
    .irq_fast_i     (irq_fast_i),
    .haddr_o        (m_haddr_o),
    .htrans_o       (m_htrans_o),
    .hwrite_o       (m_hwrite_o),
    .hsize_o        (m_hsize_o),
    .hburst_o       (m_hburst_o),
    .hprot_o        (m_hprot_o),
    .hmastlock_o    (m_hmastlock_o),
    .hwdata_o       (m_hwdata_o),
    .hrdata_i       (m_hrdata_i),
    .hready_i       (m_hready_i),
    .hresp_i        (m_hresp_i),
    .core_sleep_o   (core_sleep_o)
  );

  // ---- timer ------------------------------------------------------------------
  rv32_timer #(
    .PRESCALE_RESET (TIMER_PRESCALE)
  ) u_timer (
    .clk_i          (clk_i),
    .rst_ni         (rst_ni),
    .addr_i         (tmr_addr),
    .word_i         (tmr_word),
    .err_o          (tmr_err),
    .rdata_o        (tmr_rdata),
    .we_i           (tmr_we),
    .wdata_i        (tmr_wdata),
    .mtime_o        (mtime),
    .irq_timer_o    (irq_timer),
    .irq_software_o (irq_software)
  );

  // ---- AHB slave ----------------------------------------------------------------
  logic        s_itcm_req, s_dtcm_req, s_itcm_gnt, s_dtcm_gnt, s_we;
  logic [3:0]  s_be;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] s_addr, s_wdata;
  /* verilator lint_on UNUSEDSIGNAL */

  rv32_ahb_tcm_slave #(
    .ITCM_BASE (ITCM_BASE),
    .ITCM_SIZE (ITCM_SIZE),
    .DTCM_BASE (DTCM_BASE),
    .DTCM_SIZE (DTCM_SIZE)
  ) u_ahb_slave (
    .clk_i        (clk_i),
    .rst_ni       (rst_ni),
    .hsel_i       (s_hsel_i),
    .haddr_i      (s_haddr_i),
    .htrans_i     (s_htrans_i),
    .hwrite_i     (s_hwrite_i),
    .hsize_i      (s_hsize_i),
    .hwdata_i     (s_hwdata_i),
    .hready_i     (s_hready_i),
    .hreadyout_o  (s_hreadyout_o),
    .hresp_o      (s_hresp_o),
    .hrdata_o     (s_hrdata_o),
    .itcm_req_o   (s_itcm_req),
    .itcm_gnt_i   (s_itcm_gnt),
    .dtcm_req_o   (s_dtcm_req),
    .dtcm_gnt_i   (s_dtcm_gnt),
    .we_o         (s_we),
    .be_o         (s_be),
    .addr_o       (s_addr),
    .wdata_o      (s_wdata),
    .itcm_rdata_i (itcm_rdata_i),
    .dtcm_rdata_i (dtcm_rdata_i)
  );

  // ---- ITCM arbitration: LSU > fetch > AHB slave -----------------------------
  assign if_gnt     = !lsu_itcm_req;
  assign s_itcm_gnt = !lsu_itcm_req && !if_req;

  always_comb begin
    itcm_req_o   = 1'b0;
    itcm_we_o    = 1'b0;
    itcm_be_o    = 4'b0000;
    itcm_addr_o  = if_addr[ITCM_AW+1:2];
    itcm_wdata_o = lsu_wdata;
    if (lsu_itcm_req) begin
      itcm_req_o   = 1'b1;
      itcm_we_o    = lsu_we;
      itcm_be_o    = lsu_be;
      itcm_addr_o  = lsu_addr[ITCM_AW+1:2];
      itcm_wdata_o = lsu_wdata;
    end else if (if_req) begin
      itcm_req_o   = 1'b1;
      itcm_addr_o  = if_addr[ITCM_AW+1:2];
    end else if (s_itcm_req) begin
      itcm_req_o   = 1'b1;
      itcm_we_o    = s_we;
      itcm_be_o    = s_be;
      itcm_addr_o  = s_addr[ITCM_AW+1:2];
      itcm_wdata_o = s_wdata;
    end
  end

  // ---- DTCM arbitration: LSU > AHB slave ----------------------------------------
  assign s_dtcm_gnt = !lsu_dtcm_req;

  always_comb begin
    dtcm_req_o   = 1'b0;
    dtcm_we_o    = 1'b0;
    dtcm_be_o    = 4'b0000;
    dtcm_addr_o  = lsu_addr[DTCM_AW+1:2];
    dtcm_wdata_o = lsu_wdata;
    if (lsu_dtcm_req) begin
      dtcm_req_o   = 1'b1;
      dtcm_we_o    = lsu_we;
      dtcm_be_o    = lsu_be;
    end else if (s_dtcm_req) begin
      dtcm_req_o   = 1'b1;
      dtcm_we_o    = s_we;
      dtcm_be_o    = s_be;
      dtcm_addr_o  = s_addr[DTCM_AW+1:2];
      dtcm_wdata_o = s_wdata;
    end
  end

endmodule
