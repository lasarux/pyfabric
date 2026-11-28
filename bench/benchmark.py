#!/usr/bin/env python3
"""Head-to-head benchmark: PyFabric (pure ARM64 FPGA compiler) vs CPython 3.15."""
import os
import re
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PYFABRIC = os.path.join(ROOT, "pyfabric")

BENCHMARKS = [
    (
        "fib(35) [IP Core Recursion]",
        """
def fib(n):
    if n <= 1:
        return n
    return fib(n - 1) + fib(n - 2)

print(fib(35))
""",
    ),
    (
        "Prime Sieve N=1,000,000 [BRAM Array]",
        """
n = 1000000
is_prime = [1] * (n + 1)
is_prime[0] = 0
is_prime[1] = 0
p = 2
while p * p <= n:
    if is_prime[p] == 1:
        m = p * p
        while m <= n:
            is_prime[m] = 0
            m += p
    p += 1

count = 0
for i in range(n + 1):
    count += is_prime[i]
print(count)
""",
    ),
    (
        "DSP MAC Loop 10M iters [MADD + Flip-Flop]",
        """
acc = 0
for i in range(10000000):
    acc = acc + i * 3 + 1
print(acc)
""",
    ),
    (
        "Branchless Collatz 1..100,000 [MUX + ASR + MADD]",
        """
total_steps = 0
for start in range(1, 100001):
    x = start
    while x != 1:
        if x % 2 == 0:
            x = x // 2
        else:
            x = 3 * x + 1
        total_steps += 1
print(total_steps)
""",
    ),
    (
        "Fixed-Point Mandelbrot 240x160 [Loops + DSP]",
        """
def mandel_iter(cx, cy, max_iter):
    zx = 0
    zy = 0
    for i in range(max_iter):
        zx2 = (zx * zx) // 1024
        zy2 = (zy * zy) // 1024
        if zx2 + zy2 > 4096:
            return i
        zy = (2 * zx * zy) // 1024 + cy
        zx = zx2 - zy2 + cx
    return max_iter

checksum = 0
for py in range(-80, 80):
    cy = py * 16
    for px in range(-120, 120):
        cx = px * 16
        checksum += mandel_iter(cx, cy, 64)
print(checksum)
""",
    ),
]


def run_bench():
    print(f"PyFabric binary: {os.path.getsize(PYFABRIC):,} bytes")
    print(f"Reference Python: {sys.version.split()[0]}\n")
    hdr = f"{'Benchmark':<48} | {'Compile':>9} | {'PyFabric':>10} | {'CPython':>10} | {'Speedup':>9}"
    print(hdr)
    print("-" * len(hdr))

    with tempfile.TemporaryDirectory() as td:
        for name, code in BENCHMARKS:
            path = os.path.join(td, "bench.py")
            with open(path, "w") as f:
                f.write(code.lstrip())

            # Run PyFabric with --stats
            t0 = time.perf_counter()
            pf = subprocess.run([PYFABRIC, "--stats", path], capture_output=True, text=True)
            pf_wall_ms = (time.perf_counter() - t0) * 1000.0
            assert pf.returncode == 0, f"PyFabric failed on {name}: {pf.stderr}"
            pf_lines = pf.stdout.strip().splitlines()
            pf_result = pf_lines[0].strip()

            m_comp = re.search(r"Compile time\s*:\s*(\d+)\s*us", pf.stdout)
            m_exec = re.search(r"Execute time\s*:\s*(\d+)\s*us", pf.stdout)
            comp_us = int(m_comp.group(1)) if m_comp else 0
            exec_ms = (int(m_exec.group(1)) / 1000.0) if m_exec else pf_wall_ms

            # Run CPython
            t0 = time.perf_counter()
            cp = subprocess.run([sys.executable, path], capture_output=True, text=True)
            cp_ms = (time.perf_counter() - t0) * 1000.0
            assert cp.returncode == 0, f"CPython failed on {name}: {cp.stderr}"
            cp_result = cp.stdout.strip().splitlines()[0].strip()

            assert pf_result == cp_result, f"Mismatch on {name}: {pf_result} != {cp_result}"
            speedup = cp_ms / max(exec_ms, 0.001)

            print(
                f"{name:<48} | {comp_us:>6} us | {exec_ms:>7.2f} ms | {cp_ms:>7.2f} ms | {speedup:>7.1f}x"
            )


if __name__ == "__main__":
    run_bench()
