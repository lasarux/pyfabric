# PyFabric

**An 84 KB (stripped), FPGA-inspired, direct-to-ARM64 Python compiler written in pure ARM64 assembly.**

Zero C compiler. Zero LLVM. Zero Python runtime. Just `/usr/bin/as`, `/usr/bin/ld`, and bare-metal AArch64 machine code flashed straight into executable JIT memory in **~30–60 microseconds**.

<p align="center">
  <img src="docs/render.png" alt="320x200 3D scene raytraced in 35.9 ms by PyFabric" width="480" />
  <br />
  <em>320×200 reflective 3D scene (3 spheres, checkered floor, hard shadows, Blinn-Phong specular, 1-bounce reflections) compiled from <a href="examples/raytracer.py">examples/raytracer.py</a> in <strong>464 µs</strong> and rendered in <strong>35.9 ms</strong> by PyFabric.</em>
</p>

---

## Why "Like an FPGA"?

Instead of interpreting bytecode on a stack VM or allocating pointer-heavy AST/SSA graphs, **PyFabric** models compilation as an **FPGA High-Level Synthesis (HLS)** EDA toolchain running in six linear passes over static fixed-stride tables (zero `malloc`):

| FPGA Hardware Primitive | Python Construct | Synthesized ARM64 Machine Code |
| :--- | :--- | :--- |
| **Flat 16-Byte Circuit Netlist** | Expressions & wires | Contiguous static array `_g_nodes[65534]` indexed by 16-bit wire IDs |
| **2:1 Branchless `MUX`** | Pure `if/else`, ternaries, `min`, `max`, `abs` | `cmp` + `csel` / `csneg` — **zero branch mispredictions** |
| **DSP Slices (Int & FP FMA)** | `a * b + c`, `c - a * b`, `a + (b << k)` | Hardware `madd`, `msub`, `fmadd`, `fmsub`, `add ..., lsl #k` |
| **Clocked Flip-Flops** | Loop-carried & local variables | Pinned directly to callee-saved registers **`x19`–`x28`** (spill-free loops!) |
| **BRAM Scratchpad Banks** | Lists `[0] * N`, `[a, b, c]`, `arr[i]`, `len()` | Unboxed 64-bit contiguous banks (`ldr xt, [xbase, xidx, lsl #3]`, 1 insn with `NONNEG` proof) |
| **IP Cores & Feedback Wires** | `def` functions, recursion, tail calls | Direct PC-relative `bl` / `ret`; tail recursion lowers to zero-stack `b` feedback loop |
| **Direct Bitstream Flash** | `./pyfabric prog.py` | Raw 32-bit AArch64 words emitted directly into `MAP_JIT` (`mprotect` on Linux ARM64) |

---

## Performance: PyFabric vs. CPython 3.15 & Pure C/C++

Measured on **Apple Silicon (`arm64-apple-darwin`)** against **CPython 3.15.2** and **Apple Clang 21** (reproducible via `python3 bench/benchmark.py` and `python3 bench/benchmark_vs_c.py`):

### Pure Execution Time (2 warmup + 11 interleaved runs, median)

| Benchmark | **PyFabric** | **CPython 3.15** | **vs. CPython** | **C `-O0`** | **C `-O2`** | **C `-O3`** | **C++ `-O3`** | **PyFabric vs. C `-O3`** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Mandelbrot 240×160** *(Fixed-Point)* | **1.93 ms** | 143.59 ms | **74.5× faster** | 2.44 ms | 1.82 ms | 1.82 ms | 1.82 ms | **1.06×** |
| **Collatz 1..100,000** *(Branchless MUX)* | **24.81 ms** | 2,412.76 ms | **92.3× faster** | 39.43 ms | 17.66 ms | 17.63 ms | 17.62 ms | **1.41×** |
| **Prime Sieve N=1,000,000** *(BRAM Array)* | **4.35 ms** | 454.00 ms | **116.1× faster** | 9.68 ms | 3.04 ms | 3.05 ms | 3.10 ms | **1.42×** |
| **`fib(35)`** *(IP Core Recursion)* | **75.09 ms** | 1,327.63 ms | **18.2× faster** | 81.36 ms | 46.22 ms | 44.97 ms | 45.01 ms | **1.67×** |
| **DSP MAC Loop 10M** *(volatile sink)* | **11.18 ms** | 1,814.69 ms | **152.0× faster** | 35.20 ms | 5.12 ms | 5.12 ms | 5.12 ms | **2.19×** |
| **Arto Inkala 2012 Sudoku** *(Knuth DLX)* | **893 µs** | 11.78 ms | **13.2× faster** | — | — | 568 µs | — | **1.57×** |

