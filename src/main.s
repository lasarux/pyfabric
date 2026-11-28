// ============================================================================
// PyFabric — CLI Driver, Source Loader, Netlist Dumper, Bitstream Dumper & Stats
// Usage:
//   ./pyfabric [options] <file.py>
//   ./pyfabric [options] -e "<code>"
// Options:
//   --netlist   Print synthesized FPGA circuit netlist
//   --disasm    Dump raw ARM64 machine-code bitstream hex words
//   --stats     Print synthesis, optimization, compile-time & run-time telemetry
// ============================================================================
.include "defs.inc"

TEXT_SEC
.align 2

.ifdef __LINUX__
.globl main
main:
    b   _main
.endif

// ----------------------------------------------------------------------------
// _main(x0 = argc, x1 = argv)
// ----------------------------------------------------------------------------
.globl _main
_main:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    mov x19, x0                     // argc
    mov x20, x1                     // argv
    mov x21, #0                     // cli_flags
    mov x22, #0                     // input_arg (file path or inline code)

    cmp x19, #2
    b.lt .Lusage

    // Initialize prog_argc = 0, out_path = NULL
    ADRP_ADDR x0, _g_prog_argc
    str xzr, [x0]
    ADRP_ADDR x0, _g_prog_argv
    str xzr, [x0]
    ADRP_ADDR x0, _g_out_path
    str xzr, [x0]

    // Parse CLI arguments (any args after <file.py> are forwarded to the Python program!)
    mov x23, #1
