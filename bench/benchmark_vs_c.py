#!/usr/bin/env python3
"""Head-to-head benchmark: PyFabric vs C (clang -O0/-O2/-O3) vs C++ (clang++ -O3) vs CPython."""
import os
import re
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


def run_c_variant(compiler, flags, src_path, bin_path, runs=3):
    tc0 = time.perf_counter()
    subprocess.run([compiler, *flags, src_path, "-o", bin_path], check=True)
    comp_ms = (time.perf_counter() - tc0) * 1000.0

    best_us = None
    out_val = None
    for _ in range(runs):
        r = subprocess.run([bin_path], capture_output=True, text=True, check=True)
        out_val = r.stdout.strip()
        m = re.search(r"EXEC_US=(\d+)", r.stderr)
        us = int(m.group(1))
        if best_us is None or us < best_us:
            best_us = us
    return comp_ms, best_us / 1000.0, out_val


def run_pyfabric(py_path, runs=3):
    best_comp_us = None
    best_exec_us = None
    out_val = None
    for _ in range(runs):
        r = subprocess.run([PYFABRIC, "--stats", py_path], capture_output=True, text=True, check=True)
        out_val = r.stdout.strip().splitlines()[0].strip()
        mc = re.search(r"Compile time\s*:\s*(\d+)\s*us", r.stdout)
        me = re.search(r"Execute time\s*:\s*(\d+)\s*us", r.stdout)
        c_us, e_us = int(mc.group(1)), int(me.group(1))
        if best_exec_us is None or e_us < best_exec_us:
            best_exec_us = e_us
            best_comp_us = c_us
    return best_comp_us, best_exec_us / 1000.0, out_val


def main():
    hdr = (
        f"{'Benchmark':<34} | {'PyFabric':>9} | {'C -O0':>9} | {'C -O2':>9} | "
        f"{'C -O3':>9} | {'C++ -O3':>9} | {'PF/C-O3':>8} | {'PF/C-O0':>8}"
    )
    print("=== Pure Execution Time (best of 3 runs, ms) ===")
    print(hdr)
    print("-" * len(hdr))

    cc, cxx, sys_flags = resolve_toolchain()
    comp_rows = []
    with tempfile.TemporaryDirectory() as td:
        for b in BENCHMARKS:
            py_p = os.path.join(td, "b.py")
            c_p = os.path.join(td, "b.c")
            cpp_p = os.path.join(td, "b.cpp")
            with open(py_p, "w") as f:
                f.write(b["py"].lstrip())
            with open(c_p, "w") as f:
                f.write(b["c"].lstrip())
            with open(cpp_p, "w") as f:
                f.write(b["cpp"].lstrip())

            pf_comp_us, pf_ms, pf_out = run_pyfabric(py_p)
            c0_comp, c0_ms, c0_out = run_c_variant(cc, [*sys_flags, "-O0"], c_p, os.path.join(td, "c0"))
            c2_comp, c2_ms, c2_out = run_c_variant(cc, [*sys_flags, "-O2"], c_p, os.path.join(td, "c2"))
            c3_comp, c3_ms, c3_out = run_c_variant(cc, [*sys_flags, "-O3"], c_p, os.path.join(td, "c3"))
            cpp3_comp, cpp3_ms, cpp3_out = run_c_variant(
                cxx, [*sys_flags, "-O3", "-std=c++17"], cpp_p, os.path.join(td, "cpp3")
            )

            assert pf_out == c0_out == c2_out == c3_out == cpp3_out, (
                f"Output mismatch on {b['name']}: {pf_out} vs {c3_out}"
            )

            ratio_o3 = pf_ms / max(c3_ms, 0.001)
            ratio_o0 = c0_ms / max(pf_ms, 0.001)
            print(
                f"{b['name']:<34} | {pf_ms:>6.2f} ms | {c0_ms:>6.2f} ms | {c2_ms:>6.2f} ms | "
                f"{c3_ms:>6.2f} ms | {cpp3_ms:>6.2f} ms | {ratio_o3:>6.2f}x | {ratio_o0:>6.2f}x faster"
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
