# PyFabric Documentation

**PyFabric** is a minimal, FPGA-inspired, direct-to-machine-code Python compiler written in **pure ARM64 assembly** (~150 KB standalone binary, zero C/LLVM/Python runtime dependencies, supporting **macOS Apple Silicon** and **Linux AArch64**).

Instead of interpreting bytecode on a stack VM or lowering through heavyweight multi-pass SSA frameworks, PyFabric models compilation as **FPGA High-Level Synthesis (HLS)**: synthesizing Python source directly into a flat 16-byte hardware circuit netlist (Wires, LUTs, Branchless MUXes, Integer & FP DSP Slices, Flip-Flops, Global Flip-Flops, and BRAM Banks), optimizing the circuit in-place, pinning Flip-Flops to physical ARM64 registers via linear-scan Place & Route, and flashing raw 32-bit AArch64 machine code directly into executable JIT memory in **~30–60 microseconds**.

## Documentation Index

| Document | Focus |
| :--- | :--- |
| [philosophy.md](philosophy.md) | Why model a Python compiler like an FPGA EDA toolchain? Design principles, trade-offs, and why pure ARM64 assembly makes the compiler both smaller and faster. |
| [architecture.md](architecture.md) | Complete technical specification of the 6-stage synthesis pipeline, the 16-byte flat netlist IR, IEEE-754 `f64` bit-unified wire fabric, module globals, register partition, ARM64 encodings, and Darwin/Linux JIT mechanics. |
| [performance.md](performance.md) | Real measured benchmarks comparing **PyFabric** against **pure C (`clang -O0/-O2/-O3`)**, **C++ (`clang++ -O3`)**, and **CPython 3.15.2**, covering pure execution speed, compile latency, and end-to-end time. |
| [risks.md](risks.md) | Honest analysis of security, correctness, portability, semantic gaps vs. full Python, capacity limits, and maintenance risks — plus concrete mitigations. |

## Quick CLI Reference

```sh
make                                        # Assemble & link ./pyfabric (~150 KB, 84 KB stripped)
./pyfabric script.py [arg0 arg1..]          # Direct compile (~30 us) & bare-metal JIT execution
./pyfabric -e "print(sqrt(81.0))"           # Inline execution
./pyfabric --netlist prog.py                # Inspect synthesized FPGA circuit netlist
./pyfabric --disasm prog.py                 # Dump raw 32-bit ARM64 bitstream hex words
./pyfabric --stats prog.py                  # Print compile/run timing, gate pruning, DSP/MUX telemetry
./pyfabric --bare-metal -o pyos.bin pyos.py # Emit standalone bootable ARM64 EL1 kernel image
make test                                   # Run 11-test differential & I/O suite against CPython
python3 bench/benchmark.py                  # Benchmark PyFabric vs CPython
python3 bench/benchmark_vs_c.py             # Benchmark PyFabric vs C (-O0/-O2/-O3) & C++ (-O3)
python3 bench/benchmark_sudoku_dlx_vs_c.py  # Benchmark Knuth DLX Sudoku vs C / C++ / CPython
```
