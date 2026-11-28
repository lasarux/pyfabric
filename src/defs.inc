// ============================================================================
// PyFabric — Shared Constants, Netlist IR Definitions, and ARM64 ABI Macros
// Target: Apple Silicon (arm64-apple-darwin)
// Rule: NEVER touch x18 (reserved by Apple Darwin ABI).
// ============================================================================

// --- Buffer Capacities (Phase 2 Bumped + Hardened) ---
.equ SRC_BUF_SIZE,      1048576     // 1 MB source buffer
.equ MAX_TOKENS,        131072      // 128K tokens * 16B = 2 MB
.equ MAX_NODES,         65534       // 64K-2 netlist nodes (u16 max before WIRE_NONE)
.equ MAX_CONSTS,        32768       // 32K 64-bit constants (int64 + f64)
.equ STR_POOL_SIZE,     131072      // 128 KB decoded string literals
.equ MAX_CORES,         512         // Up to 512 IP Cores (def functions + __main__)
.equ MAX_LABELS,        16384       // Control-flow labels
.equ MAX_FIXUPS,        16384       // Forward branch patch entries
.equ MAX_LOCALS,        64          // Up to 64 Flip-Flop variables per IP Core
.equ MAX_GLOBALS,       128         // Up to 128 Module-Level Global Flip-Flops
.equ MAX_PINNED_FLOPS,  10          // Flip-Flops 0..9 pinned to x19..x28
.equ JIT_BUF_SIZE,      4194304     // 4 MB MAP_JIT fabric slab (supports multi-kernel libpyfabric)
.equ BRAM_ARENA_SIZE,   268435456   // 256 MB lazy-paged BRAM scratchpad arena
.equ WIRE_NONE,         0xFFFF

// --- CLI Flags ---
.equ CLI_DUMP_NETLIST,  1
.equ CLI_DUMP_DISASM,   2
.equ CLI_DUMP_STATS,    4
.equ CLI_INLINE_EXPR,   8
.equ CLI_BARE_METAL,    16      // Emit standalone bare-metal ARM64 kernel image (-o)
.equ CLI_VERILOG,       32      // Emit synthesizable Verilog-2001 RTL (--verilog)
.equ CLI_BOUNDS_CHECK,  64      // Emit runtime BRAM bounds checks (--bounds-check)

// --- Token Struct (16 bytes) ---
.equ TOK_SIZE,          16
.equ TOK_OFF_KIND,      0
.equ TOK_OFF_LEN,       2
.equ TOK_OFF_LINE,      4
.equ TOK_OFF_VAL,       8

// --- Token Kinds ---
.equ TOK_EOF,           0
.equ TOK_NEWLINE,       1
.equ TOK_INDENT,        2
.equ TOK_DEDENT,        3
.equ TOK_INT,           4
.equ TOK_IDENT,         5
.equ TOK_STR,           6
.equ TOK_FLOAT,         7       // val = IEEE-754 f64 raw 64-bit pattern

// Keywords (10..39)
.equ TOK_KW_DEF,        10
.equ TOK_KW_RETURN,     11
.equ TOK_KW_IF,         12
.equ TOK_KW_ELIF,       13
.equ TOK_KW_ELSE,       14
.equ TOK_KW_WHILE,      15
.equ TOK_KW_FOR,        16
.equ TOK_KW_IN,         17
.equ TOK_KW_BREAK,      18
.equ TOK_KW_CONTINUE,   19
.equ TOK_KW_PASS,       20
.equ TOK_KW_AND,        21
.equ TOK_KW_OR,         22
.equ TOK_KW_NOT,        23
.equ TOK_KW_TRUE,       24
.equ TOK_KW_FALSE,      25
.equ TOK_KW_GLOBAL,     26
.equ TOK_KW_UNSUP,      27      // Reserved unsupported Python keyword (from, try, with, ...)
.equ TOK_KW_CLASS,      28
.equ TOK_KW_IMPORT,     29

