# Philosophy: Compiling Python Like an FPGA

## The Core Question

Most Python compilers fall into one of two extremes:
1. **Heavyweight AOT/JIT toolchains** (LLVM, Cranelift, PyPy, GraalPy): hundreds of thousands to millions of lines of code, tens to hundreds of megabytes of binaries, and tens to hundreds of milliseconds of compilation latency.
2. **Toy bytecode interpreters**: tiny and fast to start, but 50×–150× slower than native hardware because every operation pays dispatch, boxing, and stack-traffic overhead.

**PyFabric** asks a different question:

> *What happens if you stop thinking of a modern superscalar CPU as a sequential bytecode machine, and instead treat it as a **reconfigurable FPGA fabric** programmed directly by a tiny single-file-scale EDA toolchain?*

---

## Five Foundational Principles

### 1. Spatial Netlists Over Pointer-Chasing ASTs
Traditional compilers allocate recursive AST nodes on the heap, lower them to a Control-Flow Graph (CFG) of basic blocks, construct SSA form with dominance frontiers, lower again to Machine IR, and run graph-coloring register allocation.

In an FPGA High-Level Synthesis (HLS) flow, a program is simply a **wired circuit** — a flat indexed list of primitive hardware gates connected by wire IDs:
- Every operation in PyFabric is a **fixed 16-byte node** in a static contiguous array (`_g_nodes[16384]`).
- Every wire reference is a **16-bit integer index**, not a 64-bit heap pointer.
- Zero `malloc`, zero `free`, zero garbage collection, zero tree traversals.

Indexing wire `w` is literally one ARM64 instruction (`add x1, x_base, w, uxtw #4`). Because wires are immutable SSA-like values inside straight-line segments, constant propagation, algebraic simplification, DSP fusion, and backwards dead-wire pruning each fit in ~100–250 lines of clean assembly.

### 2. Predication Over Branching ("Everything Pure Is a MUX")
On an FPGA, conditional logic like:
```python
if x % 2 == 0:
    x = x // 2
else:
    x = 3 * x + 1
```
does not split control flow — it synthesizes a **2:1 Multiplexer (`MUX`)** that computes both paths combinationally and selects the output using the condition signal.

On modern out-of-order CPUs (especially Apple Silicon with deep pipelines and 8-wide execution), unpredictable branches (like Collatz parity, binary-search comparisons, clamps, `min`/`max`, `abs`) cost **12–18 cycles per misprediction**. By detecting pure `if/else` blocks and ternaries at synthesis time and emitting `OP_MUX` → ARM64 `cmp` + `csel`, PyFabric eliminates branch mispredictions entirely without needing a profile-guided optimizer.

### 3. Hardware Slices Over Generic Instructions
FPGAs pack adjacent logic into dedicated silicon blocks (DSP48 multiply-accumulate slices, BRAM banks, clocked Flip-Flops). Apple Silicon's AArch64 ISA already has direct silicon equivalents:
- **DSP Slices**: `a * b + c` → `madd`, `c - a * b` → `msub`, `a + (b << k)` → `add xd, xn, xm, lsl #k`.
- **Clocked Flip-Flops**: Loop-carried variables pin directly to callee-saved registers `x19`–`x28`, keeping hot loops completely register-resident with zero stack loads/stores.
- **BRAM Banks**: Flat contiguous unboxed `int64_t` arrays accessed via single-instruction scaled addressing (`ldr xt, [xbase, xidx, lsl #3]`), using wire-level `FLAG_NONNEG` range proofs (analogous to hardware bit-width/signedness analysis) to elide negative-index fixups inside `range()` loops.
- **Exact Python Arithmetic Without Branches**: Because two's-complement arithmetic right shift (`asr`) and masking (`and #(2^k-1)`) both floor toward $-\infty$, Python's signed `// 2^k` and `% 2^k` strength-reduce unconditionally — and general `//` and `%` use a 6-instruction branchless `sdiv` + `msub` + `ccmp` + `csel` circuit.

### 4. Sub-Millisecond "Flash & Run" Compilation
An FPGA bitstream is flashed directly into fabric and starts running immediately. PyFabric compiles Python straight to raw 32-bit ARM64 instruction words in a `MAP_JIT` buffer in **27–60 microseconds** — **~3,000× faster to compile than `clang -O3`** (~100–150 ms).

For short-to-medium scripts (runtime < 100 ms), **PyFabric finishes compiling AND executing before `clang -O3` even finishes compiling the C source.**

### 5. Radical Minimalism in Pure Assembly
Writing the compiler itself in pure ARM64 assembly enforces extreme architectural discipline:
- **No accidental complexity**: Every feature must justify its exact instruction budget.
- **Zero dependency supply chain**: Only `/usr/bin/as`, `/usr/bin/ld`, and macOS `libSystem`.
- **Direct hardware sympathy**: The compiler's own binary is **~120 KB** (fitting comfortably inside a single Apple Silicon L1/L2 cache slice), which is a major reason compilation takes ~30 microseconds.

---

## What PyFabric Is (and Is Not)

- **PyFabric IS**: A proof-of-concept and high-speed native compiler for algorithmic, numeric, loop-heavy, and array-processing Python — demonstrating how an FPGA EDA mental model yields near-C execution speed with microsecond compile times in a 120 KB zero-dependency binary.
- **PyFabric IS NOT**: A drop-in replacement for CPython's dynamic object model (`ctypes`, C-extensions, metaclasses, arbitrary-precision BigInts, exceptions, or stdlib ecosystem). Those intentionally live outside the "synthesizable Python" subset, just as only a synthesizable subset of Verilog/C++ maps to real FPGA silicon.
