// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// Minimal environment for the directed tests in tests/custom.
//
// Register conventions (do not use them in test bodies):
//   gp  : current test number (TESTNUM)
//   t5, t6 : clobbered by the trap handler / CHECK
//   s6  : vector slot recorded by the vectored trap table
//   s7  : recovery address for the next exception (0: skip the instruction)
//   s8  : number of traps taken
//   s9  : last mtval, s10: last mcause, s11: last mepc

#define TESTNUM gp
#define TOHOST  0x20000000
#define TIMER   0xE0000000
#define MSIP     (TIMER + 0x0000)
#define MTIMECMP (TIMER + 0x4000)
#define MTIME    (TIMER + 0xBFF8)
#define PRESCALE (TIMER + 0xC000)
#define IRQREG  0x40000000
#define BUSERR  0x50000000

// CHECK n, reg, value : fail with test number n unless reg == value
#define CHECK(n, reg, val) li TESTNUM, n; li t6, val; bne reg, t6, fail
// CHECKR n, reg, reg2 : fail with test number n unless reg == reg2
#define CHECKR(n, reg, reg2) li TESTNUM, n; bne reg, reg2, fail

  .section .text.init, "ax"
  .globl _start
_start:
  la   t0, trap_handler
  csrw mtvec, t0
  li   s6, 0
  li   s7, 0
  li   s8, 0
  li   s9, 0
  li   s10, 0
  li   s11, 0
  li   TESTNUM, 0
  j    main

  .align 2
trap_handler:
  csrr s10, mcause
  csrr s11, mepc
  csrr s9, mtval
  addi s8, s8, 1
  bltz s10, 2f
  // exception: resume at s7 if set, else skip the faulting instruction
  beqz s7, 1f
  csrw mepc, s7
  li   s7, 0
  mret
1:
  lhu  t6, 0(s11)
  andi t6, t6, 3
  li   t5, 3
  bne  t6, t5, 3f
  addi t6, s11, 4
  j    4f
3:
  addi t6, s11, 2
4:
  csrw mepc, t6
  mret
2:
  // interrupt: silence every source, then return
  li   t6, MSIP
  sw   zero, 0(t6)
  li   t5, -1
  li   t6, MTIMECMP
  sw   t5, 0(t6)
  sw   t5, 4(t6)
  li   t6, IRQREG
  sw   zero, 0(t6)
  mret

pass:
  li   t0, TOHOST
  li   t1, 1
  sw   t1, 0(t0)
1:
  j    1b

fail:
  li   t0, TOHOST
  slli t1, TESTNUM, 1
  ori  t1, t1, 1
  sw   t1, 0(t0)
1:
  j    1b
