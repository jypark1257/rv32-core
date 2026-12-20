// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_timer: machine timer + software interrupt (CLINT-compatible offsets).
//
//   offset 0x0000  msip        [0] RW  -> mip.MSIP
//   offset 0x4000  mtimecmp lo     RW
//   offset 0x4004  mtimecmp hi     RW  (reset: all ones)
//   offset 0xBFF8  mtime lo        RW
//   offset 0xBFFC  mtime hi        RW
//   offset 0xC000  prescaler       RW  mtime += 1 every (prescaler + 1) cycles
//
// Only aligned 32-bit accesses are supported; anything else (other offsets,
// byte/halfword accesses) is reported through err_o and becomes an access
// fault in the core. Accesses come from the core's EX stage.

module rv32_timer #(
  parameter logic [31:0] PRESCALE_RESET = 32'd0
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic [15:0] addr_i,       // offset inside the 64 KiB timer region
  input  logic        word_i,       // the access is a 32-bit access
  output logic        err_o,        // combinational: illegal access
  output logic [31:0] rdata_o,      // combinational read data
  input  logic        we_i,         // commit a write
  input  logic [31:0] wdata_i,

  output logic [63:0] mtime_o,
  output logic        irq_timer_o,
  output logic        irq_software_o
);

  logic [63:0] mtime_q, mtimecmp_q;
  logic [31:0] prescale_q, pcnt_q;
  logic        msip_q;

  logic sel_msip, sel_cmp_lo, sel_cmp_hi, sel_time_lo, sel_time_hi, sel_pre;
  assign sel_msip    = (addr_i == 16'h0000);
  assign sel_cmp_lo  = (addr_i == 16'h4000);
  assign sel_cmp_hi  = (addr_i == 16'h4004);
  assign sel_time_lo = (addr_i == 16'hBFF8);
  assign sel_time_hi = (addr_i == 16'hBFFC);
  assign sel_pre     = (addr_i == 16'hC000);

  assign err_o = !word_i ||
                 !(sel_msip | sel_cmp_lo | sel_cmp_hi | sel_time_lo | sel_time_hi | sel_pre);

  always_comb begin
    rdata_o = 32'd0;
    if (sel_msip)    rdata_o = {31'd0, msip_q};
    if (sel_cmp_lo)  rdata_o = mtimecmp_q[31:0];
    if (sel_cmp_hi)  rdata_o = mtimecmp_q[63:32];
    if (sel_time_lo) rdata_o = mtime_q[31:0];
    if (sel_time_hi) rdata_o = mtime_q[63:32];
    if (sel_pre)     rdata_o = prescale_q;
  end

  logic wr;
  assign wr = we_i && !err_o;

  logic tick;
  assign tick = (pcnt_q >= prescale_q);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mtime_q    <= 64'd0;
      mtimecmp_q <= 64'hFFFF_FFFF_FFFF_FFFF;
      prescale_q <= PRESCALE_RESET;
      pcnt_q     <= 32'd0;
      msip_q     <= 1'b0;
    end else begin
      // time base
      if (tick) pcnt_q <= 32'd0;
      else      pcnt_q <= pcnt_q + 32'd1;

      if (wr && sel_time_lo)      mtime_q <= {mtime_q[63:32], wdata_i};
      else if (wr && sel_time_hi) mtime_q <= {wdata_i, mtime_q[31:0]};
      else if (tick)              mtime_q <= mtime_q + 64'd1;

      if (wr && sel_cmp_lo) mtimecmp_q[31:0]  <= wdata_i;
      if (wr && sel_cmp_hi) mtimecmp_q[63:32] <= wdata_i;
      if (wr && sel_pre)    prescale_q        <= wdata_i;
      if (wr && sel_msip)   msip_q            <= wdata_i[0];
    end
  end

  assign mtime_o        = mtime_q;
  assign irq_timer_o    = (mtime_q >= mtimecmp_q);
  assign irq_software_o = msip_q;

endmodule
