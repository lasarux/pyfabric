# Performance Analysis: PyFabric vs. Pure C, C++, and CPython

All measurements in this document were collected directly on **Apple Silicon (`arm64-apple-darwin`)** using:
- **PyFabric**: 122,888-byte standalone pure-ARM64 binary (`./pyfabric --stats`)
- **C / C++**: Apple Clang 21.0.0 (`clang -O0`, `clang -O2`, `clang -O3`, `clang++ -O3 -std=c++17`)
- **Python**: CPython 3.15.2
- **Harness**: [bench/benchmark_vs_c.py](file:///Users/lasarux/ai/projects/python/bench/benchmark_vs_c.py) and [bench/benchmark.py](file:///Users/lasarux/ai/projects/python/bench/benchmark.py) (best of 3 runs; pure execution measured in-process via `mach_absolute_time` / `clock_gettime(CLOCK_MONOTONIC)` to exclude process spawn overhead; stdout verified identical across all 6 engines).

---

## 1. Pure Execution Speed (PyFabric vs. Pure C / C++ / CPython)

| Benchmark | **PyFabric** | **C `-O0`** | **C `-O2`** | **C `-O3`** | **C++ `-O3`** | **CPython 3.15** | **vs. C `-O0`** | **vs. C `-O3`** | **vs. CPython** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Mandelbrot 240×160** *(Fixed-Point)* | **2.06 ms** | 2.90 ms | 1.85 ms | 2.37 ms | 2.30 ms | 145.84 ms | **1.40× faster** | **1.15× faster** (`0.87×`) | **70.7× faster** |
| **Prime Sieve N=1M** *(int64 array)* | **4.34 ms** | 9.19 ms | 2.87 ms | 3.27 ms | 3.23 ms | 455.32 ms | **2.12× faster** | **1.33× slower** | **104.2× faster** |
| **`fib(35)`** *(Recursion)* | **73.12 ms** | 80.81 ms | 45.69 ms | 48.62 ms | 44.49 ms | 1,336.80 ms | **1.11× faster** | **1.50× slower** | **18.0× faster** |
| **Collatz 1..100,000** *(Branchless MUX)* | **30.25 ms** | 39.48 ms | 17.60 ms | 17.67 ms | 17.60 ms | 2,239.16 ms | **1.30× faster** | **1.71× slower** | **73.7× faster** |
| **DSP MAC Loop 10M** *(volatile sink)* | **20.57 ms** | 35.57 ms | 7.13 ms | 6.32 ms | 5.29 ms | 1,799.66 ms | **1.73× faster** | **3.25× slower** | **87.8× faster** |

### Executive Summary vs. Pure C / C++
- **Faster than `clang -O0` on 5 out of 5 benchmarks (1.11× – 2.12× faster)** — because PyFabric pins Flip-Flops in `x19`–`x28`, fuses DSP slices (`madd`/`msub`), and emits branchless `csel` MUXes, whereas `clang -O0` spills every C local variable to the stack on every statement.
- **Within ~0.87× – 1.71× of `clang -O3` and `clang++ -O3`** on 4 of 5 real algorithmic workloads (Prime Sieve, `fib(35)`, Collatz, and Mandelbrot) — remarkable for a **120 KB** single-pass compiler written in assembly with zero LLVM passes.
- **Note on closed-form folding**: In the DSP MAC benchmark, without an inline-asm optimization barrier (`volatile sink`), LLVM's Scalar Evolution (SCEV) reduces `sum(i * 3 + 1 for i in range(10M))` algebraically to O(1) (`0.00 ms`). The table above measures actual 10,000,000-iteration loop throughput in C/C++ for an apples-to-apples codegen comparison.

---

## 2. Compile Latency & End-to-End Time (Compile + Run)

Where PyFabric completely changes the equation is **compile latency** — compiling straight from Python text into live `MAP_JIT` ARM64 machine code in **28–53 microseconds**:

| Benchmark | **PyFabric Compile** | **C `-O3` Compile** | **C++ `-O3` Compile** | **Compile Speedup vs C `-O3`** | **PyFabric Total** | **C `-O3` Total** | **C++ `-O3` Total** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **`fib(35)`** | **33 µs** | 83.4 ms | 668.4 ms | **2,527×** | **73.16 ms** | 132.0 ms | 712.9 ms |
| **Prime Sieve N=1M** | **40 µs** | 90.6 ms | 484.0 ms | **2,265×** | **4.38 ms** | 93.9 ms | 487.2 ms |
| **DSP MAC Loop 10M** | **28 µs** | 164.7 ms | 510.1 ms | **5,882×** | **20.59 ms** | 171.1 ms | 515.4 ms |
| **Collatz 1..100,000** | **42 µs** | 87.9 ms | 441.6 ms | **2,093×** | **30.29 ms** | 105.6 ms | 459.2 ms |
| **Mandelbrot 240×160** | **53 µs** | 85.9 ms | 454.0 ms | **1,621×** | **2.12 ms** | 88.3 ms | 456.3 ms |

- **PyFabric compiles 1,600×–5,800× faster than `clang -O3`** and **8,500×–20,000× faster than `clang++ -O3`**.
- **End-to-end (Compile + Execute)**: PyFabric beats `clang -O3` on **all 5 workloads** (up to **41.7× faster** on Mandelbrot and **21.4× faster** on Prime Sieve) and beats `clang++ -O3` by **9.7× to 215×**.

---

## 3. Microarchitectural Breakdown: Why Each Workload Lands Where It Does

### Prime Sieve `N = 1,000,000` (`4.34 ms` vs. C `-O3` `3.27 ms` — `1.33×`)
- **Why PyFabric is so close to C `-O3`**: The inner loop is memory-bandwidth and L2/L3 cache latency bound, and PyFabric's `FLAG_NONNEG` range proof + Flip-Flop pinning lowers `is_prime[m] = 0` directly to `str x9, [x19, x21, lsl #3]`, matching C's memory access pattern.
- **Why C `-O3` is 1.33× faster**: `clang -O3` uses `str xzr, [x19, x21, lsl #3]` directly (without `movz x9, #0` inside the loop) and auto-vectorizes the initial `fill(1)` and final `sum` loops with 128-bit NEON (`stp q0, q0` / `add.2d`).

### Mandelbrot `240×160` (`2.06 ms` vs. C `-O3` `2.37 ms` — `0.87×`, beating `-O3`!)
- **Why PyFabric matches/beats `-O3` here**: Every division `// 1024` strength-reduces to single-cycle `asr #10`, every loop variable lives in pinned registers `x19`–`x24`, and Apple Silicon's wide out-of-order core hides the small `mandel_iter` call overhead cleanly. (Note: `clang -O2` hit `1.85 ms` while `-O3` slightly regressed to `2.37 ms` due to aggressive loop unrolling/vectorization overhead on early-exiting escape loops!)

### `fib(35)` (`73.12 ms` vs. C `-O3` `48.62 ms` — `1.50×`)
- **Why C `-O3` is 1.50× faster**: `clang -O3` transforms `return fib(n-1) + fib(n-2)` into a **half-tail-recursive loop** (iterating `n -= 2` in-place and only recursing on `fib(n-1)`!), cutting total `bl`/`ret` call frames roughly in half, and uses immediate `subs x0, x0, #1` + `b.le` instead of `movz #1; cmp; cset; cbz`.

### Branchless Collatz `1..100,000` (`30.25 ms` vs. C `-O3` `17.67 ms` — `1.71×`)
- **Why PyFabric is 73.7× faster than CPython**: PyFabric automatically synthesizes `if x % 2 == 0: x = x // 2 else: x = 3 * x + 1` into a single branchless `OP_MUX` (`and #1`, `asr #1`, `madd`, `csel`) with **zero branch mispredictions** on pseudorandom Collatz parity.
- **Why C `-O3` is 1.71× faster**: In C `-O3`, `clang` folds `cmp` + `cbz` into a single `tst x, #1` + `csel` and uses `add x, x, x, lsl #1` (`3*x` via 1-cycle shifted-add instead of 3-cycle `madd`!) plus `add x, x, #1` without materializing constants `1`, `2`, `3` per iteration.

### DSP MAC Loop 10M (`20.57 ms` vs. C `-O3` `6.32 ms` — `3.25×`)
- **Exact reason for the `3.25×` gap**: Inside the hot loop, PyFabric currently emits ~11 instructions per iteration:
  - `movz x9, #3; madd x9, x20, x9, x19` + `movz x10, #1; add x9, x9, x10; mov x19, x9`
  - `movz x9, #1; add x9, x20, x9; mov x20, x9`
  - `cmp x20, x21; cset x9, lt; cbz x9, end; b head`
- Meanwhile `clang -O3` hoists `3` outside the loop, fuses `cmp + b.lt`, targets `x19`/`x20` directly, and uses `add x19, x19, #1` (4 instructions per iteration — **2.75× fewer instructions**, closely matching the `3.25×` runtime ratio!).

---

## 4. Complex Application Benchmark: Knuth Dancing Links (DLX) Sudoku & Binary Sizes

Measured via [bench/benchmark_sudoku_dlx_vs_c.py](file:///Users/lasarux/ai/projects/python/bench/benchmark_sudoku_dlx_vs_c.py) running an identical 324-column Exact Cover DLX + Digit/Cell Forcing-Chain solver across all 6 engines (best of 5 runs, verified byte-for-byte):

### Arto Inkala 2012 ("World's Hardest Sudoku") — DLX Only (`1,784` search nodes)

| Engine | Compile Time | Execute Time | Total (Compile + Run) | Execute vs. `C -O3` |
| :--- | :---: | :---: | :---: | :---: |
| **PyFabric (ARM64)** | **613 µs** | **990 µs** *(0.99 ms)* | **1.60 ms** | **1.75×** |
| **C (`clang -O0`)** | 636.7 ms | 745 µs | 637.49 ms | 1.32× |
| **C (`clang -O2`)** | 244.4 ms | 570 µs | 244.97 ms | 1.01× |
| **C (`clang -O3`)** | 205.6 ms | **566 µs** | 206.17 ms | 1.00× |
| **C++ (`clang++ -O3`)** | 239.1 ms | 569 µs | 239.65 ms | 1.01× |
| **CPython 3.15.2** | interp | 11.78 ms | 11.78 ms | 20.81× |

### Full 4-Puzzle Suite (Arto Inkala 2012 + AI Escargot + Easter Monster + Platinum Blonde)
- **PyFabric**: **17.07 ms** (`663 µs` compile) — beats `clang -O0` (`17.86 ms`), `2.87×` of `clang -O3` (`5.95 ms`), **`22.6×` faster than CPython 3.15** (`385.26 ms`), and **`20.7×` faster end-to-end than `clang -O3`** (`17.73 ms` vs. `367.76 ms`).

### Binary & Code Size Comparison

| Artifact / Toolchain | Total Size | Executable Code (`__TEXT` / JIT) |
| :--- | :---: | :---: |
| **PyFabric emitted DLX bitstream** | **19,808 B** *(19.3 KB)* | **19,808 B** *(4,952 ARM64 insns)* |
| **PyOS bare-metal kernel (`examples/pyos.bin`)** | **7,240 B** *(7.1 KB)* | **7,240 B** *(boots EL1 in QEMU)* |
| **C DLX binary (`clang -O2` / `-Os`)** | 34,368 B *(33.6 KB)* | 16,384 B |
| **C / C++ DLX binary (`clang -O3` / `clang++ -O3`)** | 50,752 B / 50,824 B | 32,768 B |
| **PyFabric compiler (unstripped / stripped)** | **150.4 KB / 84 KB** | **48 KB** |
| **CPython 3.15 (`libpython` alone, excl. stdlib)** | 5.6 MB *(~68× stripped PF)* | — |
| **Apple Clang 21 (`clang` binary alone)** | 118.8 MB *(~1,450× stripped PF)* | — |

---

## 5. Roadmap to ~1.0×–1.2× of `clang -O3`

Four small, FPGA-aligned additions (~300 lines of assembly total) would close almost the entire remaining gap to `clang -O3`:

1. **Immediate ALU Fusion (`OP_ADD_IMM`, `OP_SUB_IMM`, `OP_CMP_IMM`)**: Emit `add xd, xn, #imm12` and `cmp xn, #imm12` directly instead of `movz` + register ALU. *(Eliminates ~30% of hot-loop instructions.)*
2. **Fused Compare-and-Branch (`OP_BR_CMP`)**: Fuse `OP_CMP` + `OP_BRZ` directly into a single `cmp` + `b.cond` instead of `cmp` + `cset` + `cbz`. *(Saves 2 instructions per loop iteration & branch.)*
3. **Direct Flip-Flop Destination Coalescing**: When `OP_FFLOP_WR(slot, w)` immediately consumes `w` and `w` has no other uses, compute `w` directly into `x19 + slot`, eliminating the trailing `mov x19, x9`.
4. **Loop-Invariant Constant Hoisting**: Keep small loop constants (`3`, `1024`) in unused Flip-Flop registers above the loop header.