// Single-char & punctuation (40..69)
.equ TOK_LPAREN,        40
.equ TOK_RPAREN,        41
.equ TOK_LBRACK,        42
.equ TOK_RBRACK,        43
.equ TOK_COLON,         44
.equ TOK_COMMA,         45
.equ TOK_PLUS,          46
.equ TOK_MINUS,         47
.equ TOK_STAR,          48
.equ TOK_SLASH,         49
.equ TOK_PERCENT,       50
.equ TOK_AMP,           51
.equ TOK_PIPE,          52
.equ TOK_CARET,         53
.equ TOK_TILDE,         54
.equ TOK_ASSIGN,        55
.equ TOK_LT,            56
.equ TOK_GT,            57
.equ TOK_DOT,           58      // '.' attribute / module access

// Multi-char operators (70..99)
.equ TOK_FLOORDIV,      70      // //
.equ TOK_LSHIFT,        71      // <<
.equ TOK_RSHIFT,        72      // >>
.equ TOK_EQ,            73      // ==
.equ TOK_NE,            74      // !=
.equ TOK_LE,            75      // <=
.equ TOK_GE,            76      // >=
.equ TOK_PLUSEQ,        77      // +=
.equ TOK_MINUSEQ,       78      // -=
.equ TOK_STAREQ,        79      // *=
.equ TOK_FLOORDIVEQ,    80      // //=
.equ TOK_PERCENTEQ,     81      // %=
.equ TOK_AMPEQ,         82      // &=
.equ TOK_PIPEEQ,        83      // |=
.equ TOK_CARETEQ,       84      // ^=
.equ TOK_LSHIFTEQ,      85      // <<=
.equ TOK_RSHIFTEQ,      86      // >>=
.equ TOK_SLASHEQ,       87      // /=
.equ TOK_ARROW,         88      // ->

// --- Netlist Node Struct (16 bytes) ---
.equ NODE_SIZE,         16
.equ NODE_OFF_OP,       0
.equ NODE_OFF_FLAGS,    1
.equ NODE_OFF_REG,      2
.equ NODE_OFF_AUX,      3
.equ NODE_OFF_IN0,      4
.equ NODE_OFF_IN1,      6
.equ NODE_OFF_IN2,      8
.equ NODE_OFF_NEXT,     10
.equ NODE_OFF_IMM,      12

.equ REG_NONE,          0xFF
.equ REG_SPILLED,       0xFE

// Node Flags
.equ FLAG_LIVE,         0x01
.equ FLAG_PURE,         0x02
.equ FLAG_NONNEG,       0x04
.equ FLAG_BOOL,         0x08
.equ FLAG_PINNED,       0x10
.equ FLAG_DEAD,         0x20
.equ FLAG_FLOAT,        0x40    // Wire carries IEEE-754 f64 bit pattern

// --- Netlist Opcodes (0..67) ---
.equ OP_NOP,            0
.equ OP_CONST,          1       // imm = const_pool idx -> int64 or f64 (FLAG_FLOAT)
.equ OP_COPY,           2       // in0 -> wire copy

// Combinational Integer LUT ops (pure)
.equ OP_ADD,            3
.equ OP_SUB,            4
.equ OP_MUL,            5
.equ OP_DIV,            6       // Python floor div //
.equ OP_MOD,            7       // Python floor mod %
.equ OP_AND,            8
.equ OP_OR,             9
.equ OP_XOR,            10
.equ OP_SHL,            11
.equ OP_SHR,            12
.equ OP_NEG,            13
.equ OP_BITNOT,         14
.equ OP_LNOT,           15
.equ OP_ABS,            16
.equ OP_CMP,            17      // in0 <aux:CC> in1 -> 0/1

// FPGA Branchless MUX & Integer DSP Slice ops (pure)
.equ OP_MUX,            18      // in2 ? in0 : in1
.equ OP_DSP_MADD,       19      // in0 * in1 + in2
.equ OP_DSP_MSUB,       20      // in2 - in0 * in1
.equ OP_DSP_ADD_SHL,    21      // in0 + (in1 << aux)
.equ OP_SHL_IMM,        22      // in0 << aux
.equ OP_SHR_IMM,        23      // in0 >> aux
.equ OP_AND_IMM,        24      // in0 & const[imm]

