// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_fetch: instruction fetch unit.
//
// Fetches aligned 32-bit words from the ITCM (1-cycle read latency, may be
// denied by gnt_i when the LSU uses the ITCM) into a 6-halfword buffer and
// realigns them into 16/32-bit instructions, so mixed RVC code runs at up to
// one instruction per cycle. The response of the current cycle is bypassed
// into the aligner, which gives a 2-cycle redirect-to-instruction latency.
//
// A fetch outside the ITCM range produces an "instruction access fault"
// pseudo-instruction (fault_o) instead of a memory request.

module rv32_fetch #(
  parameter logic [31:0] RESET_PC  = 32'h0000_0000,
  parameter logic [31:0] ITCM_BASE = 32'h0000_0000,
  parameter int          ITCM_SIZE = 32 * 1024
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        fetch_enable_i,

  // redirect (branch / jump / trap / fence.i), highest priority
  input  logic        redirect_i,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic [31:0] redirect_pc_i,   // bit 0 is always zero
  /* verilator lint_on UNUSEDSIGNAL */

  // ITCM read port
  output logic        req_o,
  output logic [31:0] addr_o,        // word aligned
  input  logic        gnt_i,
  input  logic [31:0] rdata_i,       // valid the cycle after a granted request

  // instruction output to the IF/ID register
  output logic        valid_o,
  output logic [31:0] instr_o,       // [15:0] only meaningful for compressed
  output logic [31:0] pc_o,
  output logic        fault_o,       // instruction access fault
  output logic [31:0] fault_tval_o,
  input  logic        ready_i        // IF/ID register accepts the instruction
);

  localparam int CAP = 6;  // halfwords

  function automatic logic in_itcm(input logic [31:0] a);
    in_itcm = ((a - ITCM_BASE) < ITCM_SIZE);
  endfunction

  // ---- state ----------------------------------------------------------------
  logic [15:0] buf_q [CAP];
  logic [2:0]  cnt_q;
  logic [31:0] pc_q;            // address of buf_q[0] / next instruction
  logic [31:0] faddr_q;         // next word address to request
  logic        rsp_q;           // granted request last cycle -> rdata_i valid now
  logic        rsp_drop_lo_q;   // drop the low halfword of the current response
  logic        odd_pending_q;   // next granted word starts at its upper halfword
  logic        fault_sent_q;

  // ---- virtual buffer: stored halfwords followed by the incoming response ---
  logic [15:0] vbuf [CAP+2];
  logic [3:0]  vcnt;
  logic [1:0]  rsp_n;

  always_comb begin
    rsp_n = 2'd0;
    if (rsp_q && !redirect_i) rsp_n = rsp_drop_lo_q ? 2'd1 : 2'd2;
  end

  always_comb begin
    for (int i = 0; i < CAP + 2; i++) vbuf[i] = 16'h0000;
    for (int i = 0; i < CAP; i++) begin
      if (i < cnt_q) vbuf[i] = buf_q[i];
    end
    if (rsp_n == 2'd1) begin
      vbuf[cnt_q] = rdata_i[31:16];
    end else if (rsp_n == 2'd2) begin
      vbuf[cnt_q]        = rdata_i[15:0];
      vbuf[cnt_q + 3'd1] = rdata_i[31:16];
    end
    vcnt = {1'b0, cnt_q} + {2'b00, rsp_n};
  end

  // ---- aligner ------------------------------------------------------------------
  logic is32, have_instr;
  assign is32       = (vbuf[0][1:0] == 2'b11);
  assign have_instr = is32 ? (vcnt >= 4'd2) : (vcnt >= 4'd1);

  logic fetch_oor;  // the next sequential word lies outside the ITCM
  assign fetch_oor = !in_itcm(faddr_q);

  logic want_fault;
  assign want_fault = !have_instr && !rsp_q && fetch_oor && !fault_sent_q;

  assign valid_o      = !redirect_i && (have_instr || want_fault);
  assign fault_o      = !have_instr;
  assign instr_o      = {vbuf[1], vbuf[0]};
  assign pc_o         = pc_q;
  assign fault_tval_o = (vcnt == 4'd0) ? pc_q : (pc_q + 32'd2);

  logic [1:0] pop;
  always_comb begin
    pop = 2'd0;
    if (!redirect_i && have_instr && ready_i) pop = is32 ? 2'd2 : 2'd1;
  end

  // ---- request ------------------------------------------------------------------
  logic        credit_ok;
  logic [31:0] req_addr;
  logic        req_odd;
  assign credit_ok = ({1'b0, cnt_q} + (rsp_q ? 4'd2 : 4'd0)) <= 4'(CAP - 2);
  assign req_addr  = redirect_i ? {redirect_pc_i[31:2], 2'b00} : faddr_q;
  assign req_odd   = redirect_i ? redirect_pc_i[1] : odd_pending_q;

  assign req_o  = fetch_enable_i && in_itcm(req_addr) && (redirect_i || credit_ok);
  assign addr_o = req_addr;

  // ---- sequential ---------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      for (int i = 0; i < CAP; i++) buf_q[i] <= 16'h0000;
      cnt_q         <= 3'd0;
      pc_q          <= RESET_PC;
      faddr_q       <= {RESET_PC[31:2], 2'b00};
      rsp_q         <= 1'b0;
      rsp_drop_lo_q <= 1'b0;
      odd_pending_q <= RESET_PC[1];
      fault_sent_q  <= 1'b0;
    end else begin
      rsp_q         <= req_o && gnt_i;
      rsp_drop_lo_q <= req_odd;

      if (redirect_i) begin
        cnt_q         <= 3'd0;
        pc_q          <= {redirect_pc_i[31:1], 1'b0};
        fault_sent_q  <= 1'b0;
        if (req_o && gnt_i) begin
          faddr_q       <= req_addr + 32'd4;
          odd_pending_q <= 1'b0;
        end else begin
          faddr_q       <= req_addr;
          odd_pending_q <= redirect_pc_i[1];
        end
      end else begin
        for (int i = 0; i < CAP; i++) buf_q[i] <= vbuf[i + int'(pop)];
        cnt_q <= 3'(vcnt - {2'b00, pop});
        pc_q  <= pc_q + {29'd0, pop, 1'b0};
        if (req_o && gnt_i) begin
          faddr_q       <= faddr_q + 32'd4;
          odd_pending_q <= 1'b0;
        end
        if (want_fault && ready_i) fault_sent_q <= 1'b1;
      end
    end
  end

endmodule
