# rv32-core

ASIC(MPW) 타깃의 32비트 RISC-V 코어입니다. [riscv_mpw](https://github.com/jypark1257/riscv_mpw) SoC의 코어를 처음부터 다시 설계했습니다.

- **ISA**: RV32IMC + Zicsr + Zifencei, M-mode only
- **파이프라인**: 5단 in-order (IF / ID / EX / MEM / WB), BTFN 정적 분기 예측
- **메모리**: ITCM 32 KiB + DTCM 32 KiB (SRAM은 코어 밖, 1사이클 동기 포트)
- **버스**: AHB3-Lite 마스터(데이터) 1개 + AHB3-Lite 슬레이브(외부에서 TCM 접근) 1개
- **인터럽트**: 외부 / 타이머 / 소프트웨어 + fast IRQ 16개, direct·vectored `mtvec`
- **타이머**: CLINT 호환 `mtime`/`mtimecmp`/`msip` 내장 (프리스케일러 포함)
- **기타**: WFI 시 `core_sleep_o`, `mcycle`/`minstret`/`mcountinhibit`, misaligned 접근은 예외
- 벤더 IP(DesignWare 등) 없이 순수 SystemVerilog. Verilator, Icarus Verilog, Yosys에서 모두 동작합니다.

자세한 설계는 [docs/architecture.md](docs/architecture.md)에 있습니다.
기존 설계를 분석하고 무엇을 바꿨는지는 [docs/riscv_mpw_analysis.md](docs/riscv_mpw_analysis.md)에 정리했습니다.

## 블록 다이어그램

```mermaid
flowchart LR
  subgraph TOP[rv32_core_top]
    subgraph CORE[rv32_core]
      IF[IF<br/>fetch + RVC aligner] --> ID[ID<br/>decode / RF / BTFN]
      ID --> EX[EX<br/>ALU / branch / CSR<br/>MUL·DIV / LSU issue]
      EX --> MEM[MEM<br/>load align / AHB master]
      MEM --> WB[WB]
    end
    ARBI[ITCM arbiter<br/>LSU > fetch > slave]
    ARBD[DTCM arbiter<br/>LSU > slave]
    SLV[AHB slave<br/>TCM access]
    TMR[timer<br/>mtime / mtimecmp / msip]
    IF --> ARBI
    EX --> ARBI
    EX --> ARBD
    EX --> TMR
    SLV --> ARBI
    SLV --> ARBD
  end
  ARBI <--> ITCM[(ITCM SRAM<br/>32 KiB)]
  ARBD <--> DTCM[(DTCM SRAM<br/>32 KiB)]
  MEM <--> AHBM{{AHB3-Lite master}}
  AHBS{{AHB3-Lite slave}} <--> SLV
```

## 메모리 맵 (기본값, 전부 파라미터)

| 주소 | 크기 | 대상 |
|---|---|---|
| `0x0000_0000` | 32 KiB | ITCM (리셋 PC, 명령 fetch 가능, load/store 가능) |
| `0x2000_0000` | 32 KiB | DTCM (load/store 전용, fetch 시 instruction access fault) |
| `0xE000_0000` | 64 KiB | 내장 타이머 (`msip` +0x0, `mtimecmp` +0x4000, `mtime` +0xBFF8, prescaler +0xC000) |
| 그 외 | | AHB3-Lite 마스터 |

## 성능 (마이크로벤치마크, ITCM 실행)

| 루프 본문 | 사이클/반복 | 비고 |
|---|---|---|
| 32비트 ALU 명령 6개 + 루프 | 9.0 (명령 8개) | CPI ≈ 1, taken 분기 예측 시 1사이클 |
| 16비트(RVC) ALU 명령 6개 + 루프 | 9.0 (명령 8개) | 압축 명령도 1 IPC |
| `mul` 2개 + 루프 | 7.0 | MUL 2사이클 |
| `div` 1개 + 루프 | 38.0 | DIV 34사이클 |

- load-use 종속은 1사이클 stall이 생깁니다.
- 분기 예측이 틀리면(EX에서 판정) 2사이클 손실입니다.
- AHB 접근은 wait state가 없어도 최소 3사이클(address phase + data phase + 1)이 걸립니다.

## 디렉터리

```
rtl/        합성 대상 RTL (rtl.f 파일 목록)
tb/         테스트벤치 (SRAM 모델, AHB 메모리/IRQ 모델, AHB 슬레이브 BFM)
tests/      riscv-tests (submodule), 직접 작성한 테스트(custom), 링커 스크립트
scripts/    elf2hex.py, run_tests.py
syn/        Yosys 범용 합성 스크립트
docs/       설계 문서
```

## 빠른 시작

필요한 도구는 다음과 같습니다.

- Verilator ≥ 5.0 또는 Icarus Verilog ≥ 12
- Python 3
- RISC-V GCC (`riscv-none-elf-gcc`, `riscv64-unknown-elf-gcc` 중 하나를 PATH에 두거나 `RISCV_PREFIX`로 지정)
- (선택) Yosys

```sh
git clone --recursive https://github.com/jypark1257/rv32-core.git
cd rv32-core

make lint            # verilator -Wall lint (경고 0개)
make test            # Verilator로 전체 회귀 테스트
make test-iverilog   # Icarus Verilog로 전체 회귀 테스트
make synth           # Yosys 범용 합성 (면적 추정)

# 일부만 실행
python3 scripts/run_tests.py --config itcm-c --test rv32um -v

# 한 테스트를 명령어 트레이스와 함께 실행
build/verilator/Vtb_top +ITCM_HEX=build/tests/itcm-c/rv32ui-add.itcm.hex \
                        +DTCM_HEX=build/tests/itcm-c/rv32ui-add.dtcm.hex +TRACE
```

## 검증 현황

`make test` / `make test-iverilog` 모두 **313/313 통과**합니다.

| 구성 | 내용 | 테스트 수 |
|---|---|---|
| `itcm-c` | 코드·데이터 ITCM, RVC 사용 (rv32ui/um/uc/mi) | 66 |
| `itcm-noc` | 코드·데이터 ITCM, RVC 미사용 | 65 |
| `dtcm` | 데이터 DTCM, 실행 중 AHB 슬레이브로 ITCM 백그라운드 읽기 (경합) | 65 |
| `ahb` | 데이터를 AHB RAM에 둠, 랜덤 wait state 0–3 | 65 |
| `loader` | fetch 정지 상태에서 AHB 슬레이브로 프로그램 적재 후 실행 | 49 |
| `custom` | 인터럽트/타이머/WFI/버스 에러/fetch fault 등 직접 작성한 테스트 | 3 |

제외한 테스트는 다음 두 개입니다(설계상 의도).

- `rv32ui-ma_data`: 하드웨어 misaligned 접근을 요구하는데, 이 코어는 예외를 냅니다.
- `rv32mi-pmpaddr`: PMP 엔트리가 1개 이상 있어야 하는데, PMP는 구현하지 않았습니다(PMP CSR은 0 고정).

## 라이선스

Apache License 2.0 — [LICENSE](LICENSE)
