// ============================================================================
// PyFabric — Bare-Metal ARM64 Runtime Fabric, BRAM Arena, Float, File & CLI I/O
// ============================================================================
.include "defs.inc"

TEXT_SEC
.align 2

// --- Linux ELF libc symbol thunks (macOS Mach-O already uses leading '_') ---
.ifdef __LINUX__
.globl _open
_open:    b open
.globl _read
_read:    b read
.globl _write
_write:   b write
.globl _close
_close:   b close
.globl _mmap
_mmap:    b mmap
.globl _strtod
_strtod:  b strtod
.globl _strtoll
_strtoll: b strtoll
.globl _exit
_exit:    b exit
.endif

// ----------------------------------------------------------------------------
// _fabric_init: Allocate 4 MB JIT slab + 256 MB BRAM arena + timer setup
// Idempotent: safe to call multiple times in library mode!
// ----------------------------------------------------------------------------
.globl _fabric_init
_fabric_init:
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    // Already initialized?
    ADRP_ADDR x0, _g_jit_slab_base
    ldr x0, [x0]
    cbnz x0, .Linit_already

    // 1. Allocate 4 MB executable JIT fabric slab
    mov x0, #0
    mov x1, #JIT_BUF_SIZE
.ifdef __LINUX__
    mov x2, #PROT_RW
    mov x3, #MAP_ANON_FLAGS
.else
    mov x2, #PROT_RWX
    mov x3, #MAP_JIT_FLAGS
.endif
    mov x4, #-1
    mov x5, #0
    bl  _mmap
    cmn x0, #1
    b.eq .Linit_fail
    ADRP_ADDR x1, _g_jit_slab_base
    str x0, [x1]
    ADRP_ADDR x1, _g_jit_slab_cur
    str x0, [x1]
    ADRP_ADDR x1, _g_jit_buf
    str x0, [x1]

    // 2. Allocate 256 MB lazy-paged BRAM scratchpad arena
    mov x0, #0
    mov x1, #BRAM_ARENA_SIZE
    mov x2, #PROT_RW
    mov x3, #MAP_ANON_FLAGS
    mov x4, #-1
    mov x5, #0
    bl  _mmap
    cmn x0, #1
    b.eq .Linit_fail
    ADRP_ADDR x1, _g_bram_base
    str x0, [x1]
    ADRP_ADDR x1, _g_bram_cur
    str x0, [x1]

.ifndef __LINUX__
    // 3. Query mach_timebase_info (macOS only)
    ADRP_ADDR x0, _g_timebase
    bl  _mach_timebase_info
.endif

.Linit_already:
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret
.Linit_fail:
    mov x0, #-1
    ldp x29, x30, [sp], #16
    ret

.globl _fabric_write_enable
_fabric_write_enable:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
.ifdef __LINUX__
    ADRP_ADDR x0, _g_jit_slab_base
    ldr x0, [x0]
    mov x1, #JIT_BUF_SIZE
    mov x2, #PROT_RW
    bl  mprotect
.else
    mov x0, #0
    bl  _pthread_jit_write_protect_np
.endif
    ldp x29, x30, [sp], #16
    ret

.globl _fabric_exec_enable
_fabric_exec_enable:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
.ifdef __LINUX__
    ADRP_ADDR x0, _g_jit_slab_base
    ldr x0, [x0]
    mov x1, #JIT_BUF_SIZE
    mov x2, #PROT_RX
    bl  mprotect
.else
    mov x0, #1
    bl  _pthread_jit_write_protect_np
.endif
    ldp x29, x30, [sp], #16
    ret

.globl _fabric_flush_icache
_fabric_flush_icache:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
.ifdef __LINUX__
    // Pure ARM64 icache/dcache synchronization (dc cvau + ic ivau, 64B stride)
    ADRP_ADDR x2, _g_jit_buf
    ldr x1, [x2]
    add x2, x1, x0
    bic x3, x1, #63