// Flip-Flop & Global Flip-Flop state pins
.equ OP_FFLOP_RD,       25      // imm = local slot
.equ OP_FFLOP_WR,       26      // imm = local slot, in0 = wire

// BRAM (Block RAM / Array) ops
.equ OP_BRAM_ALLOC,     27      // in0 = count, in1 = init_val -> ptr
.equ OP_BRAM_LD,        28      // in0 = arr, in1 = idx -> val (aux bit0 = nonneg)
.equ OP_BRAM_ST,        29      // in0 = arr, in1 = idx, in2 = val
.equ OP_BRAM_LEN,       30      // in0 = arr -> len

// Control Flow & IP Cores
.equ OP_LABEL,          31      // imm = label_id
.equ OP_JMP,            32      // imm = label_id
.equ OP_BRZ,            33      // if in0 == 0 goto label[imm]
.equ OP_BRNZ,           34      // if in0 != 0 goto label[imm]
.equ OP_ARG,            35      // aux = arg_idx (0..7), in0 = wire
.equ OP_CORE_CALL,      36      // imm = core_id, aux = num_args -> ret val
.equ OP_CORE_TAIL,      37      // imm = core_id, aux = num_args
.equ OP_RET,            38      // in0 = return wire

// Basic I/O Pins
.equ OP_IO_PRINT_INT,   39      // in0 = int wire
.equ OP_IO_PRINT_BOOL,  40      // in0 = bool wire
.equ OP_IO_PRINT_STR,   41      // imm = str_pool offset, next = length
.equ OP_IO_PRINT_SPACE, 42
.equ OP_IO_PRINT_NL,    43

// IEEE-754 f64 Floating-Point Hardware Ops (pure)
.equ OP_FADD,           44      // in0 + in1 (f64)
.equ OP_FSUB,           45      // in0 - in1 (f64)
.equ OP_FMUL,           46      // in0 * in1 (f64)
.equ OP_FDIV,           47      // in0 / in1 (f64)
.equ OP_FNEG,           48      // -in0 (f64)
.equ OP_FABS,           49      // fabs(in0) (f64)
.equ OP_FSQRT,          50      // sqrt(in0) (f64)
.equ OP_FCMP,           51      // fcmp in0 <aux:CC> in1 -> 0/1 bool
.equ OP_ITOF,           52      // scvtf: int64 -> f64
.equ OP_FTOI,           53      // fcvtzs: f64 -> int64 (trunc)
.equ OP_DSP_FMADD,      54      // fmadd: in0 * in1 + in2 (f64)
.equ OP_DSP_FMSUB,      55      // fmsub: in2 - in0 * in1 (f64)
.equ OP_IO_PRINT_FLOAT, 56      // print f64 wire

// Module-Level Global Flip-Flop Pins
.equ OP_GLOB_RD,        57      // imm = global slot (0..127) -> val
.equ OP_GLOB_WR,        58      // imm = global slot, in0 = wire

// File, Stdin, Raw Byte & CLI Argument I/O Pins
.equ OP_IO_PUT_CHAR,    59      // in0 = byte -> write 1 char to stdout
.equ OP_IO_WRITE_BYTES, 60      // in0 = BRAM byte array -> write to stdout
.equ OP_IO_READ_FILE,   61      // imm = str_pool path offset -> returns BRAM byte array
.equ OP_IO_WRITE_FILE,  62      // imm = str_pool path offset, in0 = BRAM array -> returns bytes written
.equ OP_IO_READ_STDIN,  63      // -> returns BRAM byte array read from fd 0
.equ OP_IO_ARG_COUNT,   64      // -> returns _g_prog_argc
.equ OP_IO_ARG_INT,     65      // in0 = idx -> returns int64 parsed from argv[idx]

