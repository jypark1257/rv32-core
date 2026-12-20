// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_ahb_tcm_slave: AHB3-Lite slave giving external masters (program
// loader, DMA, ...) access to the ITCM and DTCM.
//
// * The core has priority on both TCMs; the slave inserts wait states
//   (HREADYOUT = 0) until the memory is free.
// * Writes complete in the data phase as soon as the memory is free
//   (0 wait states when uncontended). Reads issue in the data phase and
//   return one cycle later (1 wait state when uncontended).
// * Addresses outside both TCMs, or HSIZE > word, get an ERROR response.

module rv32_ahb_tcm_slave #(
  parameter logic [31:0] ITCM_BASE = 32'h0000_0000,
  parameter int          ITCM_SIZE = 32 * 1024,
  parameter logic [31:0] DTCM_BASE = 32'h2000_0000,
  parameter int          DTCM_SIZE = 32 * 1024
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // AHB3-Lite slave
  input  logic        hsel_i,
  input  logic [31:0] haddr_i,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic [1:0]  htrans_i,        // NONSEQ and SEQ are treated alike
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic        hwrite_i,
  input  logic [2:0]  hsize_i,
  input  logic [31:0] hwdata_i,
  input  logic        hready_i,
  output logic        hreadyout_o,
  output logic        hresp_o,
  output logic [31:0] hrdata_o,

  // memory request (granted when the core does not use the memory)
  output logic        itcm_req_o,
  input  logic        itcm_gnt_i,
  output logic        dtcm_req_o,
  input  logic        dtcm_gnt_i,
  output logic        we_o,
  output logic [3:0]  be_o,
  output logic [31:0] addr_o,
  output logic [31:0] wdata_o,
  input  logic [31:0] itcm_rdata_i,
  input  logic [31:0] dtcm_rdata_i
);

  localparam logic [2:0] S_IDLE   = 3'd0;
  localparam logic [2:0] S_WRITE  = 3'd1;  // data phase of a write, waiting for the memory
  localparam logic [2:0] S_RD_REQ = 3'd2;  // data phase of a read, waiting for the memory
  localparam logic [2:0] S_RD_DAT = 3'd3;  // read data available
  localparam logic [2:0] S_ERR1   = 3'd4;  // first error cycle
  localparam logic [2:0] S_ERR2   = 3'd5;  // second error cycle

  logic [2:0]  state_q;
  logic [31:0] addr_q;
  logic [1:0]  size_q;
  logic        dtcm_q;   // 0: ITCM, 1: DTCM

  // ---- address phase decode ---------------------------------------------------
  logic accept, a_itcm, a_dtcm, a_bad;
  assign accept = hsel_i && htrans_i[1] && hready_i;
  assign a_itcm = ((haddr_i - ITCM_BASE) < ITCM_SIZE);
  assign a_dtcm = ((haddr_i - DTCM_BASE) < DTCM_SIZE);
  assign a_bad  = !(a_itcm || a_dtcm) || hsize_i[2] || (hsize_i[1:0] == 2'b11);

  // ---- memory request ---------------------------------------------------------
  logic mem_req, gnt;
  assign mem_req    = (state_q == S_WRITE) || (state_q == S_RD_REQ);
  assign itcm_req_o = mem_req && !dtcm_q;
  assign dtcm_req_o = mem_req && dtcm_q;
  assign gnt        = dtcm_q ? dtcm_gnt_i : itcm_gnt_i;
  assign we_o       = (state_q == S_WRITE);
  assign addr_o     = addr_q;
  assign wdata_o    = hwdata_i;

  always_comb begin
    case (size_q)
      2'd0:    be_o = 4'b0001 << addr_q[1:0];
      2'd1:    be_o = addr_q[1] ? 4'b1100 : 4'b0011;
      default: be_o = 4'b1111;
    endcase
  end

  // ---- response -----------------------------------------------------------------
  always_comb begin
    case (state_q)
      S_WRITE:  hreadyout_o = gnt;
      S_RD_REQ: hreadyout_o = 1'b0;
      S_ERR1:   hreadyout_o = 1'b0;
      default:  hreadyout_o = 1'b1;   // IDLE, RD_DAT, ERR2
    endcase
  end
  assign hresp_o  = (state_q == S_ERR1) || (state_q == S_ERR2);
  assign hrdata_o = dtcm_q ? dtcm_rdata_i : itcm_rdata_i;

  // ---- FSM ------------------------------------------------------------------------
  logic data_phase_done;
  always_comb begin
    case (state_q)
      S_WRITE:  data_phase_done = gnt;
      S_RD_REQ: data_phase_done = 1'b0;
      S_ERR1:   data_phase_done = 1'b0;
      default:  data_phase_done = 1'b1;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= S_IDLE;
      addr_q  <= 32'd0;
      size_q  <= 2'd0;
      dtcm_q  <= 1'b0;
    end else begin
      case (state_q)
        S_RD_REQ: if (gnt) state_q <= S_RD_DAT;
        S_ERR1:   state_q <= S_ERR2;
        default: begin
          // IDLE / WRITE / RD_DAT / ERR2: a new address phase may be accepted
          // once the current data phase completes (hready_i is high then).
          if (data_phase_done) begin
            if (accept) begin
              addr_q <= haddr_i;
              size_q <= hsize_i[1:0];
              dtcm_q <= !a_itcm;
              if (a_bad)         state_q <= S_ERR1;
              else if (hwrite_i) state_q <= S_WRITE;
              else               state_q <= S_RD_REQ;
            end else begin
              state_q <= S_IDLE;
            end
          end
        end
      endcase
    end
  end

endmodule
