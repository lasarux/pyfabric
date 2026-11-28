// ============================================================================
// PyFabric — Embeddable C-ABI JIT Library Interface (libpyfabric.dylib / .so)
// Exposes:
//   int         pf_compile(const char *src)
//   void       *pf_get_fn(const char *name)
//   int         pf_get_fn_sig(const char *name, int *nparams, uint32_t *flt_mask,
//                             uint32_t *ptr_mask, uint32_t *fptr_mask, int *ret_flt)
//   int64_t     pf_compile_ns(void)
//   int64_t     pf_code_bytes(void)
//   const char *pf_last_error(void)
//   void        pf_bram_reset(void)
//   void        pf_set_bounds_check(int enable)
// ============================================================================
.include "defs.inc"

.ifdef __LINUX__
    .macro EXPORT_C name
        .globl \name
        \name:
    .endm
.else
    .macro EXPORT_C name
        .globl _\name
        _\name:
    .endm
.endif

TEXT_SEC
.align 2

// ----------------------------------------------------------------------------
// int pf_compile(const char *src) -> 0 on success, -1 on error (see pf_last_error)
// ----------------------------------------------------------------------------
EXPORT_C pf_compile
    // Save caller's callee-saved regs + sp BEFORE prologue so _rt_die can longjmp cleanly!
    ADRP_ADDR x9, _g_err_jmpbuf
    stp x19, x20, [x9, #0]
    stp x21, x22, [x9, #16]
    stp x23, x24, [x9, #32]
    stp x25, x26, [x9, #48]
    stp x27, x28, [x9, #64]
    stp x29, x30, [x9, #80]
    mov x10, sp
    str x10, [x9, #96]

    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    mov x19, x0                     // src C-string

    // Clear last error & enable library error-trap mode
    ADRP_ADDR x0, _g_last_err
    strb wzr, [x0]
    mov x0, #1
    ADRP_ADDR x1, _g_lib_mode
    str x0, [x1]

    // Validate src != NULL
    cbz x19, .Lapi_err_null

    // Idempotent fabric init (4 MB MAP_JIT slab + 256 MB BRAM + timer)
    bl  _fabric_init
    cbnz x0, .Lapi_err_init

    // Copy src into _g_src_buf (up to SRC_BUF_SIZE - 1)
    ADRP_ADDR x20, _g_src_buf
    mov x21, #0
    mov x22, #(SRC_BUF_SIZE - 1)
.Lapi_cp_src:
    ldrb w2, [x19, x21]
    cbz w2, .Lapi_cp_done
    cmp x21, x22
    b.ge .Lapi_err_src_big
    strb w2, [x20, x21]
    add x21, x21, #1
    b   .Lapi_cp_src
.Lapi_cp_done:
    strb wzr, [x20, x21]
    ADRP_ADDR x0, _g_src_len
    str x21, [x0]

    // Set CLI flags from _g_api_flags (e.g. CLI_BOUNDS_CHECK if requested)
    ADRP_ADDR x0, _g_api_flags
    ldr x0, [x0]
    ADRP_ADDR x1, _g_cli_flags
    str x0, [x1]

    // Check remaining space in 4 MB JIT slab (require at least 256 KB headroom; wrap if full)
    ADRP_ADDR x0, _g_jit_slab_cur
    ldr x20, [x0]
    ADRP_ADDR x1, _g_jit_slab_base
    ldr x21, [x1]
    mov x22, #JIT_BUF_SIZE
    add x22, x21, x22               // slab_end
    sub x23, x22, x20               // remaining
    mov x24, #262144                // 256 KB
    cmp x23, x24
    b.ge .Lapi_slab_ok
    mov x20, x21                    // wrap slab cursor
    str x20, [x0]
.Lapi_slab_ok:
    ADRP_ADDR x0, _g_jit_buf
    str x20, [x0]

    // Time full compilation pipeline
    bl  _rt_now_ns
    mov x24, x0                     // t_start

    bl  _lex_source
    bl  _synth_program
    bl  _opt_netlist
    bl  _pnr_allocate
    bl  _fabric_write_enable
    bl  _bitstream_emit

    // Emit C-ABI float adapter stubs for cores that take/return floats!
    // Store callable C-ABI function pointers into _g_api_fn_ptrs[0..core_count-1].
    ADRP_ADDR x20, _g_jit_buf
    ldr x20, [x20]                  // mod_base
    ADRP_ADDR x21, _g_jit_len
    ldr x21, [x21]                  // cur_off (bytes)
    ADRP_ADDR x22, _g_cores
    ADRP_ADDR x0, _g_core_count
    ldr x23, [x0]
    ADRP_ADDR x25, _g_api_fn_ptrs
    mov x26, #0                     // core_id

.Lapi_stub_loop:
    cmp x26, x23
    b.ge .Lapi_stubs_done
    mov x0, #CORE_SIZE
    mul x0, x26, x0
    add x27, x22, x0                // core ptr
    ldr w0, [x27, #CORE_OFF_JIT_OFF]
    ldr w1, [x27, #CORE_OFF_PFLT_MSK]
    ldr w2, [x27, #CORE_OFF_RET_FLT]
    orr w3, w1, w2
    cbnz w3, .Lapi_emit_stub

    // Pure int64 / ptr signature: ZERO trampoline overhead!
    add x4, x20, w0, uxtw
    str x4, [x25, x26, lsl #3]
    b   .Lapi_stub_next

.Lapi_emit_stub:
    // Record stub entry address
    add x4, x20, x21
    str x4, [x25, x26, lsl #3]

    // 1. stp x29, x30, [sp, #-16]! = 0xA9BF7BFD
    mov w5, #0x7BFD
    movk w5, #0xA9BF, lsl #16
    str w5, [x20, x21]
    add x21, x21, #4

    // 2. Capture all C AAPCS64 args into x9..x(9+nparams-1)
    ldr w6, [x27, #CORE_OFF_NPARAMS]
    mov w7, #0                      // k = 0
    mov w8, #0                      // int_idx = 0
    mov w9, #0                      // flt_idx = 0
.Lapi_s_cap:
    cmp w7, w6
    b.ge .Lapi_s_mov
    add w10, w7, #9                 // tmp dst = x(9+k)
    lsr w11, w1, w7
    tst w11, #1
    b.ne .Lapi_s_farg
    // Integer / ptr arg: mov x(9+k), x(int_idx) = 0xAA0003E0 | (int_idx<<16) | (9+k)
    mov w5, #0x03E0
    movk w5, #0xAA00, lsl #16
    orr w5, w5, w10
    orr w5, w5, w8, lsl #16
    str w5, [x20, x21]
    add x21, x21, #4
    add w8, w8, #1
    b   .Lapi_s_cnext
.Lapi_s_farg:
    // Float arg: fmov x(9+k), d(flt_idx) = 0x9E660000 | (flt_idx<<5) | (9+k)
    mov w5, #0
    movk w5, #0x9E66, lsl #16
    orr w5, w5, w10
    orr w5, w5, w9, lsl #5
    str w5, [x20, x21]
    add x21, x21, #4
    add w9, w9, #1
.Lapi_s_cnext:
    add w7, w7, #1
    b   .Lapi_s_cap

    // 3. Move x(9+k) -> x(k) for k = 0..nparams-1
.Lapi_s_mov:
    mov w7, #0
.Lapi_s_mloop:
    cmp w7, w6
    b.ge .Lapi_s_bl
    add w10, w7, #9
    mov w5, #0x03E0
    movk w5, #0xAA00, lsl #16
    orr w5, w5, w7
    orr w5, w5, w10, lsl #16
    str w5, [x20, x21]
    add x21, x21, #4
    add w7, w7, #1
    b   .Lapi_s_mloop

    // 4. PC-relative BL to core.jit_offset (w0)
.Lapi_s_bl:
    sub w11, w0, w21                // byte delta (negative!)
    asr w11, w11, #2                // word delta
    and w11, w11, #0x03FFFFFF
    mov w5, #0
    movk w5, #0x9400, lsl #16       // BL
    orr w5, w5, w11
    str w5, [x20, x21]
    add x21, x21, #4

    // 5. If ret_is_float (w2 != 0): fmov d0, x0 = 0x9E670000
    cbz w2, .Lapi_s_ret
    mov w5, #0
    movk w5, #0x9E67, lsl #16
    str w5, [x20, x21]
    add x21, x21, #4

.Lapi_s_ret:
    // 6. ldp x29, x30, [sp], #16 = 0xA8C17BFD; ret = 0xD65F03C0
    mov w5, #0x7BFD
    movk w5, #0xA8C1, lsl #16
    str w5, [x20, x21]
    add x21, x21, #4
    mov w5, #0x03C0
    movk w5, #0xD65F, lsl #16
    str w5, [x20, x21]
    add x21, x21, #4

.Lapi_stub_next:
    add x26, x26, #1
    b   .Lapi_stub_loop

.Lapi_stubs_done:
    // Update _g_jit_len with total emitted bytes including stubs
    ADRP_ADDR x0, _g_jit_len
    str x21, [x0]

    bl  _fabric_exec_enable
    mov x0, x21
    bl  _fabric_flush_icache

    // Advance _g_jit_slab_cur by 16-byte aligned module size so prior kernels stay live!
    add x22, x21, #15
    and x22, x22, #~15
    add x20, x20, x22
    ADRP_ADDR x0, _g_jit_slab_cur
    str x20, [x0]

    bl  _rt_now_ns
    sub x24, x0, x24                // compile_ns
    ADRP_ADDR x0, _g_api_compile_ns
    str x24, [x0]
    ADRP_ADDR x0, _g_api_code_bytes
    str x21, [x0]

    // Leave library mode cleanly
    ADRP_ADDR x0, _g_lib_mode
    str xzr, [x0]
    mov x0, #0
    b   .Lapi_ret

.Lapi_err_null:
    ADRP_ADDR x0, _str_api_null
    bl  _rt_die
.Lapi_err_init:
    ADRP_ADDR x0, _str_api_init
    bl  _rt_die
.Lapi_err_src_big:
    ADRP_ADDR x0, _str_api_big
    bl  _rt_die

.Lapi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ----------------------------------------------------------------------------
// Internal helper: .Lapi_find_core(x0 = cstr name) -> x0 = core_id or -1
// ----------------------------------------------------------------------------
.Lapi_find_core:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    cbz x0, .Lafc_none
    mov x19, x0
    // Measure cstr length
    mov x20, #0
.Lafc_len:
    ldrb w1, [x19, x20]
    cbz w1, .Lafc_scan
    add x20, x20, #1
    b   .Lafc_len

.Lafc_scan:
    ADRP_ADDR x21, _g_cores
    ADRP_ADDR x0, _g_core_count
    ldr x22, [x0]
    mov x23, #0
.Lafc_loop:
    cmp x23, x22
    b.ge .Lafc_none
    mov x0, #CORE_SIZE
    mul x0, x23, x0
    add x24, x21, x0
    mov x0, x19
    mov x1, x20
    ldr x2, [x24, #CORE_OFF_NAME_PTR]
    ldr w3, [x24, #CORE_OFF_NAME_LEN]
    bl  _rt_streq
    cbnz x0, .Lafc_found
    add x23, x23, #1
    b   .Lafc_loop
.Lafc_found:
    mov x0, x23
    b   .Lafc_ret
.Lafc_none:
    mov x0, #-1
.Lafc_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ----------------------------------------------------------------------------
// void *pf_get_fn(const char *name) -> C-ABI callable function pointer or NULL
// ----------------------------------------------------------------------------
EXPORT_C pf_get_fn
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl  .Lapi_find_core
    cmp x0, #0
    b.lt .Lgf_null
    ADRP_ADDR x1, _g_api_fn_ptrs
    ldr x0, [x1, x0, lsl #3]
    ldp x29, x30, [sp], #16
    ret
.Lgf_null:
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret

// ----------------------------------------------------------------------------
// int pf_get_fn_sig(name, *nparams, *flt_mask, *ptr_mask, *fptr_mask, *ret_flt)
// Returns 0 if found, -1 if not found
// ----------------------------------------------------------------------------
EXPORT_C pf_get_fn_sig
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // *nparams
    mov x20, x2                     // *flt_mask
    mov x21, x3                     // *ptr_mask
    mov x22, x4                     // *fptr_mask
    mov x23, x5                     // *ret_flt
    bl  .Lapi_find_core
    cmp x0, #0
    b.lt .Lgfs_fail
    mov x1, #CORE_SIZE
    mul x0, x0, x1
    ADRP_ADDR x1, _g_cores
    add x24, x1, x0
    cbz x19, .Lgfs_1
    ldr w2, [x24, #CORE_OFF_NPARAMS]
    str w2, [x19]
.Lgfs_1:
    cbz x20, .Lgfs_2
    ldr w2, [x24, #CORE_OFF_PFLT_MSK]
    str w2, [x20]
.Lgfs_2:
    cbz x21, .Lgfs_3
    ldr w2, [x24, #CORE_OFF_PPTR_MSK]
    str w2, [x21]
.Lgfs_3:
    cbz x22, .Lgfs_4
    ldr w2, [x24, #CORE_OFF_PFPTR_MSK]
    str w2, [x22]
.Lgfs_4:
    cbz x23, .Lgfs_ok
    ldr w2, [x24, #CORE_OFF_RET_FLT]
    str w2, [x23]
.Lgfs_ok:
    mov x0, #0
    b   .Lgfs_ret
.Lgfs_fail:
    mov x0, #-1
.Lgfs_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ----------------------------------------------------------------------------
// Telemetry, Error & Control Helpers
// ----------------------------------------------------------------------------
EXPORT_C pf_compile_ns
    ADRP_ADDR x0, _g_api_compile_ns
    ldr x0, [x0]
    ret

EXPORT_C pf_code_bytes
    ADRP_ADDR x0, _g_api_code_bytes
    ldr x0, [x0]
    ret

EXPORT_C pf_last_error
    ADRP_ADDR x0, _g_last_err
    ret

EXPORT_C pf_bram_reset
    ADRP_ADDR x0, _g_bram_base
    ldr x0, [x0]
    ADRP_ADDR x1, _g_bram_cur
    str x0, [x1]
    ret

EXPORT_C pf_set_bounds_check
    cmp x0, #0
    mov x1, #CLI_BOUNDS_CHECK
    csel x1, x1, xzr, ne
    ADRP_ADDR x2, _g_api_flags
    str x1, [x2]
    ret

RODATA_SEC
_str_api_null: .asciz "pyfabric: NULL source pointer"
_str_api_init: .asciz "pyfabric: failed to initialize MAP_JIT fabric"
_str_api_big:  .asciz "pyfabric: source exceeds 1 MB capacity"

BSS_SEC
.align 3
_g_api_flags:      .space 8
_g_api_compile_ns: .space 8
_g_api_code_bytes: .space 8
_g_api_fn_ptrs:    .space (MAX_CORES * 8)
