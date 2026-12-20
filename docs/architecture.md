# rv32-core 설계 문서

## 1. 개요

| 항목 | 내용 |
|---|---|
| ISA | RV32IMC, Zicsr, Zifencei (`misa` = `0x4000_1104`) |
| 특권 모드 | M-mode only (`mstatus.MPP` = 3 고정) |
| 파이프라인 | 5단 in-order: IF / ID / EX / MEM / WB |
| 분기 예측 | BTFN 정적 예측 (ID에서 backward 분기·JAL을 taken으로 처리) |
| 곱셈/나눗셈 | 곱셈 2사이클(33×33 곱셈기), 나눗셈 34사이클(radix-2 반복형) |
| 메모리 | ITCM / DTCM (외부 SRAM 포트), 그 외 영역은 AHB3-Lite |
| 인터럽트 | MEI, MSI, MTI, fast IRQ 16개 (`mie`/`mip` [31:16]) |
| 리셋 | 비동기 assert, active-low `rst_ni`. de-assert 동기화는 SoC 쪽 책임. 레지스터 파일은 리셋하지 않음 |
| 디버그 | 미구현. 후크로 `fetch_enable_i` 제공 |

### 파일 구성

| 파일 | 내용 |
|---|---|
| `rtl/rv32_core_top.sv` | 최상위: 코어, TCM 중재, AHB 슬레이브, 타이머 |
| `rtl/rv32_core.sv` | 5단 파이프라인, 해저드·포워딩, 트랩 커밋, AHB 마스터 |
| `rtl/rv32_fetch.sv` | ITCM 프리페치 버퍼(halfword 6개) + RVC 정렬기 |
| `rtl/rv32_decoder.sv` | 32비트/압축 명령 디코드, illegal 판정, CSR 존재 여부 판정 |
| `rtl/rv32_cdecoder.sv` | RV32C → 32비트 확장 |
| `rtl/rv32_alu.sv` | ALU |
| `rtl/rv32_muldiv.sv` | MUL/DIV |
| `rtl/rv32_csr.sv` | CSR, 트랩 진입/복귀, 인터럽트 선택 |
| `rtl/rv32_regfile.sv` | 31×32 플립플롭 레지스터 파일 (2R1W, write-through) |
| `rtl/rv32_timer.sv` | CLINT 호환 타이머 |
| `rtl/rv32_ahb_tcm_slave.sv` | AHB3-Lite 슬레이브 → TCM |
| `rtl/rv32_defs.svh` | 공통 상수 (각 모듈 안에서 include) |

## 2. 파라미터 (`rv32_core_top`)

| 파라미터 | 기본값 | 설명 |
|---|---|---|
| `ITCM_BASE` / `ITCM_SIZE` | `0x0000_0000` / 32 KiB | 2의 거듭제곱 크기, 크기 정렬 |
| `DTCM_BASE` / `DTCM_SIZE` | `0x2000_0000` / 32 KiB | 〃 |
| `TIMER_BASE` | `0xE000_0000` | 64 KiB 정렬 |
| `RESET_PC` | `ITCM_BASE` | 리셋 후 첫 fetch 주소 |
| `MTVEC_RESET` | `ITCM_BASE` | `mtvec` 리셋값 |
| `HART_ID` | 0 | `mhartid` |
| `TIMER_PRESCALE` | 0 | `mtime`이 (N+1) 클럭마다 1 증가 (런타임 변경 가능) |

## 3. 포트

### 3.1 클럭·제어·인터럽트

| 포트 | 방향 | 설명 |
|---|---|---|
| `clk_i` | in | 단일 클럭 |
| `rst_ni` | in | active-low, 비동기 assert / 동기 de-assert |
| `fetch_enable_i` | in | 0이면 새 명령을 fetch하지 않음 (프로그램 적재용 후크) |
| `irq_external_i` | in | `mip.MEIP` (레벨, `clk_i` 동기) |
| `irq_fast_i[15:0]` | in | `mip[31:16]` (레벨, `clk_i` 동기) |
| `core_sleep_o` | out | WFI로 대기 중이며 파이프라인이 비어 있음 (클럭 게이팅 힌트) |

### 3.2 TCM SRAM 포트 (`itcm_*`, `dtcm_*`)

| 신호 | 설명 |
|---|---|
| `req_o` | 이번 사이클 접근 |
| `we_o` | 1 = 쓰기(`be_o`로 바이트 선택), 0 = 읽기 |
| `be_o[3:0]` | 바이트 쓰기 enable |
| `addr_o[AW-1:0]` | **워드** 주소 (32 KiB → 13비트) |
| `wdata_o[31:0]` | 쓰기 데이터 |
| `rdata_i[31:0]` | 직전 읽기 요청의 데이터. 다음 읽기 전까지 유지되어야 함 |

