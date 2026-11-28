#!/usr/bin/env python3
"""Head-to-head benchmark: PyFabric vs C (clang -O0/-O2/-O3) vs C++ (clang++ -O3) vs CPython."""
import os
import re
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PYFABRIC = os.path.join(ROOT, "pyfabric")

C_TIMER_HEADER = r"""
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static inline uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}
"""

CPP_TIMER_HEADER = r"""
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <vector>

static inline uint64_t now_ns() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}
"""

BENCHMARKS = [
    {
        "name": "fib(35) [Recursion]",
        "py": """
def fib(n):
    if n <= 1:
        return n
    return fib(n - 1) + fib(n - 2)

print(fib(35))
""",
        "c": C_TIMER_HEADER
        + r"""
static int64_t fib(int64_t n) {
    if (n <= 1) return n;
    return fib(n - 1) + fib(n - 2);
}
int main(void) {
    uint64_t t0 = now_ns();
    int64_t r = fib(35);
    uint64_t t1 = now_ns();
    printf("%lld\n", (long long)r);
    fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
        "cpp": CPP_TIMER_HEADER
        + r"""
static int64_t fib(int64_t n) {
    if (n <= 1) return n;
    return fib(n - 1) + fib(n - 2);
}
int main() {
    uint64_t t0 = now_ns();
    int64_t r = fib(35);
    uint64_t t1 = now_ns();
    std::printf("%lld\n", (long long)r);
    std::fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
    },
    {
        "name": "Prime Sieve N=1M [int64 array]",
        "py": """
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
        "c": C_TIMER_HEADER
        + r"""
int main(void) {
    uint64_t t0 = now_ns();
    int64_t n = 1000000;
    int64_t *is_prime = (int64_t *)malloc((size_t)(n + 1) * sizeof(int64_t));
    for (int64_t i = 0; i <= n; i++) is_prime[i] = 1;
    is_prime[0] = 0;
    is_prime[1] = 0;
    for (int64_t p = 2; p * p <= n; p++) {
        if (is_prime[p] == 1) {
            for (int64_t m = p * p; m <= n; m += p) is_prime[m] = 0;
        }
    }
    int64_t count = 0;
    for (int64_t i = 0; i <= n; i++) count += is_prime[i];
    uint64_t t1 = now_ns();
    free(is_prime);
    printf("%lld\n", (long long)count);
    fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
        "cpp": CPP_TIMER_HEADER
        + r"""
int main() {
    uint64_t t0 = now_ns();
    int64_t n = 1000000;
    std::vector<int64_t> is_prime((size_t)(n + 1), 1);
    is_prime[0] = 0;
    is_prime[1] = 0;
    for (int64_t p = 2; p * p <= n; p++) {
        if (is_prime[p] == 1) {
            for (int64_t m = p * p; m <= n; m += p) is_prime[m] = 0;
        }
    }
    int64_t count = 0;
    for (int64_t i = 0; i <= n; i++) count += is_prime[i];
    uint64_t t1 = now_ns();
    std::printf("%lld\n", (long long)count);
    std::fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
    },
    {
        "name": "DSP MAC Loop 10M [volatile sink]",
        "py": """
acc = 0
for i in range(10000000):
    acc = acc + i * 3 + 1
print(acc)
""",
        # Prevent closed-form algebraic collapse in C/C++ so loop execution itself is measured
        "c": C_TIMER_HEADER
        + r"""
static __attribute__((noinline)) int64_t run_mac(int64_t n) {
    int64_t acc = 0;
    for (int64_t i = 0; i < n; i++) {
        acc = acc + i * 3 + 1;
        __asm__ volatile("" : "+r"(acc));
    }
    return acc;
}
int main(void) {
    volatile int64_t n = 10000000;
    uint64_t t0 = now_ns();
    int64_t r = run_mac(n);
    uint64_t t1 = now_ns();
    printf("%lld\n", (long long)r);
    fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
        "cpp": CPP_TIMER_HEADER
        + r"""
static __attribute__((noinline)) int64_t run_mac(int64_t n) {
    int64_t acc = 0;
    for (int64_t i = 0; i < n; i++) {
        acc = acc + i * 3 + 1;
        asm volatile("" : "+r"(acc));
    }
    return acc;
}
int main() {
    volatile int64_t n = 10000000;
    uint64_t t0 = now_ns();
    int64_t r = run_mac(n);
    uint64_t t1 = now_ns();
    std::printf("%lld\n", (long long)r);
    std::fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
    },
    {
        "name": "Collatz 1..100,000 [Branchless MUX]",
        "py": """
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
        "c": C_TIMER_HEADER
        + r"""
int main(void) {
    uint64_t t0 = now_ns();
    int64_t total_steps = 0;
    for (int64_t start = 1; start <= 100000; start++) {
        int64_t x = start;
        while (x != 1) {
            if ((x & 1) == 0) x = x >> 1;
            else x = 3 * x + 1;
            total_steps++;
        }
    }
    uint64_t t1 = now_ns();
    printf("%lld\n", (long long)total_steps);
    fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
        "cpp": CPP_TIMER_HEADER
        + r"""
int main() {
    uint64_t t0 = now_ns();
    int64_t total_steps = 0;
    for (int64_t start = 1; start <= 100000; start++) {
        int64_t x = start;
        while (x != 1) {
            x = ((x & 1) == 0) ? (x >> 1) : (3 * x + 1);
            total_steps++;
        }
    }
    uint64_t t1 = now_ns();
    std::printf("%lld\n", (long long)total_steps);
    std::fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
    },
    {
        "name": "Mandelbrot 240x160 [Fixed-Point]",
        "py": """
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
        "c": C_TIMER_HEADER
        + r"""
static int64_t mandel_iter(int64_t cx, int64_t cy, int64_t max_iter) {
    int64_t zx = 0, zy = 0;
    for (int64_t i = 0; i < max_iter; i++) {
        int64_t zx2 = (zx * zx) >> 10;
        int64_t zy2 = (zy * zy) >> 10;
        if (zx2 + zy2 > 4096) return i;
        zy = ((2 * zx * zy) >> 10) + cy;
        zx = zx2 - zy2 + cx;
    }
    return max_iter;
}
int main(void) {
    uint64_t t0 = now_ns();
    int64_t checksum = 0;
    for (int64_t py = -80; py < 80; py++) {
        int64_t cy = py * 16;
        for (int64_t px = -120; px < 120; px++) {
            int64_t cx = px * 16;
            checksum += mandel_iter(cx, cy, 64);
        }
    }
    uint64_t t1 = now_ns();
    printf("%lld\n", (long long)checksum);
    fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
        "cpp": CPP_TIMER_HEADER
        + r"""
static int64_t mandel_iter(int64_t cx, int64_t cy, int64_t max_iter) {
    int64_t zx = 0, zy = 0;
    for (int64_t i = 0; i < max_iter; i++) {
        int64_t zx2 = (zx * zx) >> 10;
        int64_t zy2 = (zy * zy) >> 10;
        if (zx2 + zy2 > 4096) return i;
        zy = ((2 * zx * zy) >> 10) + cy;
        zx = zx2 - zy2 + cx;
    }
    return max_iter;
}
int main() {
    uint64_t t0 = now_ns();
    int64_t checksum = 0;
    for (int64_t py = -80; py < 80; py++) {
        int64_t cy = py * 16;
        for (int64_t px = -120; px < 120; px++) {
            int64_t cx = px * 16;
            checksum += mandel_iter(cx, cy, 64);
        }
    }
    uint64_t t1 = now_ns();
    std::printf("%lld\n", (long long)checksum);
    std::fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
""",
    },
]


def resolve_toolchain():
    xc_bin = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin"
    sdk = "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    if os.path.exists(os.path.join(xc_bin, "clang")) and os.path.exists(sdk):
        return (
            os.path.join(xc_bin, "clang"),
            os.path.join(xc_bin, "clang++"),
            ["-isysroot", sdk],
        )
    return "clang", "clang++", []


def compile_c(compiler, flags, src_path, bin_path):
    tc0 = time.perf_counter()
    subprocess.run([compiler, *flags, src_path, "-o", bin_path], check=True)
    return (time.perf_counter() - tc0) * 1000.0


def exec_c_once(bin_path):
    r = subprocess.run([bin_path], capture_output=True, text=True, check=True)
    out_val = r.stdout.strip()
    m = re.search(r"EXEC_US=(\d+)", r.stderr)
    return int(m.group(1)) / 1000.0, out_val


def exec_pyfabric_once(py_path):
    r = subprocess.run([PYFABRIC, "--stats", py_path], capture_output=True, text=True, check=True)
    out_val = r.stdout.strip().splitlines()[0].strip()
    mc = re.search(r"Compile time\s*:\s*(\d+)\s*us", r.stdout)
    me = re.search(r"Execute time\s*:\s*(\d+)\s*us", r.stdout)
    return int(mc.group(1)), int(me.group(1)) / 1000.0, out_val


def main():
    hdr = (
        f"{'Benchmark':<34} | {'PyFabric':>9} | {'C -O0':>9} | {'C -O2':>9} | "
        f"{'C -O3':>9} | {'C++ -O3':>9} | {'PF/C-O3':>8} | {'PF/C-O0':>12}"
    )
    print("=== Pure Execution Time (2 warmup + 11 interleaved runs, median ms) ===")
    print(hdr)
    print("-" * len(hdr))

    cc, cxx, sys_flags = resolve_toolchain()
    comp_rows = []
    with tempfile.TemporaryDirectory() as td:
        for b in BENCHMARKS:
            py_p = os.path.join(td, "b.py")
            c_p = os.path.join(td, "b.c")
            cpp_p = os.path.join(td, "b.cpp")
            b0, b2, b3, bcpp = (
                os.path.join(td, "c0"),
                os.path.join(td, "c2"),
                os.path.join(td, "c3"),
                os.path.join(td, "cpp3"),
            )
            with open(py_p, "w") as f:
                f.write(b["py"].lstrip())
            with open(c_p, "w") as f:
                f.write(b["c"].lstrip())
            with open(cpp_p, "w") as f:
                f.write(b["cpp"].lstrip())

            c0_comp = compile_c(cc, [*sys_flags, "-O0"], c_p, b0)
            c2_comp = compile_c(cc, [*sys_flags, "-O2"], c_p, b2)
            c3_comp = compile_c(cc, [*sys_flags, "-O3"], c_p, b3)
            cpp3_comp = compile_c(cxx, [*sys_flags, "-O3", "-std=c++17"], cpp_p, bcpp)

            pf_cs, pf_s, c0_s, c2_s, c3_s, cpp3_s = [], [], [], [], [], []
            for run in range(13):  # 2 warmup + 11 interleaved measured runs
                pf_cu, t_pf, pf_out = exec_pyfabric_once(py_p)
                t_c0, c0_out = exec_c_once(b0)
                t_c2, c2_out = exec_c_once(b2)
                t_c3, c3_out = exec_c_once(b3)
                t_cpp3, cpp3_out = exec_c_once(bcpp)
                if run == 0:
                    assert pf_out == c0_out == c2_out == c3_out == cpp3_out, (
                        f"Output mismatch on {b['name']}: {pf_out} vs {c3_out}"
                    )
                if run >= 2:
                    pf_cs.append(pf_cu)
                    pf_s.append(t_pf)
                    c0_s.append(t_c0)
                    c2_s.append(t_c2)
                    c3_s.append(t_c3)
                    cpp3_s.append(t_cpp3)

            pf_comp_us = int(statistics.median(pf_cs))
            pf_ms = statistics.median(pf_s)
            c0_ms = statistics.median(c0_s)
            c2_ms = statistics.median(c2_s)
            c3_ms = statistics.median(c3_s)
            cpp3_ms = statistics.median(cpp3_s)

            ratio_o3 = pf_ms / max(c3_ms, 0.001)
            ratio_o0 = c0_ms / max(pf_ms, 0.001)
            print(
                f"{b['name']:<34} | {pf_ms:>6.2f} ms | {c0_ms:>6.2f} ms | {c2_ms:>6.2f} ms | "
                f"{c3_ms:>6.2f} ms | {cpp3_ms:>6.2f} ms | {ratio_o3:>6.2f}x | {ratio_o0:>5.2f}x faster"
            )
            comp_rows.append((b["name"], pf_comp_us, c3_comp, cpp3_comp, pf_ms, c3_ms, cpp3_ms))

    print("\n=== Compile Time + End-to-End (Compile + Execute) ===")
    chdr = (
        f"{'Benchmark':<34} | {'PF Comp':>9} | {'C-O3 Comp':>10} | {'C++-O3 Cp':>10} | "
        f"{'PF Total':>9} | {'C-O3 Tot':>9}"
    )
    print(chdr)
    print("-" * len(chdr))
    for name, pf_cus, c3_c, cpp3_c, pf_ms, c3_ms, cpp3_ms in comp_rows:
        pf_tot = (pf_cus / 1000.0) + pf_ms
        c3_tot = c3_c + c3_ms
        print(
            f"{name:<34} | {pf_cus:>6} us | {c3_c:>7.1f} ms | {cpp3_c:>7.1f} ms | "
            f"{pf_tot:>6.2f} ms | {c3_tot:>6.1f} ms"
        )


if __name__ == "__main__":
    main()