### Compile Latency & End-to-End Time (Compile + Run)
- **PyFabric compiles in 34–60 µs** — **1,575×–2,344× faster than `clang -O3`** (80–105 ms) and **7,200×–17,000× faster than `clang++ -O3`** (430–680 ms).
- **End-to-end (Compile + Execute)**: PyFabric beats `clang -O3` on **all benchmarks** (e.g., Mandelbrot: **1.99 ms** total vs. **107.0 ms**; Prime Sieve 1M: **4.41 ms** vs. **91.2 ms**; Arto Inkala DLX: **1.53 ms** vs. **177.7 ms**).

---

## Quick Start

Requires **macOS Apple Silicon (ARM64)** or **Linux AArch64** with `as` and `ld`/`cc`.

```sh
# 1. Assemble & link PyFabric (~150 KB standalone binary)
make

# 2. Run inline Python directly on bare-metal ARM64
./pyfabric -e "print(abs(-42), min(7, 3), sqrt(81.0), 10 * 5 + 2)"

# 3. Inspect the synthesized FPGA circuit netlist, ARM64 bitstream, & telemetry
./pyfabric --netlist --stats tests/programs/03_dsp_fusion.py
./pyfabric --disasm -e "print(10 * 5 + 2)"

# 4. Run the complex showcase examples
./pyfabric --stats examples/sudoku_dlx.py  # Knuth Dancing Links (DLX) + Forcing Chains (<1 ms on Arto Inkala 2012!)
./pyfabric --stats examples/sudoku.py      # Bitmask MRV backtracking Sudoku solver
./pyfabric --stats examples/raytracer.py   # Renders 320x200 examples/render.ppm + ASCII preview in 35.9 ms

# 5. Compile & boot a 7.1 KB bare-metal ARM64 OS kernel written in pure Python!
./pyfabric --bare-metal --stats -o examples/pyos.bin examples/pyos.py
qemu-system-aarch64 -M virt -cpu cortex-a72 -m 128M -nographic -kernel examples/pyos.bin

# 6. Verify all differential tests against CPython & run benchmarks
make test
make bench
python3 bench/benchmark_vs_c.py
```

### Example `--netlist` Output (`poly_mac`)
```text
=== IP Core: poly_mac ===
  w0: FFLOP_RD    in=(-,-,-)   reg=x19
  w1: FFLOP_RD    in=(-,-,-)   reg=x20
  w3: FFLOP_RD    in=(-,-,-)   reg=x21
  w4: DSP_MADD    in=(0,1,3)   reg=x9      # a * b + c   -> madd x9, x19, x20, x21
  w5: FFLOP_RD    in=(-,-,-)   reg=x22
  w7: DSP_MSUB    in=(0,3,5)   reg=x10     # d - a * c   -> msub x10, x19, x21, x22
  w10: DSP_ADD_SHL in=(4,1,-)  reg=x11     # t1 + (b<<3) -> add x11, x9, x20, lsl #3
  w11: CONST      in=(-,-,-)   reg=x12  val=5
  w13: DSP_MADD   in=(7,11,10) reg=x12     # t3 + t2 * 5 -> madd x12, x10, x12, x11
  w14: RET        in=(13,-,-)  reg=-
```

---

## Supported Language Subset ("Synthesizable Python")

