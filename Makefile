# Copyright 2026 Jiyong Park
# SPDX-License-Identifier: Apache-2.0

RTL      := $(shell cat rtl/rtl.f)
TB       := tb/tb_sram.sv tb/tb_ahb_mem.sv tb/tb_top.sv
BUILD    := build
JOBS     ?= $(shell nproc)

VERILATOR_FLAGS := +incdir+rtl --binary --timing --timescale 1ns/1ps -j $(JOBS) -Wno-fatal -Wno-lint -Wno-style \
                   --top-module tb_top -Mdir $(BUILD)/verilator -o Vtb_top

.PHONY: all lint sim-verilator sim-iverilog test test-iverilog synth clean

all: test

## Verilator lint of the synthesizable RTL (warnings are errors)
lint:
	verilator --lint-only -Wall +incdir+rtl --top-module rv32_core_top $(RTL)

$(BUILD)/verilator/Vtb_top: $(RTL) $(TB)
	@mkdir -p $(BUILD)/verilator
	verilator $(VERILATOR_FLAGS) $(RTL) $(TB)

$(BUILD)/iverilog/tb.vvp: $(RTL) $(TB)
	@mkdir -p $(BUILD)/iverilog
	iverilog -g2012 -I rtl -s tb_top -o $@ $(RTL) $(TB)

sim-verilator: $(BUILD)/verilator/Vtb_top
sim-iverilog: $(BUILD)/iverilog/tb.vvp

## Full regression with Verilator (riscv-tests + custom tests, all configurations)
test: sim-verilator
	python3 scripts/run_tests.py --sim verilator -j $(JOBS)

## Full regression with Icarus Verilog
test-iverilog: sim-iverilog
	python3 scripts/run_tests.py --sim iverilog -j $(JOBS)

## Yosys generic synthesis (area estimate, checks synthesizability)
synth:
	@mkdir -p $(BUILD)/syn
	yosys -q -l $(BUILD)/syn/yosys.log -s syn/synth.ys
	@grep -A40 "=== rv32_core_top ===" $(BUILD)/syn/yosys.log | head -60 || true

clean:
	rm -rf $(BUILD)