타이밍은 다음과 같습니다.

```
clk      __/‾‾\__/‾‾\__/‾‾\__
req      ‾‾‾‾‾‾‾‾\_______
addr     <  A  >
rdata             < M[A] >
```

기존 `sram_4096w_32b` 매크로(CEN/GWEN/WEN active-low)에 연결하는 예입니다. 32 KiB라서 4096 워드 매크로 2개를 `addr[12]`로 선택합니다.

```systemverilog
assign CEN0  = ~(itcm_req & ~itcm_addr[12]);
assign CEN1  = ~(itcm_req &  itcm_addr[12]);
assign GWEN  = ~itcm_we;                    // 전역 쓰기 enable (active-low)
assign WEN   = ~(itcm_be & {4{itcm_we}});   // 바이트 쓰기 enable (active-low)
assign A     = itcm_addr[11:0];
// rdata: 직전 요청의 addr[12]를 플롭에 저장해 Q0/Q1 중 선택
```

### 3.3 AHB3-Lite 마스터 (`m_*`)

TCM과 타이머 영역 밖의 모든 load/store가 이 포트로 나갑니다. 명령 fetch는 나가지 않습니다(ITCM 전용).

- 단일 전송만 사용합니다: `HBURST=SINGLE`, `HTRANS`는 NONSEQ와 IDLE만, `HMASTLOCK=0`, `HPROT=4'b0011`.
- 전송을 겹치지 않습니다(pipelining 없음). 한 전송이 끝난 뒤에 다음 address phase를 시작합니다.
- 바이트/하프워드 쓰기 데이터는 모든 레인에 복제해서 내보냅니다(AHB 레인 규칙 만족).
- `HRESP=ERROR`를 받으면 load/store access fault(cause 5/7)로 처리하고, `mtval`에 주소를 넣습니다.

### 3.4 AHB3-Lite 슬레이브 (`s_*`)

외부 마스터(SPI 로더, DMA 등)가 ITCM/DTCM을 읽고 쓰는 포트입니다.

- 주소는 코어와 같은 메모리 맵을 씁니다(`ITCM_BASE…`, `DTCM_BASE…`). 그 밖의 주소나 `HSIZE` > word는 2사이클 ERROR 응답입니다.
- 쓰기는 data phase에서 메모리가 비면 바로 완료합니다(경합이 없으면 wait 0).
- 읽기는 data phase에서 요청하고 다음 사이클에 응답합니다(경합이 없으면 wait 1).
- 우선순위는 ITCM이 LSU > fetch > 슬레이브, DTCM이 LSU > 슬레이브입니다. 코어가 쓰는 동안 슬레이브는 `HREADYOUT=0`으로 기다립니다.
- 코어가 ITCM에서 쉬지 않고 fetch하면 ITCM 슬레이브 접근이 늦어질 수 있습니다. 실제로는 프리페치 버퍼가 차면 fetch가 쉬므로 진행됩니다(`dtcm` 회귀 구성에서 확인). 대량 적재는 `fetch_enable_i=0` 상태에서 하는 것을 권장합니다.

## 4. 파이프라인

```
 IF            ID                 EX                          MEM                 WB
 fetch ──▶ IF/ID ──▶ decode ──▶ ID/EX ──▶ ALU/branch/AGU ──▶ EX/MEM ──▶ load align ──▶ MEM/WB ──▶ RF
 (ITCM)         RF read           CSR, MUL/DIV                AHB master
                BTFN redirect     TCM/timer issue, trap 커밋
```

### 4.1 IF: fetch 유닛

- ITCM에서 정렬된 32비트 워드를 읽어 halfword 6개짜리 버퍼에 쌓고, 16/32비트 명령으로 정렬해 내보냅니다. 32비트 명령, 압축 명령, 둘이 섞인 코드 모두 1 IPC를 유지합니다.
- 응답 워드는 같은 사이클에 정렬기로 바로 전달(bypass)됩니다. 그래서 redirect 후 2사이클이면 ID에 새 명령이 들어옵니다.
- ITCM 범위 밖 주소를 fetch하면 메모리 요청 대신 *instruction access fault* 의사 명령을 만듭니다. `mtval`은 오류가 난 halfword 주소입니다.
- LSU가 ITCM을 쓰는 사이클에는 fetch 요청이 거절되고(`gnt=0`), 다음 사이클에 다시 시도합니다.

### 4.2 ID

