# Architecture Specification

## 1. High-Level Pipeline

PyFabric is structured as a 6-stage FPGA EDA toolchain implemented across 7 pure Apple Silicon ARM64 assembly modules (`src/*.s`) plus shared definitions (`src/defs.inc`). Every stage reads and writes static fixed-stride tables in `.bss` with **zero dynamic heap allocation**.

```mermaid
flowchart LR
    Src["Python Source (256 KB static buf)"] --> Lex["1. Lexer (src/lexer.s)"]
    Lex --> Synth["2. HLS Synthesizer (src/synth.s)"]
    Synth --> Opt["3. Logic Optimizer (src/opt.s)"]
    Opt --> PnR["4. Place & Route (src/pnr.s)"]
    PnR --> Bit["5. ARM64 Bitstream (src/bitstream.s)"]
    Bit --> Run["6. MAP_JIT Fabric (src/runtime.s)"]
```

### Module Inventory

| File | Responsibility |
| :--- | :--- |
| [src/defs.inc](file:///Users/lasarux/ai/projects/python/src/defs.inc) | Token IDs, 83 netlist opcodes (`OP_NOP`..`OP_MUX_CMP_IMM`), 16-byte struct offsets, Phase 2 capacities (64K nodes / 256 MB BRAM), bare-metal RAM layout, and dual-OS Darwin/Linux macros. |
| [src/main.s](file:///Users/lasarux/ai/projects/python/src/main.s) | CLI parser (`--netlist`, `--disasm`, `--stats`, `--bare-metal -o`, `-e`, plus script arg forwarding), file/inline loader, nanosecond telemetry, kernel binary writer, netlist & bitstream dumpers. |
| [src/runtime.s](file:///Users/lasarux/ai/projects/python/src/runtime.s) | Dual-OS JIT fabric setup (`MAP_JIT` + `pthread_jit_write_protect_np` on macOS; `mmap` + `mprotect` + bare-metal `dc cvau`/`ic ivau` on Linux AArch64), 256 MB BRAM bump-allocator with 128-bit NEON `stp q0, q0` fill, `mach_absolute_time`/`clock_gettime` timer, float parse/print, line-numbered error diagnostics, and file/stdin/CLI I/O pins. |
| [src/bm_stub.s](file:///Users/lasarux/ai/projects/python/src/bm_stub.s) | Position-independent bare-metal ARM64 boot image blob: 64-byte standard `"ARM\x64"` boot header, EL1 FP/SIMD enable (`CPACR_EL1`), 8 MB kernel stack, PL011 UART0 (`0x09000000`) serial driver, bare-metal BRAM bump allocator, and PSCI `SYSTEM_OFF` shutdown. |
| [src/lexer.s](file:///Users/lasarux/ai/projects/python/src/lexer.s) | Indentation-stack tokenizer emitting fixed 16-byte tokens into `_g_tokens[131072]` with line tracking; scans decimal/hex/bin ints, IEEE-754 float literals (`3.14`, `1e-5`), strings, `global`, `->`, `/=`, and operators. |
| [src/synth.s](file:///Users/lasarux/ai/projects/python/src/synth.s) | Two-pass HLS frontend: Pass A pre-scans all `def` IP Cores (including `: float` / `-> float` annotations) and discovers shared module-level globals; Pass B synthesizes `__main__` first (propagating global types) then all `def` IP Cores directly into `_g_nodes[65534]`. |
| [src/opt.s](file:///Users/lasarux/ai/projects/python/src/opt.s) | In-place netlist optimization: Copy bypass, Constant Propagation, Algebraic/Pow2 & Odd-Multiplier (`*3/*5/*9`) Strength Reduction, Immediate ALU (`ADD/SUB/CMP_IMM`), Fused Compare-Branch & Compare-MUX (`BR_CMP`, `BR_CMP_IMM`, `MUX_CMP_IMM`), Integer & FP DSP Slice Fusion (`MADD`, `MSUB`, `ADD_SHL`, `FMADD`, `FMSUB`), and Backwards Liveness DCE. |
| [src/pnr.s](file:///Users/lasarux/ai/projects/python/src/pnr.s) | Linear-scan register allocator: computes `last_use[]` and `call_prefix[]`, pins Flip-Flops to `x19`–`x28`, coalesces single-use ALU destinations directly into Flip-Flops, allocates combinational wires to `x9`–`x15`, and spills cleanly across calls & I/O pins. |
| [src/bitstream.s](file:///Users/lasarux/ai/projects/python/src/bitstream.s) | Direct 32-bit AArch64 instruction encoder (immediate/register ALU, logical bitmask `AND`, fused `CMP+B.cond`/`CSEL`, opt-in `--bounds-check`, hardware IEEE-754 FP & FMA, branchless MUX & floor div/mod, BRAM, Global Flip-Flops, I/O pins) + forward branch/call fixup patcher. |
| [src/verilog.s](file:///Users/lasarux/ai/projects/python/src/verilog.s) | Synthesizable Verilog-2001 HLS RTL backend (`--verilog`): partitions each IP Core's netlist into basic-block FSM states, inserts cross-block SSA pipeline registers, and emits Verilator-clean 2-process FSMD modules (`always @(*)` + `always @(posedge clk)`). |
| [src/api.s](file:///Users/lasarux/ai/projects/python/src/api.s) | Embeddable C-ABI library interface (`libpyfabric.dylib`/`.so`): multi-kernel 4 MB `MAP_JIT` slab, longjmp error trapping (`pf_last_error()`), automatic AAPCS64 `d0..d7` float-ABI adapter stubs, and `: ptr` / `: fptr` zero-copy C/NumPy pointer support. |

---

## 2. Core Data Structures

### 2.1 Token (16 bytes)
```text
+0  u16  kind   (TOK_EOF=0 .. TOK_RSHIFTEQ=86)
+2  u16  len    (slice length for IDENT/STR)
+4  u32  line   (1-based source line number)
+8  i64  val    (int64 literal, src ptr for IDENT, or _g_str_pool offset for STR)
```

### 2.2 Circuit Netlist Node (16 bytes)
```text
+0  u8   opcode (OP_NOP=0 .. OP_MUX_CMP_IMM=82)
+1  u8   flags  (bit0=LIVE, bit1=PURE, bit2=NONNEG, bit3=BOOL, bit4=PINNED, bit5=DEAD)
+2  u8   reg    (physical reg 0..28, 0xFE=REG_SPILLED, 0xFF=REG_NONE)
+3  u8   aux    (ARM64 CC_*, shift amt 0..63, arg index, or BRAM nonneg fast-path bit)
+4  u16  in0    (input wire A index, or 0xFFFF = WIRE_NONE)
+6  u16  in1    (input wire B index)
+8  u16  in2    (input wire C: MUX cond / DSP acc / BRAM store value)
+10 u16  next   (spill slot index for spilled wires, or string length for OP_IO_PRINT_STR)
+12 i32  imm    (const_pool idx / str_pool offset / label_id / local slot / core_id)
```

### 2.3 IP Core Descriptor (48 bytes)
Each `def` function (and Core 0 = `__main__`) gets an entry in `_g_cores[128]`:
- `name_ptr`, `name_len`, `num_params`
- `start_node`, `end_node` (contiguous slice in `_g_nodes[]`)
- `num_locals`, `num_spills`, `has_calls`
- `jit_offset` (byte offset of prologue entry for `BL`)
- `body_offset` (byte offset right after prologue for zero-stack `OP_CORE_TAIL` feedback `B`)

---

## 3. Synthesis & Optimization Passes

### 3.1 Hybrid Spatial Dataflow + Flip-Flop Model (`src/synth.s`)
- **Inside a straight-line basic block**: Each variable maps to its latest SSA wire ID in `_s_var_wire[slot]` with a `_s_var_dirty[slot]` bit. Repeated assignments (`x = a * b; y = x + c`) connect wires directly without touching Flip-Flops, enabling DSP fusion and dead-store elimination.
- **Across control-flow boundaries** (`while`, `for`, general `if/elif/else`, short-circuit `and`/`or`): Dirty wires latch via `OP_FFLOP_WR` and `_s_var_wire[]` invalidates so subsequent reads emit `OP_FFLOP_RD`.
- **Automatic Branchless MUX Synthesis**: When `if cond:` is followed by 1–4 pure assignments and `else:` with 1–4 pure assignments (verified via `.Lcan_mux_if_else` lookahead), `synth.s` snapshots the wire table, synthesizes both arms combinationally, and emits `OP_MUX(w_then, w_else, w_cond)` for every modified variable — **zero control-flow branches**.
- **Tail-Call Feedback**: When `return <self>(args...)` is detected, `synth.s` emits `OP_CORE_TAIL`, which lowers to an unconditional branch `B body_offset` right after the callee-saved prologue (O(1) stack space).
- **Non-Negative Range Proofs**: Constants $\ge 0$, `abs()`, `len()`, `% 2^k`, and loop variables of `for i in range(0, n)` (positive constant step, non-negative start) carry `FLAG_NONNEG`. Any `OP_BRAM_LD`/`OP_BRAM_ST` indexed by a `FLAG_NONNEG` wire sets `aux = 1`, enabling the 1-instruction BRAM fast path.

### 3.2 Hardware Logic Optimizer (`src/opt.s`)
Runs per IP Core in three linear passes:
1. **Constant Propagation & Strength Reduction**:
   - Bypasses `OP_COPY` chains on all inputs.
   - Evaluates constant unary, binary (including exact Python floor `//` and `%`), comparison, and constant-selector `OP_MUX` nodes at compile time.
   - Simplifies identities (`x+0`, `x-0`, `x*1`, `x*0`).
   - Reduces power-of-2 operations unconditionally for all signed 64-bit integers:
     - `x * 2^k` → `OP_SHL_IMM(x, k)`
     - `x // 2^k` → `OP_SHR_IMM(x, k)` *(exact because arithmetic right shift floors toward $-\infty$)*
     - `x % 2^k` → `OP_AND_IMM(x, 2^k - 1)` *(exact and sets `FLAG_NONNEG`)*
2. **DSP Slice Fusion**:
   - `OP_ADD(OP_MUL(a, b), c)` → `OP_DSP_MADD(a, b, c)`
   - `OP_SUB(c, OP_MUL(a, b))` → `OP_DSP_MSUB(a, b, c)`
   - `OP_ADD(a, OP_SHL_IMM(b, k))` → `OP_DSP_ADD_SHL(a, b, k)`
   - Guarded by basic-block start index so fused inputs are guaranteed dominating.
3. **Dead-Wire Pruning (DCE)**:
   - Seeds `FLAG_LIVE` on side-effecting roots (`FFLOP_WR`, `BRAM_ALLOC`/`LD`/`ST`, control flow, calls, `RET`, `IO_*`) and propagates `FLAG_LIVE` backwards through `in0`/`in1`/`in2`. Unmarked pure nodes receive `FLAG_DEAD` and are skipped by Place & Route and Bitstream Gen.

---

## 4. Register Fabric Partition & Calling Convention (`src/pnr.s`)

```text
+-----------+--------------------------------------------------------------+
| Registers | Role in Synthesized IP Core Bitstream                        |
+-----------+--------------------------------------------------------------+
| x0 .. x7  | ABI call arguments & return value; free scratch during ops   |
| x8,x16,x17| Dedicated Bitstream Emitter scratch (never allocated by PnR) |
| x9 .. x15 | 7 fast combinational wire registers (caller-saved)           |
| x18       | UNTOUCHED (reserved by Apple Darwin ARM64 platform ABI)      |
| x19 .. x28| 10 pinned Flip-Flop registers (slots 0..9, callee-saved)     |
| x29, x30  | Frame pointer (FP) and Link register (LR)                    |
| sp        | 16-byte aligned stack pointer (positive [sp, #off] frame)    |
+-----------+--------------------------------------------------------------+
```

### Zero-Cost Flip-Flop Pinning with Swap Safety
When `OP_FFLOP_RD(slot)` reads a pinned slot (`0..9`), `pnr.s` scans `(i, last_use[i])` for any intervening `OP_FFLOP_WR(slot)`.
- If none exists (the common loop case), `OP_FFLOP_RD` pins directly to `x19 + slot` with `FLAG_PINNED` — **0 instructions emitted**.
- If a write occurs before `last_use[i]` (e.g., `old_a = a; a = b`), `pnr.s` allocates a regular wire register (`x9`–`x15`) so the old value is safely preserved before the Flip-Flop latches.

### Stack Frame Layout (16-Byte Aligned)
```text
[sp + 0 .. saved_pairs*16 - 1]                  Saved callee-saved Flip-Flop pairs (only used pairs!)
[sp + extra_base .. spill_base - 1]             Extra Flip-Flops (slots 10..63, if any)
[sp + spill_base .. frame_size - 1]             Spilled combinational wires (cross-call or >7 live)
[x29 + 0], [x29 + 8]                            Saved caller FP (x29) and LR (x30)
```

---

## 5. ARM64 Bitstream & Darwin `MAP_JIT` Execution (`src/bitstream.s`, `src/runtime.s`)

### Key Hardware Instruction Lowerings

| Netlist Op | Emitted ARM64 Machine Code |
| :--- | :--- |
| `OP_DSP_MADD` / `MSUB` | `madd` / `msub xd, xn, xm, xa` (1 insn) |
| `OP_DSP_FMADD` / `FMSUB` | `fmov d0..d2` + `fmadd` / `fmsub d0, d0, d1, d2` + `fmov xd, d0` (hardware IEEE-754 FMA) |
| `OP_DSP_ADD_SHL` | `add xd, xn, xm, lsl #k` (1 insn) |
| `OP_FADD`..`FDIV`, `FSQRT` | Bit-unified 64-bit wire (`FLAG_FLOAT`): `fmov` + `fadd`/`fsub`/`fmul`/`fdiv`/`fsqrt` + `fmov` |
| `OP_ITOF` / `OP_FTOI` | `scvtf d0, xn; fmov xd, d0` / `fmov d0, xn; fcvtzs xd, d0` |
| `OP_MUX` | `cmp xcond, #0; csel xd, xt, xf, ne` (2 insns, branchless — works for both `int64` & `f64`!) |
| `OP_ABS` / `OP_FABS` | `cmp xn, #0; csneg xd, xn, xn, ge` / `fabs d0, d0` |
| `OP_DIV` / `OP_MOD` | `sdiv` + `msub` + `eor` + `cmp` + `ccmp #0, #0, ne` + `cset`/`sub` or `add`/`csel` (branchless, exact Python signed floor semantics) |
| `OP_BRAM_LD` (`NONNEG`) | `ldr xd, [xarr, xidx, lsl #3]` (1 insn) |
| `OP_BRAM_LD` (general) | `ldur x16, [xarr, #-8]; add x17, xidx, x16; cmp xidx, #0; csel x16, x17, xidx, lt; ldr xd, [xarr, x16, lsl #3]` (5 insns, branchless negative indexing) |
| `OP_BRAM_LEN` | `ldur xd, [xarr, #-8]` (1 insn) |
| `OP_GLOB_RD` / `OP_GLOB_WR` | Direct 64-bit load/store to static `_g_globals[slot]` bank (shared across `__main__` and `def`s) |
| `OP_CORE_CALL` / `TAIL` | Direct PC-relative `bl #imm26` / `b #body_offset` within the 1 MB JIT buffer |
| Host runtime & File/CLI I/O | `movz`/`movk x16, #addr48; blr x16` (handles arbitrary >128 MB ASLR gap) |

### Dual-OS W^X Flash Sequence (`src/runtime.s`) & Bare-Metal Kernel Mode (`src/bm_stub.s`)
- **macOS Apple Silicon (`arm64-apple-darwin`)**: `mmap(..., PROT_RWX, MAP_PRIVATE|MAP_ANON|MAP_JIT)` → `pthread_jit_write_protect_np(0)` → emit bitstream → `pthread_jit_write_protect_np(1)` → `sys_icache_invalidate` → `blr x_entry`.
- **Linux AArch64 (`aarch64-linux-gnu`)**: `mmap(..., PROT_RW, MAP_PRIVATE|MAP_ANONYMOUS)` → emit bitstream → `mprotect(..., PROT_RX)` → bare-metal ARM64 `dc cvau` + `dsb ish` + `ic ivau` + `dsb ish` + `isb` cache sync → `blr x_entry`.
- **Bare-Metal EL1 Kernel (`--bare-metal -o kernel.bin`)**: Copies `_bm_blob_start.._bm_blob_end` (64-byte `"ARM\x64"` boot header + EL1 setup + PL011 UART0 driver + bare-metal BRAM allocator) to offset `0`, patches `bl __main__`, routes globals to physical RAM `0x41000000` and BRAM to `0x42000000`, appends `_g_str_pool` at image tail, and lowers MMIO (`peek8/32/64`, `poke8/32/64` + `dmb sy`) and ARM64 system registers (`CurrentEL`, `CNTPCT_EL0`, `CNTFRQ_EL0`, `wfi`, PSCI `hvc #0`). Boots directly under `qemu-system-aarch64 -M virt -kernel kernel.bin`.
