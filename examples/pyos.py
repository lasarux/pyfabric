# ============================================================================
# PyOS — A Bare-Metal ARM64 Operating System Kernel Written in Pure Python!
# Compiled directly by PyFabric (`./pyfabric --bare-metal -o examples/pyos.bin`)
# Zero Linux, zero macOS, zero C, zero libc, zero firmware!
#
# Boot in QEMU:
#   qemu-system-aarch64 -M virt -cpu cortex-a72 -m 128M -nographic -kernel examples/pyos.bin
#
# Kernel Subsystems:
#   1. Direct PL011 UART0 Serial Driver (RX + TX via MMIO peek32/poke32)
#   2. ARM64 Hardware System Register Introspection (CurrentEL, CNTPCT_EL0, CNTFRQ_EL0)
#   3. Physical Memory Manager (PMM): 4 KB page-frame allocator via 64-bit bitmap
#   4. Cooperative Round-Robin Task Scheduler (4 concurrent kernel tasks)
#   5. Bare-Metal Prime Sieve Benchmark (timed via hardware cycle counter)
#   6. Interactive Serial Kernel Shell (`pyos>`) + PSCI hardware poweroff
# ============================================================================

UART0 = 0x09000000
UART_FR = 0x09000018
UART_FR_RXFE = 0x10
UART_FR_TXFF = 0x20

# Boot telemetry
BOOT_TICKS = 0
TIMER_HZ = 0

# --- Subsystem 1: Physical Memory Manager (PMM) ---
# Manages 256 physical 4 KB pages (1 MB) starting at physical RAM 0x44000000
PMM_BASE = 0x44000000
PMM_TOTAL_PAGES = 256
PMM_BITMAP = [0] * 4      # 4 x 64-bit words = 256 page bits (0 = free, 1 = used)
PMM_USED = 0

def pmm_init():
    global PMM_USED
    for i in range(4):
        PMM_BITMAP[i] = 0
    PMM_USED = 0

def pmm_alloc_page():
    global PMM_USED
    for w in range(4):
        word = PMM_BITMAP[w]
        if word != -1:
            for bit in range(64):
                mask = 1 << bit
                if (word & mask) == 0:
                    PMM_BITMAP[w] = word | mask
                    PMM_USED += 1
                    page_idx = w * 64 + bit
                    addr = PMM_BASE + (page_idx << 12)
                    return addr
    return 0

def pmm_free_page(addr):
    global PMM_USED
    if addr < PMM_BASE:
        return 0
    page_idx = (addr - PMM_BASE) >> 12
    if page_idx >= PMM_TOTAL_PAGES:
        return 0
    w = page_idx >> 6
    bit = page_idx & 63
    mask = 1 << bit
    if (PMM_BITMAP[w] & mask) != 0:
        PMM_BITMAP[w] = PMM_BITMAP[w] ^ mask
        PMM_USED -= 1
        return 1
    return 0

# --- Subsystem 2: PL011 UART0 Interactive Serial Driver ---
def uart_getc():
    # Poll UART0 Flag Register bit 4 (RXFE: Receive FIFO Empty)
    while (peek32(UART_FR) & UART_FR_RXFE) != 0:
        pass
    return peek32(UART0) & 0xFF

def uart_puts_prompt():
    put_char(112)   # p
    put_char(121)   # y
    put_char(111)   # o
    put_char(115)   # s
    put_char(62)    # >
    put_char(32)    # ' '

def print_hex(val):
    put_char(48)    # '0'
    put_char(120)   # 'x'
    for shift in range(60, -1, -4):
        nib = (val >> shift) & 0xF
        if nib < 10:
            put_char(48 + nib)
        else:
            put_char(87 + nib)   # 'a'..'f'

# --- Subsystem 3: Round-Robin Kernel Task Scheduler ---
TASK_STATE = [0] * 4
TASK_ACC   = [0] * 4
TASK_STEPS = [0] * 4

def run_scheduler_demo():
    print("[sched] Starting 4-task round-robin kernel scheduler (16 slices)...")
    for t in range(4):
        TASK_STATE[t] = 0
        TASK_ACC[t] = 0
        TASK_STEPS[t] = 0
    TASK_STATE[2] = 1   # Fibonacci task b=1

    for tick in range(16):
        tid = tick & 3
        TASK_STEPS[tid] += 1
        if tid == 0:
            # Task 0: Heartbeat counter
            TASK_ACC[0] += 10
        elif tid == 1:
            # Task 1: Odd-square accumulator
            k = TASK_STEPS[1] * 2 - 1
            TASK_ACC[1] += k * k
        elif tid == 2:
            # Task 2: Incremental Fibonacci generator
            nxt = TASK_ACC[2] + TASK_STATE[2]
            TASK_ACC[2] = TASK_STATE[2]
            TASK_STATE[2] = nxt
        else:
            # Task 3: Hardware timer delta sampler
            TASK_ACC[3] = (timer_ticks() - BOOT_TICKS) * 1000000 // TIMER_HZ

    print("  Task 0 [Heartbeat]  slices:", TASK_STEPS[0], "| acc:", TASK_ACC[0])
    print("  Task 1 [OddSquares] slices:", TASK_STEPS[1], "| sum:", TASK_ACC[1])
    print("  Task 2 [FibWorker]  slices:", TASK_STEPS[2], "| fib:", TASK_ACC[2])
    print("  Task 3 [TimerProbe] slices:", TASK_STEPS[3], "| uptime_us:", TASK_ACC[3])

