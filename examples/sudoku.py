# ============================================================================
# PyFabric Showcase 1: Bitmask MRV Backtracking Sudoku Solver
# Runs identically on ./pyfabric AND standard CPython python3!
# Uses: Module-level Global Flip-Flops, BRAM arrays, Bitwise Constraint Masks,
#       MRV (Minimum Remaining Values) heuristic, and recursive IP Cores.
# ============================================================================

BOARD = [0] * 81
ROW_MASK = [0] * 9
COL_MASK = [0] * 9
BOX_MASK = [0] * 9
NODES = 0

def popcount9(m):
    c = 0
    while m != 0:
        m = m & (m - 1)
        c += 1
    return c

def box_of(r, c):
    return (r // 3) * 3 + (c // 3)

def reset_board():
    global NODES
    NODES = 0
    for i in range(81):
        BOARD[i] = 0
    for i in range(9):
        ROW_MASK[i] = 0
        COL_MASK[i] = 0
        BOX_MASK[i] = 0

# Encodes a 9-digit row with a leading `1_` sentinel so leading 0s are valid Python 3
def set_row(r, sentinel_digits):
    v = sentinel_digits
    for k in range(8, -1, -1):
        d = v % 10
        v = v // 10
        if d != 0:
            BOARD[r * 9 + k] = d
            bit = 1 << d
            ROW_MASK[r] = ROW_MASK[r] | bit
            COL_MASK[k] = COL_MASK[k] | bit
            b = box_of(r, k)
            BOX_MASK[b] = BOX_MASK[b] | bit

def solve():
    global NODES
    NODES += 1

    # MRV heuristic: pick empty cell with the fewest legal candidates
    best_idx = -1
    best_cnt = 10
    best_avail = 0
    full_mask = 0b1111111110  # bits 1..9

    for idx in range(81):
        if BOARD[idx] == 0:
            r = idx // 9
            c = idx % 9
            b = box_of(r, c)
            used = ROW_MASK[r] | COL_MASK[c] | BOX_MASK[b]
            avail = full_mask & (~used)
            if avail == 0:
                return 0  # dead end -> prune immediately
            cnt = popcount9(avail)
            if cnt < best_cnt:
                best_cnt = cnt
                best_idx = idx
                best_avail = avail
                if cnt == 1:
                    break

    if best_idx == -1:
        return 1  # all 81 cells filled -> solved!

    r = best_idx // 9
    c = best_idx % 9
    b = box_of(r, c)

    for d in range(1, 10):
        bit = 1 << d
        if (best_avail & bit) != 0:
            BOARD[best_idx] = d
            ROW_MASK[r] = ROW_MASK[r] | bit
            COL_MASK[c] = COL_MASK[c] | bit
            BOX_MASK[b] = BOX_MASK[b] | bit

            if solve() == 1:
                return 1

            BOARD[best_idx] = 0
            ROW_MASK[r] = ROW_MASK[r] ^ bit
            COL_MASK[c] = COL_MASK[c] ^ bit
            BOX_MASK[b] = BOX_MASK[b] ^ bit

    return 0

def verify_solution():
    full = 0b1111111110
    for r in range(9):
        rm = 0
        cm = 0
        for c in range(9):
            rm = rm | (1 << BOARD[r * 9 + c])
            cm = cm | (1 << BOARD[c * 9 + r])
        if rm != full or cm != full:
            return 0
    for br in range(0, 9, 3):
        for bc in range(0, 9, 3):
            bm = 0
            for dr in range(3):
                for dc in range(3):
                    bm = bm | (1 << BOARD[(br + dr) * 9 + (bc + dc)])
            if bm != full:
                return 0
    return 1

def print_board():
    for r in range(9):
        base = r * 9
        print(
            BOARD[base + 0], BOARD[base + 1], BOARD[base + 2], "|",
            BOARD[base + 3], BOARD[base + 4], BOARD[base + 5], "|",
            BOARD[base + 6], BOARD[base + 7], BOARD[base + 8]
        )
        if r == 2 or r == 5:
            print("------+-------+------")

# --- Puzzle 1: Classic Hard Sudoku ---
reset_board()
set_row(0, 1_530070000)
set_row(1, 1_600195000)
set_row(2, 1_098000060)
set_row(3, 1_800060003)
set_row(4, 1_400803001)
set_row(5, 1_700020006)
set_row(6, 1_060000280)
set_row(7, 1_000419005)
set_row(8, 1_000080079)
ok1 = solve()
print("=== Puzzle 1 (Classic) solved:", ok1, "valid:", verify_solution(), "nodes:", NODES, "===")
print_board()

# --- Puzzle 2: 17-Clue Minimal Sudoku ---
reset_board()
set_row(0, 1_000000010)
set_row(1, 1_400000000)
set_row(2, 1_020000000)
set_row(3, 1_000050407)
set_row(4, 1_008000300)
set_row(5, 1_001090000)
set_row(6, 1_300400200)
set_row(7, 1_050100000)
set_row(8, 1_000806000)
ok2 = solve()
print("=== Puzzle 2 (17-Clue Minimal) solved:", ok2, "valid:", verify_solution(), "nodes:", NODES, "===")
print_board()

# --- Puzzle 3: Arto Inkala's "World's Hardest Sudoku" (2012) ---
reset_board()
set_row(0, 1_800000000)
set_row(1, 1_003600000)
set_row(2, 1_070090200)
set_row(3, 1_050007000)
set_row(4, 1_000045700)
set_row(5, 1_000100030)
set_row(6, 1_001000068)
set_row(7, 1_008500010)
set_row(8, 1_090000400)
ok3 = solve()
print("=== Puzzle 3 (World's Hardest 2012) solved:", ok3, "valid:", verify_solution(), "nodes:", NODES, "===")
print_board()
