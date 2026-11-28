#!/usr/bin/env python3
"""Head-to-head benchmark of Knuth's Dancing Links (DLX) + Forcing-Chain Sudoku Solver:
PyFabric vs Pure C (clang -O0/-O2/-O3) vs Pure C++ (clang++ -O3) vs CPython 3.15.
"""
import os
import re
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PYFABRIC = os.path.join(ROOT, "pyfabric")
SUDOKU_PY = os.path.join(ROOT, "examples", "sudoku_dlx.py")

C_SOLVER_BODY = r"""
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static inline uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

#define MAX_DLX 3400
static int64_t PUZZLE[81], SOLVED[81];
static int64_t DLX_L[MAX_DLX], DLX_R[MAX_DLX], DLX_U[MAX_DLX], DLX_D[MAX_DLX];
static int64_t DLX_COL[MAX_DLX], DLX_SZ[326], DLX_ROW[MAX_DLX], DLX_ANS[81];
static int64_t DLX_NEXT = 0, DLX_NODES = 0;

static int64_t PEERS[81 * 20], UNITS[27 * 9], CAND[81], SCRATCH[81], UNION_GRID[81];
static int64_t FC_ELIMS = 0, FC_CELL_VERITY = 0, FC_SINGLES = 0, FC_HIDDEN = 0;

static inline int64_t box_of(int64_t r, int64_t c) { return (r / 3) * 3 + (c / 3); }

static void reset_puzzle(void) {
    for (int64_t i = 0; i < 81; i++) { PUZZLE[i] = 0; SOLVED[i] = 0; }
}

static void set_row(int64_t r, int64_t v) {
    for (int64_t k = 8; k >= 0; k--) {
        PUZZLE[r * 9 + k] = v % 10;
        v /= 10;
    }
}

static void dlx_init(void) {
    DLX_NODES = 0;
    for (int64_t i = 0; i < 325; i++) {
        DLX_L[i] = i - 1; DLX_R[i] = i + 1;
        DLX_U[i] = i; DLX_D[i] = i;
        DLX_COL[i] = i; DLX_SZ[i] = 0; DLX_ROW[i] = -1;
    }
    DLX_L[0] = 324; DLX_R[324] = 0;
    DLX_NEXT = 325;
}

static void dlx_add_row(int64_t r, int64_t c, int64_t d) {
    int64_t b = box_of(r, c);
    int64_t cols[4] = { 1 + r * 9 + c, 82 + r * 9 + d, 163 + c * 9 + d, 244 + b * 9 + d };
    int64_t row_code = r * 81 + c * 9 + d;
    int64_t base = DLX_NEXT;
    DLX_NEXT = base + 4;
    for (int64_t k = 0; k < 4; k++) {
        int64_t n = base + k;
        DLX_R[n] = base + ((k + 1) & 3);
        DLX_L[n] = base + ((k + 3) & 3);
        int64_t col = cols[k];
        int64_t u = DLX_U[col];
        DLX_D[u] = n; DLX_U[n] = u;
        DLX_D[n] = col; DLX_U[col] = n;
        DLX_COL[n] = col; DLX_ROW[n] = row_code;
        DLX_SZ[col]++;
    }
}

static void dlx_cover(int64_t c) {
    int64_t lc = DLX_L[c], rc = DLX_R[c];
    DLX_R[lc] = rc; DLX_L[rc] = lc;
    for (int64_t i = DLX_D[c]; i != c; i = DLX_D[i]) {
        for (int64_t j = DLX_R[i]; j != i; j = DLX_R[j]) {
            int64_t uj = DLX_U[j], dj = DLX_D[j];
            DLX_D[uj] = dj; DLX_U[dj] = uj;
            DLX_SZ[DLX_COL[j]]--;
        }
    }
}

static void dlx_uncover(int64_t c) {
    for (int64_t i = DLX_U[c]; i != c; i = DLX_U[i]) {
        for (int64_t j = DLX_L[i]; j != i; j = DLX_L[j]) {
            DLX_SZ[DLX_COL[j]]++;
            int64_t uj = DLX_U[j], dj = DLX_D[j];
            DLX_D[uj] = j; DLX_U[dj] = j;
        }
    }
    int64_t lc = DLX_L[c], rc = DLX_R[c];
    DLX_R[lc] = c; DLX_L[rc] = c;
}

static int64_t dlx_search(int64_t depth) {
    DLX_NODES++;
    if (DLX_R[0] == 0) {
        for (int64_t k = 0; k < depth; k++) {
            int64_t rc = DLX_ANS[k];
            int64_t r = rc / 81, rem = rc % 81, c = rem / 9, d = rem % 9;
            SOLVED[r * 9 + c] = d + 1;
        }
        return 1;
    }
    int64_t best_c = DLX_R[0], best_s = DLX_SZ[best_c];
    for (int64_t c = DLX_R[best_c]; c != 0; c = DLX_R[c]) {
        int64_t s = DLX_SZ[c];
        if (s < best_s) {
            best_s = s; best_c = c;
            if (s <= 1) break;
        }
    }
    if (best_s == 0) return 0;

    dlx_cover(best_c);
    for (int64_t r = DLX_D[best_c]; r != best_c; r = DLX_D[r]) {
        DLX_ANS[depth] = DLX_ROW[r];
        for (int64_t j = DLX_R[r]; j != r; j = DLX_R[j]) dlx_cover(DLX_COL[j]);
        if (dlx_search(depth + 1) == 1) return 1;
        for (int64_t j = DLX_L[r]; j != r; j = DLX_L[j]) dlx_uncover(DLX_COL[j]);
    }
    dlx_uncover(best_c);
    return 0;
}

static int64_t solve_dlx(void) {
    dlx_init();
    int64_t row_m[9] = {0}, col_m[9] = {0}, box_m[9] = {0};
    for (int64_t idx = 0; idx < 81; idx++) {
        int64_t v = PUZZLE[idx];
        if (v != 0) {
            int64_t r = idx / 9, c = idx % 9, d = v - 1, b = box_of(r, c);
            int64_t bit = 1LL << d;
            row_m[r] |= bit; col_m[c] |= bit; box_m[b] |= bit;
            SOLVED[idx] = v;
        }
    }
    for (int64_t r = 0; r < 9; r++) {
        for (int64_t c = 0; c < 9; c++) {
            if (PUZZLE[r * 9 + c] == 0) {
                int64_t used = row_m[r] | col_m[c] | box_m[box_of(r, c)];
                for (int64_t d = 0; d < 9; d++) {
                    if ((used & (1LL << d)) == 0) dlx_add_row(r, c, d);
                }
            }
        }
    }
    for (int64_t idx = 0; idx < 81; idx++) {
        int64_t v = PUZZLE[idx];
        if (v != 0) {
            int64_t r = idx / 9, c = idx % 9, d = v - 1, b = box_of(r, c);
            dlx_cover(1 + r * 9 + c);
            dlx_cover(82 + r * 9 + d);
            dlx_cover(163 + c * 9 + d);
            dlx_cover(244 + b * 9 + d);
        }
    }
    return dlx_search(0);
}

static void init_topology(void) {
    int64_t u = 0;
    for (int64_t r = 0; r < 9; r++) { for (int64_t c = 0; c < 9; c++) UNITS[u * 9 + c] = r * 9 + c; u++; }
    for (int64_t c = 0; c < 9; c++) { for (int64_t r = 0; r < 9; r++) UNITS[u * 9 + r] = r * 9 + c; u++; }
    for (int64_t br = 0; br < 9; br += 3) {
        for (int64_t bc = 0; bc < 9; bc += 3) {
            int64_t k = 0;
            for (int64_t dr = 0; dr < 3; dr++)
                for (int64_t dc = 0; dc < 3; dc++)
                    UNITS[u * 9 + k++] = (br + dr) * 9 + (bc + dc);
            u++;
        }
    }
    for (int64_t idx = 0; idx < 81; idx++) {
        int64_t r = idx / 9, c = idx % 9, b = box_of(r, c), p = 0;
        for (int64_t j = 0; j < 81; j++) {
            if (j != idx) {
                int64_t jr = j / 9, jc = j % 9;
                if (jr == r || jc == c || box_of(jr, jc) == b) PEERS[idx * 20 + p++] = j;
            }
        }
    }
}

static int64_t assign_in(int64_t *grid, int64_t cell, int64_t bit) {
    grid[cell] = bit;
    int64_t base = cell * 20;
    for (int64_t k = 0; k < 20; k++) {
        int64_t p = PEERS[base + k], old = grid[p];
        if ((old & bit) != 0) {
            int64_t nw = old ^ bit;
            if (nw == 0) return 0;
            grid[p] = nw;
        }
    }
    return 1;
}

static int64_t propagate_grid(int64_t *grid, int64_t track_stats) {
    int64_t changed = 1;
    while (changed != 0) {
        changed = 0;
        for (int64_t i = 0; i < 81; i++) {
            int64_t m = grid[i];
            if (m == 0) return 0;
            if ((m & (m - 1)) == 0) {
                int64_t base = i * 20;
                for (int64_t k = 0; k < 20; k++) {
                    int64_t p = PEERS[base + k], old = grid[p];
                    if ((old & m) != 0) {
                        int64_t nw = old ^ m;
                        if (nw == 0) return 0;
                        grid[p] = nw;
                        changed = 1;
                        if (track_stats == 1 && (nw & (nw - 1)) == 0) FC_SINGLES++;
                    }
                }
            }
        }
        for (int64_t u = 0; u < 27; u++) {
            int64_t ubase = u * 9;
            for (int64_t d = 0; d < 9; d++) {
                int64_t bit = 1LL << d, cnt = 0, pos = -1;
                for (int64_t k = 0; k < 9; k++) {
                    int64_t cell = UNITS[ubase + k];
                    if ((grid[cell] & bit) != 0) { cnt++; pos = cell; if (cnt > 1) break; }
                }
                if (cnt == 0) return 0;
                if (cnt == 1 && grid[pos] != bit) {
                    if (assign_in(grid, pos, bit) == 0) return 0;
                    changed = 1;
                    if (track_stats == 1) FC_HIDDEN++;
                }
            }
        }
    }
    return 1;
}

static int64_t run_digit_forcing_chains(void) {
    int64_t progress = 1;
    while (progress != 0) {
        progress = 0;
        if (propagate_grid(CAND, 1) == 0) return 0;
        for (int64_t i = 0; i < 81; i++) {
            int64_t m = CAND[i];
            if ((m & (m - 1)) != 0) {
                for (int64_t k = 0; k < 81; k++) UNION_GRID[k] = 0;
                int64_t valid_branches = 0, eliminated = 0;
                for (int64_t d = 0; d < 9; d++) {
                    int64_t bit = 1LL << d;
                    if ((CAND[i] & bit) != 0) {
                        for (int64_t k = 0; k < 81; k++) SCRATCH[k] = CAND[k];
                        int64_t ok = assign_in(SCRATCH, i, bit);
                        if (ok == 1) ok = propagate_grid(SCRATCH, 0);
                        if (ok == 0) {
                            CAND[i] ^= bit;
                            FC_ELIMS++;
                            eliminated = 1;
                            if (CAND[i] == 0) return 0;
                            if (propagate_grid(CAND, 1) == 0) return 0;
                            progress = 1;
                            break;
                        } else {
                            valid_branches++;
                            for (int64_t k = 0; k < 81; k++) UNION_GRID[k] |= SCRATCH[k];
                        }
                    }
                }
                if (eliminated == 0 && valid_branches >= 2) {
                    int64_t changed_here = 0;
                    for (int64_t k = 0; k < 81; k++) {
                        int64_t common = CAND[k] & UNION_GRID[k];
                        if (common != CAND[k]) { CAND[k] = common; FC_CELL_VERITY++; changed_here = 1; }
                    }
                    if (changed_here == 1) {
                        if (propagate_grid(CAND, 1) == 0) return 0;
                        progress = 1;
                    }
                }
            }
        }
    }
    return 1;
}

static int64_t analyze_with_forcing_chains(void) {
    FC_ELIMS = 0; FC_CELL_VERITY = 0; FC_SINGLES = 0; FC_HIDDEN = 0;
    for (int64_t i = 0; i < 81; i++) CAND[i] = 0x1FF;
    for (int64_t i = 0; i < 81; i++) if (PUZZLE[i] != 0) assign_in(CAND, i, 1LL << (PUZZLE[i] - 1));
    run_digit_forcing_chains();
    int64_t s = 0;
    for (int64_t i = 0; i < 81; i++) if (CAND[i] != 0 && (CAND[i] & (CAND[i] - 1)) == 0) s++;
    return s;
}

static int64_t verify_solution(void) {
    int64_t full = 0x3FE;
    for (int64_t r = 0; r < 9; r++) {
        int64_t rm = 0, cm = 0;
        for (int64_t c = 0; c < 9; c++) { rm |= 1LL << SOLVED[r * 9 + c]; cm |= 1LL << SOLVED[c * 9 + r]; }
        if (rm != full || cm != full) return 0;
    }
    for (int64_t br = 0; br < 9; br += 3)
        for (int64_t bc = 0; bc < 9; bc += 3) {
            int64_t bm = 0;
            for (int64_t dr = 0; dr < 3; dr++)
                for (int64_t dc = 0; dc < 3; dc++) bm |= 1LL << SOLVED[(br + dr) * 9 + (bc + dc)];
            if (bm != full) return 0;
        }
    for (int64_t i = 0; i < 81; i++) if (PUZZLE[i] != 0 && SOLVED[i] != PUZZLE[i]) return 0;
    return 1;
}

static void load_inkala(void) {
    reset_puzzle();
    set_row(0, 1800000000LL); set_row(1, 1003600000LL); set_row(2, 1070090200LL);
    set_row(3, 1050007000LL); set_row(4, 1000045700LL); set_row(5, 1000100030LL);
    set_row(6, 1001000068LL); set_row(7, 1008500010LL); set_row(8, 1090000400LL);
}
static void load_escargot(void) {
    reset_puzzle();
    set_row(0, 1100007090LL); set_row(1, 1030020008LL); set_row(2, 1009600500LL);
    set_row(3, 1005300900LL); set_row(4, 1010080002LL); set_row(5, 1600004000LL);
    set_row(6, 1300000010LL); set_row(7, 1040000007LL); set_row(8, 1007000300LL);
}
static void load_easter(void) {
    reset_puzzle();
    set_row(0, 1100000002LL); set_row(1, 1090400050LL); set_row(2, 1006000700LL);
    set_row(3, 1050903000LL); set_row(4, 1000070000LL); set_row(5, 1000850040LL);
    set_row(6, 1700000600LL); set_row(7, 1030009080LL); set_row(8, 1002000001LL);
}
static void load_platinum(void) {
    reset_puzzle();
    set_row(0, 1000000012LL); set_row(1, 1000000003LL); set_row(2, 1002300400LL);
    set_row(3, 1001800005LL); set_row(4, 1060070800LL); set_row(5, 1000009000LL);
    set_row(6, 1008500000LL); set_row(7, 1900040500LL); set_row(8, 1470006000LL);
}
"""

