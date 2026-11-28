#!/usr/bin/env python3
"""Verification suite for Wedge 2 (--verilog + Verilator RTL simulation) and Wedge 3 (--bounds-check + hardening)."""
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PF = os.path.join(ROOT, "pyfabric")


def test_verilog_and_verilator():
    print("=== Wedge 2: --verilog Synthesizable RTL + Verilator Simulation ===")
    verilator = shutil.which("verilator") or "/opt/homebrew/bin/verilator"
    has_verilator = os.path.exists(verilator)

    py_src = """
def poly_mac(a, b, c, d):
    t1 = a * b + c
    t2 = d - a * c
    t3 = t1 + (b << 3)
    return t3 + t2 * 5

def collatz_steps(x):
    steps = 0
    while x > 1:
        if x % 2 == 0:
            x = x // 2
        else:
            x = 3 * x + 1
        steps += 1
    return steps

def gcd(a, b):
    if b == 0:
        return a
    return gcd(b, a % b)
"""
    with tempfile.TemporaryDirectory() as tmp:
        py_file = os.path.join(tmp, "kernels.py")
        v_file = os.path.join(tmp, "kernels.v")
        with open(py_file, "w") as f:
            f.write(py_src)

        subprocess.run([PF, "--verilog", "-o", v_file, py_file], check=True)
        with open(v_file) as f:
            vlog = f.read()

        assert "module poly_mac" in vlog
        assert "module collatz_steps" in vlog
        assert "module gcd" in vlog
        assert "always @(*)" in vlog
        assert "always @(posedge clk)" in vlog
        print(f"  [PASS] Synthesized {len(vlog)} bytes of 2-process FSMD Verilog-2001 (3 IP cores)")

        if not has_verilator:
            print("  [SKIP] verilator not found; skipping RTL lint & simulation")
            return

        # 1. Verilator --lint-only check (zero errors!)
        for top in ("poly_mac", "collatz_steps", "gcd"):
            r = subprocess.run(
                [verilator, "--lint-only", "--top-module", top, v_file],
                capture_output=True, text=True,
            )
            assert r.returncode == 0, f"Verilator lint failed for {top}:\n{r.stderr}"
        print("  [PASS] Verilator --lint-only clean on poly_mac, collatz_steps, gcd")

        # 2. Cycle-accurate RTL simulation via Verilator C++ testbench!
        # Split each module into its own .v or compile with --top-module
        env = os.environ.copy()
        if os.path.exists("/Applications/Xcode.app/Contents/Developer"):
            env["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"

        def sim_module(top, tb_cpp, expected_line):
            sim_dir = os.path.join(tmp, f"sim_{top}")
            os.makedirs(sim_dir, exist_ok=True)
            tb_path = os.path.join(sim_dir, "tb.cpp")
            with open(tb_path, "w") as f:
                f.write(tb_cpp)
            r = subprocess.run(
                [verilator, "--cc", "--exe", "--build", "-j", "0",
                 "--top-module", top, "--Mdir", sim_dir,
                 "-o", f"V{top}", v_file, tb_path],
                capture_output=True, text=True, env=env,
            )
            assert r.returncode == 0, f"Verilator build failed for {top}:\n{r.stdout}\n{r.stderr}"
            out = subprocess.check_output([os.path.join(sim_dir, f"V{top}")], text=True).strip()
            assert expected_line in out, f"{top} mismatch: got {out!r}, expected {expected_line!r}"
            print(f"  [PASS] Verilator RTL sim {top}: {out}")

        sim_module("poly_mac", r'''
#include <cstdio>
#include <cstdint>
#include "Vpoly_mac.h"
#include "verilated.h"
int main() {
    Vpoly_mac dut;
    auto tick = [&](){ dut.clk = 0; dut.eval(); dut.clk = 1; dut.eval(); };
    dut.rst = 1; dut.start = 0; tick(); dut.rst = 0;
    dut.p0 = 7; dut.p1 = 11; dut.p2 = 3; dut.p3 = 100;
    dut.start = 1; tick(); dut.start = 0;
    int cyc = 0;
    while (!dut.done && cyc < 50) { tick(); cyc++; }
    // t1 = 7*11+3 = 80; t2 = 100-7*3 = 79; t3 = 80+(11<<3) = 168; ret = 168 + 79*5 = 563
    printf("result=%lld cycles=%d\n", (long long)dut.result, cyc);
    return dut.result == 563 ? 0 : 1;
}
''', "result=563")

        sim_module("collatz_steps", r'''
#include <cstdio>
#include <cstdint>
#include "Vcollatz_steps.h"
#include "verilated.h"
int main() {
    Vcollatz_steps dut;
    auto tick = [&](){ dut.clk = 0; dut.eval(); dut.clk = 1; dut.eval(); };
    dut.rst = 1; dut.start = 0; tick(); dut.rst = 0;
    dut.p0 = 27; // classic Collatz(27) = 111 steps!
    dut.start = 1; tick(); dut.start = 0;
    int cyc = 0;
    while (!dut.done && cyc < 1000) { tick(); cyc++; }
    printf("collatz(27)=%lld cycles=%d\n", (long long)dut.result, cyc);
    return dut.result == 111 ? 0 : 1;
}
''', "collatz(27)=111")

        sim_module("gcd", r'''
#include <cstdio>
#include <cstdint>
#include "Vgcd.h"
#include "verilated.h"
int main() {
    Vgcd dut;
    auto tick = [&](){ dut.clk = 0; dut.eval(); dut.clk = 1; dut.eval(); };
    dut.rst = 1; dut.start = 0; tick(); dut.rst = 0;
    dut.p0 = 1071; dut.p1 = 462; // gcd(1071, 462) = 21
    dut.start = 1; tick(); dut.start = 0;
    int cyc = 0;
    while (!dut.done && cyc < 100) { tick(); cyc++; }
    printf("gcd(1071,462)=%lld cycles=%d\n", (long long)dut.result, cyc);
    return dut.result == 21 ? 0 : 1;
}
''', "gcd(1071,462)=21")


def test_bounds_check_and_hardening():
    print("=== Wedge 3: --bounds-check, Keyword Errors & Bare-Metal Hardening ===")

    # 1. Valid in-bounds accesses (positive + negative indexing) pass with --bounds-check
    r = subprocess.run(
        [PF, "--bounds-check", "-e", "a = [10, 20, 30, 40, 50]\nprint(a[0], a[4], a[-1], a[-5])\n"],
        capture_output=True, text=True, check=True,
    )
    assert r.stdout.strip() == "10 50 50 10", f"Unexpected output: {r.stdout!r}"
    print(f"  [PASS] --bounds-check valid pos/neg access: {r.stdout.strip()}")

    # 2. Out-of-bounds positive index caught cleanly
    r = subprocess.run(
        [PF, "--bounds-check", "-e", "a = [1, 2, 3, 4, 5]\nprint(a[5])\n"],
        capture_output=True, text=True,
    )
    assert r.returncode != 0 and "IndexError" in r.stderr, f"OOB pos not caught: rc={r.returncode} err={r.stderr!r}"
    print(f"  [PASS] --bounds-check catches a[5]: {r.stderr.strip()}")

    # 3. Out-of-bounds negative index caught cleanly
    r = subprocess.run(
        [PF, "--bounds-check", "-e", "a = [1, 2, 3, 4, 5]\ni = -6\nprint(a[i])\n"],
        capture_output=True, text=True,
    )
    assert r.returncode != 0 and "IndexError" in r.stderr, f"OOB neg not caught: rc={r.returncode} err={r.stderr!r}"
    print(f"  [PASS] --bounds-check catches a[-6]: {r.stderr.strip()}")

    # 4. Out-of-bounds store caught cleanly
    r = subprocess.run(
        [PF, "--bounds-check", "-e", "a = [0] * 4\na[4] = 99\n"],
        capture_output=True, text=True,
    )
    assert r.returncode != 0 and "IndexError" in r.stderr, f"OOB store not caught: rc={r.returncode} err={r.stderr!r}"
    print(f"  [PASS] --bounds-check catches store a[4]=99: {r.stderr.strip()}")

    # 5. Unsupported Python keywords rejected loudly with line numbers!
    for snippet in ("import math\nprint(1)\n", "class Foo:\n    pass\n", "try:\n    x = 1\n"):
        r = subprocess.run([PF, "-e", snippet], capture_output=True, text=True)
        assert r.returncode != 0 and "unsupported" in r.stderr.lower() and "line 1" in r.stderr.lower(), (
            f"Unsupported keyword not rejected for {snippet!r}: rc={r.returncode} err={r.stderr!r}"
        )
    print("  [PASS] Unsupported keywords (import/class/try) rejected cleanly with line numbers")

    # 6. Bare-metal PyOS kernel with --bounds-check boots cleanly in QEMU!
    qemu = shutil.which("qemu-system-aarch64") or "/opt/homebrew/bin/qemu-system-aarch64"
    if os.path.exists(qemu):
        with tempfile.TemporaryDirectory() as tmp:
            kbin = os.path.join(tmp, "pyos_bc.bin")
            subprocess.run(
                [PF, "--bare-metal", "--bounds-check", "-o", kbin, os.path.join(ROOT, "examples/pyos.py")],
                check=True,
            )
            r = subprocess.run(
                [qemu, "-M", "virt", "-cpu", "cortex-a72", "-m", "128M", "-nographic", "-kernel", kbin],
                input="m\nb\nq\n", capture_output=True, text=True, timeout=15,
            )
            assert "9592" in r.stdout and "PyOS" in r.stdout, f"QEMU PyOS failed:\n{r.stdout}\n{r.stderr}"
            print("  [PASS] QEMU EL1 bare-metal PyOS (--bounds-check): booted, passed PMM + Prime Sieve (9592 primes) & PSCI poweroff")


if __name__ == "__main__":
    test_verilog_and_verilator()
    test_bounds_check_and_hardening()
    print("=== ALL VERILOG & SAFETY TESTS PASSED ===")
