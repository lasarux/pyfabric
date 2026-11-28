# Performance Analysis: PyFabric vs. Pure C, C++, and CPython

All measurements in this document were collected directly on **Apple Silicon (`arm64-apple-darwin`)** using:
- **PyFabric**: 169,192-byte unstripped / **84 KB stripped** standalone pure-ARM64 binary (`./pyfabric --stats`)
- **C / C++**: Apple Clang 21 (`clang -O0`, `clang -O2`, `clang -O3`, `clang++ -O3 -std=c++17`)
- **Python**: CPython 3.15.2
- **Harness**: [bench/benchmark_vs_c.py](file:///Users/lasarux/ai/projects/python/bench/benchmark_vs_c.py) (**2 warmup + 11 interleaved measured runs, reporting `statistics.median`** across all 5 native engines) and [bench/benchmark.py](file:///Users/lasarux/ai/projects/python/bench/benchmark.py) (CPython comparison). Pure execution is measured in-process via `mach_absolute_time` / `clock_gettime(CLOCK_MONOTONIC)` to exclude process spawn overhead, and stdout is verified identical across every engine.

---

## 1. Pure Execution Speed (PyFabric vs. Pure C / C++ / CPython)

| Benchmark | **PyFabric** | **C `-O0`** | **C `-O2`** | **C `-O3`** | **C++ `-O3`** | **CPython 3.15** | **vs. C `-O0`** | **vs. C `-O3`** | **vs. CPython** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Mandelbrot 240×160** *(Fixed-Point)* | **1.93 ms** | 2.44 ms | 1.82 ms | 1.82 ms | 1.82 ms | 143.59 ms | **1.27× faster** | **1.06×** | **74.5× faster** |
| **Collatz 1..100,000** *(Branchless MUX)* | **24.81 ms** | 39.43 ms | 17.66 ms | 17.63 ms | 17.62 ms | 2,412.76 ms | **1.59× faster** | **1.41×** | **92.3× faster** |
| **Prime Sieve N=1M** *(int64 array)* | **4.35 ms** | 9.68 ms | 3.04 ms | 3.05 ms | 3.10 ms | 454.00 ms | **2.23× faster** | **1.42×** | **116.1× faster** |
| **`fib(35)`** *(Recursion)* | **75.09 ms** | 81.36 ms | 46.22 ms | 44.97 ms | 45.01 ms | 1,327.63 ms | **1.08× faster** | **1.67×** | **18.2× faster** |
| **DSP MAC Loop 10M** *(volatile sink)* | **11.18 ms** | 35.20 ms | 5.12 ms | 5.12 ms | 5.12 ms | 1,814.69 ms | **3.15× faster** | **2.19×** | **152.0× faster** |

### Executive Summary vs. Pure C / C++
- **Faster than `clang -O0` on 5 out of 5 benchmarks (1.08× – 3.15× faster)** — because PyFabric pins Flip-Flops in `x19`–`x28`, coalesces ALU destinations directly into Flip-Flops, fuses immediate ALU / compare-and-branch / DSP slices, and emits branchless `csel` MUXes, whereas `clang -O0` spills every C local variable to the stack on every statement.
- **Within 1.06× – 1.67× of `clang -O3` and `clang++ -O3`** on 4 of 5 integer workloads (Mandelbrot, Collatz, Prime Sieve, `fib(35)`) and **2.19×** on the tight 10M MAC loop — from an **84 KB stripped** pure-assembly compiler with zero LLVM passes.
- **Up to 152× faster than CPython 3.15.2** (18× on recursion, 74.5× on Mandelbrot, 92.3× on Collatz, 116.1× on Prime Sieve, 152.0× on DSP MAC).
- **Note on closed-form folding**: In the DSP MAC benchmark, without an inline-asm optimization barrier (`volatile sink`), LLVM's Scalar Evolution (SCEV) reduces `sum(i * 3 + 1 for i in range(10M))` algebraically to O(1) (`0.00 ms`). The table above measures actual 10,000,000-iteration loop throughput in C/C++ for an apples-to-apples codegen comparison.

---

## 2. Compile Latency & End-to-End Time (Compile + Run)

Where PyFabric completely changes the equation is **compile latency** — compiling straight from Python text into live `MAP_JIT` ARM64 machine code in **34–60 microseconds**:

| Benchmark | **PyFabric Compile** | **C `-O3` Compile** | **C++ `-O3` Compile** | **Compile Speedup vs C `-O3`** | **PyFabric Total** | **C `-O3` Total** | **C++ `-O3` Total** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **`fib(35)`** | **40 µs** | 80.7 ms | 680.4 ms | **2,018×** | **75.14 ms** | 125.7 ms | 725.4 ms |
| **Prime Sieve N=1M** | **56 µs** | 88.2 ms | 459.6 ms | **1,575×** | **4.41 ms** | 91.2 ms | 462.7 ms |
| **DSP MAC Loop 10M** | **34 µs** | 79.7 ms | 429.7 ms | **2,344×** | **11.22 ms** | 84.8 ms | 434.8 ms |
| **Collatz 1..100,000** | **42 µs** | 79.8 ms | 431.9 ms | **1,900×** | **24.85 ms** | 97.5 ms | 449.5 ms |
| **Mandelbrot 240×160** | **60 µs** | 105.2 ms | 485.4 ms | **1,753×** | **1.99 ms** | 107.0 ms | 487.2 ms |

- **PyFabric compiles 1,575×–2,344× faster than `clang -O3`** and **7,200×–17,000× faster than `clang++ -O3`**.
- **End-to-end (Compile + Execute)**: PyFabric beats `clang -O3` on **all 5 workloads** (up to **53.8× faster** on Mandelbrot and **20.7× faster** on Prime Sieve) and beats `clang++ -O3` by **9.7× to 245×**.
- **The ~200 ms Break-Even Criterion**: Solving $0.04\text{ ms} + 1.4\,T < 80\text{ ms} + T$ gives $T < \sim200\text{ ms}$. Whenever a numeric kernel runs in under ~200 ms of C time (interactive renders, per-input specialization, hot-reload loops, one-shot CLI compute, `@pyfabric.jit` NumPy kernels), PyFabric beats `clang -O3` end-to-end without requiring a C toolchain; for multi-second steady-state loops, write C/Rust.
- **In-Process `libpyfabric` (`@pyfabric.jit` on NumPy)**: Compiles 100K-element zero-copy `int64` dot product in **12.5 µs** (executes in **87.3 µs**) and `float64` SAXPY (`fmadd`) in **15.2 µs** (executes in **713 µs**) directly in-process via `MAP_JIT`.

---

## 3. Microarchitectural Breakdown & Peephole Optimizations

PyFabric's optimizer (`src/opt.s`), Place & Route (`src/pnr.s`), bitstream emitter (`src/bitstream.s`), and runtime (`src/runtime.s`) apply five compact hardware peepholes that cut hot-loop instruction counts by ~40%:
1. **128-bit NEON BRAM Fill (`src/runtime.s`)**: `_rt_bram_alloc` fills `[init] * N` 32 bytes per iteration via `dup v0.2d, x1` + `stp q0, q0, [x5], #32`.
2. **Shifted-Add Odd Multipliers & Single-Instruction Bitmask `AND`**: Rewrites `x * 3`, `x * 5`, and `x * 9` into 1-cycle `add xd, xn, xn, lsl #k` (avoiding 3–4 cycle `madd` latency on loop-carried chains) and emits `x & (2^k - 1)` as a single ARM64 logical-immediate `and xd, xn, #imm`.
3. **Immediate ALU (`OP_ADD_IMM`, `OP_SUB_IMM`, `OP_CMP_IMM`)**: Folds 12-bit unsigned immediates (`0..4095`) directly into `add`/`sub`/`cmp` without materializing `movz` scratch constants.
4. **Fused Compare-and-Branch & Compare-MUX (`OP_BR_CMP`, `OP_BR_CMP_IMM`, `OP_MUX_CMP_IMM`)**: Emits `cmp` + `b.cond` / `csel` directly, removing intermediate `cset` + `cbz` instructions from every loop test and branchless MUX.
5. **Direct Flip-Flop Destination Coalescing (`src/pnr.s`)**: When a pure single-use wire feeds an adjacent `OP_FFLOP_WR(slot)` (and no other operand aliases `x19 + slot`), PnR routes the producer directly into `x19 + slot`, eliminating the trailing `mov`.

### Why Each Workload Lands Where It Does

- **Mandelbrot `240×160` (`1.93 ms` vs. C `-O3` `1.82 ms` — `1.06×`)**: Every `// 1024` lowers to single-cycle `asr #10`, loop variables stay pinned in `x19`–`x24` with coalesced increments (`add x20, x20, #1`) and fused `cmp + b.ge`, and Apple Silicon's wide out-of-order core absorbs the remaining `mandel_iter` call overhead.
- **Collatz `1..100,000` (`24.81 ms` vs. C `-O3` `17.63 ms` — `1.41×`)**: `if x % 2 == 0: x = x // 2 else: x = 3 * x + 1` lowers to a branchless `OP_MUX_CMP_IMM` using single-instruction `and x, x, #1`, `asr #1`, `add x, x, x, lsl #1` + `add #1`, and `csel` (cutting runtime from `30.35 ms` → `24.81 ms`). The remaining gap is `clang` folding `and #1; cmp #0` into `tst x, #1` plus slightly tighter instruction scheduling.
- **Prime Sieve `N = 1,000,000` (`4.35 ms` vs. C `-O3` `3.05 ms` — `1.42×`)**: `is_prime[m] = 0` uses the 1-instruction `NONNEG` fast path (`str x9, [x19, x21, lsl #3]`), and BRAM `[1] * N` uses NEON `stp q0, q0`. `clang -O3` remains 1.42× faster because it stores `xzr` directly (`str xzr, [...]`) and auto-vectorizes the final `sum` reduction loop with NEON `add.2d`.
- **`fib(35)` (`75.09 ms` vs. C `-O3` `44.97 ms` — `1.67×`)**: `clang -O3` applies a **half-tail-recursion transform** to `return fib(n-1) + fib(n-2)` (looping `n -= 2` in place and only recursing on `fib(n-1)`), cutting total `bl`/`ret` call frames roughly in half.
- **DSP MAC Loop 10M (`11.18 ms` vs. C `-O3` `5.12 ms` — `2.19×`)**: The 5 peepholes cut PyFabric's runtime nearly in half (`20.57 ms` → `11.18 ms`, 12 insns/iter → 6 insns/iter, breaking the 4-cycle `madd` dependency chain with shifted-add `*3`). `clang -O3` still wins by 2.19× via **induction-variable strength reduction** (replacing `i * 3 + 1` with a running `k += 3` accumulator, yielding 4 insns/iter and a 1-cycle critical path).

---

## 4. Complex Application Benchmark: Knuth Dancing Links (DLX) Sudoku & Binary Sizes

Measured via [bench/benchmark_sudoku_dlx_vs_c.py](file:///Users/lasarux/ai/projects/python/bench/benchmark_sudoku_dlx_vs_c.py) running an identical 324-column Exact Cover DLX + Digit/Cell Forcing-Chain solver across all 6 engines (best of 5 runs, verified byte-for-byte):

### Arto Inkala 2012 ("World's Hardest Sudoku") — DLX Only (`1,784` search nodes)

| Engine | Compile Time | Execute Time | Total (Compile + Run) | Execute vs. `C -O3` |
| :--- | :---: | :---: | :---: | :---: |
| **PyFabric (ARM64)** | **639 µs** | **893 µs** *(0.89 ms)* | **1.53 ms** | **1.57×** |
| **C (`clang -O3`)** | 177.1 ms | **568 µs** | 177.67 ms | 1.00× |
| **CPython 3.15.2** | interp | 11.78 ms | 11.78 ms | 20.74× |

### Full 4-Puzzle Suite (Arto Inkala 2012 + AI Escargot + Easter Monster + Platinum Blonde)
- **PyFabric**: **15.15 ms** (`737 µs` compile, down from `17.07 ms`) — **1.18× faster than `clang -O0`** (`17.85 ms`), `2.55×` of `clang -O3` (`5.93 ms`), **`25.3×` faster than CPython 3.15** (`383.82 ms`), and **`~23×` faster end-to-end than `clang -O3`**.
- **Bare-metal EL1 PyOS (`examples/pyos.bin`)**: Boots cleanly under `qemu-system-aarch64` in EL1 and runs its bare-metal Prime Sieve (`N = 100,000`) in **2,026 µs** (down from `2,181 µs`).

### 320×200 3D Raytracer Matrix: Idiomatic OOP `Vec3` vs. Flat `f64`+FMA vs. Fixed-Point Q12
Measured via [bench/benchmark_raytracer_vs_c.py](file:///Users/lasarux/ai/projects/python/bench/benchmark_raytracer_vs_c.py) (2 warmup + 9 interleaved median runs, pure compute without file I/O):

| Implementation (Same 320×200 Scene) | **PyFabric** | **C `-O3`** | **CPython 3.15** | **PF vs. C `-O3`** | **PF vs. CPython** |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **1. Idiomatic OOP `Vec3` (`f64` + `math.sqrt` + multi-return)** | **16.06 ms** *(229 µs comp)* | — | 321.3 ms | *(vs C f64 `9.90×`)* | **20.0× faster** |
| **2. Flat `f64` + FMA** | **9.28 ms** *(232 µs comp)* | **1.62 ms** *(214 ms comp)* | 184.7 ms | **5.72×** | **19.9× faster** |
| **3. Fixed-Point Q12 (int)** | **14.58 ms** *(236 µs comp)* | **5.34 ms** *(76 ms comp)* | 324.1 ms | **2.73×** | **22.2× faster** |

- **Why `f64` beats Q12 on every engine**: Hardware `fsqrt` + `fmadd`/`fmsub` + `frintm` outperforms multi-iteration integer `isqrt` + shifts by **1.57× on PyFabric**, **3.30× on C `-O3`**, and **1.75× on CPython**.
- **Why PyFabric `f64` is 5.72× slower than C `-O3`**: PyFabric currently stores `f64` wires bit-unified in general-purpose registers (`x9`–`x28`) and transfers via `fmov d0, xn` / `fmov xd, d0` around each FP op; keeping `f64` natively in `d8`–`d31` would close most of this gap. End-to-end (compile + render), PyFabric still finishes in **9.51 ms vs. C `-O3`'s 215.7 ms** (**22.7× faster**).

### Binary & Code Size Comparison

| Artifact / Toolchain | Total Size | Executable Code (`__TEXT` / JIT) |
| :--- | :---: | :---: |
| **PyFabric emitted raytracer bitstream** | **8,812 B** *(8.6 KB)* | **8,812 B** *(2,203 ARM64 insns)* |
| **PyOS bare-metal kernel (`examples/pyos.bin`)** | **7.1 KB** | **7.1 KB** *(boots EL1 in QEMU)* |
| **C DLX binary (`clang -O2` / `-Os`)** | 34,368 B *(33.6 KB)* | 16,384 B |
| **C / C++ DLX binary (`clang -O3` / `clang++ -O3`)** | 50,752 B / 50,824 B | 32,768 B |
| **PyFabric compiler CLI (unstripped / stripped)** | **206 KB / 100 KB** | **~64 KB** |
| **Embeddable `libpyfabric.dylib` (unstripped / stripped)** | **203 KB / 103 KB** | **~64 KB** |
| **CPython 3.15 (`libpython` alone, excl. stdlib)** | 5.6 MB *(~68× stripped PF)* | — |
| **Apple Clang 21 (`clang` binary alone)** | 118.8 MB *(~1,450× stripped PF)* | — |

---

## 5. Remaining Structural Gaps vs. `clang -O3`

With immediate ALU, fused compare-branches, shifted-add multipliers, NEON BRAM fill, and Flip-Flop coalescing in place, the remaining 1.06×–2.19× gap comes from deeper compiler passes that require loop/CFG analysis:

1. **Induction-Variable Strength Reduction & LICM**: Rewriting `i * k` inside a loop into a running `+k` accumulator and hoisting loop-invariant constants out of loops would bring DSP MAC close to 1.0× of `clang -O3`.
2. **Half-Tail-Recursion Transform**: Converting `return f(n-1) + f(n-2)` into an in-place loop for the second recursive call would close most of the `fib(35)` gap.
3. **NEON Loop Reductions & Zero-Store (`xzr`)**: Vectorizing array reductions (`sum`) with NEON `add.2d` and emitting `str xzr` directly for constant-zero BRAM stores would close the Prime Sieve gap.
4. **Aliasing-Free Vectorization Advantage**: Because every PyFabric BRAM array is disjoint by construction (bump-allocated, non-escaping, with static `FLAG_NONNEG` proofs), PyFabric can eventually emit alias-check-free NEON array kernels where C requires `restrict`.