MAIN_INKALA_DLX = r"""
int main(void) {
    uint64_t t0 = now_ns();
    load_inkala();
    int64_t ok = solve_dlx();
    int64_t val = verify_solution();
    uint64_t t1 = now_ns();
    printf("%lld %lld %lld\n", (long long)ok, (long long)val, (long long)DLX_NODES);
    fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
"""

MAIN_FULL_SUITE = r"""
int main(void) {
    uint64_t t0 = now_ns();
    init_topology();
    int64_t sum_nodes = 0, sum_fc = 0;

    load_inkala();   solve_dlx(); sum_nodes += DLX_NODES; sum_fc += analyze_with_forcing_chains();
    load_escargot(); solve_dlx(); sum_nodes += DLX_NODES; sum_fc += analyze_with_forcing_chains();
    load_easter();   solve_dlx(); sum_nodes += DLX_NODES; sum_fc += analyze_with_forcing_chains();
    load_platinum(); solve_dlx(); sum_nodes += DLX_NODES; sum_fc += analyze_with_forcing_chains();

    uint64_t t1 = now_ns();
    printf("%lld %lld\n", (long long)sum_nodes, (long long)sum_fc);
    fprintf(stderr, "EXEC_US=%llu\n", (unsigned long long)((t1 - t0) / 1000ULL));
    return 0;
}
"""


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