// Bare-Metal Hardware MMIO & ARM64 System Register Intrinsics (66..76)
.equ OP_PEEK8,          66      // in0 = addr -> zero-extended u8 (ldrb + dmb)
.equ OP_PEEK32,         67      // in0 = addr -> zero-extended u32 (ldr w + dmb)
.equ OP_PEEK64,         68      // in0 = addr -> u64 (ldr x + dmb)
.equ OP_POKE8,          69      // in0 = addr, in1 = val (dmb + strb + dmb)
.equ OP_POKE32,         70      // in0 = addr, in1 = val (dmb + str w + dmb)
.equ OP_POKE64,         71      // in0 = addr, in1 = val (dmb + str x + dmb)
.equ OP_TIMER_TICKS,    72      // -> mrs rd, CNTPCT_EL0
.equ OP_TIMER_FREQ,     73      // -> mrs rd, CNTFRQ_EL0
.equ OP_CURRENT_EL,     74      // -> mrs rd, CurrentEL >> 2
.equ OP_WFI,            75      // -> wfi
.equ OP_POWEROFF,       76      // -> PSCI SYSTEM_OFF (hvc #0)

// Hardware Peephole Immediate & Fused Branch/MUX Ops (77..82)
.equ OP_ADD_IMM,        77      // in0 + imm (0..4095) -> ADD Xd, Xn, #imm12
.equ OP_SUB_IMM,        78      // in0 - imm (0..4095) -> SUB Xd, Xn, #imm12
.equ OP_CMP_IMM,        79      // in0 <aux:CC> imm (0..4095) -> CMP #imm12; CSET
.equ OP_BR_CMP,         80      // if (in0 <aux:CC> in1) goto label[imm] -> CMP; B.cond
.equ OP_BR_CMP_IMM,     81      // if (in0 <aux:CC> next) goto label[imm] -> CMP #imm12; B.cond
.equ OP_MUX_CMP_IMM,    82      // (in2 <aux:CC> imm) ? in0 : in1 -> CMP #imm12; CSEL

// Idiomatic Python Math, Static Object/Class & Multi-Return Ops (83..88)
.equ OP_FFLOOR,         83      // math.floor(in0: f64) -> int64 (frintm + fcvtzs)
.equ OP_OBJ_ALLOC,      84      // imm = aligned byte size -> obj ptr (fast BRAM bump alloc)
.equ OP_OBJ_LD,         85      // in0 = obj ptr, imm = byte offset -> val (1-insn LDR)
.equ OP_OBJ_ST,         86      // in0 = obj ptr, in1 = val, imm = byte offset (1-insn STR)
.equ OP_RET_MULTI,      87      // aux = nret (lanes 0..nret-1 already in x0..x(nret-1)) -> B epi
.equ OP_RET_LANE,       88      // aux = lane (0..7) -> mov Rd, x(lane) right after CORE_CALL
.equ OP_BR_FCMP,        89      // if (f64 in0 <aux:CC> in1) goto label[imm] -> FCMP; B.cond

// Static Class Metadata Table Limits
.equ MAX_CLASSES,       32
.equ MAX_FIELDS,        16
.equ CLASS_SIZE,        512

// Bare-Metal Physical RAM Layout (QEMU aarch64 virt: RAM at 0x40000000..0x48000000)
.equ BM_GLOBALS_ADDR,   0x41000000  // 128 x 8B globals
.equ BM_META_ADDR,      0x41001000  // +0: bram_cur, +8: load_base, +16: str_pool_off
.equ BM_STACK_TOP,      0x41800000  // 8 MB kernel stack
.equ BM_BRAM_START,     0x42000000  // 96 MB physical BRAM scratchpad
.equ BM_UART0_ADDR,     0x09000000  // PL011 UART0 MMIO base on QEMU virt