# --- Subsystem 4: Bare-Metal EL1 Prime Sieve Benchmark ---
def run_bare_metal_bench():
    n = 100000
    t0 = timer_ticks()
    sieve = [1] * (n + 1)
    sieve[0] = 0
    sieve[1] = 0
    p = 2
    while p * p <= n:
        if sieve[p] == 1:
            m = p * p
            while m <= n:
                sieve[m] = 0
                m += p
        p += 1
    cnt = 0
    for i in range(n + 1):
        cnt += sieve[i]
    t1 = timer_ticks()
    dt_us = ((t1 - t0) * 1000000) // TIMER_HZ
    print("[bench] Bare-metal EL1 Prime Sieve (N=100,000): primes =", cnt, "| time =", dt_us, "us")

# --- Subsystem 5: PMM Allocator + Live RAM Read/Write Verification ---
def run_pmm_demo():
    p0 = pmm_alloc_page()
    p1 = pmm_alloc_page()
    p2 = pmm_alloc_page()
    # Write a 64-bit magic value directly to physical RAM page p1 and read it back!
    poke64(p1, 0x50794F53_CAFEBABE)
    rd = peek64(p1)
    print("[pmm] Allocated 3 x 4KB pages | used:", PMM_USED, "/", PMM_TOTAL_PAGES)
    put_char(32); put_char(32); print("p0 =", p0, "| p1 =", p1, "| p2 =", p2)
    print("  MMIO/RAM verify @ p1: match =", rd == 0x50794F53_CAFEBABE)
    pmm_free_page(p1)
    p3 = pmm_alloc_page()
    print("  Freed p1, re-allocated p3 == p1:", p3 == p1, "| used:", PMM_USED)
    pmm_free_page(p0)
    pmm_free_page(p2)
    pmm_free_page(p3)
    print("  All demo pages freed | used:", PMM_USED, "/", PMM_TOTAL_PAGES)

def cmd_info():
    up_us = ((timer_ticks() - BOOT_TICKS) * 1000000) // TIMER_HZ
    print("[info] PyOS v0.1 (Bare-Metal ARM64 Python Kernel)")
    print("  Exception Level : EL", current_el())
    print("  Hardware Timer  :", TIMER_HZ, "Hz | uptime:", up_us, "us")
    print("  PMM Free Pages  :", PMM_TOTAL_PAGES - PMM_USED, "/", PMM_TOTAL_PAGES, "(4 KB each)")
    print("  PL011 UART0 FR  :", peek32(UART_FR))

def cmd_help():
    print("PyOS Shell Commands (single key + Enter):")
    print("  h - help       | i - system info    | m - PMM page allocator test")
    print("  b - EL1 bench  | t - task scheduler | p - peek hardware regs")
    print("  q - PSCI hardware poweroff")

def cmd_peek():
    print("[peek] Live ARM64 Hardware Registers & RAM:")
    print("  UART0 FR (0x09000018) :", peek32(UART_FR))
    print("  CNTPCT_EL0 (ticks)    :", timer_ticks())
    print("  BM_META bram_cur      :", peek64(0x41001000))
    print("  BM_META load_base     :", peek64(0x41001008))

# ============================================================================
# KERNEL BOOT SEQUENCE
# ============================================================================
BOOT_TICKS = timer_ticks()
TIMER_HZ = timer_freq()
pmm_init()

print("==========================================================")
print("  PyOS v0.1 — Bare-Metal ARM64 Kernel Compiled by PyFabric")
print("  Zero Linux | Zero C | Zero libc | Pure Python -> ARM64")
print("==========================================================")
cmd_info()
cmd_help()

# Interactive PL011 UART0 Kernel Shell
running = 1
while running == 1:
    uart_puts_prompt()
    # Read first non-CR/LF command character and drain until newline
    cmd = 0
    while 1 == 1:
        ch = uart_getc()
        if ch == 10 or ch == 13:
            put_char(10)
            break
        if cmd == 0:
            cmd = ch
        put_char(ch)

    if cmd == 104:          # 'h'
        cmd_help()
    elif cmd == 105:        # 'i'
        cmd_info()
    elif cmd == 109:        # 'm'
        run_pmm_demo()
    elif cmd == 98:         # 'b'
        run_bare_metal_bench()
    elif cmd == 116:        # 't'
        run_scheduler_demo()
    elif cmd == 112:        # 'p'
        cmd_peek()
    elif cmd == 113:        # 'q'
        print("[pyos] Issuing ARM64 PSCI SYSTEM_OFF... Goodbye!")
        poweroff()
        running = 0
    elif cmd != 0:
        print("[pyos] Unknown command. Press 'h' for help.")