def bench_c(compiler, flags, src_path, bin_path, runs=5):
    t0 = time.perf_counter()
    subprocess.run([compiler, *flags, src_path, "-o", bin_path], check=True)
    comp_ms = (time.perf_counter() - t0) * 1000.0
    best_us = None
    out = None
    for _ in range(runs):
        r = subprocess.run([bin_path], capture_output=True, text=True, check=True)
        out = r.stdout.strip()
        us = int(re.search(r"EXEC_US=(\d+)", r.stderr).group(1))
        if best_us is None or us < best_us:
            best_us = us
    return comp_ms, best_us, out


def bench_pyfabric(py_path, runs=5):
    best_exec_us = None
    best_comp_us = None
    out = None
    for _ in range(runs):
        r = subprocess.run([PYFABRIC, "--stats", py_path], capture_output=True, text=True, check=True)
        out = r.stdout.strip().splitlines()[0].strip()
        c_us = int(re.search(r"Compile time\s*:\s*(\d+)\s*us", r.stdout).group(1))
        e_us = int(re.search(r"Execute time\s*:\s*(\d+)\s*us", r.stdout).group(1))
        if best_exec_us is None or e_us < best_exec_us:
            best_exec_us = e_us
            best_comp_us = c_us
    return best_comp_us, best_exec_us, out


