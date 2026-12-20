// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// Built-in timer: time CSR, timer interrupt + WFI, software interrupt in
// vectored mode, WFI wake-up with interrupts globally disabled, prescaler.

#include "custom_env.h"

main:
  // 1: the time CSR mirrors the memory-mapped mtime
  li   t0, MTIME
  lw   a0, 0(t0)
  rdtime a1
  sub  a2, a1, a0
  li   TESTNUM, 1
  bltz a2, fail
  li   t6, 20
  bgeu a2, t6, fail

  // 2: timer interrupt wakes the core from WFI (mtimecmp = mtime + 200)
  li   t0, MTIME
  lw   a0, 0(t0)
  addi a0, a0, 200
  li   t0, MTIMECMP
  sw   zero, 4(t0)
  sw   a0, 0(t0)
  li   t0, 0x80
  csrw mie, t0
  csrsi mstatus, 8
  wfi
  csrci mstatus, 8
  CHECK(2, s8, 1)
  CHECK(3, s10, 0x80000007)
  li   t0, MTIME
  lw   a1, 0(t0)
  li   TESTNUM, 4
  bltu a1, a0, fail                 // woke up no earlier than mtimecmp

  // 5: software interrupt, vectored mode -> slot 3
  la   t0, vec_table
  ori  t0, t0, 1
  csrw mtvec, t0
  li   t0, 0x8
  csrw mie, t0
  csrsi mstatus, 8
  li   t0, MSIP
  li   t1, 1
  sw   t1, 0(t0)
  nop
  nop
  nop
  csrci mstatus, 8
  CHECK(5, s8, 2)
  CHECK(6, s10, 0x80000003)
  CHECK(7, s6, 3)
  la   t0, trap_handler
  csrw mtvec, t0

  // 8: WFI with mstatus.MIE = 0 resumes without trapping when (mip & mie) != 0
  li   t0, MSIP
  li   t1, 1
  sw   t1, 0(t0)
  wfi
  CHECK(8, s8, 2)
  csrr a0, mip
  andi a0, a0, 0x8
  CHECK(9, a0, 0x8)
  li   t0, MSIP
  sw   zero, 0(t0)
  csrr a0, mip
  andi a0, a0, 0x8
  CHECK(10, a0, 0)

  // 11: prescaler = 9 -> mtime advances once every 10 cycles
  li   t0, PRESCALE
  li   t1, 9
  sw   t1, 0(t0)
  lw   t2, 0(t0)
  CHECK(11, t2, 9)
  li   t0, MTIME
  lw   a0, 0(t0)
  rdcycle a1
  li   t1, 300
1:
  addi t1, t1, -1
  bnez t1, 1b
  lw   a2, 0(t0)
  rdcycle a3
  sub  a0, a2, a0                   // mtime delta
  sub  a1, a3, a1                   // cycle delta
  li   t1, 10
  mul  a0, a0, t1
  sub  a2, a1, a0                   // cycles - 10 * ticks, expected in [-10, 20]
  li   TESTNUM, 12
  li   t6, -10
  blt  a2, t6, fail
  li   t6, 20
  bgt  a2, t6, fail

  // 13: mtimecmp register read back
  li   t0, MTIMECMP
  li   t1, 0x12345678
  sw   t1, 4(t0)
  lw   t2, 4(t0)
  CHECK(13, t2, 0x12345678)
  li   t1, -1
  sw   t1, 4(t0)

  j    pass

  // vector table: every slot records its index in s6
  .align 6
vec_table:
  .option push
  .option norvc
  .irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  j    vec_\n
  .endr
  .option pop
  .irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
vec_\n:
  li   s6, \n
  j    trap_handler
  .endr
