# ============================================================================
# PyFabric Showcase 3: Advanced Sudoku Solvers
#   Engine 1: Donald Knuth's Algorithm X / Dancing Links (DLX) Exact Cover
#   Engine 2: Constraint Propagation (Naked + Hidden Singles) + Digit Forcing Chains
#
# Benchmark Puzzles:
#   1. Arto Inkala's 2012 "World's Hardest Sudoku" (21/23-clue benchmark)
#   2. Arto Inkala's 2006 "AI Escargot"
#   3. "Easter Monster" (21 clues, rated SE 11.6)
#   4. "Platinum Blonde" (21 clues, notoriously hard for backtracking)
#
# Runs identically on BOTH ./pyfabric AND standard CPython python3!
# ============================================================================

# --- Shared Puzzle Board (81 cells) ---
PUZZLE = [0] * 81
SOLVED = [0] * 81

# ============================================================================
# ENGINE 1: KNUTH'S DANCING LINKS (DLX) — 324-Column Exact Cover Matrix
#   Columns 1..81:    Cell (r, c) has a digit
#   Columns 82..162:  Row r has digit d
#   Columns 163..243: Col c has digit d
#   Columns 244..324: Box b has digit d
#   Header root = 0; max nodes = 325 headers + 729 * 4 = 3241
# ============================================================================
MAX_DLX = 3400
DLX_L   = [0] * MAX_DLX
DLX_R   = [0] * MAX_DLX
DLX_U   = [0] * MAX_DLX
DLX_D   = [0] * MAX_DLX
DLX_COL = [0] * MAX_DLX
DLX_SZ  = [0] * 326
DLX_ROW = [0] * MAX_DLX     # encodes r * 81 + c * 9 + d
DLX_ANS = [0] * 81
DLX_NEXT = 0
DLX_NODES = 0