**Supported:**
- **Types**: 64-bit signed integers (`int`), IEEE-754 double-precision `float` (`f64` with `: float` / `-> float` annotations and automatic `int`→`float` promotion), booleans (`True`/`False`), hex/bin literals (`0x..`, `0b..`, `1_000_000`), and string literals in `print()` / file paths.
- **Operators**: `+`, `-`, `*`, `/` (true float div), `//` & `%` (exact branchless Python floor div/mod), `&`, `|`, `^`, `~`, `<<`, `>>`, comparisons (including chained `0 <= x < 10`), short-circuit `and`/`or`, `not`, and all augmented assignments (`+=`, `-=`, etc.).
- **Control Flow**: `if`/`elif`/`else` (automatic branchless `MUX` for pure assignments), ternary `a if c else b`, `while`, `for i in range(...)` (1/2/3 args, negative & dynamic steps), `break`, `continue`, `pass`.
- **Functions & State**: `def` IP Cores (up to 8 args, forward & mutual recursion, automatic O(1) tail-call optimization), module-level global Flip-Flops (implicit read + `global x` write).
- **BRAM Arrays**: `[0] * N`, `[0.0] * N`, `[a, b, c]`, `arr[i]`, `arr[i] = v`, negative indexing `arr[-1]`, `len(arr)`.
- **Built-ins & I/O Pins**: `print(...)`, `abs()`, `min()`, `max()`, `len()`, `int()`, `float()`, `bool()`, `sqrt()`, `put_char()`, `write_bytes()`, `read_file()`, `write_file()`, `read_stdin()`, `arg_count()`, `arg_int()`.
- **Bare-Metal Hardware Intrinsics (`--bare-metal -o kernel.bin`)**: `peek8/32/64(addr)`, `poke8/32/64(addr, val)`, `current_el()`, `timer_ticks()`, `timer_freq()`, `wfi()`, `poweroff()` (PSCI `SYSTEM_OFF`).

**Intentionally Out of Scope (Not CPython):**
- Arbitrary-precision BigInts (integers wrap at signed 64-bit)
- Dynamic strings/dicts/sets/tuples, `.append()`/slicing, classes, closures, `try`/`except`, and `import` stdlib
- Runtime array bounds checks (out-of-bounds `arr[i]` behaves like C — see [docs/risks.md](docs/risks.md))

---

## Project Layout & Documentation

```text
src/
├── defs.inc       # Shared IR opcodes, 16B netlist layout, dual-OS Darwin/Linux macros
├── main.s         # CLI driver, source loader, --netlist/--disasm/--stats/--bare-metal
├── runtime.s      # MAP_JIT/mprotect fabric, 256 MB BRAM arena, timer, float & file I/O
├── bm_stub.s      # Bare-metal ARM64 EL1 boot header, PL011 UART0 & BRAM drivers, PSCI
├── lexer.s        # Indentation-aware Python scanner (int/float/str/ops + line numbers)
├── synth.s        # Recursive-descent parser -> FPGA HLS Netlist (MUX/FFLOP/Globals/BRAM)
├── opt.s          # Constant prop, pow2 SR, Int & FP DSP FMA fusion, dead-wire pruning
├── pnr.s          # Place & Route linear-scan register pinning (x19..x28, x9..x15)
└── bitstream.s    # Direct 32-bit ARM64 machine-code encoder & branch fixup patcher
examples/          # Bare-metal PyOS kernel, 3D raytracer, DLX & MRV Sudoku solvers
tests/             # 11-test differential correctness suite against CPython
bench/             # Reproducible benchmarks vs. CPython, clang (-O0/-O2/-O3), clang++ (-O3)
docs/              # Deep-dive documentation & rendered 3D raytracer preview
```

Dive deeper in [`docs/`](docs/README.md):
- [Philosophy](docs/philosophy.md) — Why compile Python like an FPGA?
- [Architecture](docs/architecture.md) — Full IR, register partition, and ARM64 encoding spec
- [Performance](docs/performance.md) — Detailed C / C++ / CPython analysis & microarchitectural breakdown
- [Risks & Limitations](docs/risks.md) — Semantic differences, capacity bounds, and security considerations

## License

[MIT](LICENSE)
