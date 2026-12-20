# 기존 riscv_mpw 코어 분석과 재설계 내용

분석 대상은 [jypark1257/riscv_mpw](https://github.com/jypark1257/riscv_mpw)의 `rtl/core/*`, `rtl/core_top.sv`, `rtl/bus/*`입니다. 이 문서는 **코어**를 다시 설계한 이유와 무엇이 달라졌는지 정리합니다. PIM/DMA/버스는 별도로 재설계할 예정이라 문제점만 간단히 적었습니다.

## 1. 기존 구조 요약

- 4단(IF / ID / EX / WB) RV32IMC 코어입니다. load/store는 EX에서 SRAM 주소를 내고 WB에서 데이터를 받습니다.
- `core_top`에는 코어, PIM DMA(v2), `sys_bus`(주소 디코더 + `bus_arbiter`), IMEM/DMEM/PIM 버퍼 SRAM, UART, SPI slave가 들어 있습니다.
- PIM은 custom-0 opcode(`0001011`)로 코어 파이프라인에 직접 들어가 있고, DMA 엔진을 구동합니다.

## 2. 코어의 문제점

### 2.1 기능 버그 (스펙 위반)

| 문제 | 위치 | 영향 |
|---|---|---|
| JALR 타깃의 bit0을 지우지 않음 | `branch_unit.sv` | 홀수 타깃이면 잘못 점프 |
| FPGA 경로 REM/REMU ÷0 결과가 0 | `muldiv_unit.sv` | 스펙상 피제수를 돌려줘야 함 |
| 코어가 `gnt_dmem_i`를 무시 | `core.sv` | DMA/SPI가 버스를 잡고 있을 때 load/store가 조용히 깨짐 |
| mul/div 대기 중에도 WB 레지스터가 매 사이클 갱신 | `core.sv` | 같은 rd에 중간값을 여러 번 씀(타이밍이 우연히 맞아 동작) |
| funct7/funct3를 검증하지 않음 | `decoder.sv`, `alu_control_unit.sv` | 잘못된 명령이 ADD 등으로 실행됨 |
| 압축 명령 `illegal_instr_o`를 연결하지 않음 | `core_id_stage.sv` | 잘못된 RVC 명령도 실행됨 |
| CSR, 예외, 인터럽트, ECALL/EBREAK/MRET, FENCE.I, 카운터 없음 | — | 펌웨어·RTOS를 돌릴 수 없고 rv32mi 테스트도 불가 |

### 2.2 구조 문제

- **RVC fetch 방식**: PC를 매 사이클 +2 하고 `valid_q`로 32비트 명령의 윗 halfword를 버립니다. 그래서 **32비트 명령마다 2사이클(CPI ≥ 2)**이 걸립니다. 이를 받치려고 IMEM을 8비트 SRAM 4개와 lane별 주소 +1 회로로 만들어 unaligned read를 지원했습니다. `pc_curr == RESET_PC` 같은 특수 처리도 들어 있습니다.
- **임계 경로**: SRAM Q → load 정렬·부호 확장 → WB 포워딩 → ALU → branch 판정 → IMEM 주소(`instr_addr_o = branch_taken ? pc_branch : pc_curr`)가 모두 한 사이클의 조합 경로입니다.
- **분기 판정이 ALU에 묶임**: ALU의 zero 플래그를 다시 해석해서 분기 여부를 정합니다.
- **PIM이 파이프라인에 박혀 있음**: `OPCODE_PIM` 특수 처리가 decoder, forwarding, imm 생성기, stall 로직(`dma_stall`) 곳곳에 퍼져 있습니다.
- **stall 제어가 꼬여 있음**: `pc_write`는 ID의 `muldiv_en`과 `ex_valid_pc`로, ID stall은 `ex_valid`로 제어됩니다. 서로 다른 신호를 사이클 단위로 맞춰 둔 구조라 깨지기 쉽습니다.
- **DesignWare 의존**: `DW02_mult_3_stage`와 `DW_div_pipe`가 레포에 없어서(.gitignore) 오픈소스 시뮬레이터로 돌릴 수 없습니다. FPGA 경로는 33비트 조합 나눗셈기라 회로가 매우 큽니다.

### 2.3 SoC·검증 쪽 (재설계 때 참고)

- **버스**: `bus_arbiter`는 grant를 1사이클 늦게 주는데, 코어는 이를 기다리지 않습니다.
- **리셋**: 버스 리셋이 `rv_rst_ni || spi_rst_ni`라서 두 리셋이 모두 걸려야 버스가 리셋됩니다.
- **PIM 쪽 정리 안 된 부분**: DMA v1/v2가 함께 남아 있고, PIM 버퍼 1은 주석 처리되어 있습니다. `pim.h` 주석은 32 KB라고 하는데 실제로는 16 KB입니다.
- **테스트**: `test_asm.py` 5,918줄이 거의 복사·붙여넣기입니다. 비트 단위로 SRAM을 초기화하고, 레포에 없는 SRAM 모델에 의존합니다. README는 존재하지 않는 `sim/test_core.py`를 안내합니다.

## 3. 재설계에서 바뀐 점

| 항목 | 기존 | rv32-core |
|---|---|---|
| 파이프라인 | 4단, 메모리 출력 → ALU 직결 | 5단, 포워딩은 파이프라인 레지스터에서만 |
| RVC fetch | +2 PC, 32비트 명령 CPI ≥ 2, 바이트 SRAM 4개 필요 | 프리페치 버퍼 + 정렬기, 32/16비트 모두 CPI ≈ 1, 일반 32비트 SRAM |
| 분기 | EX에서 판정, 예측 없음 | BTFN 정적 예측(ID), EX에서 판정, 전용 비교기 |
| ISA | RV32IMC (검증 없음) | RV32IMC + Zicsr + Zifencei, 잘못된 인코딩은 전부 illegal 예외 |
| 특권 | 없음 | M-mode, 정밀 예외, 인터럽트(외부/타이머/SW/fast 16), WFI |
| MUL/DIV | DesignWare 3단 / FPGA 조합 | 자체 구현: 곱셈 2사이클, 나눗셈 34사이클 반복형 |
| 메모리 인터페이스 | 하나의 버스 + 무시된 grant | ITCM/DTCM 전용 포트 + AHB3-Lite 마스터/슬레이브 |
| PIM | 코어 안 custom 명령 | 코어에서 분리. AHB 메모리 맵 장치로 붙일 수 있음 |
| 검증 | cocotb 수동 테스트 | riscv-tests 자동 회귀 313개, 두 시뮬레이터, 4가지 메모리 구성 |

## 4. PIM 재설계 시 연결 방법 (제안)

- PIM 컨트롤러와 DMA를 AHB3-Lite 슬레이브(제어 레지스터)이자 마스터(데이터 이동)로 설계합니다.
  - 제어: 코어의 AHB 마스터 포트로 레지스터에 씁니다(예: `0x4000_0000`대).
  - 데이터: DMA가 코어의 **AHB 슬레이브 포트**로 DTCM을 직접 읽고 씁니다. 코어가 우선이고, DMA는 wait state로 기다립니다.
  - 완료 알림: `irq_fast_i[n]`로 인터럽트를 겁니다.
- 이렇게 하면 코어 파이프라인을 손대지 않고 PIM 명령 세트와 DMA를 독립적으로 바꿀 수 있습니다.