def bench_cpython(py_path, runs=3):
    best_us = None
    out = None
    # Wrap with in-process monotonic timer so we measure pure execution (no interpreter startup!)
    wrapper = f"""
import time, io, contextlib
with open({py_path!r}) as _f:
    _code = compile(_f.read(), {py_path!r}, 'exec')
_buf = io.StringIO()
_t0 = time.perf_counter_ns()
with contextlib.redirect_stdout(_buf):
    exec(_code, {{}})
_t1 = time.perf_counter_ns()
print(_buf.getvalue().strip().splitlines()[0])
print("EXEC_US=" + str((_t1 - _t0) // 1000))
"""
    for _ in range(runs):
        r = subprocess.run([sys.executable, "-c", wrapper], capture_output=True, text=True, check=True)
        lines = r.stdout.strip().splitlines()
        out = lines[0].strip()
        us = int(lines[1].split("=")[1])
        if best_us is None or us < best_us:
            best_us = us
    return best_us, out


def main():
    cc, cxx, sys_flags = resolve_toolchain()
    with open(SUDOKU_PY) as f:
        base_py = f.read().split("# RUN SUITE")[0]

    py_inkala = (
        base_py
        + """
reset_puzzle()
set_row(0, 1_800000000)
set_row(1, 1_003600000)
set_row(2, 1_070090200)
set_row(3, 1_050007000)
set_row(4, 1_000045700)
set_row(5, 1_000100030)
set_row(6, 1_001000068)
set_row(7, 1_008500010)
set_row(8, 1_090000400)
ok = solve_dlx()
print(ok, verify_solution(), DLX_NODES)
"""
    )

    py_full = (
        base_py
        + """
init_topology()
sum_nodes = 0
sum_fc = 0
reset_puzzle()
set_row(0, 1_800000000); set_row(1, 1_003600000); set_row(2, 1_070090200)
set_row(3, 1_050007000); set_row(4, 1_000045700); set_row(5, 1_000100030)
set_row(6, 1_001000068); set_row(7, 1_008500010); set_row(8, 1_090000400)
solve_dlx(); sum_nodes += DLX_NODES; sum_fc += analyze_with_forcing_chains()
reset_puzzle()
set_row(0, 1_100007090); set_row(1, 1_030020008); set_row(2, 1_009600500)
set_row(3, 1_005300900); set_row(4, 1_010080002); set_row(5, 1_600004000)
set_row(6, 1_300000010); set_row(7, 1_040000007); set_row(8, 1_007000300)
solve_dlx(); sum_nodes += DLX_NODES; sum_fc += analyze_with_forcing_chains()
reset_puzzle()
set_row(0, 1_100000002); set_row(1, 1_090400050); set_row(2, 1_006000700)
set_row(3, 1_050903000); set_row(4, 1_000070000); set_row(5, 1_000850040)
set_row(6, 1_700000600); set_row(7, 1_030009080); set_row(8, 1_002000001)
solve_dlx(); sum_nodes += DLX_NODES; sum_fc += analyze_with_forcing_chains()
reset_puzzle()
set_row(0, 1_000000012); set_row(1, 1_000000003); set_row(2, 1_002300400)
set_row(3, 1_001800005); set_row(4, 1_060070800); set_row(5, 1_000009000)
set_row(6, 1_008500000); set_row(7, 1_900040500); set_row(8, 1_470006000)
solve_dlx(); sum_nodes += DLX_NODES; sum_fc += analyze_with_forcing_chains()
print(sum_nodes, sum_fc)
"""
    )

    cases = [
        ("Arto Inkala 2012 (DLX only)", py_inkala, C_SOLVER_BODY + MAIN_INKALA_DLX),
        ("4 Hardest Sudokus (DLX + Forcing Chains)", py_full, C_SOLVER_BODY + MAIN_FULL_SUITE),
    ]

    with tempfile.TemporaryDirectory() as td:
        for title, py_src, c_src in cases:
            py_p = os.path.join(td, "s.py")
            c_p = os.path.join(td, "s.c")
            cpp_p = os.path.join(td, "s.cpp")
            with open(py_p, "w") as f: f.write(py_src)
            with open(c_p, "w") as f: f.write(c_src)
            with open(cpp_p, "w") as f: f.write(c_src)

            pf_c, pf_e, pf_out = bench_pyfabric(py_p)
            cp_e, cp_out = bench_cpython(py_p)
            c0_c, c0_e, c0_out = bench_c(cc, [*sys_flags, "-O0"], c_p, os.path.join(td, "c0"))
            c2_c, c2_e, c2_out = bench_c(cc, [*sys_flags, "-O2"], c_p, os.path.join(td, "c2"))
            c3_c, c3_e, c3_out = bench_c(cc, [*sys_flags, "-O3"], c_p, os.path.join(td, "c3"))
            cpp3_c, cpp3_e, cpp3_out = bench_c(cxx, [*sys_flags, "-O3", "-std=c++17"], cpp_p, os.path.join(td, "cpp3"))

            assert pf_out == cp_out == c0_out == c2_out == c3_out == cpp3_out, (
                f"Output mismatch! PF={pf_out!r} C3={c3_out!r} CP={cp_out!r}"
            )

            print(f"\n=== {title} (verified output: {pf_out}) ===")
            print(f"  {'Engine':<18} | {'Compile':>10} | {'Execute':>11} | {'Total':>11} | {'vs C -O3':>10}")
            print("  " + "-" * 72)
            rows = [
                ("PyFabric (ARM64)", f"{pf_c} us", pf_e, pf_c / 1000.0 + pf_e / 1000.0),
                ("C (clang -O0)",    f"{c0_c:.1f} ms", c0_e, c0_c + c0_e / 1000.0),
                ("C (clang -O2)",    f"{c2_c:.1f} ms", c2_e, c2_c + c2_e / 1000.0),
                ("C (clang -O3)",    f"{c3_c:.1f} ms", c3_e, c3_c + c3_e / 1000.0),
                ("C++ (clang++ -O3)",f"{cpp3_c:.1f} ms", cpp3_e, cpp3_c + cpp3_e / 1000.0),
                ("CPython 3.15.2",   "interp",         cp_e, cp_e / 1000.0),
            ]
            for eng, cstr, e_us, tot_ms in rows:
                ratio = e_us / max(c3_e, 1)
                estr = f"{e_us} us" if e_us < 10000 else f"{e_us/1000.0:.2f} ms"
                print(f"  {eng:<18} | {cstr:>10} | {estr:>11} | {tot_ms:>8.2f} ms | {ratio:>8.2f}x")


if __name__ == "__main__":
    main()
