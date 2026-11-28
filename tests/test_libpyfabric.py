#!/usr/bin/env python3
"""Comprehensive verification suite for libpyfabric + @pyfabric.jit + C/NumPy ABI."""
import math
import os
import subprocess
import sys
import tempfile
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import pyfabric


def test_int_and_recursion():
    @pyfabric.jit
    def fib(n: int) -> int:
        if n <= 1:
            return n
        return fib(n - 1) + fib(n - 2)

    assert fib(0) == 0
    assert fib(1) == 1
    assert fib(10) == 55
    assert fib(25) == 75025
    print(f"  [PASS] @jit fib(25)={fib(25)} (compiled in {fib.compile_ns/1e3:.1f} us, {fib.code_bytes} B)")
    return fib


def test_mixed_float_cabi():
    @pyfabric.jit
    def poly(a: float, n: int, b: float, c: float) -> float:
        acc = 0.0
        for i in range(n):
            acc = acc + a * float(i) + b
        return acc + c

    got = poly(1.5, 100, 0.25, 10.0)
    expected = sum(1.5 * i + 0.25 for i in range(100)) + 10.0
    assert math.isclose(got, expected, rel_tol=1e-12), f"{got} != {expected}"
    print(f"  [PASS] @jit mixed C-ABI float/int poly={got:.4f} (compiled in {poly.compile_ns/1e3:.1f} us)")
    return poly


def test_numpy_zero_copy():
    @pyfabric.jit
    def int_dot(a: pyfabric.ptr, b: pyfabric.ptr, n: int) -> int:
        s = 0
        for i in range(n):
            s = s + a[i] * b[i]
        return s

    @pyfabric.jit
    def saxpy_sum(alpha: float, x: pyfabric.fptr, y: pyfabric.fptr, n: int) -> float:
        total = 0.0
        for i in range(n):
            v = alpha * x[i] + y[i]
            y[i] = v
            total = total + v
        return total

    # 1. Zero-copy int64 dot product
    n = 100_000
    a = np.arange(n, dtype=np.int64)
    b = np.arange(n, 0, -1, dtype=np.int64)
    t0 = time.perf_counter()
    got_dot = int_dot(a, b, n)
    t_pf = (time.perf_counter() - t0) * 1e6
    exp_dot = int(np.dot(a, b))
    assert got_dot == exp_dot, f"{got_dot} != {exp_dot}"
    print(f"  [PASS] @jit NumPy int64 dot(100K)={got_dot} in {t_pf:.1f} us (comp {int_dot.compile_ns/1e3:.1f} us)")

    # 2. Zero-copy float64 SAXPY in-place mutation + sum
    x = np.linspace(0.0, 10.0, n, dtype=np.float64)
    y = np.ones(n, dtype=np.float64)
    y_ref = y.copy()
    t0 = time.perf_counter()
    got_sum = saxpy_sum(2.5, x, y, n)
    t_pf = (time.perf_counter() - t0) * 1e6
    y_ref = 2.5 * x + y_ref
    assert np.allclose(y, y_ref, rtol=1e-12), "SAXPY array mismatch"
    assert math.isclose(got_sum, float(y_ref.sum()), rel_tol=1e-12), "SAXPY sum mismatch"
    print(f"  [PASS] @jit NumPy float64 saxpy(100K) in {t_pf:.1f} us (comp {saxpy_sum.compile_ns/1e3:.1f} us)")
    return int_dot, saxpy_sum


def test_error_recovery():
    # Syntax error must raise Python SyntaxError cleanly without killing the process!
    try:
        pyfabric.compile_module("def broken(:\n    return 1\n")
        assert False, "Expected SyntaxError"
    except SyntaxError as e:
        assert "line" in str(e).lower() or "syntax" in str(e).lower(), f"Unexpected msg: {e}"
        print(f"  [PASS] Error recovery (no crash): SyntaxError({str(e)!r})")


def test_c_host():
    # Verify pure C caller linking libpyfabric.dylib via include/pyfabric.h!
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    clang = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"
    sdk = "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    if not os.path.exists(clang):
        clang = "clang"
    c_src = r'''
#include <stdio.h>
#include <stdint.h>
#include <math.h>
#include "pyfabric.h"

typedef double (*saxpy_fn)(double, const double*, double*, int64_t);

int main(void) {
    const char *py =
        "def saxpy(a: float, x: fptr, y: fptr, n: int) -> float:\n"
        "    s = 0.0\n"
        "    for i in range(n):\n"
        "        y[i] = a * x[i] + y[i]\n"
        "        s += y[i]\n"
        "    return s\n";
    if (pf_compile(py) != 0) {
        fprintf(stderr, "compile failed: %s\n", pf_last_error());
        return 1;
    }
    saxpy_fn fn = (saxpy_fn)pf_get_fn("saxpy");
    if (!fn) { fprintf(stderr, "fn not found\n"); return 2; }
    double x[4] = {1.0, 2.0, 3.0, 4.0};
    double y[4] = {10.0, 20.0, 30.0, 40.0};
    double s = fn(2.0, x, y, 4);
    // y becomes {12, 24, 36, 48}, sum = 120.0
    if (fabs(s - 120.0) > 1e-9 || fabs(y[3] - 48.0) > 1e-9) {
        fprintf(stderr, "bad result: s=%f y[3]=%f\n", s, y[3]);
        return 3;
    }
    printf("C_HOST_OK sum=%.1f compile_us=%.1f bytes=%lld\n",
           s, (double)pf_compile_ns() / 1000.0, (long long)pf_code_bytes());
    return 0;
}
'''
    with tempfile.TemporaryDirectory() as tmp:
        c_file = os.path.join(tmp, "host.c")
        exe = os.path.join(tmp, "host")
        with open(c_file, "w") as f:
            f.write(c_src)
        cmd = [clang, "-O2", f"-I{os.path.join(root, 'include')}", c_file,
               f"-L{root}", "-lpyfabric", f"-Wl,-rpath,{root}", "-o", exe]
        if os.path.exists(sdk):
            cmd.extend(["-isysroot", sdk])
        subprocess.run(cmd, check=True)
        out = subprocess.check_output([exe], text=True).strip()
        assert out.startswith("C_HOST_OK sum=120.0"), f"Unexpected C output: {out}"
        print(f"  [PASS] Pure C host + include/pyfabric.h: {out}")


if __name__ == "__main__":
    print("=== PyFabric libpyfabric + @jit Verification ===")
    f_fib = test_int_and_recursion()
    f_poly = test_mixed_float_cabi()
    f_dot, f_saxpy = test_numpy_zero_copy()
    test_error_recovery()
    # Verify earlier compiled functions are STILL live after subsequent compiles & errors!
    assert f_fib(20) == 6765
    assert math.isclose(f_poly(2.0, 10, 1.0, 5.0), sum(2.0 * i + 1.0 for i in range(10)) + 5.0)
    print("  [PASS] Multi-kernel persistence across compiles & error recovery")
    test_c_host()
    pyfabric.bram_reset()
    print("=== ALL LIBPYFABRIC TESTS PASSED ===")
