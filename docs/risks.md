# Risks, Limitations & Mitigations

PyFabric achieves microsecond compilation, a ~150 KB binary, and near-C execution speed by making deliberate architectural trade-offs. This document catalogs the technical risks, semantic differences from CPython, and engineering boundaries you should understand before relying on or extending PyFabric.

---

## 1. Semantic Differences from Standard CPython

| Risk Area | Behavior in CPython | Behavior in PyFabric | Severity | Mitigation / Roadmap |
| :--- | :--- | :--- | :--- | :--- |
| **Integer Overflow** | Arbitrary-precision `BigInt` (never overflows) | Fixed **64-bit signed two's-complement** (`int64_t`, wraps silently on overflow) | **High** for crypto/combinatorics | Documented hardware semantics; optional overflow-trap mode (`adds`/`smulh` checks) can be added as a CLI flag. |
| **Division by Zero** | Raises `ZeroDivisionError` | Integer `sdiv` returns `0`; float `fdiv` produces IEEE-754 `inf`/`nan` | **Medium** | Optional `--safe` flag can emit `cbz xm, _rt_divzero` before `sdiv`. |
| **BRAM Array Bounds** | Raises `IndexError` on out-of-bounds access | No runtime bounds check (raw `[xbase, xidx, lsl #3]` load/store, like C) | **High** (memory corruption / SIGSEGV) | Optional `--bounds-check` flag emitting `cmp xidx, xlen; b.hs _rt_oob` against `[xarr, #-8]`. |
| **Float Parameters in `def`** | Dynamic typing (any parameter accepts `float` or `int`) | Parameters default to `int` unless annotated `: float` (and `-> float` for float returns) | **Low** | Standard Python 3 type annotations (`def f(x: float) -> float:`) work identically in both PyFabric and CPython. |
| **Dynamic Typing & Objects** | Variables can hold strings, dicts, classes, tuples, `None` | Runtime wires are `int64`, `f64`, or BRAM array pointers; strings are literals for `print()` / file paths | **Expected** (scope) | NaN-boxing or tagged 64-bit values if dynamic objects are desired later. |
| **Recursion Depth** | Raises `RecursionError` at depth ~1,000 | Uses native OS thread stack (~8 MB, ~100k+ normal frames; **O(1) infinite** for tail recursion via `OP_CORE_TAIL`) | **Low** | Non-tail infinite recursion triggers OS guard-page `SIGSEGV` instead of a Python exception. |

---

## 2. Capacity & Memory Limits (Static Buffers — Hardened in Phase 2)

Because PyFabric eliminates heap `malloc` inside the compiler, every internal table has a compile-time cap in [src/defs.inc](file:///Users/lasarux/ai/projects/python/src/defs.inc). All major capacity tables enforce explicit overflow checks and exit cleanly with diagnostic messages rather than silently corrupting memory:

| Resource | Limit | Overflow Handling |
| :--- | :--- | :--- |
| Source file size (`SRC_BUF_SIZE`) | 1 MB | Truncated safely at `SRC_BUF_SIZE - 1` |
| Token count (`MAX_TOKENS`) | 131,072 tokens | Bounds-checked in `.Lemit_tok` → clean exit |
| Netlist nodes (`MAX_NODES`) | 65,534 nodes (`u16` max) | Bounds-checked in `.Lemit_node` → clean exit |
| Constant pool (`MAX_CONSTS`) | 32,768 constants | Bounds-checked in `.Lemit_const` & `.Ladd_const_val` |
| IP Cores (`MAX_CORES`) | 512 functions | Bounds-checked in Pass A prescan |
| Locals per IP Core (`MAX_LOCALS`) | 64 Flip-Flops | Bounds-checked in `.Llookup_or_add_local` |
| Module Globals (`MAX_GLOBALS`) | 128 Global Flip-Flops | Bounds-checked in `.Lregister_global` |
| JIT code buffer (`JIT_BUF_SIZE`) | 1 MB (262,144 ARM64 insns) | Bounds-checked in `.Lemit32` |
| Stack frame size per Core | 4 KB (`imm12` limit) | Bounds-checked in `.Lemit_one_core` |
| BRAM arena (`BRAM_ARENA_SIZE`) | 256 MB lazy-paged bump arena | Bounds-checked in `_rt_bram_alloc` (no GC/free until exit) |
| Function call arguments | 8 parameters (`x0`–`x7`) | Bounds-checked in `.Lcall_args_loop` |
| List literal length | 64 elements (use `[0] * N` for larger) | Bounds-checked in `.Llist_el_loop` |

---

## 3. Security & Platform Risks

### 3.1 JIT Memory Permissions (macOS & Linux)
- **macOS Apple Silicon**: Uses `mmap(..., MAP_JIT)` + `pthread_jit_write_protect_np`. Works out of the box for local ad-hoc signed binaries; notarized Hardened Runtime builds require the `com.apple.security.cs.allow-jit` entitlement.
- **Linux AArch64**: Uses standard `mmap(..., PROT_RW)` → `mprotect(..., PROT_RX)` + bare-metal ARM64 `dc cvau`/`ic ivau` cache synchronization. May be blocked on systems enforcing strict SELinux `execmem` restrictions. *(Note: Linux AArch64 support is implemented via assembly macros and `Makefile` auto-detection; verified statically on macOS — test directly on your target Linux ARM64 host.)*

### 3.2 Untrusted Python Input
- Because PyFabric executes generated native machine code directly in the same process without BRAM bounds checks or sandboxing, **running untrusted Python code carries the same risk as running untrusted C code** (arbitrary memory read/write via out-of-bounds `arr[i]`).
- **Mitigation**: Only compile trusted scripts, or run `pyfabric` inside an OS sandbox (`sandbox-exec` / container) and enable runtime bounds checks if adapting for multi-tenant use.

### 3.3 ISA Specificity
- PyFabric targets **ARM64 (AArch64)** only (macOS Apple Silicon & Linux AArch64). Supporting x86-64 or RISC-V would require rewriting the assembly codebase.

---

## 4. Compiler Engineering & Optimization Trade-Offs

### 4.1 Speculative MUX Safety
- Pure `if/else` blocks synthesize into branchless `OP_MUX` (`csel`), evaluating both arms unconditionally. PyFabric automatically disables MUX synthesis when branches contain function calls, BRAM memory accesses, or global writes.

### 4.2 Maintenance & Verification Discipline
- Hand-written ARM64 assembly gives unmatched binary minimalism (~150 KB) and microsecond compile latency, at the cost of manual register discipline. Every change should be validated against the differential suite ([tests/run_tests.py](file:///Users/lasarux/ai/projects/python/tests/run_tests.py)) and inspected via `--netlist` / `--disasm`.

### 4.3 Remaining Optimization Headroom vs. `clang -O3`
- Adding immediate-operand ALU lowering (`add xd, xn, #imm12`), fused compare-and-branch (`cmp` + `b.cond`), direct Flip-Flop destination coalescing, and loop-invariant constant hoisting (outlined in [performance.md](performance.md#4-roadmap-to-10x12x-of-clang--o3)) would cut tight-loop instruction counts by ~40%–60%.