- 디코드, illegal 판정, CSR 존재 여부와 읽기 전용 CSR 쓰기 판정을 합니다.
- 레지스터 파일을 읽습니다. WB 쓰기는 write-through로 같은 사이클에 보입니다.
- **load-use interlock**: EX의 load 결과를 쓰는 명령이면 ID에서 1사이클 대기합니다.
- **BTFN**: JAL과 offset이 음수인 조건 분기를 taken으로 예측하고 ID에서 바로 fetch를 redirect합니다(손실 1사이클).

### 4.3 EX (커밋 지점)

- 포워딩은 EX/MEM과 MEM/WB **레지스터에서만** 합니다. 메모리 출력이 ALU로 바로 가는 경로가 없어서 임계 경로가 짧습니다.
- 분기 판정은 ALU와 분리된 비교기로 합니다. 예측이 틀렸거나 JALR(`target & ~1`), MRET, FENCE.I이면 redirect합니다(손실 2사이클).
- AGU(`rs1 + imm`)로 영역(ITCM/DTCM/타이머/AHB)을 판정하고 misaligned를 검사합니다. TCM 접근은 명령이 EX를 떠나는(커밋하는) 사이클에만 SRAM에 요청합니다.
- CSR 읽기/쓰기, MRET, WFI, 트랩/인터럽트 진입이 모두 여기서 일어납니다.
- MUL/DIV는 EX에 머물면서 계산합니다(곱셈 +1, 나눗셈 +33 사이클).

### 4.4 MEM

- TCM load 데이터(EX에서 요청 → 이번 사이클 `rdata`)를 정렬하고 부호 확장합니다.
- AHB 전송: address phase → data phase. 끝날 때까지 MEM이 멈춥니다.

### 4.5 WB

- 레지스터 파일에 씁니다.

### 4.6 정밀 예외(precise exception) 보장

모든 예외는 EX에서 결정됩니다. 예외가 아닌 명령이 EX를 떠나면 커밋된 것으로 봅니다. 예외는 AHB 버스 에러 하나뿐이고, 이것은 MEM에서 납니다. 그래서 **MEM에 AHB 전송이 있는 동안에는 EX를 멈춥니다.** 이 덕분에 버스 에러가 나도 뒤따르는 명령의 부작용(TCM store, CSR 쓰기 등)이 생기지 않습니다. `custom-exceptions` 테스트 1번에서 확인합니다.

### 4.7 `minstret`

- 일반 명령은 EX를 떠날 때 셉니다.
- AHB load/store는 MEM에서 에러 없이 끝날 때 셉니다.
- `minstret`/`minstreth`에 쓰는 명령 자체는 세지 않습니다(riscv-tests `instret_overflow`).

## 5. 예외와 인터럽트

### 5.1 예외 (`mcause`, `mtval`)

| cause | 이름 | `mtval` |
|---|---|---|
| 1 | instruction access fault (ITCM 밖 fetch) | 오류 주소 |
| 2 | illegal instruction | 명령어 비트 (압축 명령은 16비트) |
| 3 | breakpoint (`ebreak`, `c.ebreak`) | pc |
| 4 / 6 | load / store address misaligned | 주소 |
| 5 / 7 | load / store access fault (AHB ERROR, 타이머 영역 잘못된 접근) | 주소 |
| 11 | ecall from M-mode | 0 |

같은 명령에서 여러 예외가 나면 fetch fault > illegal > ebreak/ecall > misaligned > access fault 순입니다. 정렬된 분기 타깃만 생기므로(C 확장) instruction-address-misaligned는 발생하지 않습니다.

### 5.2 인터럽트

- 조건: `mstatus.MIE && (mip & mie) != 0`. EX에 있는 명령 대신 트랩을 받고, 그 명령의 pc가 `mepc`가 됩니다.
- 우선순위: **MEI(11) > MSI(3) > MTI(7) > fast 16 > … > fast 31**.
- `mtvec.MODE=1`(vectored)이면 인터럽트는 `BASE + 4×cause`로 갑니다.
- 나눗셈이 진행 중이거나 MEM에 AHB 전송이 있으면, 그것이 끝난 다음 명령에서 받습니다.
- **WFI**: `(mip & mie) != 0`이 될 때까지 EX에서 멈추고, 파이프라인이 비면 `core_sleep_o=1`입니다. `mstatus.MIE`와 상관없이 깨어나며, 인터럽트 트랩은 WFI 다음 명령에서 받습니다(스펙 권장 동작).

## 6. CSR

