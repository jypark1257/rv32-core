// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// rv32_muldiv: RV32M multiply / divide unit (no vendor IP).
//
//  * MUL/MULH/MULHSU/MULHU: operands are registered on start_i, the 33x33
//    signed product is computed in the following cycle -> 2 cycles in EX.
//  * DIV/DIVU/REM/REMU: radix-2 restoring divider on operand magnitudes,
//    32 iterations + 1 setup cycle + 1 result cycle -> 34 cycles in EX.
//    Division by zero and signed overflow follow the RISC-V specification.
//
// Handshake: start_i is asserted (one cycle) while the unit is idle. done_o
// stays high, with result_o valid, until ack_i (the instruction leaves EX).
// kill_i returns the unit to idle at any time.

module rv32_muldiv (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        start_i,
  input  logic        kill_i,
  input  logic        ack_i,
  input  logic [2:0]  op_i,      // funct3
  input  logic [31:0] a_i,
  input  logic [31:0] b_i,
  output logic        busy_o,    // not idle
  output logic        done_o,
  output logic [31:0] result_o
);

  localparam logic [1:0] S_IDLE = 2'd0;
  localparam logic [1:0] S_MUL  = 2'd1;
  localparam logic [1:0] S_DIV  = 2'd2;
  localparam logic [1:0] S_DONE = 2'd3;

  logic [1:0]  state_q;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [2:0]  op_q;                // op_q[2] (div/mul) is implied by the state
  /* verilator lint_on UNUSEDSIGNAL */
  logic [32:0] ma_q, mb_q;          // multiplier operands (sign/zero extended)
  logic [31:0] quot_q, rem_q, divisor_q;
  logic [5:0]  cnt_q;
  logic        neg_q_q, neg_r_q, div0_q;
  logic [31:0] a_orig_q;

  logic is_div;
  assign is_div = op_i[2];

  // ---- multiplier --------------------------------------------------------
  /* verilator lint_off UNUSEDSIGNAL */
  logic signed [65:0] product;      // only [63:0] is architecturally visible
  /* verilator lint_on UNUSEDSIGNAL */
  assign product = $signed(ma_q) * $signed(mb_q);

  logic [31:0] mul_result;
  always_comb begin
    case (op_q[1:0])
      2'b00:   mul_result = product[31:0];   // MUL
      default: mul_result = product[63:32];  // MULH, MULHSU, MULHU
    endcase
  end

  // ---- divider -----------------------------------------------------------
  logic        a_signed_op, b_signed_op;
  logic [31:0] a_abs, b_abs;
  assign a_signed_op = is_div && !op_i[0];            // DIV, REM
  assign b_signed_op = is_div && !op_i[0];
  assign a_abs = (a_signed_op && a_i[31]) ? (~a_i + 32'd1) : a_i;
  assign b_abs = (b_signed_op && b_i[31]) ? (~b_i + 32'd1) : b_i;

  // one restoring step: shift {rem, quot} left by one, try subtracting divisor
  logic [32:0] rem_shift;
  logic [32:0] rem_sub;
  assign rem_shift = {rem_q, quot_q[31]};
  assign rem_sub   = rem_shift - {1'b0, divisor_q};

  logic [31:0] div_q_final, div_r_final, div_result;
  assign div_q_final = neg_q_q ? (~quot_q + 32'd1) : quot_q;
  assign div_r_final = neg_r_q ? (~rem_q + 32'd1) : rem_q;
  always_comb begin
    if (div0_q) div_result = op_q[1] ? a_orig_q : 32'hFFFF_FFFF;  // REM(U): dividend, DIV(U): -1
    else        div_result = op_q[1] ? div_r_final : div_q_final;
  end

  // ---- control ------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q   <= S_IDLE;
      op_q      <= 3'd0;
      ma_q      <= 33'd0;
      mb_q      <= 33'd0;
      quot_q    <= 32'd0;
      rem_q     <= 32'd0;
      divisor_q <= 32'd0;
      cnt_q     <= 6'd0;
      neg_q_q   <= 1'b0;
      neg_r_q   <= 1'b0;
      div0_q    <= 1'b0;
      a_orig_q  <= 32'd0;
    end else if (kill_i) begin
      state_q <= S_IDLE;
    end else begin
      case (state_q)
        S_IDLE: begin
          if (start_i) begin
            op_q <= op_i;
            if (!is_div) begin
              // MUL/MULH: signed x signed; MULHSU: signed x unsigned; MULHU: unsigned x unsigned
              ma_q    <= {(op_i[1:0] != 2'b11) & a_i[31], a_i};
              mb_q    <= {(op_i[1:0] == 2'b00 || op_i[1:0] == 2'b01) & b_i[31], b_i};
              state_q <= S_MUL;
            end else begin
              quot_q    <= a_abs;
              rem_q     <= 32'd0;
              divisor_q <= b_abs;
              a_orig_q  <= a_i;
              div0_q    <= (b_i == 32'd0);
              neg_q_q   <= a_signed_op && (a_i[31] ^ b_i[31]);
              neg_r_q   <= a_signed_op && a_i[31];
              cnt_q     <= 6'd32;
              state_q   <= S_DIV;
            end
          end
        end

        S_MUL: begin
          // result is produced combinationally in this state; wait for ack
          if (ack_i) state_q <= S_IDLE;
        end

        S_DIV: begin
          if (!rem_sub[32]) begin
            rem_q  <= rem_sub[31:0];
            quot_q <= {quot_q[30:0], 1'b1};
          end else begin
            rem_q  <= rem_shift[31:0];
            quot_q <= {quot_q[30:0], 1'b0};
          end
          cnt_q <= cnt_q - 6'd1;
          if (cnt_q == 6'd1) state_q <= S_DONE;
        end

        default: begin  // S_DONE
          if (ack_i) state_q <= S_IDLE;
        end
      endcase
    end
  end

  assign busy_o   = (state_q != S_IDLE);
  assign done_o   = (state_q == S_MUL) || (state_q == S_DONE);
  assign result_o = (state_q == S_MUL) ? mul_result : div_result;

endmodule
