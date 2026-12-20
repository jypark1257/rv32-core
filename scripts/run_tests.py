#!/usr/bin/env python3
# Copyright 2026 Jiyong Park
# SPDX-License-Identifier: Apache-2.0
"""Build and run the rv32-core regression (riscv-tests + custom tests).

    run_tests.py [--sim verilator|iverilog] [--config NAME ...] [--test SUBSTR] [-j N] [-v]

Each configuration selects a link script (where .data/.bss live), the
-march string used to assemble the tests and extra testbench plusargs.
"""
import argparse
import concurrent.futures as cf
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RT = ROOT / "tests" / "riscv-tests"
BUILD = ROOT / "build"

MARCH_C = "rv32imc_zicsr_zifencei"
MARCH_NOC = "rv32im_zicsr_zifencei"

# tests that cannot pass by design (see docs)
EXCLUDE = {
    "rv32ui": {"ma_data"},    # needs hardware misaligned access; this core traps instead
    "rv32mi": {"pmpaddr"},    # needs at least one PMP entry; PMP is not implemented
}

CONFIGS = {
    # name:      link   march      suites                                  plusargs       extra excludes
    "itcm-c":   ("itcm", MARCH_C,   ["rv32ui", "rv32um", "rv32uc", "rv32mi"], [],              set()),
    "itcm-noc": ("itcm", MARCH_NOC, ["rv32ui", "rv32um", "rv32mi"],           [],              set()),
    "dtcm":     ("dtcm", MARCH_C,   ["rv32ui", "rv32um", "rv32uc", "rv32mi"], ["+SLV_TRAFFIC"], {"fence_i"}),
    "ahb":      ("ahb",  MARCH_C,   ["rv32ui", "rv32um", "rv32uc", "rv32mi"], ["+AHB_WAIT=3"],  {"fence_i"}),
    "loader":   ("dtcm", MARCH_C,   ["rv32ui", "rv32um"],                     ["+LOADER"],      {"fence_i"}),
    "custom":   ("itcm", MARCH_C,   ["custom"],                               ["+AHB_WAIT=2"],  set()),
}


def find_tool(name):
    path = shutil.which(name)
    if path:
        return path
    xpack = Path.home() / ".local/opt/xpack-riscv-none-elf-gcc-15.2.0-1/bin" / name
    if xpack.exists():
        return str(xpack)
    sys.exit(f"cannot find {name}; set PATH to a RISC-V toolchain")


def gcc():
    prefix = os.environ.get("RISCV_PREFIX")
    if prefix:
        return prefix + "gcc"
    for cand in ("riscv-none-elf-gcc", "riscv64-unknown-elf-gcc", "riscv32-unknown-elf-gcc"):
        if shutil.which(cand):
            return cand
    return find_tool("riscv-none-elf-gcc")


def test_sources(suite):
    if suite == "custom":
        return sorted((ROOT / "tests" / "custom").glob("*.S"))
    makefrag = (RT / "isa" / suite / "Makefrag").read_text()
    names = []
    collecting = False
    for line in makefrag.splitlines():
        if line.startswith(f"{suite}_sc_tests"):
            collecting = True
            line = line.split("=", 1)[1]
        if collecting:
            names += line.replace("\\", " ").split()
            if not line.rstrip().endswith("\\"):
                break
    return [RT / "isa" / suite / f"{n}.S" for n in names]


def build_test(cc, src, suite, link, march, outdir):
    outdir.mkdir(parents=True, exist_ok=True)
    elf = outdir / f"{suite}-{src.stem}.elf"
    cmd = [cc, f"-march={march}", "-mabi=ilp32", "-static", "-mcmodel=medany",
           "-fvisibility=hidden", "-nostdlib", "-nostartfiles",
           f"-I{RT / 'env' / 'p'}", f"-I{RT / 'isa' / 'macros' / 'scalar'}",
           f"-I{ROOT / 'tests' / 'custom'}",
           "-T", str(ROOT / "tests" / "link" / f"{link}.ld"), str(src), "-o", str(elf)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        return None, r.stderr
    prefix = outdir / f"{suite}-{src.stem}"
    for old in outdir.glob(f"{prefix.name}.*.hex"):
        old.unlink()
    subprocess.run([sys.executable, str(ROOT / "scripts" / "elf2hex.py"), str(elf), str(prefix)],
                   check=True)
    return prefix, ""


def run_sim(sim, prefix, plusargs, verbose):
    args = []
    for region, arg in (("itcm", "ITCM_HEX"), ("dtcm", "DTCM_HEX"), ("ahb", "AHB_HEX")):
        hexf = Path(f"{prefix}.{region}.hex")
        if hexf.exists():
            args.append(f"+{arg}={hexf}")
    args += plusargs
    if sim == "verilator":
        cmd = [str(BUILD / "verilator" / "Vtb_top")] + args
    else:
        cmd = ["vvp", "-n", str(BUILD / "iverilog" / "tb.vvp")] + args
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
    out = r.stdout + r.stderr
    ok = "[TB] PASS" in out
    summary = next((l for l in out.splitlines() if l.startswith("[TB] PASS") or l.startswith("[TB] FAIL")),
                   "[TB] no result")
    if verbose or not ok:
        summary += "\n" + "\n".join("      " + l for l in out.splitlines()[-15:])
    return ok, summary


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog"])
    ap.add_argument("--config", nargs="*", default=list(CONFIGS))
    ap.add_argument("--test", default="")
    ap.add_argument("-j", type=int, default=os.cpu_count())
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()

    cc = gcc()
    jobs = []
    for cfg in a.config:
        link, march, suites, plusargs, extra_excl = CONFIGS[cfg]
        for suite in suites:
            for src in test_sources(suite):
                if src.stem in EXCLUDE.get(suite, set()) | extra_excl:
                    continue
                name = f"{suite}-{src.stem}"
                if a.test and a.test not in name:
                    continue
                jobs.append((cfg, suite, src, link, march, plusargs))

    def work(job):
        cfg, suite, src, link, march, plusargs = job
        prefix, err = build_test(cc, src, suite, link, march, BUILD / "tests" / cfg)
        if prefix is None:
            return cfg, f"{suite}-{src.stem}", False, "[BUILD] FAIL\n" + err
        ok, summary = run_sim(a.sim, prefix, plusargs, a.v)
        return cfg, f"{suite}-{src.stem}", ok, summary

    results = []
    with cf.ThreadPoolExecutor(max_workers=a.j) as ex:
        for cfg, name, ok, summary in ex.map(work, jobs):
            results.append((cfg, name, ok))
            print(f"{'PASS' if ok else 'FAIL'}  {cfg:9s} {name:28s} {summary if (a.v or not ok) else ''}".rstrip())

    failed = [r for r in results if not r[2]]
    print(f"\n{len(results) - len(failed)}/{len(results)} passed ({a.sim})")
    for cfg in a.config:
        n = sum(1 for r in results if r[0] == cfg)
        p = sum(1 for r in results if r[0] == cfg and r[2])
        print(f"  {cfg:9s} {p}/{n}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