| 주소 | 이름 | 비고 |
|---|---|---|
| 0x300 | `mstatus` | MIE, MPIE 쓰기 가능. MPP=3 고정 |
| 0x301 | `misa` | `0x4000_1104` 읽기 전용(쓰기 무시) |
| 0x304 | `mie` | 비트 3, 7, 11, 16–31 |
| 0x305 | `mtvec` | BASE[31:2], MODE[0] (direct/vectored) |
| 0x310 | `mstatush` | 0 |
| 0x320 | `mcountinhibit` | CY(0), IR(2) |
| 0x340–0x343 | `mscratch`, `mepc`, `mcause`, `mtval` | |
| 0x344 | `mip` | 읽기 전용 (입력 핀 / 타이머 상태를 그대로 반영) |
| 0x3A0–0x3EF | `pmpcfg*`, `pmpaddr*` | 0 고정 (PMP 엔트리 0개) |
| 0x323–0x33F | `mhpmevent3–31` | 0 고정 |
| 0x7A0–0x7A3 | `tselect`, `tdata1–3` | 0 고정 (트리거 없음) |
| 0xB00/0xB80, 0xB02/0xB82 | `mcycle(h)`, `minstret(h)` | 64비트 |
| 0xB03–0xB1F, 0xB83–0xB9F | `mhpmcounter3–31(h)` | 0 고정 |
| 0xC00–0xC02, 0xC80–0xC82 | `cycle`, `time`, `instret` (+h) | 읽기 전용 (`time`은 내장 타이머) |
| 0xF11–0xF15 | `mvendorid`, `marchid`, `mimpid`, `mhartid`, `mconfigptr` | 읽기 전용 |

목록에 없는 CSR에 접근하거나 읽기 전용 CSR(주소[11:10]=11)에 쓰면 illegal instruction입니다.

## 7. 내장 타이머 (`TIMER_BASE` + offset)

| offset | 레지스터 | 설명 |
|---|---|---|
| 0x0000 | `msip` | [0] → `mip.MSIP` |
| 0x4000 / 0x4004 | `mtimecmp` lo / hi | 리셋값 전부 1. `mtime >= mtimecmp`면 `mip.MTIP` |
| 0xBFF8 / 0xBFFC | `mtime` lo / hi | 쓰기 가능 |
| 0xC000 | `prescale` | `mtime`이 (prescale+1) 클럭마다 1 증가 |

워드 접근만 허용합니다. 바이트/하프워드 접근이나 정의되지 않은 offset은 access fault입니다. CLINT와 offset이 같아서 기존 RISC-V 소프트웨어(FreeRTOS 등)의 타이머 코드를 그대로 쓸 수 있습니다.

## 8. 검증

`make test`(Verilator)와 `make test-iverilog`(Icarus)로 같은 회귀 테스트를 돌립니다. 테스트벤치(`tb/tb_top.sv`) 구성은 다음과 같습니다.

- `tb_sram`: TCM 동작 모델
- `tb_ahb_mem`: 코어 AHB 마스터에 붙는 슬레이브 모델. 랜덤 wait state(`+AHB_WAIT=n`), RAM(`0x6000_0000`), IRQ 레지스터(`0x4000_0000`), 콘솔(`0x4000_0004`)이 있고, 나머지 주소는 ERROR입니다.
- AHB 슬레이브 BFM: `+LOADER`(프로그램 적재 후 읽어서 확인), `+SLV_TRAFFIC`(실행 중 ITCM 랜덤 읽기로 경합 검증)
- pass/fail: `tohost`(DTCM 0번 워드)에 1을 쓰면 PASS

| 구성 | 링크 | 내용 |
|---|---|---|
| `itcm-c` / `itcm-noc` | 코드·데이터 ITCM | rv32ui/um/(uc)/mi, RVC 사용 / 미사용 |
| `dtcm` | 데이터 DTCM | + AHB 슬레이브 백그라운드 읽기 |
| `ahb` | 데이터 AHB RAM | + 랜덤 wait state 0–3 |
| `loader` | 데이터 DTCM | AHB 슬레이브로 적재한 뒤 실행 |
| `custom` | ITCM | `timer.S`, `fast_irq.S`, `exceptions.S` |

## 9. 한계와 다음 단계

- **디버그**: RISC-V Debug Spec(JTAG/DM)은 아직 없습니다. 지금은 `fetch_enable_i`와 AHB 슬레이브로 적재·검사합니다.
- **PMP, U-mode**: 미구현입니다.
- **AHB 마스터**: 단일 전송만 합니다(버스트, pipelining 없음).
- **ITCM 슬레이브 접근 기아**: 코어 우선 정책이라 이론적으로 가능합니다(4.1, 3.4 참고).
- **검증 범위**: riscv-tests와 직접 작성한 테스트만 돌렸습니다. Spike와 대조하는 랜덤 명령 테스트(RVFI/riscv-dv)는 앞으로 할 일입니다.
