/* Copyright 2026 Jiyong Park
 * SPDX-License-Identifier: Apache-2.0
 *
 * Test link script: code in ITCM, tohost at the start of DTCM,
 * .data/.bss in XRAM. */
OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY
{
  ITCM (rwx) : ORIGIN = 0x00000000, LENGTH = 32K
  DTCM (rw)  : ORIGIN = 0x20000000, LENGTH = 32K
  XRAM (rw)  : ORIGIN = 0x60000000, LENGTH = 64K
}

SECTIONS
{
  .tohost : { *(.tohost) } > DTCM
  .text.init : { *(.text.init) } > ITCM
  .text : { *(.text) *(.text.*) } > ITCM
  .data : ALIGN(16) { *(.data) *(.data.*) *(.sdata) *(.sdata.*) *(.rodata) *(.rodata.*) } > XRAM
  .bss : ALIGN(16) { *(.bss) *(.bss.*) *(.sbss) *(.sbss.*) *(COMMON) } > XRAM
  _end = .;
}