.Ldc_loop:
    cmp x3, x2
    b.hs .Ldc_done
    dc  cvau, x3
    add x3, x3, #64
    b   .Ldc_loop
.Ldc_done:
    dsb ish
    bic x3, x1, #63
.Lic_loop:
    cmp x3, x2
    b.hs .Lic_done
    ic  ivau, x3
    add x3, x3, #64
    b   .Lic_loop
.Lic_done:
    dsb ish
    isb
.else
    mov x1, x0
    ADRP_ADDR x2, _g_jit_buf
    ldr x0, [x2]
    bl  _sys_icache_invalidate
.endif
    ldp x29, x30, [sp], #16
    ret

.globl _rt_now_ns
_rt_now_ns:
.ifdef __LINUX__
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    mov x0, #1                      // CLOCK_MONOTONIC
    add x1, sp, #16
    bl  clock_gettime
    ldr x0, [sp, #16]               // tv_sec
    ldr x1, [sp, #24]               // tv_nsec
    mov x2, #0xCA00
    movk x2, #0x3B9A, lsl #16       // 1,000,000,000
    mul x0, x0, x2
    add x0, x0, x1
    ldp x29, x30, [sp], #32
    ret
.else
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl  _mach_absolute_time
    ADRP_ADDR x1, _g_timebase
    ldr w2, [x1, #0]
    ldr w3, [x1, #4]
    mul x0, x0, x2
    udiv x0, x0, x3
    ldp x29, x30, [sp], #16
    ret
.endif

// ----------------------------------------------------------------------------
// _rt_bram_alloc(x0 = count, x1 = init_val) -> x0 = ptr to elem[0]
// ----------------------------------------------------------------------------
.globl _rt_bram_alloc
_rt_bram_alloc:
    cmp x0, #0
    csel x0, xzr, x0, lt

    add x2, x0, #1
    lsl x2, x2, #3
    add x2, x2, #15
    and x2, x2, #~15

    ADRP_ADDR x3, _g_bram_cur
    ldr x4, [x3]
    add x5, x4, x2
    ADRP_ADDR x6, _g_bram_base
    ldr x6, [x6]
    mov x7, #BRAM_ARENA_SIZE
    add x6, x6, x7
    cmp x5, x6
    b.hi .Lbram_oom
    str x5, [x3]

    str x0, [x4]
    add x6, x4, #8

    // Fast 128-bit NEON vectorized fill (32 bytes / 4 int64s per iteration!)
    mov x7, x0
    mov x5, x6
    dup v0.2d, x1
.Lbram_fill_vec:
    cmp x7, #4
    b.lt .Lbram_fill_tail
    stp q0, q0, [x5], #32
    sub x7, x7, #4
    b   .Lbram_fill_vec
.Lbram_fill_tail:
    cbz x7, .Lbram_done
.Lbram_fill:
    str x1, [x5], #8
    subs x7, x7, #1
    b.ne .Lbram_fill
.Lbram_done:
    mov x0, x6
    ret
.Lbram_oom:
    ADRP_ADDR x0, _str_err_oom
    bl  _rt_die

// ----------------------------------------------------------------------------
// _rt_obj_alloc(x0 = aligned byte size) -> x0 = ptr (5-insn fast bump alloc!)
// ----------------------------------------------------------------------------
.globl _rt_obj_alloc
_rt_obj_alloc:
    ADRP_ADDR x1, _g_bram_cur
    ldr x2, [x1]
    add x3, x2, x0
    ADRP_ADDR x4, _g_bram_base
    ldr x4, [x4]
    mov x5, #BRAM_ARENA_SIZE
    add x4, x4, x5
    cmp x3, x4
    b.hi .Lbram_oom
    str x3, [x1]
    mov x0, x2
    ret

// ----------------------------------------------------------------------------
// Basic Output Pins
// ----------------------------------------------------------------------------
.globl _rt_print_str
_rt_print_str:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x2, x1
    mov x1, x0
    mov x0, #1
    bl  _write
    ldp x29, x30, [sp], #16
    ret

.globl _rt_print_stderr
_rt_print_stderr:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x2, x1
    mov x1, x0
    mov x0, #2
    bl  _write
    ldp x29, x30, [sp], #16
    ret

.globl _rt_print_space
_rt_print_space:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADRP_ADDR x1, _str_space
    mov x0, #1
    mov x2, #1
    bl  _write
    ldp x29, x30, [sp], #16
    ret

.globl _rt_print_nl
_rt_print_nl:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADRP_ADDR x1, _str_nl
    mov x0, #1
    mov x2, #1
    bl  _write
    ldp x29, x30, [sp], #16
    ret

.globl _rt_print_bool
_rt_print_bool:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz x0, .Lpb_false
    ADRP_ADDR x1, _str_true
    mov x2, #4
    b   .Lpb_out
.Lpb_false:
    ADRP_ADDR x1, _str_false
    mov x2, #5
.Lpb_out:
    mov x0, #1
    bl  _write
    ldp x29, x30, [sp], #16
    ret

.globl _rt_print_int
_rt_print_int:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x4, sp, #48
    mov x5, x4
    mov x6, #0
    cmp x0, #0
    b.ge .Lpi_pos
    mov x6, #1
    neg x0, x0
.Lpi_pos:
    mov x7, #10
    cbnz x0, .Lpi_loop
    mov w2, #'0'
    strb w2, [x5, #-1]!
    b   .Lpi_sign
.Lpi_loop:
    udiv x2, x0, x7
    msub x3, x2, x7, x0
    add w3, w3, #'0'
    strb w3, [x5, #-1]!
    mov x0, x2
    cbnz x0, .Lpi_loop
.Lpi_sign:
    cbz x6, .Lpi_write
    mov w2, #'-'
    strb w2, [x5, #-1]!
.Lpi_write:
    sub x2, x4, x5
    mov x1, x5
    mov x0, #1
    bl  _write
    ldp x29, x30, [sp], #48
    ret

// ----------------------------------------------------------------------------
// _rt_print_float(x0 = IEEE-754 f64 raw bits): Print Python-formatted float
// Uses Darwin libSystem _snprintf(buf, 64, "%.15g", d0) (vararg on stack!)
// Appends ".0" if output is purely integer digits (matches CPython print!)
// ----------------------------------------------------------------------------
.globl _rt_print_float
_rt_print_float:
    sub sp, sp, #96
    stp x29, x30, [sp, #80]
    add x29, sp, #80
.ifdef __LINUX__
    fmov d0, x0                     // AAPCS64 Linux passes float vararg in d0
    add x0, sp, #16
    mov x1, #60
    ADRP_ADDR x2, _str_fmt_float
    bl  snprintf
.else
    str x0, [sp, #0]                // Darwin ARM64 passes variadic double on stack!
    add x0, sp, #16                 // buf
    mov x1, #60                     // size
    ADRP_ADDR x2, _str_fmt_float    // "%.15g"
    bl  _snprintf
.endif
    mov x3, x0                      // len
    cmp x3, #0
    b.le .Lpf_done

    // Check if buf contains '.', 'e', 'E', 'n', 'i' (nan/inf)
    add x1, sp, #16
    mov x4, #0
    mov x5, #0                      // has_dot_or_exp
.Lpf_scan:
    cmp x4, x3
    b.ge .Lpf_chk_dot
    ldrb w6, [x1, x4]
    cmp w6, #'.'
    b.eq .Lpf_found
    cmp w6, #'e'
    b.eq .Lpf_found
    cmp w6, #'E'
    b.eq .Lpf_found
    cmp w6, #'n'
    b.eq .Lpf_found
    cmp w6, #'i'
    b.eq .Lpf_found
    add x4, x4, #1
    b   .Lpf_scan
.Lpf_found:
    mov x5, #1
.Lpf_chk_dot:
    cbnz x5, .Lpf_write
    // Append ".0" to match Python float repr (e.g., 1.0 instead of 1)
    mov w6, #'.'
    strb w6, [x1, x3]
    add x3, x3, #1
    mov w6, #'0'
    strb w6, [x1, x3]
    add x3, x3, #1
.Lpf_write:
    mov x0, #1
    add x1, sp, #16
    mov x2, x3
    bl  _write
.Lpf_done:
    ldp x29, x30, [sp, #80]
    add sp, sp, #96
    ret

// ----------------------------------------------------------------------------
// _rt_parse_f64(x0 = ptr, x1 = len) -> x0 = IEEE-754 f64 raw 64-bit pattern
// Copies slice to stack NUL-terminated buffer and calls libSystem _strtod
// ----------------------------------------------------------------------------
.globl _rt_parse_f64
_rt_parse_f64:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    cmp x1, #63
    mov x2, #63
    csel x1, x1, x2, lt
    add x3, sp, #16
    mov x4, #0
    mov x5, #0                      // dest len (strips '_' separators)
.Lpf64_cp:
    cmp x4, x1
    b.ge .Lpf64_term
    ldrb w6, [x0, x4]
    add x4, x4, #1
    cmp w6, #'_'
    b.eq .Lpf64_cp
    strb w6, [x3, x5]
    add x5, x5, #1
    b   .Lpf64_cp
.Lpf64_term:
    strb wzr, [x3, x5]
    add x0, sp, #16
    mov x1, #0                      // endptr = NULL
    bl  _strtod                     // returns double in d0!
    fmov x0, d0                     // return raw IEEE-754 bits in x0!
    ldp x29, x30, [sp], #96
    ret

// ----------------------------------------------------------------------------
// Phase 2 File, Stdin, Raw Byte & CLI Argument I/O Helpers
// ----------------------------------------------------------------------------

// _rt_put_char(x0 = byte): write 1 byte to stdout
.globl _rt_put_char
_rt_put_char:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w0, [sp, #16]
    mov x0, #1
    add x1, sp, #16
    mov x2, #1
    bl  _write
    ldp x29, x30, [sp], #32
    ret

// _rt_write_bytes(x0 = BRAM array ptr): write low byte of each int64 to stdout
.globl _rt_write_bytes
_rt_write_bytes:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    mov x19, x0                     // arr ptr
    ldur x20, [x19, #-8]            // len
    mov x21, #0                     // idx
    sub sp, sp, #4096               // 4 KB chunk buffer on stack
.Lwb_chunk:
    cmp x21, x20
    b.ge .Lwb_done
    sub x22, x20, x21
    mov x1, #4096
    cmp x22, x1
    csel x22, x22, x1, lt           // chunk_len
    mov x2, #0
.Lwb_pack:
    cmp x2, x22
    b.ge .Lwb_flush
    add x3, x21, x2
    ldr x4, [x19, x3, lsl #3]
    strb w4, [sp, x2]
    add x2, x2, #1
    b   .Lwb_pack
.Lwb_flush:
    mov x0, #1                      // stdout
    mov x1, sp
    mov x2, x22
    bl  _write
    add x21, x21, x22
    b   .Lwb_chunk
.Lwb_done:
    add sp, sp, #4096
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// _rt_write_file(x0 = path_cstr, x1 = BRAM array ptr) -> x0 = total bytes written (or -1)
.globl _rt_write_file
_rt_write_file:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    mov x19, x1                     // arr ptr
    // open(path, O_WRONLY|O_CREAT|O_TRUNC, 0644)
.ifdef __LINUX__
    mov x1, #O_WRONLY_CREAT_TR
    mov x2, #0x1A4                  // AAPCS64 Linux passes mode in x2
    bl  _open
.else
    sub sp, sp, #16
    mov x2, #0x1A4
    str x2, [sp, #0]                // Darwin open() variadic mode on stack
    mov x1, #O_WRONLY_CREAT_TR
    bl  _open
    add sp, sp, #16
.endif
    cmp x0, #0
    b.lt .Lwf_err
    mov x23, x0                     // fd

    ldur x20, [x19, #-8]            // len
    mov x21, #0                     // idx
    sub sp, sp, #4096
.Lwf_chunk:
    cmp x21, x20
    b.ge .Lwf_close
    sub x22, x20, x21
    mov x1, #4096
    cmp x22, x1
    csel x22, x22, x1, lt
    mov x2, #0
.Lwf_pack:
    cmp x2, x22
    b.ge .Lwf_wr
    add x3, x21, x2
    ldr x4, [x19, x3, lsl #3]
    strb w4, [sp, x2]
    add x2, x2, #1
    b   .Lwf_pack
.Lwf_wr:
    mov x0, x23
    mov x1, sp
    mov x2, x22
    bl  _write
    add x21, x21, x22
    b   .Lwf_chunk
.Lwf_close:
    add sp, sp, #4096
    mov x0, x23
    bl  _close
    mov x0, x20                     // return bytes written
    b   .Lwf_ret
.Lwf_err:
    mov x0, #-1
.Lwf_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// _rt_read_fd_to_bram(x0 = fd) -> x0 = BRAM array of bytes (0..255)
.Lrt_read_fd_to_bram:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    mov x19, x0                     // fd
    ADRP_ADDR x20, _g_io_tmp_buf
    mov x21, #0                     // total bytes read
.Lrfd_loop:
    mov x0, #SRC_BUF_SIZE
    sub x2, x0, x21
    cbz x2, .Lrfd_alloc
    mov x0, x19
    add x1, x20, x21
    bl  _read
    cmp x0, #0
    b.le .Lrfd_alloc
    add x21, x21, x0
    b   .Lrfd_loop
.Lrfd_alloc:
    mov x0, x21                     // count
    mov x1, #0
    bl  _rt_bram_alloc              // x0 = BRAM array
    mov x22, x0
    mov x1, #0
.Lrfd_expand:
    cmp x1, x21
    b.ge .Lrfd_done
    ldrb w2, [x20, x1]
    str x2, [x22, x1, lsl #3]
    add x1, x1, #1
    b   .Lrfd_expand
.Lrfd_done:
    mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// _rt_read_file(x0 = path_cstr) -> x0 = BRAM byte array (empty if open fails)
.globl _rt_read_file
_rt_read_file:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x1, #O_RDONLY
    bl  _open
    cmp x0, #0
    b.lt .Lrf_empty
    mov x19, x0
    bl  .Lrt_read_fd_to_bram
    mov x20, x0
    mov x0, x19
    bl  _close
    mov x0, x20
    b   .Lrf_ret
.Lrf_empty:
    mov x0, #0
    mov x1, #0
    bl  _rt_bram_alloc
.Lrf_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// _rt_read_stdin() -> x0 = BRAM byte array
.globl _rt_read_stdin
_rt_read_stdin:
    mov x0, #0
    b   .Lrt_read_fd_to_bram

// _rt_arg_count() -> x0 = _g_prog_argc
.globl _rt_arg_count
_rt_arg_count:
    ADRP_ADDR x0, _g_prog_argc
    ldr x0, [x0]
    ret

// _rt_arg_int(x0 = idx) -> x0 = signed int64 parsed from _g_prog_argv[idx]
.globl _rt_arg_int
_rt_arg_int:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADRP_ADDR x1, _g_prog_argc
    ldr x1, [x1]
    cmp x0, #0
    b.lt .Lai_zero
    cmp x0, x1
    b.ge .Lai_zero
    ADRP_ADDR x2, _g_prog_argv
    ldr x2, [x2]
    ldr x0, [x2, x0, lsl #3]
    mov x1, #0
    mov x2, #10
    bl  _strtoll
    ldp x29, x30, [sp], #16
    ret
.Lai_zero:
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret

// ----------------------------------------------------------------------------
// Utility Helpers
// ----------------------------------------------------------------------------
.globl _rt_print_hex32
_rt_print_hex32:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x1, sp, #16
    ADRP_ADDR x2, _str_hex_digits
    mov w3, #8
    mov w4, #28
.Lph_loop:
    lsr w5, w0, w4
    and w5, w5, #0xF
    ldrb w6, [x2, w5, uxtw]
    strb w6, [x1], #1
    sub w4, w4, #4
    subs w3, w3, #1
    b.ne .Lph_loop
    add x1, sp, #16
    mov x0, #1
    mov x2, #8
    bl  _write
    ldp x29, x30, [sp], #32
    ret

.globl _rt_print_cstr
_rt_print_cstr:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x1, x0
    mov x2, #0
.Lpcs_len:
    ldrb w3, [x1, x2]
    cbz w3, .Lpcs_write
    add x2, x2, #1
    b   .Lpcs_len
.Lpcs_write:
    mov x0, #1
    bl  _write
    ldp x29, x30, [sp], #16
    ret

.globl _rt_die
_rt_die:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    // In library mode (pf_compile), record error string and longjmp back instead of exit(1)!
    ADRP_ADDR x9, _g_lib_mode
    ldr x9, [x9]
    cbnz x9, .Ldie_lib_err
    mov x1, x0
    mov x2, #0
.Ldie_len:
    ldrb w3, [x1, x2]
    cbz w3, .Ldie_write
    add x2, x2, #1
    b   .Ldie_len
.Ldie_write:
    mov x0, #2
    bl  _write
    mov x0, #1
    bl  _exit

.Ldie_lib_err:
    // Copy msg (x0) into _g_last_err[0..254]
    ADRP_ADDR x1, _g_last_err
    mov x2, #0
.Ldle_cp:
    cmp x2, #254
    b.ge .Ldle_term
    ldrb w3, [x0, x2]
    cbz w3, .Ldle_term
    strb w3, [x1, x2]
    add x2, x2, #1
    b   .Ldle_cp
.Ldle_term:
    strb wzr, [x1, x2]
    b   .Llib_longjmp

// _rt_die_line(x0 = msg_cstr, x1 = 1-based line number): Print "<msg> (line N)\n" to stderr & exit(1)
.globl _rt_die_line
_rt_die_line:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // line num
    ADRP_ADDR x9, _g_lib_mode
    ldr x9, [x9]
    cbnz x9, .Ldl_lib_err
    mov x1, x0
    mov x2, #0
.Ldl_len:
    ldrb w3, [x1, x2]
    cbz w3, .Ldl_msg
    add x2, x2, #1
    b   .Ldl_len
.Ldl_msg:
    mov x0, #2
    bl  _write
    ADRP_ADDR x1, _str_line_pfx
    mov x0, #2
    mov x2, #7                      // " (line "
    bl  _write
    // Format line number into [sp+32..63]
    add x4, sp, #64
    mov x5, x4
    mov x0, x19
    mov x7, #10
    cbnz x0, .Ldl_digits
    mov w2, #'0'
    strb w2, [x5, #-1]!
    b   .Ldl_num_wr
.Ldl_digits:
    udiv x2, x0, x7
    msub x3, x2, x7, x0
    add w3, w3, #'0'
    strb w3, [x5, #-1]!
    mov x0, x2
    cbnz x0, .Ldl_digits
.Ldl_num_wr:
    sub x2, x4, x5
    mov x1, x5
    mov x0, #2
    bl  _write
    ADRP_ADDR x1, _str_line_sfx
    mov x0, #2
    mov x2, #2                      // ")\n"
    bl  _write
    mov x0, #1
    bl  _exit

.Ldl_lib_err:
    // Format "<msg> (line N)" into _g_last_err
    ADRP_ADDR x1, _g_last_err
    mov x2, #0
.Ldll_cp:
    cmp x2, #220
    b.ge .Ldll_pfx
    ldrb w3, [x0, x2]
    cbz w3, .Ldll_pfx
    strb w3, [x1, x2]
    add x2, x2, #1
    b   .Ldll_cp
.Ldll_pfx:
    ADRP_ADDR x4, _str_line_pfx
    mov x5, #0
.Ldll_cp2:
    ldrb w3, [x4, x5]
    cbz w3, .Ldll_num
    strb w3, [x1, x2]
    add x2, x2, #1
    add x5, x5, #1
    b   .Ldll_cp2
.Ldll_num:
    add x4, sp, #64
    mov x5, x4
    mov x0, x19
    mov x7, #10
    cbnz x0, .Ldll_dig
    mov w3, #'0'
    strb w3, [x5, #-1]!
    b   .Ldll_cpn
.Ldll_dig:
    udiv x6, x0, x7
    msub x3, x6, x7, x0
    add w3, w3, #'0'
    strb w3, [x5, #-1]!
    mov x0, x6
    cbnz x0, .Ldll_dig
.Ldll_cpn:
    cmp x5, x4
    b.ge .Ldll_end
    ldrb w3, [x5], #1
    strb w3, [x1, x2]
    add x2, x2, #1
    b   .Ldll_cpn
.Ldll_end:
    mov w3, #')'
    strb w3, [x1, x2]
    add x2, x2, #1
    strb wzr, [x1, x2]

.Llib_longjmp:
    // Clear _g_lib_mode, restore saved registers + sp from _g_err_jmpbuf, return -1
    ADRP_ADDR x9, _g_lib_mode
    str xzr, [x9]
    ADRP_ADDR x9, _g_err_jmpbuf
    ldp x19, x20, [x9, #0]
    ldp x21, x22, [x9, #16]
    ldp x23, x24, [x9, #32]
    ldp x25, x26, [x9, #48]
    ldp x27, x28, [x9, #64]
    ldp x29, x30, [x9, #80]
    ldr x10, [x9, #96]
    mov sp, x10
    mov x0, #-1
    ret

// _rt_oob_die(x0 = idx, x1 = len): Runtime BRAM bounds-check failure (--bounds-check)
.globl _rt_oob_die
_rt_oob_die:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // idx
    mov x20, x1                     // len
    ADRP_ADDR x1, _str_err_oob1
    mov x0, #2
    mov x2, #32                     // "pyfabric: IndexError: BRAM index " (actually measure len below)
    mov x2, #0
.Loob_l1:
    ldrb w3, [x1, x2]
    cbz w3, .Loob_w1
    add x2, x2, #1
    b   .Loob_l1
.Loob_w1:
    bl  _write
    mov x0, x19
    bl  .Lrt_print_int_stderr
    ADRP_ADDR x1, _str_err_oob2
    mov x2, #0
.Loob_l2:
    ldrb w3, [x1, x2]
    cbz w3, .Loob_w2
    add x2, x2, #1
    b   .Loob_l2
.Loob_w2:
    mov x0, #2
    bl  _write
    mov x0, x20
    bl  .Lrt_print_int_stderr
    ADRP_ADDR x1, _str_err_oob3
    mov x0, #2
    mov x2, #2                      // ")\n"
    bl  _write
    mov x0, #1
    bl  _exit

.Lrt_print_int_stderr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x4, sp, #48
    mov x5, x4
    mov x6, #0
    cmp x0, #0
    b.ge .Lpis_pos
    mov x6, #1
    neg x0, x0
.Lpis_pos:
    mov x7, #10
    cbnz x0, .Lpis_loop
    mov w2, #'0'
    strb w2, [x5, #-1]!
    b   .Lpis_sign
.Lpis_loop:
    udiv x2, x0, x7
    msub x3, x2, x7, x0
    add w3, w3, #'0'
    strb w3, [x5, #-1]!
    mov x0, x2
    cbnz x0, .Lpis_loop
.Lpis_sign:
    cbz x6, .Lpis_wr
    mov w2, #'-'
    strb w2, [x5, #-1]!
.Lpis_wr:
    sub x2, x4, x5
    mov x1, x5
    mov x0, #2
    bl  _write
    ldp x29, x30, [sp], #48
    ret

.globl _rt_streq
_rt_streq:
    cmp x1, x3
    b.ne .Lseq_no
    cbz x1, .Lseq_yes
    mov x4, #0
.Lseq_loop:
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne .Lseq_no
    add x4, x4, #1
    cmp x4, x1
    b.lt .Lseq_loop
.Lseq_yes:
    mov x0, #1
    ret
.Lseq_no:
    mov x0, #0
    ret

// ============================================================================
// Read-Only Strings
// ============================================================================
RODATA_SEC
_str_space:      .asciz " "
_str_nl:         .asciz "\n"
_str_true:       .asciz "True"
_str_false:      .asciz "False"
_str_hex_digits: .asciz "0123456789abcdef"
_str_fmt_float:  .asciz "%.15g"
_str_line_pfx:   .asciz " (line "
_str_line_sfx:   .asciz ")\n"
_str_err_oom:    .asciz "pyfabric: BRAM arena OOM (256 MB exceeded)\n"
_str_err_oob1:   .asciz "pyfabric: IndexError: BRAM index "
_str_err_oob2:   .asciz " out of range [0, "
_str_err_oob3:   .asciz ")\n"

// ============================================================================
// Global Static Buffers (Zero Heap Malloc!)
// ============================================================================
BSS_SEC
.align 4
.globl _g_jit_slab_base
_g_jit_slab_base:   .space 8
.globl _g_jit_slab_cur
_g_jit_slab_cur:    .space 8
.globl _g_jit_buf
_g_jit_buf:         .space 8
.globl _g_jit_len
_g_jit_len:         .space 8
.globl _g_lib_mode
_g_lib_mode:        .space 8
.globl _g_err_jmpbuf
_g_err_jmpbuf:      .space 112
.globl _g_last_err
_g_last_err:        .space 256
.globl _g_bram_base
_g_bram_base:       .space 8
.globl _g_bram_cur
_g_bram_cur:        .space 8
.globl _g_timebase
_g_timebase:        .space 8
.globl _g_cli_flags
_g_cli_flags:       .space 8
.globl _g_prog_argc
_g_prog_argc:       .space 8
.globl _g_prog_argv
_g_prog_argv:       .space 8

// Module-level Global Flip-Flop Bank (128 x 64-bit)
.globl _g_globals
_g_globals:         .space (MAX_GLOBALS * 8)

.globl _g_src_len
_g_src_len:         .space 8
.globl _g_src_buf
_g_src_buf:         .space SRC_BUF_SIZE
_g_io_tmp_buf:      .space SRC_BUF_SIZE

.globl _g_tok_count
_g_tok_count:       .space 8
.globl _g_tokens
_g_tokens:          .space (MAX_TOKENS * TOK_SIZE)

.globl _g_str_used
_g_str_used:        .space 8
.globl _g_str_pool
_g_str_pool:        .space STR_POOL_SIZE

.globl _g_const_count
_g_const_count:     .space 8
.globl _g_const_pool
_g_const_pool:      .space (MAX_CONSTS * 8)

.globl _g_node_count
_g_node_count:      .space 8
.globl _g_nodes
_g_nodes:           .space (MAX_NODES * NODE_SIZE)

.globl _g_core_count
_g_core_count:      .space 8
.globl _g_cores
_g_cores:           .space (MAX_CORES * CORE_SIZE)

.globl _g_label_count
_g_label_count:     .space 8
.globl _g_label_off
_g_label_off:       .space (MAX_LABELS * 4)

// Telemetry counters for --stats
.globl _g_stat_nodes_raw
_g_stat_nodes_raw:  .space 8
.globl _g_stat_nodes_live
_g_stat_nodes_live: .space 8
.globl _g_stat_const_fold
_g_stat_const_fold: .space 8
.globl _g_stat_dsp_fusions
_g_stat_dsp_fusions:.space 8
.globl _g_stat_mux_gates
_g_stat_mux_gates:  .space 8
.globl _g_stat_dead_pruned
_g_stat_dead_pruned:.space 8
.globl _g_stat_tail_calls
_g_stat_tail_calls: .space 8