// --- ARM64 Condition Codes ---
.equ CC_EQ,             0       // ==
.equ CC_NE,             1       // !=
.equ CC_MI,             4       // <  (float)
.equ CC_LS,             9       // <= (float)
.equ CC_GE,             10      // >= (signed & float)
.equ CC_LT,             11      // <  (signed)
.equ CC_GT,             12      // >  (signed & float)
.equ CC_LE,             13      // <= (signed)

// --- IP Core Metadata Struct (64 bytes) ---
//   +0:  u64 name_ptr
//   +8:  u32 name_len
//   +12: u32 num_params
//   +16: u32 start_node
//   +20: u32 end_node
//   +24: u32 num_locals
//   +28: u32 num_spills
//   +32: u32 jit_offset
//   +36: u32 body_offset
//   +40: u32 has_calls
//   +44: u32 param_float_mask  (bit k = 1 if param k is float)
//   +48: u32 ret_is_float      (1 if return type is float)
//   +52: u32 param_ptr_mask    (bit k = 1 if param k is : ptr or : fptr)
//   +56: u32 param_fptr_mask   (bit k = 1 if param k is : fptr)
//   +60: u32 pad
.equ CORE_SIZE,         64
.equ CORE_OFF_NAME_PTR, 0
.equ CORE_OFF_NAME_LEN, 8
.equ CORE_OFF_NPARAMS,  12
.equ CORE_OFF_START,    16
.equ CORE_OFF_END,      20
.equ CORE_OFF_NLOCALS,  24
.equ CORE_OFF_NSPILLS,  28
.equ CORE_OFF_JIT_OFF,  32
.equ CORE_OFF_BODY_OFF, 36
.equ CORE_OFF_HASCALLS, 40
.equ CORE_OFF_PFLT_MSK, 44
.equ CORE_OFF_RET_FLT,  48
.equ CORE_OFF_PPTR_MSK, 52
.equ CORE_OFF_PFPTR_MSK,56

// --- OS-Specific Syscall / mmap / open Constants & Section Macros ---
.equ PROT_READ,         1
.equ PROT_WRITE,        2
.equ PROT_EXEC,         4
.equ PROT_RW,           3
.equ PROT_RX,           5
.equ PROT_RWX,          7
.equ O_RDONLY,          0

.ifdef __LINUX__
    .equ MAP_PRIVATE,       0x0002
    .equ MAP_ANON,          0x0020
    .equ MAP_ANON_FLAGS,    0x0022      // MAP_PRIVATE | MAP_ANONYMOUS
    .equ O_WRONLY_CREAT_TR, 0x0241      // O_WRONLY (1) | O_CREAT (0x40) | O_TRUNC (0x200)

    .macro TEXT_SEC
        .section .text
    .endm
    .macro RODATA_SEC
        .section .rodata
    .endm
    .macro DATA_SEC
        .section .data
    .endm
    .macro BSS_SEC
        .section .bss
    .endm
    .macro ADRP_ADDR reg, sym
        adrp \reg, \sym
        add  \reg, \reg, :lo12:\sym
    .endm
.else
    .equ MAP_PRIVATE,       0x0002
    .equ MAP_ANON,          0x1000
    .equ MAP_JIT,           0x0800
    .equ MAP_JIT_FLAGS,     0x1802
    .equ MAP_ANON_FLAGS,    0x1002
    .equ O_WRONLY_CREAT_TR, 0x0601      // O_WRONLY (1) | O_CREAT (0x200) | O_TRUNC (0x400)

    .macro TEXT_SEC
        .section __TEXT,__text,regular,pure_instructions
    .endm
    .macro RODATA_SEC
        .section __TEXT,__cstring,cstring_literals
    .endm
    .macro DATA_SEC
        .section __DATA,__data
    .endm
    .macro BSS_SEC
        .section __DATA,__bss
    .endm
    .macro ADRP_ADDR reg, sym
        adrp \reg, \sym@PAGE
        add  \reg, \reg, \sym@PAGEOFF
    .endm
.endif

.macro CMP_WIRE_NONE wreg
    mov w15, #WIRE_NONE
    cmp \wreg, w15
.endm
