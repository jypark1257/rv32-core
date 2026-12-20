// Copyright 2026 Jiyong Park
// SPDX-License-Identifier: Apache-2.0
//
// Synchronous exceptions: AHB bus errors (precise), timer access faults,
// instruction access fault (fetch outside ITCM), ecall/ebreak/c.ebreak,
// illegal instructions and CSR accesses, misaligned load/store.

#include "custom_env.h"

main:
  // 1: AHB load error is precise: rd unchanged, younger store not executed
  la   t1, scratch
  sw   zero, 0(t1)
  li   t0, BUSERR
  li   t2, 0x55
  li   a0, 7
  la   s7, 1f
  lw   a0, 0(t0)
  sw   t2, 0(t1)
  j    fail
1:
  CHECK(1, s10, 5)
  CHECK(2, s9, BUSERR)
  CHECK(3, a0, 7)
  lw   a1, 0(t1)
  CHECK(4, a1, 0)

  // 5: AHB store error
  la   s7, 1f
  sw   t2, 4(t0)
  j    fail
1:
  CHECK(5, s10, 7)
  CHECK(6, s9, BUSERR + 4)

  // 7: timer region: byte access and unmapped offset are access faults
  li   t0, TIMER
  lb   a0, 0(t0)
  CHECK(7, s10, 5)
  CHECK(8, s9, TIMER)
  li   t0, TIMER + 0x1000
  sw   zero, 0(t0)
  CHECK(9, s10, 7)
  CHECK(10, s9, TIMER + 0x1000)

  // 11: fetch outside the ITCM -> instruction access fault
  li   t0, 0x20000100
  la   s7, 1f
  jalr t0
  j    fail
1:
  CHECK(11, s10, 1)
  CHECK(12, s9, 0x20000100)
  CHECK(13, s11, 0x20000100)

  // 14: ecall / ebreak / c.ebreak
  ecall
  CHECK(14, s10, 11)
  .option push
  .option norvc
1:
  ebreak
  .option pop
  CHECK(15, s10, 3)
  la   t0, 1b
  CHECKR(16, s9, t0)
  .option push
  .option rvc
1:
  c.ebreak
  .option pop
  CHECK(17, s10, 3)
  la   t0, 1b
  CHECKR(18, s11, t0)

  // 19: illegal instructions
  .half 0x0000                      // all-zero 16-bit pattern
  CHECK(19, s10, 2)
  CHECK(20, s9, 0)
  csrw mvendorid, zero              // write to a read-only CSR
  CHECK(21, s10, 2)
  CHECK(22, s9, 0xF1101073)
  csrr a0, 0x7C0                    // unimplemented CSR
  CHECK(23, s10, 2)
  .word 0x02000033 | (1 << 30)      // OP with reserved funct7
  CHECK(24, s10, 2)

  // 25: misaligned accesses
  la   t0, scratch
  lw   a0, 1(t0)
  CHECK(25, s10, 4)
  addi t1, t0, 1
  CHECKR(26, s9, t1)
  sh   a0, 3(t0)
  CHECK(27, s10, 6)
  CHECK(28, s8, 14)

  // 29: AHB RAM access works (byte write, word read)
  li   t0, 0x60000000
  li   t1, 0x11223344
  sw   t1, 0(t0)
  li   t1, 0xAA
  sb   t1, 2(t0)
  lw   a0, 0(t0)
  CHECK(29, a0, 0x11AA3344)
  lhu  a0, 2(t0)
  CHECK(30, a0, 0x11AA)
  lb   a0, 2(t0)
  CHECK(31, a0, -86)

  j    pass

  .data
  .align 4
scratch:
  .word 0, 0, 0, 0