.Larg_loop:
    cmp x23, x19
    b.ge .Larg_done
    ldr x24, [x20, x23, lsl #3]     // arg = argv[i]

    // If input_arg is already set, remaining args belong to the Python script!
    cbz x22, .Larg_chk_flags
    sub x0, x19, x23
    ADRP_ADDR x1, _g_prog_argc
    str x0, [x1]
    add x0, x20, x23, lsl #3
    ADRP_ADDR x1, _g_prog_argv
    str x0, [x1]
    b   .Larg_done

.Larg_chk_flags:
    // Measure arg len
    mov x0, x24
    bl  .Lcstrlen
    mov x25, x0                     // arg_len

    // Check --netlist
    mov x0, x24
    mov x1, x25
    ADRP_ADDR x2, _str_opt_netlist
    mov x3, #9
    bl  _rt_streq
    cbz x0, .Larg_chk_disasm
    orr x21, x21, #CLI_DUMP_NETLIST
    b   .Larg_next

.Larg_chk_disasm:
    mov x0, x24
    mov x1, x25
    ADRP_ADDR x2, _str_opt_disasm
    mov x3, #8
    bl  _rt_streq
    cbz x0, .Larg_chk_stats
    orr x21, x21, #CLI_DUMP_DISASM
    b   .Larg_next

.Larg_chk_stats:
    mov x0, x24
    mov x1, x25
    ADRP_ADDR x2, _str_opt_stats
    mov x3, #7
    bl  _rt_streq
    cbz x0, .Larg_chk_e
    orr x21, x21, #CLI_DUMP_STATS
    b   .Larg_next

.Larg_chk_e:
    mov x0, x24
    mov x1, x25
    ADRP_ADDR x2, _str_opt_bm
    mov x3, #12
    bl  _rt_streq
    cbz x0, .Larg_chk_verilog
    orr x21, x21, #CLI_BARE_METAL
    b   .Larg_next

.Larg_chk_verilog:
    mov x0, x24
    mov x1, x25
    ADRP_ADDR x2, _str_opt_verilog
    mov x3, #9
    bl  _rt_streq
    cbz x0, .Larg_chk_bounds
    orr x21, x21, #CLI_VERILOG
    b   .Larg_next

.Larg_chk_bounds:
    mov x0, x24
    mov x1, x25
    ADRP_ADDR x2, _str_opt_bounds
    mov x3, #14
    bl  _rt_streq
    cbz x0, .Larg_chk_o
    orr x21, x21, #CLI_BOUNDS_CHECK
    b   .Larg_next

.Larg_chk_o:
    mov x0, x24
    mov x1, x25
    ADRP_ADDR x2, _str_opt_o
    mov x3, #2
    bl  _rt_streq
    cbz x0, .Larg_chk_e_real
    add x23, x23, #1
    cmp x23, x19
    b.ge .Lusage
    ldr x0, [x20, x23, lsl #3]
    ADRP_ADDR x1, _g_out_path
    str x0, [x1]
    b   .Larg_next

.Larg_chk_e_real:
    mov x0, x24
    mov x1, x25
    ADRP_ADDR x2, _str_opt_e
    mov x3, #2
    bl  _rt_streq
    cbz x0, .Larg_positional
    orr x21, x21, #CLI_INLINE_EXPR
    add x23, x23, #1
    cmp x23, x19
    b.ge .Lusage
    ldr x22, [x20, x23, lsl #3]
    b   .Larg_next

.Larg_positional:
    mov x22, x24

.Larg_next:
    add x23, x23, #1
    b   .Larg_loop

.Larg_done:
    cbz x22, .Lusage
    // If -o <path> was given without --verilog, default to --bare-metal (preserves backward compat)
    tst x21, #CLI_VERILOG
    b.ne .Larg_save_flags
    ADRP_ADDR x0, _g_out_path
    ldr x0, [x0]
    cbz x0, .Larg_save_flags
    orr x21, x21, #CLI_BARE_METAL
.Larg_save_flags:
    ADRP_ADDR x0, _g_cli_flags
    str x21, [x0]

    // Initialize MAP_JIT fabric, BRAM arena & timer
    bl  _fabric_init
    cbnz x0, .Lerr_fabric

    // Load Python source into _g_src_buf
    tst x21, #CLI_INLINE_EXPR
    b.ne .Lload_inline

    // Open and read file
    mov x0, x22
    mov x1, #O_RDONLY
    mov x2, #0
    bl  _open
    cmp x0, #0
    b.lt .Lerr_open
    mov x23, x0                     // fd

    mov x0, x23
    ADRP_ADDR x1, _g_src_buf
    mov x2, #(SRC_BUF_SIZE - 1)
    bl  _read
    cmp x0, #0
    b.lt .Lerr_open
    ADRP_ADDR x1, _g_src_len
    str x0, [x1]
    mov x0, x23
    bl  _close
    b   .Lcompile_start

.Lload_inline:
    mov x0, x22
    bl  .Lcstrlen
    ADRP_ADDR x1, _g_src_len
    str x0, [x1]
    ADRP_ADDR x2, _g_src_buf
    mov x3, #0
.Lcopy_in:
    cmp x3, x0
    b.ge .Lcompile_start
    ldrb w4, [x22, x3]
    strb w4, [x2, x3]
    add x3, x3, #1
    b   .Lcopy_in

    // ========================================================================
    // COMPILATION PIPELINE (Timed in Nanoseconds!)
    // ========================================================================
.Lcompile_start:
    bl  _rt_now_ns
    mov x24, x0                     // t_comp_start

    bl  _lex_source                 // 1. Lexer
    bl  _synth_program              // 2. HLS Netlist Synthesis
    bl  _opt_netlist                // 3. Hardware Logic Optimization
    bl  _pnr_allocate               // 4. Place & Route
    bl  _fabric_write_enable        // 5. Unlock MAP_JIT for flashing
    bl  _bitstream_emit             // 6. Emit raw ARM64 machine code
    bl  _fabric_exec_enable         // 7. Lock W^X to execute
    ADRP_ADDR x0, _g_jit_len
    ldr x0, [x0]
    bl  _fabric_flush_icache        // 8. Invalidate Apple Silicon icache

    bl  _rt_now_ns
    sub x25, x0, x24                // compile_ns

    // Optional introspection dumps BEFORE execution
    tst x21, #CLI_DUMP_NETLIST
    b.eq .Lchk_disasm
    bl  .Ldump_netlist
.Lchk_disasm:
    tst x21, #CLI_DUMP_DISASM
    b.eq .Lchk_verilog
    bl  .Ldump_disasm

    // If --verilog: emit synthesizable Verilog-2001 RTL to stdout or -o <file.v> & exit!
.Lchk_verilog:
    tst x21, #CLI_VERILOG
    b.eq .Lchk_bare_metal
    ADRP_ADDR x0, _g_out_path
    ldr x0, [x0]
    cbz x0, .Lv_to_stdout
.ifdef __LINUX__
    mov x1, #O_WRONLY_CREAT_TR
    mov x2, #0x1A4
    bl  _open
.else
    sub sp, sp, #16
    mov x2, #0x1A4
    str x2, [sp, #0]
    mov x1, #O_WRONLY_CREAT_TR
    bl  _open
    add sp, sp, #16
.endif
    cmp x0, #0
    b.lt .Lerr_open
    mov x26, x0
    bl  _verilog_emit
    mov x0, x26
    bl  _close
    b   .Lv_after
.Lv_to_stdout:
    mov x0, #1
    bl  _verilog_emit
.Lv_after:
    tst x21, #CLI_DUMP_STATS
    b.eq .Lexit_ok
    mov x0, x25
    mov x1, #0
    bl  .Ldump_stats
    b   .Lexit_ok

    // If --bare-metal / -o <kernel.bin>, write flat ARM64 kernel image & exit!
.Lchk_bare_metal:
    tst x21, #CLI_BARE_METAL
    b.eq .Lexec_fabric
    ADRP_ADDR x0, _g_out_path
    ldr x0, [x0]
    cbnz x0, .Lbm_write_out
    ADRP_ADDR x0, _str_default_kbin
.Lbm_write_out:
    // Open output file (O_WRONLY|O_CREAT|O_TRUNC, 0644)
.ifdef __LINUX__
    mov x1, #O_WRONLY_CREAT_TR
    mov x2, #0x1A4
    bl  _open
.else
    sub sp, sp, #16
    mov x2, #0x1A4
    str x2, [sp, #0]
    mov x1, #O_WRONLY_CREAT_TR
    bl  _open
    add sp, sp, #16
.endif
    cmp x0, #0
    b.lt .Lerr_open
    mov x26, x0                     // out fd
    ADRP_ADDR x1, _g_jit_buf
    ldr x1, [x1]
    ADRP_ADDR x2, _g_jit_len
    ldr x2, [x2]
    bl  _write
    mov x0, x26
    bl  _close
    mov x27, #0                     // run_ns = 0 (AOT image emitted)
    tst x21, #CLI_DUMP_STATS
    b.eq .Lexit_ok
    mov x0, x25
    mov x1, #0
    bl  .Ldump_stats
    b   .Lexit_ok

    // ========================================================================
    // DIRECT EXECUTION ON BARE-METAL ARM64 FABRIC (Core 0 = __main__)
    // ========================================================================
.Lexec_fabric:
    bl  _rt_now_ns
    mov x26, x0                     // t_run_start

    ADRP_ADDR x0, _g_jit_buf
    ldr x0, [x0]
    ADRP_ADDR x1, _g_cores
    ldr w2, [x1, #CORE_OFF_JIT_OFF] // __main__ entry offset
    add x0, x0, w2, uxtw
    blr x0                          // FLASH & RUN!

    bl  _rt_now_ns
    sub x27, x0, x26                // run_ns

    // Optional --stats report
    tst x21, #CLI_DUMP_STATS
    b.eq .Lexit_ok
    mov x0, x25                     // compile_ns
    mov x1, x27                     // run_ns
    bl  .Ldump_stats

.Lexit_ok:
    mov x0, #0
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

.Lusage:
    ADRP_ADDR x0, _str_usage
    bl  _rt_die
.Lerr_fabric:
    ADRP_ADDR x0, _str_err_fabric
    bl  _rt_die
.Lerr_open:
    ADRP_ADDR x0, _str_err_open
    bl  _rt_die

// Helper: .Lcstrlen(x0) -> x0
.Lcstrlen:
    mov x1, #0
.Lcsl_loop:
    ldrb w2, [x0, x1]
    cbz w2, .Lcsl_done
    add x1, x1, #1
    b   .Lcsl_loop
.Lcsl_done:
    mov x0, x1
    ret

// ----------------------------------------------------------------------------
// .Ldump_netlist: Print synthesized FPGA Circuit Netlist per IP Core
// ----------------------------------------------------------------------------
.Ldump_netlist:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    ADRP_ADDR x0, _str_nl_hdr
    bl  _rt_print_cstr

    ADRP_ADDR x19, _g_cores
    ADRP_ADDR x0, _g_core_count
    ldr x20, [x0]
    mov x21, #0
.Ldnl_core:
    cmp x21, x20
    b.ge .Ldnl_done
    mov x0, #CORE_SIZE
    mul x0, x21, x0
    add x22, x19, x0

    // Print "=== IP Core <name> ==="
    ADRP_ADDR x0, _str_core_pfx
    bl  _rt_print_cstr
    ldr x0, [x22, #CORE_OFF_NAME_PTR]
    ldr w1, [x22, #CORE_OFF_NAME_LEN]
    bl  _rt_print_str
    ADRP_ADDR x0, _str_core_sfx
    bl  _rt_print_cstr

    ldr w23, [x22, #CORE_OFF_START]
    ldr w24, [x22, #CORE_OFF_END]
.Ldnl_node:
    cmp w23, w24
    b.ge .Ldnl_core_next
    ADRP_ADDR x1, _g_nodes
    add x1, x1, w23, uxtw #4
    ldrb w2, [x1, #NODE_OFF_FLAGS]
    tst w2, #FLAG_DEAD
    b.ne .Ldnl_node_next

    // Print "  w<id>: <OPNAME> in=(a,b,c) reg=x<r> imm=<imm>\n"
    stp x1, xzr, [sp, #-16]!
    ADRP_ADDR x0, _str_wire_pfx
    bl  _rt_print_cstr
    mov x0, x23
    bl  _rt_print_int
    ADRP_ADDR x0, _str_colon_sp
    bl  _rt_print_cstr

    ldr x1, [sp]
    ldrb w2, [x1, #NODE_OFF_OP]
    ADRP_ADDR x3, _op_names
    ldr x0, [x3, x2, lsl #3]
    bl  _rt_print_cstr

    ADRP_ADDR x0, _str_in_pfx
    bl  _rt_print_cstr
    ldr x1, [sp]
    ldrh w0, [x1, #NODE_OFF_IN0]
    bl  .Lprint_wire_or_dash
    ADRP_ADDR x0, _str_comma
    bl  _rt_print_cstr
    ldr x1, [sp]
    ldrh w0, [x1, #NODE_OFF_IN1]
    bl  .Lprint_wire_or_dash
    ADRP_ADDR x0, _str_comma
    bl  _rt_print_cstr
    ldr x1, [sp]
    ldrh w0, [x1, #NODE_OFF_IN2]
    bl  .Lprint_wire_or_dash

    ADRP_ADDR x0, _str_reg_pfx
    bl  _rt_print_cstr
    ldr x1, [sp]
    ldrb w2, [x1, #NODE_OFF_REG]
    cmp w2, #REG_NONE
    b.eq .Ldnl_r_none
    cmp w2, #REG_SPILLED
    b.eq .Ldnl_r_spill
    ADRP_ADDR x0, _str_x
    bl  _rt_print_cstr
    ldr x1, [sp]
    ldrb w0, [x1, #NODE_OFF_REG]
    bl  _rt_print_int
    b   .Ldnl_imm
.Ldnl_r_none:
    ADRP_ADDR x0, _str_dash
    bl  _rt_print_cstr
    b   .Ldnl_imm
.Ldnl_r_spill:
    ADRP_ADDR x0, _str_spill
    bl  _rt_print_cstr
    ldr x1, [sp]
    ldrh w0, [x1, #NODE_OFF_NEXT]
    bl  _rt_print_int

.Ldnl_imm:
    ldr x1, [sp]
    ldrb w2, [x1, #NODE_OFF_OP]
    cmp w2, #OP_CONST
    b.ne .Ldnl_nl
    ADRP_ADDR x0, _str_val_eq
    bl  _rt_print_cstr
    ldr x1, [sp]
    ldr w2, [x1, #NODE_OFF_IMM]
    ADRP_ADDR x3, _g_const_pool
    ldr x0, [x3, x2, lsl #3]
    bl  _rt_print_int

.Ldnl_nl:
    ldp x1, xzr, [sp], #16
    bl  _rt_print_nl

.Ldnl_node_next:
    add w23, w23, #1
    b   .Ldnl_node
.Ldnl_core_next:
    add x21, x21, #1
    b   .Ldnl_core
.Ldnl_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

.Lprint_wire_or_dash:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    CMP_WIRE_NONE w0
    b.eq .Lpw_dash
    bl  _rt_print_int
    ldp x29, x30, [sp], #16
    ret
.Lpw_dash:
    ADRP_ADDR x0, _str_dash
    bl  _rt_print_cstr
    ldp x29, x30, [sp], #16
    ret

// ----------------------------------------------------------------------------
// .Ldump_disasm: Print synthesized ARM64 bitstream hex words & offsets
// ----------------------------------------------------------------------------
.Ldump_disasm:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    ADRP_ADDR x0, _str_dis_hdr
    bl  _rt_print_cstr

    ADRP_ADDR x0, _g_jit_buf
    ldr x19, [x0]
    ADRP_ADDR x0, _g_jit_len
    ldr x20, [x0]
    mov x21, #0
.Ldis_loop:
    cmp x21, x20
    b.ge .Ldis_done
    ADRP_ADDR x0, _str_0x
    bl  _rt_print_cstr
    mov w0, w21
    bl  _rt_print_hex32
    ADRP_ADDR x0, _str_colon_0x
    bl  _rt_print_cstr
    ldr w0, [x19, x21]
    bl  _rt_print_hex32
    bl  _rt_print_nl
    add x21, x21, #4
    b   .Ldis_loop
.Ldis_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ----------------------------------------------------------------------------
// .Ldump_stats(x0 = compile_ns, x1 = run_ns)
// ----------------------------------------------------------------------------
.Ldump_stats:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // compile_ns
    mov x20, x1                     // run_ns

    ADRP_ADDR x0, _str_st_hdr
    bl  _rt_print_cstr

    ADRP_ADDR x0, _str_st_comp
    bl  _rt_print_cstr
    mov x1, #1000
    udiv x0, x19, x1
    bl  _rt_print_int
    ADRP_ADDR x0, _str_us_nl
    bl  _rt_print_cstr

    ADRP_ADDR x0, _str_st_run
    bl  _rt_print_cstr
    mov x1, #1000
    udiv x0, x20, x1
    bl  _rt_print_int
    ADRP_ADDR x0, _str_us_nl
    bl  _rt_print_cstr

    ADRP_ADDR x0, _str_st_bytes
    bl  _rt_print_cstr
    ADRP_ADDR x0, _g_jit_len
    ldr x0, [x0]
    bl  _rt_print_int
    ADRP_ADDR x0, _str_insns_pfx
    bl  _rt_print_cstr
    ADRP_ADDR x0, _g_jit_len
    ldr x0, [x0]
    lsr x0, x0, #2
    bl  _rt_print_int
    ADRP_ADDR x0, _str_insns_sfx
    bl  _rt_print_cstr

    ADRP_ADDR x0, _str_st_gates
    bl  _rt_print_cstr
    ADRP_ADDR x0, _g_stat_nodes_raw
    ldr x0, [x0]
    bl  _rt_print_int
    ADRP_ADDR x0, _str_arrow
    bl  _rt_print_cstr
    ADRP_ADDR x0, _g_stat_nodes_live
    ldr x0, [x0]
    bl  _rt_print_int
    ADRP_ADDR x0, _str_pruned_pfx
    bl  _rt_print_cstr
    ADRP_ADDR x0, _g_stat_dead_pruned
    ldr x0, [x0]
    bl  _rt_print_int
    ADRP_ADDR x0, _str_rparen_nl
    bl  _rt_print_cstr

    ADRP_ADDR x0, _str_st_opt
    bl  _rt_print_cstr
    ADRP_ADDR x0, _g_stat_const_fold
    ldr x0, [x0]
    bl  _rt_print_int
    ADRP_ADDR x0, _str_st_dsp
    bl  _rt_print_cstr
    ADRP_ADDR x0, _g_stat_dsp_fusions
    ldr x0, [x0]
    bl  _rt_print_int
    ADRP_ADDR x0, _str_st_mux
    bl  _rt_print_cstr
    ADRP_ADDR x0, _g_stat_mux_gates
    ldr x0, [x0]
    bl  _rt_print_int
    ADRP_ADDR x0, _str_st_tail
    bl  _rt_print_cstr
    ADRP_ADDR x0, _g_stat_tail_calls
    ldr x0, [x0]
    bl  _rt_print_int
    bl  _rt_print_nl

    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ============================================================================
// CLI Strings & Opcode Name Table
// ============================================================================
RODATA_SEC
_str_opt_netlist: .asciz "--netlist"
_str_opt_disasm:  .asciz "--disasm"
_str_opt_stats:   .asciz "--stats"
_str_opt_bm:      .asciz "--bare-metal"
_str_opt_verilog: .asciz "--verilog"
_str_opt_bounds:  .asciz "--bounds-check"
_str_opt_o:       .asciz "-o"
_str_opt_e:       .asciz "-e"
_str_default_kbin:.asciz "kernel.bin"
_str_usage:       .asciz "Usage: pyfabric [--netlist] [--disasm] [--stats] [--bounds-check] [--verilog [-o out.v]] [--bare-metal -o kernel.bin] (<file.py> | -e <code>)\n"
_str_err_fabric:  .asciz "pyfabric: failed to allocate MAP_JIT fabric\n"
_str_err_open:    .asciz "pyfabric: failed to open source file\n"

_str_nl_hdr:      .asciz "--- PyFabric FPGA Circuit Netlist ---\n"
_str_core_pfx:    .asciz "=== IP Core: "
_str_core_sfx:    .asciz " ===\n"
_str_wire_pfx:    .asciz "  w"
_str_colon_sp:    .asciz ": "
_str_in_pfx:      .asciz "  in=("
_str_comma:       .asciz ","
_str_reg_pfx:     .asciz ")  reg="
_str_x:           .asciz "x"
_str_dash:        .asciz "-"
_str_spill:       .asciz "sp#"
_str_val_eq:      .asciz "  val="
_str_dis_hdr:     .asciz "--- PyFabric ARM64 Bitstream ---\n"
_str_0x:          .asciz "  0x"
_str_colon_0x:    .asciz ": 0x"

_str_st_hdr:      .asciz "--- PyFabric Telemetry ---\n"
_str_st_comp:     .asciz "  Compile time : "
_str_st_run:      .asciz "  Execute time : "
_str_us_nl:       .asciz " us\n"
_str_st_bytes:    .asciz "  Bitstream    : "
_str_insns_pfx:   .asciz " bytes ("
_str_insns_sfx:   .asciz " ARM64 insns)\n"
_str_st_gates:    .asciz "  Netlist gates: "
_str_arrow:       .asciz " raw -> "
_str_pruned_pfx:  .asciz " live (dead pruned: "
_str_rparen_nl:   .asciz ")\n"
_str_st_opt:      .asciz "  Synthesis    : const_fold="
_str_st_dsp:      .asciz ", dsp_fusions="
_str_st_mux:      .asciz ", mux_gates="
_str_st_tail:     .asciz ", tail_calls="

// Opcode name strings (0..43)
_opn_0:  .asciz "NOP"
_opn_1:  .asciz "CONST"
_opn_2:  .asciz "COPY"
_opn_3:  .asciz "LUT_ADD"
_opn_4:  .asciz "LUT_SUB"
_opn_5:  .asciz "LUT_MUL"
_opn_6:  .asciz "LUT_DIV"
_opn_7:  .asciz "LUT_MOD"
_opn_8:  .asciz "LUT_AND"
_opn_9:  .asciz "LUT_OR"
_opn_10: .asciz "LUT_XOR"
_opn_11: .asciz "LUT_SHL"
_opn_12: .asciz "LUT_SHR"
_opn_13: .asciz "LUT_NEG"
_opn_14: .asciz "LUT_NOT"
_opn_15: .asciz "LUT_LNOT"
_opn_16: .asciz "LUT_ABS"
_opn_17: .asciz "LUT_CMP"
_opn_18: .asciz "FPGA_MUX"
_opn_19: .asciz "DSP_MADD"
_opn_20: .asciz "DSP_MSUB"
_opn_21: .asciz "DSP_ADD_SHL"
_opn_22: .asciz "SHL_IMM"
_opn_23: .asciz "SHR_IMM"
_opn_24: .asciz "AND_IMM"
_opn_25: .asciz "FFLOP_RD"
_opn_26: .asciz "FFLOP_WR"
_opn_27: .asciz "BRAM_ALLOC"
_opn_28: .asciz "BRAM_LD"
_opn_29: .asciz "BRAM_ST"
_opn_30: .asciz "BRAM_LEN"
_opn_31: .asciz "LABEL"
_opn_32: .asciz "JMP"
_opn_33: .asciz "BRZ"
_opn_34: .asciz "BRNZ"
_opn_35: .asciz "ARG"
_opn_36: .asciz "CORE_CALL"
_opn_37: .asciz "CORE_TAIL"
_opn_38: .asciz "RET"
_opn_39: .asciz "IO_INT"
_opn_40: .asciz "IO_BOOL"
_opn_41: .asciz "IO_STR"
_opn_42: .asciz "IO_SPC"
_opn_43: .asciz "IO_NL"
_opn_44: .asciz "FP_ADD"
_opn_45: .asciz "FP_SUB"
_opn_46: .asciz "FP_MUL"
_opn_47: .asciz "FP_DIV"
_opn_48: .asciz "FP_NEG"
_opn_49: .asciz "FP_ABS"
_opn_50: .asciz "FP_SQRT"
_opn_51: .asciz "FP_CMP"
_opn_52: .asciz "ITOF"
_opn_53: .asciz "FTOI"
_opn_54: .asciz "DSP_FMADD"
_opn_55: .asciz "DSP_FMSUB"
_opn_56: .asciz "IO_FLOAT"
_opn_57: .asciz "GLOB_RD"
_opn_58: .asciz "GLOB_WR"
_opn_59: .asciz "IO_PUTC"
_opn_60: .asciz "IO_WBYTES"
_opn_61: .asciz "IO_RFILE"
_opn_62: .asciz "IO_WFILE"
_opn_63: .asciz "IO_RSTDIN"
_opn_64: .asciz "IO_ARGC"
_opn_65: .asciz "IO_ARGI"
_opn_66: .asciz "MMIO_RD8"
_opn_67: .asciz "MMIO_RD32"
_opn_68: .asciz "MMIO_RD64"
_opn_69: .asciz "MMIO_WR8"
_opn_70: .asciz "MMIO_WR32"
_opn_71: .asciz "MMIO_WR64"
_opn_72: .asciz "SYS_TICKS"
_opn_73: .asciz "SYS_FREQ"
_opn_74: .asciz "SYS_EL"
_opn_75: .asciz "SYS_WFI"
_opn_76: .asciz "SYS_PWROFF"
_opn_77: .asciz "ADD_IMM"
_opn_78: .asciz "SUB_IMM"
_opn_79: .asciz "CMP_IMM"
_opn_80: .asciz "BR_CMP"
_opn_81: .asciz "BR_CMP_IMM"
_opn_82: .asciz "MUX_CMP_I"
_opn_83: .asciz "FP_FLOOR"
_opn_84: .asciz "OBJ_ALLOC"
_opn_85: .asciz "OBJ_LD"
_opn_86: .asciz "OBJ_ST"
_opn_87: .asciz "RET_MULTI"
_opn_88: .asciz "RET_LANE"
_opn_89: .asciz "BR_FCMP"

DATA_SEC
.align 3
_op_names:
    .quad _opn_0,  _opn_1,  _opn_2,  _opn_3,  _opn_4,  _opn_5,  _opn_6,  _opn_7
    .quad _opn_8,  _opn_9,  _opn_10, _opn_11, _opn_12, _opn_13, _opn_14, _opn_15
    .quad _opn_16, _opn_17, _opn_18, _opn_19, _opn_20, _opn_21, _opn_22, _opn_23
    .quad _opn_24, _opn_25, _opn_26, _opn_27, _opn_28, _opn_29, _opn_30, _opn_31
    .quad _opn_32, _opn_33, _opn_34, _opn_35, _opn_36, _opn_37, _opn_38, _opn_39
    .quad _opn_40, _opn_41, _opn_42, _opn_43, _opn_44, _opn_45, _opn_46, _opn_47
    .quad _opn_48, _opn_49, _opn_50, _opn_51, _opn_52, _opn_53, _opn_54, _opn_55
    .quad _opn_56, _opn_57, _opn_58, _opn_59, _opn_60, _opn_61, _opn_62, _opn_63
    .quad _opn_64, _opn_65, _opn_66, _opn_67, _opn_68, _opn_69, _opn_70, _opn_71
    .quad _opn_72, _opn_73, _opn_74, _opn_75, _opn_76, _opn_77, _opn_78, _opn_79
    .quad _opn_80, _opn_81, _opn_82, _opn_83, _opn_84, _opn_85, _opn_86, _opn_87
    .quad _opn_88, _opn_89

BSS_SEC
.align 3
_g_out_path: .space 8
