// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// tb_top: simulation testbench for rv32_core_top.
//
// Plusargs
//   +ITCM_HEX=<f> +DTCM_HEX=<f> +AHB_HEX=<f>  memory images ($readmemh, word addressed)
//   +AHB_WAIT=<n>      random 0..n wait states on the core's AHB master port
//   +LOADER            load ITCM/DTCM through the AHB slave port while fetch is disabled
//   +SLV_TRAFFIC       background ITCM reads through the AHB slave port during the run
//   +TIMEOUT=<cycles>  default 200000
//   +TRACE             print committed instructions and traps
//
// Pass/fail: the program writes to tohost (DTCM word 0, 0x2000_0000):
//   1 -> PASS, (n << 1) | 1 -> FAIL in test case n (riscv-tests convention).

`timescale 1ns / 1ps

module tb_top;

  localparam int ITCM_WORDS = 8192;   // 32 KiB
  localparam int DTCM_WORDS = 8192;   // 32 KiB

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  logic fetch_enable = 1'b0;

  always #5 clk = ~clk;

  // ---- DUT signals ----------------------------------------------------------------
  logic        itcm_req, itcm_we, dtcm_req, dtcm_we;
  logic [3:0]  itcm_be, dtcm_be;
  logic [12:0] itcm_addr, dtcm_addr;
  logic [31:0] itcm_wdata, itcm_rdata, dtcm_wdata, dtcm_rdata;

  logic [31:0] m_haddr, m_hwdata, m_hrdata;
  logic [1:0]  m_htrans;
  logic        m_hwrite, m_hmastlock, m_hready, m_hresp;
  logic [2:0]  m_hsize, m_hburst;
  logic [3:0]  m_hprot;

  logic        s_hsel = 1'b0, s_hwrite = 1'b0;
  logic [31:0] s_haddr = 32'd0, s_hwdata = 32'd0, s_hrdata;
  logic [1:0]  s_htrans = 2'b00;
  logic [2:0]  s_hsize = 3'd2;
  logic        s_hreadyout, s_hresp;

  logic [15:0] irq_fast;
  logic        irq_external, core_sleep;

  int max_wait;

  rv32_core_top dut (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .fetch_enable_i (fetch_enable),
    .irq_external_i (irq_external),
    .irq_fast_i     (irq_fast),
    .core_sleep_o   (core_sleep),
    .itcm_req_o     (itcm_req),
    .itcm_we_o      (itcm_we),
    .itcm_be_o      (itcm_be),
    .itcm_addr_o    (itcm_addr),
    .itcm_wdata_o   (itcm_wdata),
    .itcm_rdata_i   (itcm_rdata),
    .dtcm_req_o     (dtcm_req),
    .dtcm_we_o      (dtcm_we),
    .dtcm_be_o      (dtcm_be),
    .dtcm_addr_o    (dtcm_addr),
    .dtcm_wdata_o   (dtcm_wdata),
    .dtcm_rdata_i   (dtcm_rdata),
    .m_haddr_o      (m_haddr),
    .m_htrans_o     (m_htrans),
    .m_hwrite_o     (m_hwrite),
    .m_hsize_o      (m_hsize),
    .m_hburst_o     (m_hburst),
    .m_hprot_o      (m_hprot),
    .m_hmastlock_o  (m_hmastlock),
    .m_hwdata_o     (m_hwdata),
    .m_hrdata_i     (m_hrdata),
    .m_hready_i     (m_hready),
    .m_hresp_i      (m_hresp),
    .s_hsel_i       (s_hsel),
    .s_haddr_i      (s_haddr),
    .s_htrans_i     (s_htrans),
    .s_hwrite_i     (s_hwrite),
    .s_hsize_i      (s_hsize),
    .s_hwdata_i     (s_hwdata),
    .s_hready_i     (s_hreadyout),   // single slave on this bus
    .s_hreadyout_o  (s_hreadyout),
    .s_hresp_o      (s_hresp),
    .s_hrdata_o     (s_hrdata)
  );

  tb_sram #(.WORDS(ITCM_WORDS)) u_itcm (
    .clk_i (clk), .req_i (itcm_req), .we_i (itcm_we), .be_i (itcm_be),
    .addr_i (itcm_addr), .wdata_i (itcm_wdata), .rdata_o (itcm_rdata)
  );

  tb_sram #(.WORDS(DTCM_WORDS)) u_dtcm (
    .clk_i (clk), .req_i (dtcm_req), .we_i (dtcm_we), .be_i (dtcm_be),
    .addr_i (dtcm_addr), .wdata_i (dtcm_wdata), .rdata_o (dtcm_rdata)
  );

  tb_ahb_mem u_ahb_mem (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .max_wait       (max_wait),
    .haddr_i        (m_haddr),
    .htrans_i       (m_htrans),
    .hwrite_i       (m_hwrite),
    .hsize_i        (m_hsize),
    .hwdata_i       (m_hwdata),
    .hrdata_o       (m_hrdata),
    .hready_o       (m_hready),
    .hresp_o        (m_hresp),
    .irq_fast_o     (irq_fast),
    .irq_external_o (irq_external)
  );

  // ---- program images ------------------------------------------------------------
  string itcm_hex, dtcm_hex, ahb_hex;
  logic [31:0] itcm_img [ITCM_WORDS];
  logic [31:0] dtcm_img [DTCM_WORDS];
  logic [31:0] ahb_img  [16384];
  bit loader, slv_traffic, trace;
  int timeout;

  initial begin
    for (int i = 0; i < ITCM_WORDS; i++) itcm_img[i] = 32'h0;
    for (int i = 0; i < DTCM_WORDS; i++) dtcm_img[i] = 32'h0;
    for (int i = 0; i < 16384; i++)      ahb_img[i]  = 32'h0;
    if ($value$plusargs("ITCM_HEX=%s", itcm_hex)) $readmemh(itcm_hex, itcm_img);
    if ($value$plusargs("DTCM_HEX=%s", dtcm_hex)) $readmemh(dtcm_hex, dtcm_img);
    if ($value$plusargs("AHB_HEX=%s", ahb_hex))   $readmemh(ahb_hex, ahb_img);
    if (!$value$plusargs("AHB_WAIT=%d", max_wait)) max_wait = 0;
    if (!$value$plusargs("TIMEOUT=%d", timeout))   timeout  = 200000;
    loader      = $test$plusargs("LOADER");
    slv_traffic = $test$plusargs("SLV_TRAFFIC");
    trace       = $test$plusargs("TRACE");
  end

  // ---- AHB slave-port BFM ----------------------------------------------------------
  task automatic slv_xfer(input logic wr, input logic [31:0] addr, input logic [31:0] wdata,
                          output logic [31:0] rdata, output logic err);
    @(negedge clk);
    s_hsel   = 1'b1;
    s_haddr  = addr;
    s_htrans = 2'b10;
    s_hwrite = wr;
    s_hsize  = 3'd2;
    while (!s_hreadyout) @(negedge clk);
    @(negedge clk);                       // address phase accepted at the posedge in between
    s_hsel   = 1'b0;
    s_htrans = 2'b00;
    s_hwdata = wdata;
    while (!s_hreadyout) @(negedge clk);
    rdata = s_hrdata;
    err   = s_hresp;
  endtask

  int unsigned slv_errors = 0;

  task automatic load_via_slave();
    logic [31:0] rd;
    logic        err;
    int          n = 0;
    for (int i = 0; i < ITCM_WORDS; i++) begin
      if (itcm_img[i] != 32'h0) begin
        slv_xfer(1'b1, 32'h0000_0000 + i * 4, itcm_img[i], rd, err);
        n++;
      end
    end
    for (int i = 0; i < DTCM_WORDS; i++) begin
      if (dtcm_img[i] != 32'h0) begin
        slv_xfer(1'b1, 32'h2000_0000 + i * 4, dtcm_img[i], rd, err);
        n++;
      end
    end
    // read back and check
    for (int i = 0; i < ITCM_WORDS; i++) begin
      if (itcm_img[i] != 32'h0) begin
        slv_xfer(1'b0, i * 4, 32'h0, rd, err);
        if (rd !== itcm_img[i] || err) begin
          $display("[TB] LOADER readback mismatch @%08x: %08x != %08x", i * 4, rd, itcm_img[i]);
          slv_errors++;
        end
      end
    end
    // an access outside both TCMs must get an ERROR response
    slv_xfer(1'b0, 32'h1000_0000, 32'h0, rd, err);
    if (!err) begin
      $display("[TB] LOADER expected ERROR response");
      slv_errors++;
    end
    $display("[TB] loaded %0d words through the AHB slave port", n);
  endtask

  // ---- reset / start -----------------------------------------------------------------
  initial begin
    #1;
    for (int i = 0; i < 16384; i++) u_ahb_mem.ram[i] = ahb_img[i];
    if (!loader) begin
      for (int i = 0; i < ITCM_WORDS; i++) u_itcm.mem[i] = itcm_img[i];
      for (int i = 0; i < DTCM_WORDS; i++) u_dtcm.mem[i] = dtcm_img[i];
    end
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    if (loader) load_via_slave();
    repeat (2) @(posedge clk);
    fetch_enable = 1'b1;
  end

  // background slave traffic: random reads of (unmodified) program words
  initial begin
    logic [31:0] rd;
    logic        err;
    int          idx;
    wait (fetch_enable);
    if (slv_traffic) begin
      forever begin
        idx = $urandom % 256;
        slv_xfer(1'b0, idx * 4, 32'h0, rd, err);
        if (rd !== itcm_img[idx] || err) begin
          $display("[TB] SLV_TRAFFIC mismatch @%08x: %08x != %08x", idx * 4, rd, itcm_img[idx]);
          slv_errors++;
        end
      end
    end
  end

  // ---- tohost monitor / timeout ----------------------------------------------------------
  longint cycle = 0;
  int unsigned sleep_cycles = 0;

  always @(posedge clk) begin
    cycle <= cycle + 1;
    if (core_sleep) sleep_cycles <= sleep_cycles + 1;
    if (dtcm_req && dtcm_we && dtcm_addr == 13'd0 && dtcm_be[0] && rst_n && fetch_enable) begin
      if (dtcm_wdata == 32'd1 && slv_errors == 0) begin
        $display("[TB] PASS  cycles=%0d instret=%0d sleep=%0d", cycle,
                 dut.u_core.u_csr.minstret_q, sleep_cycles);
      end else if (dtcm_wdata == 32'd1) begin
        $display("[TB] FAIL  (AHB slave port errors: %0d)", slv_errors);
      end else begin
        $display("[TB] FAIL  test case %0d (tohost=%08x) cycles=%0d", dtcm_wdata >> 1, dtcm_wdata, cycle);
      end
      $finish;
    end
    if (cycle > timeout) begin
      $display("[TB] FAIL  timeout after %0d cycles (pc in EX=%08x)", cycle, dut.u_core.ex_pc_q);
      $finish;
    end
  end

  // ---- trace ----------------------------------------------------------------------------
  always @(posedge clk) begin
    if (trace && rst_n) begin
      if (dut.u_core.ex_fire)
        $display("%8d  %08x  %08x", cycle, dut.u_core.ex_pc_q, dut.u_core.ex_result);
      if (dut.u_core.trap)
        $display("%8d  TRAP irq=%0d cause=%0d pc=%08x tval=%08x", cycle, dut.u_core.trap_irq,
                 dut.u_core.trap_cause, dut.u_core.trap_pc, dut.u_core.trap_tval);
    end
  end

endmodule