def box_of(r, c):
    return (r // 3) * 3 + (c // 3)

def reset_puzzle():
    for i in range(81):
        PUZZLE[i] = 0
        SOLVED[i] = 0

def set_row(r, sentinel_digits):
    v = sentinel_digits
    for k in range(8, -1, -1):
        d = v % 10
        v = v // 10
        PUZZLE[r * 9 + k] = d

def dlx_init():
    global DLX_NEXT, DLX_NODES
    DLX_NODES = 0
    # Circular doubly-linked column header row 0..324
    for i in range(325):
        DLX_L[i] = i - 1
        DLX_R[i] = i + 1
        DLX_U[i] = i
        DLX_D[i] = i
        DLX_COL[i] = i
        DLX_SZ[i] = 0
        DLX_ROW[i] = -1
    DLX_L[0] = 324
    DLX_R[324] = 0
    DLX_NEXT = 325

def dlx_add_row(r, c, d):
    global DLX_NEXT
    b = box_of(r, c)
    c0 = 1 + r * 9 + c
    c1 = 82 + r * 9 + d
    c2 = 163 + c * 9 + d
    c3 = 244 + b * 9 + d
    row_code = r * 81 + c * 9 + d

    n0 = DLX_NEXT
    n1 = n0 + 1
    n2 = n0 + 2
    n3 = n0 + 3
    DLX_NEXT = n0 + 4

    # Horizontal circular links: n0 <-> n1 <-> n2 <-> n3 <-> n0
    DLX_R[n0] = n1
    DLX_L[n1] = n0
    DLX_R[n1] = n2
    DLX_L[n2] = n1
    DLX_R[n2] = n3
    DLX_L[n3] = n2
    DLX_R[n3] = n0
    DLX_L[n0] = n3

    # Vertical links into each of the 4 constraint columns
    u0 = DLX_U[c0]
    DLX_D[u0] = n0
    DLX_U[n0] = u0
    DLX_D[n0] = c0
    DLX_U[c0] = n0
    DLX_COL[n0] = c0
    DLX_ROW[n0] = row_code
    DLX_SZ[c0] += 1

    u1 = DLX_U[c1]
    DLX_D[u1] = n1
    DLX_U[n1] = u1
    DLX_D[n1] = c1
    DLX_U[c1] = n1
    DLX_COL[n1] = c1
    DLX_ROW[n1] = row_code
    DLX_SZ[c1] += 1

    u2 = DLX_U[c2]
    DLX_D[u2] = n2
    DLX_U[n2] = u2
    DLX_D[n2] = c2
    DLX_U[c2] = n2
    DLX_COL[n2] = c2
    DLX_ROW[n2] = row_code
    DLX_SZ[c2] += 1

    u3 = DLX_U[c3]
    DLX_D[u3] = n3
    DLX_U[n3] = u3
    DLX_D[n3] = c3
    DLX_U[c3] = n3
    DLX_COL[n3] = c3
    DLX_ROW[n3] = row_code
    DLX_SZ[c3] += 1

def dlx_cover(c):
    # Remove column header c from header list
    lc = DLX_L[c]
    rc = DLX_R[c]
    DLX_R[lc] = rc
    DLX_L[rc] = lc
    # Remove all rows that intersect column c
    i = DLX_D[c]
    while i != c:
        j = DLX_R[i]
        while j != i:
            uj = DLX_U[j]
            dj = DLX_D[j]
            DLX_D[uj] = dj
            DLX_U[dj] = uj
            col_j = DLX_COL[j]
            DLX_SZ[col_j] -= 1
            j = DLX_R[j]
        i = DLX_D[i]

def dlx_uncover(c):
    # Exact reverse of dlx_cover: restore rows bottom-up, then column header
    i = DLX_U[c]
    while i != c:
        j = DLX_L[i]
        while j != i:
            col_j = DLX_COL[j]
            DLX_SZ[col_j] += 1
            uj = DLX_U[j]
            dj = DLX_D[j]
            DLX_D[uj] = j
            DLX_U[dj] = j
            j = DLX_L[j]
        i = DLX_U[i]
    lc = DLX_L[c]
    rc = DLX_R[c]
    DLX_R[lc] = c
    DLX_L[rc] = c

def dlx_search(depth):
    global DLX_NODES
    DLX_NODES += 1

    if DLX_R[0] == 0:
        # All 324 constraints satisfied -> decode solution!
        for k in range(depth):
            rc = DLX_ANS[k]
            r = rc // 81
            rem = rc % 81
            c = rem // 9
            d = rem % 9
            SOLVED[r * 9 + c] = d + 1
        return 1

    # S-heuristic: choose column with minimum number of candidates
    # Automatically fires Naked Singles (cell col size 1) & Hidden Singles (unit col size 1)!
    best_c = DLX_R[0]
    best_s = DLX_SZ[best_c]
    c = DLX_R[best_c]
    while c != 0:
        s = DLX_SZ[c]
        if s < best_s:
            best_s = s
            best_c = c
            if s <= 1:
                break
        c = DLX_R[c]

    if best_s == 0:
        return 0  # dead end!

    dlx_cover(best_c)
    r = DLX_D[best_c]
    while r != best_c:
        DLX_ANS[depth] = DLX_ROW[r]
        j = DLX_R[r]
        while j != r:
            dlx_cover(DLX_COL[j])
            j = DLX_R[j]

        if dlx_search(depth + 1) == 1:
            return 1

        j = DLX_L[r]
        while j != r:
            dlx_uncover(DLX_COL[j])
            j = DLX_L[j]
        r = DLX_D[r]

    dlx_uncover(best_c)
    return 0

def solve_dlx():
    dlx_init()
    # Pre-filter candidate rows using given clues and cover clue columns directly!
    row_m = [0] * 9
    col_m = [0] * 9
    box_m = [0] * 9
    for idx in range(81):
        v = PUZZLE[idx]
        if v != 0:
            r = idx // 9
            c = idx % 9
            d = v - 1
            b = box_of(r, c)
            bit = 1 << d
            row_m[r] = row_m[r] | bit
            col_m[c] = col_m[c] | bit
            box_m[b] = box_m[b] | bit
            SOLVED[idx] = v

    for r in range(9):
        for c in range(9):
            if PUZZLE[r * 9 + c] == 0:
                used = row_m[r] | col_m[c] | box_m[box_of(r, c)]
                for d in range(9):
                    if (used & (1 << d)) == 0:
                        dlx_add_row(r, c, d)

    # Directly cover all 4 satisfied constraints for every given clue (eliminates clue rows!)
    for idx in range(81):
        v = PUZZLE[idx]
        if v != 0:
            r = idx // 9
            c = idx % 9
            d = v - 1
            b = box_of(r, c)
            dlx_cover(1 + r * 9 + c)
            dlx_cover(82 + r * 9 + d)
            dlx_cover(163 + c * 9 + d)
            dlx_cover(244 + b * 9 + d)

    return dlx_search(0)

# ============================================================================
# ENGINE 2: CONSTRAINT PROPAGATION + DIGIT FORCING CHAINS (Human-Style Logic)
#   - Bitmask candidate grid CAND[81] (bits 0..8 = digits 1..9)
#   - Propagates Naked Singles + Hidden Singles (Row, Col, Box) to fixpoint
#   - Digit Forcing Chains: speculatively asserts candidate (cell, d) in a
#     scratchpad copy; if propagation hits a contradiction, logically eliminates d!
# ============================================================================
PEERS = [0] * (81 * 20)     # Precomputed 20 peer indices for every cell
UNITS = [0] * (27 * 9)      # Precomputed 27 units (9 rows + 9 cols + 9 boxes)
CAND  = [0] * 81
SCRATCH = [0] * 81
UNION_GRID = [0] * 81
FC_ELIMS = 0
FC_CELL_VERITY = 0
FC_SINGLES = 0
FC_HIDDEN = 0

def init_topology():
    # Precompute 27 units
    u = 0
    for r in range(9):
        for c in range(9):
            UNITS[u * 9 + c] = r * 9 + c
        u += 1
    for c in range(9):
        for r in range(9):
            UNITS[u * 9 + r] = r * 9 + c
        u += 1
    for br in range(0, 9, 3):
        for bc in range(0, 9, 3):
            k = 0
            for dr in range(3):
                for dc in range(3):
                    UNITS[u * 9 + k] = (br + dr) * 9 + (bc + dc)
                    k += 1
            u += 1

    # Precompute 20 unique peers per cell
    for idx in range(81):
        r = idx // 9
        c = idx % 9
        b = box_of(r, c)
        p = 0
        for j in range(81):
            if j != idx:
                jr = j // 9
                jc = j % 9
                if jr == r or jc == c or box_of(jr, jc) == b:
                    PEERS[idx * 20 + p] = j
                    p += 1

def popcount9(m):
    c = 0
    while m != 0:
        m = m & (m - 1)
        c += 1
    return c

def assign_in(grid, cell, bit):
    grid[cell] = bit
    base = cell * 20
    for k in range(20):
        p = PEERS[base + k]
        old = grid[p]
        if (old & bit) != 0:
            nw = old ^ bit
            if nw == 0:
                return 0  # contradiction!
            grid[p] = nw
    return 1

# Propagate Naked Singles + Hidden Singles on `grid` to fixpoint.
# Returns 1 if consistent, 0 if contradiction!
def propagate_grid(grid, track_stats):
    global FC_SINGLES, FC_HIDDEN
    changed = 1
    while changed != 0:
        changed = 0
        # 1. Naked Singles
        for i in range(81):
            m = grid[i]
            if m == 0:
                return 0
            if (m & (m - 1)) == 0:
                # Single candidate -> eliminate from any peer still containing it
                base = i * 20
                for k in range(20):
                    p = PEERS[base + k]
                    old = grid[p]
                    if (old & m) != 0:
                        nw = old ^ m
                        if nw == 0:
                            return 0
                        grid[p] = nw
                        changed = 1
                        if track_stats == 1 and (nw & (nw - 1)) == 0:
                            FC_SINGLES += 1

        # 2. Hidden Singles across all 27 units (rows, cols, boxes)
        for u in range(27):
            ubase = u * 9
            for d in range(9):
                bit = 1 << d
                cnt = 0
                pos = -1
                for k in range(9):
                    cell = UNITS[ubase + k]
                    if (grid[cell] & bit) != 0:
                        cnt += 1
                        pos = cell
                        if cnt > 1:
                            break
                if cnt == 0:
                    return 0  # digit has no valid placement in unit -> contradiction!
                if cnt == 1 and grid[pos] != bit:
                    if assign_in(grid, pos, bit) == 0:
                        return 0
                    changed = 1
                    if track_stats == 1:
                        FC_HIDDEN += 1
    return 1

# Digit & Cell Forcing Chains:
#   1. Contradiction Digit Forcing Chain: if asserting (i, d) reaches contradiction -> eliminate d.
#   2. Verity Cell Forcing Chain: union all valid branch grids of cell i; any candidate absent
#      from EVERY branch is logically eliminated across the entire board!
def run_digit_forcing_chains():
    global FC_ELIMS, FC_CELL_VERITY
    progress = 1
    while progress != 0:
        progress = 0
        if propagate_grid(CAND, 1) == 0:
            return 0
        for i in range(81):
            m = CAND[i]
            if (m & (m - 1)) != 0:
                for k in range(81):
                    UNION_GRID[k] = 0
                valid_branches = 0
                eliminated = 0
                for d in range(9):
                    bit = 1 << d
                    if (CAND[i] & bit) != 0:
                        for k in range(81):
                            SCRATCH[k] = CAND[k]
                        ok = assign_in(SCRATCH, i, bit)
                        if ok == 1:
                            ok = propagate_grid(SCRATCH, 0)
                        if ok == 0:
                            # Contradiction Digit Forcing Chain!
                            CAND[i] = CAND[i] ^ bit
                            FC_ELIMS += 1
                            eliminated = 1
                            if CAND[i] == 0:
                                return 0
                            if propagate_grid(CAND, 1) == 0:
                                return 0
                            progress = 1
                            break
                        else:
                            valid_branches += 1
                            for k in range(81):
                                UNION_GRID[k] = UNION_GRID[k] | SCRATCH[k]

                # Verity Cell Forcing Chain: apply common eliminations shared by ALL branches
                if eliminated == 0 and valid_branches >= 2:
                    changed_here = 0
                    for k in range(81):
                        common = CAND[k] & UNION_GRID[k]
                        if common != CAND[k]:
                            CAND[k] = common
                            FC_CELL_VERITY += 1
                            changed_here = 1
                    if changed_here == 1:
                        if propagate_grid(CAND, 1) == 0:
                            return 0
                        progress = 1
    return 1

def count_solved_cells(grid):
    s = 0
    for i in range(81):
        m = grid[i]
        if m != 0 and (m & (m - 1)) == 0:
            s += 1
    return s

def analyze_with_forcing_chains():
    global FC_ELIMS, FC_CELL_VERITY, FC_SINGLES, FC_HIDDEN
    FC_ELIMS = 0
    FC_CELL_VERITY = 0
    FC_SINGLES = 0
    FC_HIDDEN = 0
    for i in range(81):
        CAND[i] = 0b111111111
    for i in range(81):
        v = PUZZLE[i]
        if v != 0:
            assign_in(CAND, i, 1 << (v - 1))
    run_digit_forcing_chains()
    return count_solved_cells(CAND)

# --- Verification & Pretty-Printing ---
def verify_solution():
    full = 0b1111111110
    for r in range(9):
        rm = 0
        cm = 0
        for c in range(9):
            rm = rm | (1 << SOLVED[r * 9 + c])
            cm = cm | (1 << SOLVED[c * 9 + r])
        if rm != full or cm != full:
            return 0
    for br in range(0, 9, 3):
        for bc in range(0, 9, 3):
            bm = 0
            for dr in range(3):
                for dc in range(3):
                    bm = bm | (1 << SOLVED[(br + dr) * 9 + (bc + dc)])
            if bm != full:
                return 0
    # Verify clues preserved
    for i in range(81):
        if PUZZLE[i] != 0 and SOLVED[i] != PUZZLE[i]:
            return 0
    return 1

def print_board():
    for r in range(9):
        base = r * 9
        print(
            SOLVED[base + 0], SOLVED[base + 1], SOLVED[base + 2], "|",
            SOLVED[base + 3], SOLVED[base + 4], SOLVED[base + 5], "|",
            SOLVED[base + 6], SOLVED[base + 7], SOLVED[base + 8]
        )
        if r == 2 or r == 5:
            print("------+-------+------")

# ============================================================================
# RUN SUITE OF WORLD'S HARDEST SUDOKUS
# ============================================================================
init_topology()

# 1. Arto Inkala's 2012 "World's Hardest Sudoku"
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
fc_cells = analyze_with_forcing_chains()
print("=== 1. Arto Inkala 2012 (World's Hardest) ===")
print("  DLX solved:", ok, "| valid:", verify_solution(), "| DLX search nodes:", DLX_NODES)
print("  Forcing-Chain logic: cells resolved:", fc_cells, "/ 81 | contradiction:", FC_ELIMS, "| verity:", FC_CELL_VERITY, "| singles:", FC_SINGLES, "| hidden:", FC_HIDDEN)
print_board()

# 2. Arto Inkala's 2006 "AI Escargot"
reset_puzzle()
set_row(0, 1_100007090)
set_row(1, 1_030020008)
set_row(2, 1_009600500)
set_row(3, 1_005300900)
set_row(4, 1_010080002)
set_row(5, 1_600004000)
set_row(6, 1_300000010)
set_row(7, 1_040000007)
set_row(8, 1_007000300)
ok = solve_dlx()
fc_cells = analyze_with_forcing_chains()
print("=== 2. AI Escargot (2006) ===")
print("  DLX solved:", ok, "| valid:", verify_solution(), "| DLX search nodes:", DLX_NODES)
print("  Forcing-Chain logic: cells resolved:", fc_cells, "/ 81 | contradiction:", FC_ELIMS, "| verity:", FC_CELL_VERITY, "| singles:", FC_SINGLES, "| hidden:", FC_HIDDEN)

# 3. Easter Monster (21 clues, SE 11.6)
reset_puzzle()
set_row(0, 1_100000002)
set_row(1, 1_090400050)
set_row(2, 1_006000700)
set_row(3, 1_050903000)
set_row(4, 1_000070000)
set_row(5, 1_000850040)
set_row(6, 1_700000600)
set_row(7, 1_030009080)
set_row(8, 1_002000001)
ok = solve_dlx()
fc_cells = analyze_with_forcing_chains()
print("=== 3. Easter Monster (SE 11.6) ===")
print("  DLX solved:", ok, "| valid:", verify_solution(), "| DLX search nodes:", DLX_NODES)
print("  Forcing-Chain logic: cells resolved:", fc_cells, "/ 81 | contradiction:", FC_ELIMS, "| verity:", FC_CELL_VERITY, "| singles:", FC_SINGLES, "| hidden:", FC_HIDDEN)

# 4. Platinum Blonde (21 clues, notorious backtracking killer)
reset_puzzle()
set_row(0, 1_000000012)
set_row(1, 1_000000003)
set_row(2, 1_002300400)
set_row(3, 1_001800005)
set_row(4, 1_060070800)
set_row(5, 1_000009000)
set_row(6, 1_008500000)
set_row(7, 1_900040500)
set_row(8, 1_470006000)
ok = solve_dlx()
fc_cells = analyze_with_forcing_chains()
print("=== 4. Platinum Blonde ===")
print("  DLX solved:", ok, "| valid:", verify_solution(), "| DLX search nodes:", DLX_NODES)
print("  Forcing-Chain logic: cells resolved:", fc_cells, "/ 81 | contradiction:", FC_ELIMS, "| verity:", FC_CELL_VERITY, "| singles:", FC_SINGLES, "| hidden:", FC_HIDDEN)
