// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// Fast / external interrupts driven by the testbench IRQ register (AHB
// 0x4000_0000: [15:0] fast, [16] external): cause codes, priority, masking,
// and interrupts arriving around multi-cycle MUL/DIV instructions.

#include "custom_env.h"

#define RAISE(v) li t0, IRQREG; li t1, v; sw t1, 0(t0); nop; nop; nop; nop

main:
  li   t0, 0xFFFF0800
  csrw mie, t0
  csrsi mstatus, 8

  // 1: fast interrupt 5 -> cause 21
  RAISE(1 << 5)
  CHECK(1, s8, 1)
  CHECK(2, s10, 0x80000015)

  // 3: fast 3 and fast 7 together -> lower index wins (cause 19)
  RAISE((1 << 3) | (1 << 7))
  CHECK(3, s10, 0x80000013)

  // 4: external + fast 0 -> external wins (cause 11)
  RAISE((1 << 16) | 1)
  CHECK(4, s10, 0x8000000b)
  CHECK(5, s8, 3)

  // 6: interrupt raised right before a chain of MUL/DIV/REM
  li   a0, 1000000
  li   a1, 7
  li   t0, IRQREG
  li   t1, 1 << 2
  sw   t1, 0(t0)
  div  a2, a0, a1
  div  a3, a0, a1
  rem  a4, a0, a1
  mul  a5, a0, a1
  divu a6, a0, a1
  CHECK(6, a2, 142857)
  CHECK(7, a3, 142857)
  CHECK(8, a4, 1)
  CHECK(9, a5, 7000000)
  CHECK(10, a6, 142857)
  CHECK(11, s10, 0x80000012)
  CHECK(12, s8, 4)

  // 13: a masked fast interrupt is visible in mip but not taken
  csrw mie, zero
  RAISE(1 << 9)
  CHECK(13, s8, 4)
  csrr a0, mip
  li   t1, 1 << 25
  and  a0, a0, t1
  CHECK(14, a0, 1 << 25)
  // enabling it now takes it immediately
  csrw mie, t1
  nop
  nop
  CHECK(15, s8, 5)
  CHECK(16, s10, 0x80000019)

  // 17: mstatus.MPIE / MIE handling across the trap (handler ran with MIE = 0)
  csrr a0, mstatus
  andi a1, a0, 0x8
  CHECK(17, a1, 0x8)                // mret restored MIE
  li   t1, 0x1800
  and  a1, a0, t1
  CHECK(18, a1, 0x1800)             // MPP is fixed to M

  csrci mstatus, 8
  j    pass
