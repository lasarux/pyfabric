// ============================================================================
// PyFabric — Recursive-Descent Parser & FPGA HLS Netlist Synthesizer
// Synthesizes _g_tokens[] -> flat 16-byte Circuit Netlist in _g_nodes[]
// Supports: IP Cores (def + tail-call), Branchless MUX synthesis, Flip-Flops,
//           BRAM arrays ([0]*N, [a,b,c], arr[i], len), while/for range, print
// ============================================================================
.include "defs.inc"

TEXT_SEC
.align 2

// ----------------------------------------------------------------------------
// _synth_program: Main entry point for HLS synthesis
// ----------------------------------------------------------------------------
.globl _synth_program
_synth_program:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    // Reset global counters
    ADRP_ADDR x0, _g_node_count
    str xzr, [x0]
    ADRP_ADDR x0, _g_const_count
    str xzr, [x0]
    ADRP_ADDR x0, _g_label_count
    str xzr, [x0]
    ADRP_ADDR x0, _g_stat_mux_gates
    str xzr, [x0]
    ADRP_ADDR x0, _g_stat_tail_calls
    str xzr, [x0]
    ADRP_ADDR x0, _s_num_globals
    str xzr, [x0]
    ADRP_ADDR x0, _s_last_arr_flt
    str xzr, [x0]

    // Clear global type flags
    ADRP_ADDR x1, _s_glob_float
    ADRP_ADDR x2, _s_glob_elem_flt
    mov x3, #0
.Lclr_glob_t:
    strb wzr, [x1, x3]
    strb wzr, [x2, x3]
    add x3, x3, #1
    cmp x3, #MAX_GLOBALS
    b.lt .Lclr_glob_t

    // Register Core 0 = "__main__"
    ADRP_ADDR x19, _g_cores
    ADRP_ADDR x0, _str_core_main
    str x0, [x19, #CORE_OFF_NAME_PTR]
    mov w0, #8
    str w0, [x19, #CORE_OFF_NAME_LEN]
    str wzr, [x19, #CORE_OFF_NPARAMS]
    str wzr, [x19, #CORE_OFF_PFLT_MSK]
    str wzr, [x19, #CORE_OFF_RET_FLT]
    str wzr, [x19, #CORE_OFF_PPTR_MSK]
    str wzr, [x19, #CORE_OFF_PFPTR_MSK]
    mov x20, #1                     // core_count = 1

    // --- Pass A: Pre-scan top-level `def` headers (with : float / -> float annotations!) ---
    ADRP_ADDR x21, _g_tokens
    ADRP_ADDR x0, _g_tok_count
    ldr x22, [x0]
    mov x1, #0                      // tok idx
    mov x2, #0                      // indent depth
.Lprescan_loop:
    cmp x1, x22
    b.ge .Lprescan_done
    lsl x3, x1, #4
    ldrh w4, [x21, x3]              // tok.kind
    cmp w4, #TOK_INDENT
    b.ne .Lps_chk_dedent
    add x2, x2, #1
    b   .Lps_next
.Lps_chk_dedent:
    cmp w4, #TOK_DEDENT
    b.ne .Lps_chk_def
    sub x2, x2, #1
    b   .Lps_next
.Lps_chk_def:
    cbnz x2, .Lps_next              // only top-level defs
    cmp w4, #TOK_KW_DEF
    b.ne .Lps_next

    // Bounds check MAX_CORES
    cmp x20, #MAX_CORES
    b.ge .Lerr_too_many_cores

    // Record def token index in _s_core_tok_idx[x20]
    ADRP_ADDR x5, _s_core_tok_idx
    str w1, [x5, x20, lsl #2]

    // Next token is function name
    add x6, x1, #1
    lsl x7, x6, #4
    add x7, x21, x7
    ldr x8, [x7, #TOK_OFF_VAL]      // name_ptr
    ldrh w9, [x7, #TOK_OFF_LEN]     // name_len

    // Count parameters & parse optional `: float` / `: ptr` / `: fptr` annotations inside '(' ... ')'
    add x6, x6, #2                  // skip name and '('
    mov w10, #0                     // nparams = 0
    mov w13, #0                     // param_float_mask = 0
    stp xzr, xzr, [sp, #-16]!       // [sp,#0]=param_ptr_mask, [sp,#8]=param_fptr_mask
.Lps_param_loop:
    cmp x6, x22
    b.ge .Lps_param_done
    lsl x7, x6, #4
    ldrh w11, [x21, x7]
    cmp w11, #TOK_RPAREN
    b.eq .Lps_param_done
    cmp w11, #TOK_IDENT
    b.ne .Lps_param_next
    // Check if followed by `:` <type>
    add x14, x6, #2
    cmp x14, x22
    b.ge .Lps_param_inc
    add x15, x6, #1
    lsl x7, x15, #4
    ldrh w11, [x21, x7]
    cmp w11, #TOK_COLON
    b.ne .Lps_param_inc
    // Peek type name at x14
    lsl x7, x14, #4
    add x7, x21, x7
    ldrh w11, [x7, #TOK_OFF_KIND]
    cmp w11, #TOK_IDENT
    b.ne .Lps_param_skip_ann
    // Check if type == "float"
    stp x1, x2, [sp, #-64]!
    stp x6, x8, [sp, #16]
    stp x9, x10, [sp, #32]
    stp x13, x14, [sp, #48]
    stp x7, xzr, [sp, #-16]!
    ldr x0, [x7, #TOK_OFF_VAL]
    ldrh w1, [x7, #TOK_OFF_LEN]
    ADRP_ADDR x2, _str_bi_float
    mov x3, #5
    bl  _rt_streq
    cbnz x0, .Lps_ann_is_flt
    // Check if type == "ptr"
    ldr x7, [sp, #0]
    ldr x0, [x7, #TOK_OFF_VAL]
    ldrh w1, [x7, #TOK_OFF_LEN]
    ADRP_ADDR x2, _str_ty_ptr
    mov x3, #3
    bl  _rt_streq
    cbnz x0, .Lps_ann_is_ptr
    // Check if type == "fptr"
    ldr x7, [sp, #0]
    ldr x0, [x7, #TOK_OFF_VAL]
    ldrh w1, [x7, #TOK_OFF_LEN]
    ADRP_ADDR x2, _str_ty_fptr
    mov x3, #4
    bl  _rt_streq
    cbnz x0, .Lps_ann_is_fptr
    mov x0, #0
    b   .Lps_ann_rest
.Lps_ann_is_flt:
    mov x0, #1
    b   .Lps_ann_rest
.Lps_ann_is_ptr:
    mov x0, #2
    b   .Lps_ann_rest
.Lps_ann_is_fptr:
    mov x0, #3
.Lps_ann_rest:
    ldp x7, xzr, [sp], #16
    ldp x13, x14, [sp, #48]
    ldp x9, x10, [sp, #32]
    ldp x6, x8, [sp, #16]
    ldp x1, x2, [sp], #64
    cbz x0, .Lps_param_skip_ann
    mov w15, #1
    lsl w15, w15, w10
    cmp x0, #1
    b.ne .Lps_ann_set_ptr
    orr w13, w13, w15               // set bit nparams in param_float_mask
    b   .Lps_param_skip_ann
.Lps_ann_set_ptr:
    ldr x11, [sp, #0]
    orr x11, x11, x15
    str x11, [sp, #0]               // set bit in param_ptr_mask
    cmp x0, #3
    b.ne .Lps_param_skip_ann
    ldr x11, [sp, #8]
    orr x11, x11, x15
    str x11, [sp, #8]               // set bit in param_fptr_mask
.Lps_param_skip_ann:
    mov x6, x14                     // advance past type ident
.Lps_param_inc:
    add w10, w10, #1
.Lps_param_next:
    add x6, x6, #1
    b   .Lps_param_loop

.Lps_param_done:
    // Check optional `-> float` return annotation right after ')'
    mov w14, #0                     // ret_is_float = 0
    add x6, x6, #1                  // token after ')'
    add x15, x6, #1
    cmp x15, x22
    b.ge .Lps_store_core
    lsl x7, x6, #4
    ldrh w11, [x21, x7]
    cmp w11, #TOK_ARROW
    b.ne .Lps_store_core
    lsl x7, x15, #4
    add x7, x21, x7
    ldrh w11, [x7, #TOK_OFF_KIND]
    cmp w11, #TOK_IDENT
    b.ne .Lps_store_core
    stp x1, x2, [sp, #-48]!
    stp x8, x9, [sp, #16]
    stp x10, x13, [sp, #32]
    ldr x0, [x7, #TOK_OFF_VAL]
    ldrh w1, [x7, #TOK_OFF_LEN]
    ADRP_ADDR x2, _str_bi_float
    mov x3, #5
    bl  _rt_streq
    ldp x10, x13, [sp, #32]
    ldp x8, x9, [sp, #16]
    ldp x1, x2, [sp], #48
    mov w14, w0

.Lps_store_core:
    // Pop saved (param_ptr_mask, param_fptr_mask)
    ldp x15, x16, [sp], #16
    // Store core metadata at _g_cores[x20]
    mov x11, #CORE_SIZE
    mul x12, x20, x11
    add x12, x19, x12
    str x8, [x12, #CORE_OFF_NAME_PTR]
    str w9, [x12, #CORE_OFF_NAME_LEN]
    str w10, [x12, #CORE_OFF_NPARAMS]
    str w13, [x12, #CORE_OFF_PFLT_MSK]
    str w14, [x12, #CORE_OFF_RET_FLT]
    str w15, [x12, #CORE_OFF_PPTR_MSK]
    str w16, [x12, #CORE_OFF_PFPTR_MSK]
    add x20, x20, #1

.Lps_next:
    add x1, x1, #1
    b   .Lprescan_loop

.Lprescan_done:
    ADRP_ADDR x0, _g_core_count
    str x20, [x0]

    // Discover module-level globals shared between __main__ and def IP Cores
    bl  .Ldiscover_globals

    // --- Pass B1: Synthesize Core 0 (__main__) FIRST so global types propagate to defs! ---
    mov x0, #0
    bl  .Lbegin_core
    ADRP_ADDR x0, _s_pos
    str xzr, [x0]

.Lmain_stmt_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_EOF
    b.eq .Lmain_done
    cmp w0, #TOK_NEWLINE
    b.ne .Lmain_chk_def
    bl  .Ladvance
    b   .Lmain_stmt_loop
.Lmain_chk_def:
    cmp w0, #TOK_KW_DEF
    b.ne .Lmain_parse_stmt
    bl  .Lskip_def_block
    b   .Lmain_stmt_loop
.Lmain_parse_stmt:
    bl  .Lparse_stmt
    b   .Lmain_stmt_loop

.Lmain_done:
    bl  .Lflush_dirty_vars
    mov x0, #0
    mov x1, #0
    bl  .Lemit_const
    mov w3, w0
    mov x0, #OP_RET
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node

    mov x0, #0
    bl  .Lend_core

    // --- Pass B2: Synthesize all user IP Cores (1..core_count-1) ---
    mov x21, #1
.Lsynth_cores_loop:
    cmp x21, x20
    b.ge .Lsynth_all_done
    mov x0, x21
    bl  .Lsynth_def_core
    add x21, x21, #1
    b   .Lsynth_cores_loop

.Lsynth_all_done:
    // Record raw node count for --stats
    ADRP_ADDR x0, _g_node_count
    ldr x1, [x0]
    ADRP_ADDR x0, _g_stat_nodes_raw
    str x1, [x0]

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.Lerr_too_many_cores:
    ADRP_ADDR x0, _str_err_cores
    bl  _rt_die

// ----------------------------------------------------------------------------
// .Ldiscover_globals: Find top-level variables referenced inside any `def`
// Variables ONLY used in __main__ remain register-pinned Flip-Flops (zero slowdown!)
// ----------------------------------------------------------------------------
.Ldiscover_globals:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    ADRP_ADDR x19, _g_tokens
    ADRP_ADDR x0, _g_tok_count
    ldr x20, [x0]
    mov x21, #0                     // cand_count = 0

    // Sub-pass 1: Collect top-level assigned identifiers into _s_cand_ptrs/_s_cand_lens
    mov x22, #0                     // tok idx
    mov x23, #0                     // indent depth
.Ldg1_loop:
    cmp x22, x20
    b.ge .Ldg2_start
    add x1, x19, x22, lsl #4
    ldrh w2, [x1, #TOK_OFF_KIND]
    cmp w2, #TOK_INDENT
    b.ne .Ldg1_ded
    add x23, x23, #1
    b   .Ldg1_next
.Ldg1_ded:
    cmp w2, #TOK_DEDENT
    b.ne .Ldg1_id
    sub x23, x23, #1
    b   .Ldg1_next
.Ldg1_id:
    cbnz x23, .Ldg1_next
    cmp w2, #TOK_IDENT
    b.ne .Ldg1_next
    // Check if next token is '=' or op=
    add x3, x22, #1
    cmp x3, x20
    b.ge .Ldg1_next
    add x4, x19, x3, lsl #4
    ldrh w5, [x4, #TOK_OFF_KIND]
    cmp w5, #TOK_ASSIGN
    b.eq .Ldg1_add
    cmp w5, #TOK_PLUSEQ
    b.lt .Ldg1_next
    cmp w5, #TOK_SLASHEQ
    b.gt .Ldg1_next
.Ldg1_add:
    cmp x21, #MAX_GLOBALS
    b.ge .Ldg1_next
    ldr x0, [x1, #TOK_OFF_VAL]
    ldrh w1, [x1, #TOK_OFF_LEN]
    // Deduplicate against existing candidates
    mov x24, #0
.Ldg1_dup:
    cmp x24, x21
    b.ge .Ldg1_store
    ADRP_ADDR x2, _s_cand_ptrs
    ldr x2, [x2, x24, lsl #3]
    ADRP_ADDR x3, _s_cand_lens
    ldr x3, [x3, x24, lsl #3]
    stp x0, x1, [sp, #-16]!
    bl  _rt_streq
    mov x6, x0
    ldp x0, x1, [sp], #16
    cbnz x6, .Ldg1_next
    add x24, x24, #1
    b   .Ldg1_dup
.Ldg1_store:
    ADRP_ADDR x2, _s_cand_ptrs
    str x0, [x2, x21, lsl #3]
    ADRP_ADDR x3, _s_cand_lens
    str x1, [x3, x21, lsl #3]
    add x21, x21, #1
.Ldg1_next:
    add x22, x22, #1
    b   .Ldg1_loop

    // Sub-pass 2: Scan inside `def` blocks; promote matching candidates & `global` decls
.Ldg2_start:
    mov x22, #0
    mov x23, #0                     // in_def (0 or 1, tracked via indent depth)
.Ldg2_loop:
    cmp x22, x20
    b.ge .Ldg_done
    add x1, x19, x22, lsl #4
    ldrh w2, [x1, #TOK_OFF_KIND]
    cmp w2, #TOK_KW_DEF
    b.ne .Ldg2_ind
    cbnz x23, .Ldg2_next
    // Advance until first TOK_INDENT of this def
.Ldg2_find_ind:
    add x22, x22, #1
    cmp x22, x20
    b.ge .Ldg_done
    add x1, x19, x22, lsl #4
    ldrh w2, [x1, #TOK_OFF_KIND]
    cmp w2, #TOK_INDENT
    b.ne .Ldg2_find_ind
    mov x23, #1                     // inside def at depth 1
    b   .Ldg2_next
.Ldg2_ind:
    cbz x23, .Ldg2_next
    cmp w2, #TOK_INDENT
    b.ne .Ldg2_ded
    add x23, x23, #1
    b   .Ldg2_next
.Ldg2_ded:
    cmp w2, #TOK_DEDENT
    b.ne .Ldg2_kw_glob
    sub x23, x23, #1
    b   .Ldg2_next
.Ldg2_kw_glob:
    cmp w2, #TOK_KW_GLOBAL
    b.ne .Ldg2_ident
    // Promote all idents until NEWLINE
.Ldg2_gl_list:
    add x22, x22, #1
    cmp x22, x20
    b.ge .Ldg_done
    add x1, x19, x22, lsl #4
    ldrh w2, [x1, #TOK_OFF_KIND]
    cmp w2, #TOK_NEWLINE
    b.eq .Ldg2_next
    cmp w2, #TOK_IDENT
    b.ne .Ldg2_gl_list
    ldr x0, [x1, #TOK_OFF_VAL]
    ldrh w1, [x1, #TOK_OFF_LEN]
    bl  .Lregister_global
    b   .Ldg2_gl_list
.Ldg2_ident:
    cmp w2, #TOK_IDENT
    b.ne .Ldg2_next
    // Skip if followed by '(' (function call, not variable)
    add x3, x22, #1
    cmp x3, x20
    b.ge .Ldg2_chk_cand
    add x4, x19, x3, lsl #4
    ldrh w5, [x4, #TOK_OFF_KIND]
    cmp w5, #TOK_LPAREN
    b.eq .Ldg2_next
.Ldg2_chk_cand:
    ldr x0, [x1, #TOK_OFF_VAL]
    ldrh w1, [x1, #TOK_OFF_LEN]
    mov x24, #0
.Ldg2_cand_loop:
    cmp x24, x21
    b.ge .Ldg2_next
    ADRP_ADDR x2, _s_cand_ptrs
    ldr x2, [x2, x24, lsl #3]
    ADRP_ADDR x3, _s_cand_lens
    ldr x3, [x3, x24, lsl #3]
    stp x0, x1, [sp, #-16]!
    bl  _rt_streq
    mov x6, x0
    ldp x0, x1, [sp], #16
    cbnz x6, .Ldg2_promote
    add x24, x24, #1
    b   .Ldg2_cand_loop
.Ldg2_promote:
    bl  .Lregister_global
.Ldg2_next:
    add x22, x22, #1
    b   .Ldg2_loop

.Ldg_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ----------------------------------------------------------------------------
// .Lsynth_def_core(x0 = core_id): Synthesize one `def` IP Core
// ----------------------------------------------------------------------------
.Lsynth_def_core:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0

    bl  .Lbegin_core

    // Seek _s_pos to _s_core_tok_idx[core_id]
    ADRP_ADDR x1, _s_core_tok_idx
    ldr w2, [x1, x19, lsl #2]
    ADRP_ADDR x1, _s_pos
    str x2, [x1]

    mov x0, #TOK_KW_DEF
    bl  .Lexpect
    mov x0, #TOK_IDENT
    bl  .Lexpect
    mov x0, #TOK_LPAREN
    bl  .Lexpect

    // Register parameters as Flip-Flop slots 0..nparams-1 (handle `: type` annotations!)
    mov x20, #0                     // param_idx = 0
.Ldef_params:
    bl  .Lpeek_kind
    cmp w0, #TOK_RPAREN
    b.eq .Ldef_params_done
    bl  .Ladvance                   // x0 = tok ptr
    ldr x1, [x0, #TOK_OFF_VAL]      // ptr
    ldrh w2, [x0, #TOK_OFF_LEN]     // len
    mov x0, x1
    mov x1, x2
    bl  .Llookup_or_add_local
    // Mark float / ptr / fptr param flags from core metadata
    mov x1, #CORE_SIZE
    mul x1, x19, x1
    ADRP_ADDR x2, _g_cores
    add x2, x2, x1
    ldr w3, [x2, #CORE_OFF_PFLT_MSK]
    lsr w3, w3, w20
    and w3, w3, #1
    ADRP_ADDR x4, _s_var_float
    strb w3, [x4, x0]
    ldr w3, [x2, #CORE_OFF_PPTR_MSK]
    lsr w3, w3, w20
    and w3, w3, #1
    ADRP_ADDR x4, _s_var_is_ptr
    strb w3, [x4, x0]
    ldr w3, [x2, #CORE_OFF_PFPTR_MSK]
    lsr w3, w3, w20
    and w3, w3, #1
    ADRP_ADDR x4, _s_var_elem_flt
    strb w3, [x4, x0]
    add x20, x20, #1
    // Skip optional `: type` annotation
    bl  .Lpeek_kind
    cmp w0, #TOK_COLON
    b.ne .Ldef_param_comma
    bl  .Ladvance                   // ':'
    bl  .Ladvance                   // type ident
.Ldef_param_comma:
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Ldef_params
    bl  .Ladvance
    b   .Ldef_params

.Ldef_params_done:
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    // Skip optional `-> type` return annotation
    bl  .Lpeek_kind
    cmp w0, #TOK_ARROW
    b.ne .Ldef_colon
    bl  .Ladvance                   // '->'
    bl  .Ladvance                   // return type ident
.Ldef_colon:
    mov x0, #TOK_COLON
    bl  .Lexpect

    bl  .Lparse_suite

    // Implicit `return 0` at end of core
    bl  .Lflush_dirty_vars
    mov x0, #0
    mov x1, #0
    bl  .Lemit_const
    mov w3, w0
    mov x0, #OP_RET
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node

    mov x0, x19
    bl  .Lend_core

    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Skip a top-level `def ...:` block during __main__ pass
.Lskip_def_block:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    // Advance until TOK_INDENT
.Lsdb_find_ind:
    bl  .Lpeek_kind
    cmp w0, #TOK_EOF
    b.eq .Lsdb_done
    cmp w0, #TOK_INDENT
    b.eq .Lsdb_in_suite
    bl  .Ladvance
    b   .Lsdb_find_ind
.Lsdb_in_suite:
    bl  .Ladvance
    mov x9, #1
.Lsdb_skip:
    stp x9, xzr, [sp, #-16]!
    bl  .Lpeek_kind
    ldp x9, xzr, [sp], #16
    cmp w0, #TOK_EOF
    b.eq .Lsdb_done
    cmp w0, #TOK_INDENT
    b.ne .Lsdb_chk_ded
    add x9, x9, #1
    b   .Lsdb_adv
.Lsdb_chk_ded:
    cmp w0, #TOK_DEDENT
    b.ne .Lsdb_adv
    sub x9, x9, #1
    stp x9, xzr, [sp, #-16]!
    bl  .Ladvance
    ldp x9, xzr, [sp], #16
    cbz x9, .Lsdb_done
    b   .Lsdb_skip
.Lsdb_adv:
    stp x9, xzr, [sp, #-16]!
    bl  .Ladvance
    ldp x9, xzr, [sp], #16
    b   .Lsdb_skip
.Lsdb_done:
    ldp x29, x30, [sp], #16
    ret

// ----------------------------------------------------------------------------
// Core Begin / End & Local Flip-Flop Table Helpers
// ----------------------------------------------------------------------------
.Lbegin_core:
    ADRP_ADDR x1, _s_cur_core
    str x0, [x1]
    ADRP_ADDR x1, _s_num_locals
    str xzr, [x1]
    ADRP_ADDR x1, _s_loop_depth
    str xzr, [x1]

    // Set core.start_node = _g_node_count
    mov x2, #CORE_SIZE
    mul x2, x0, x2
    ADRP_ADDR x3, _g_cores
    add x3, x3, x2
    ADRP_ADDR x4, _g_node_count
    ldr w5, [x4]
    str w5, [x3, #CORE_OFF_START]

    // Clear pinned_nonneg, var_bool, var_nonneg, var_dirty, var_wire, var_float, var_elem_flt
    ADRP_ADDR x1, _s_var_wire
    ADRP_ADDR x2, _s_var_dirty
    ADRP_ADDR x3, _s_var_bool
    ADRP_ADDR x4, _s_var_nonneg
    ADRP_ADDR x5, _s_pinned_nonneg
    ADRP_ADDR x8, _s_var_float
    ADRP_ADDR x9, _s_var_elem_flt
    ADRP_ADDR x10, _s_var_is_ptr
    mov x6, #0
    mov w7, #WIRE_NONE
.Lbc_clr:
    strh w7, [x1, x6, lsl #1]
    strb wzr, [x2, x6]
    strb wzr, [x3, x6]
    strb wzr, [x4, x6]
    strb wzr, [x5, x6]
    strb wzr, [x8, x6]
    strb wzr, [x9, x6]
    strb wzr, [x10, x6]
    add x6, x6, #1
    cmp x6, #MAX_LOCALS
    b.lt .Lbc_clr

    // Clear per-def `global` declaration flags
    ADRP_ADDR x1, _s_def_is_global
    mov x6, #0
.Lbc_clr_g:
    strb wzr, [x1, x6]
    add x6, x6, #1
    cmp x6, #MAX_GLOBALS
    b.lt .Lbc_clr_g
    ret

.Lend_core:
    mov x2, #CORE_SIZE
    mul x2, x0, x2
    ADRP_ADDR x3, _g_cores
    add x3, x3, x2
    ADRP_ADDR x4, _g_node_count
    ldr w5, [x4]
    str w5, [x3, #CORE_OFF_END]
    ADRP_ADDR x4, _s_num_locals
    ldr w5, [x4]
    str w5, [x3, #CORE_OFF_NLOCALS]
    ret

// .Llookup_or_add_local(x0=ptr, x1=len) -> x0 = slot
.Llookup_or_add_local:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // ptr
    mov x20, x1                     // len
    ADRP_ADDR x0, _s_num_locals
    ldr x21, [x0]
    mov x22, #0
.Lloc_loop:
    cmp x22, x21
    b.ge .Lloc_add
    ADRP_ADDR x2, _s_local_ptrs
    ldr x2, [x2, x22, lsl #3]
    cbz x2, .Lloc_next              // anonymous temp slot
    ADRP_ADDR x3, _s_local_lens
    ldr x3, [x3, x22, lsl #3]
    mov x0, x19
    mov x1, x20
    bl  _rt_streq
    cbnz x0, .Lloc_found
.Lloc_next:
    add x22, x22, #1
    b   .Lloc_loop
.Lloc_add:
    cmp x21, #MAX_LOCALS
    b.ge .Lloc_overflow
    ADRP_ADDR x2, _s_local_ptrs
    str x19, [x2, x21, lsl #3]
    ADRP_ADDR x3, _s_local_lens
    str x20, [x3, x21, lsl #3]
    add x4, x21, #1
    ADRP_ADDR x0, _s_num_locals
    str x4, [x0]
    mov x0, x21
    b   .Lloc_ret
.Lloc_found:
    mov x0, x22
.Lloc_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
.Lloc_overflow:
    ADRP_ADDR x0, _str_err_locals
    bl  _rt_die

.Lalloc_temp_slot:
    ADRP_ADDR x1, _s_num_locals
    ldr x0, [x1]
    cmp x0, #MAX_LOCALS
    b.ge .Lloc_overflow
    ADRP_ADDR x2, _s_local_ptrs
    str xzr, [x2, x0, lsl #3]
    ADRP_ADDR x3, _s_local_lens
    str xzr, [x3, x0, lsl #3]
    add x4, x0, #1
    str x4, [x1]
    ret

// .Llookup_core(x0=ptr, x1=len) -> x0 = core_id (or -1 if not found)
.Llookup_core:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADRP_ADDR x0, _g_core_count
    ldr x21, [x0]
    mov x22, #1                     // start from core 1
.Llc_loop:
    cmp x22, x21
    b.ge .Llc_none
    mov x2, #CORE_SIZE
    mul x2, x22, x2
    ADRP_ADDR x3, _g_cores
    add x3, x3, x2
    ldr x2, [x3, #CORE_OFF_NAME_PTR]
    ldr w3, [x3, #CORE_OFF_NAME_LEN]
    mov x0, x19
    mov x1, x20
    bl  _rt_streq
    cbnz x0, .Llc_found
    add x22, x22, #1
    b   .Llc_loop
.Llc_found:
    mov x0, x22
    b   .Llc_ret
.Llc_none:
    mov x0, #-1
.Llc_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ----------------------------------------------------------------------------
// Global Flip-Flop & Float Type Helpers
// ----------------------------------------------------------------------------
// .Llookup_global(x0=ptr, x1=len) -> x0 = gslot (0..127) or -1
.Llookup_global:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADRP_ADDR x0, _s_num_globals
    ldr x21, [x0]
    mov x22, #0
.Llg_loop:
    cmp x22, x21
    b.ge .Llg_none
    ADRP_ADDR x2, _s_glob_ptrs
    ldr x2, [x2, x22, lsl #3]
    ADRP_ADDR x3, _s_glob_lens
    ldr x3, [x3, x22, lsl #3]
    mov x0, x19
    mov x1, x20
    bl  _rt_streq
    cbnz x0, .Llg_found
    add x22, x22, #1
    b   .Llg_loop
.Llg_found:
    mov x0, x22
    b   .Llg_ret
.Llg_none:
    mov x0, #-1
.Llg_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// .Lregister_global(x0=ptr, x1=len) -> x0 = gslot
.Lregister_global:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl  .Llookup_global
    cmp x0, #0
    b.ge .Lrg_ret
    ADRP_ADDR x1, _s_num_globals
    ldr x0, [x1]
    cmp x0, #MAX_GLOBALS
    b.ge .Lrg_oom
    ADRP_ADDR x2, _s_glob_ptrs
    str x19, [x2, x0, lsl #3]
    ADRP_ADDR x3, _s_glob_lens
    str x20, [x3, x0, lsl #3]
    add x4, x0, #1
    str x4, [x1]
.Lrg_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
.Lrg_oom:
    ADRP_ADDR x0, _str_err_globals
    bl  _rt_die

// .Lfind_local_only(x0=ptr, x1=len) -> x0 = slot or -1
.Lfind_local_only:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADRP_ADDR x0, _s_num_locals
    ldr x21, [x0]
    mov x22, #0
.Lflo_loop:
    cmp x22, x21
    b.ge .Lflo_none
    ADRP_ADDR x2, _s_local_ptrs
    ldr x2, [x2, x22, lsl #3]
    cbz x2, .Lflo_next
    ADRP_ADDR x3, _s_local_lens
    ldr x3, [x3, x22, lsl #3]
    mov x0, x19
    mov x1, x20
    bl  _rt_streq
    cbnz x0, .Lflo_found
.Lflo_next:
    add x22, x22, #1
    b   .Lflo_loop
.Lflo_found:
    mov x0, x22
    b   .Lflo_ret
.Lflo_none:
    mov x0, #-1
.Lflo_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// .Lis_float_wire(w0 = wire) -> w0 = 1 if FLAG_FLOAT else 0 (preserves w9!)
.Lis_float_wire:
    ADRP_ADDR x14, _g_nodes
    add x14, x14, w0, uxtw #4
    ldrb w15, [x14, #NODE_OFF_FLAGS]
    tst w15, #FLAG_FLOAT
    cset w0, ne
    ret

// .Lpromote_to_float(w0 = wire) -> w0 = float wire (emits OP_ITOF if int)
.Lpromote_to_float:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADRP_ADDR x9, _g_nodes
    add x9, x9, w0, uxtw #4
    ldrb w10, [x9, #NODE_OFF_FLAGS]
    tst w10, #FLAG_FLOAT
    b.ne .Lptf_done
    mov w3, w0
    mov x0, #OP_ITOF
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
.Lptf_done:
    ldp x29, x30, [sp], #16
    ret

// .Lread_ident(x0=ptr, x1=len) -> w0 = wire_id, w1 = elem_is_float
.Lread_ident:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1

    ADRP_ADDR x2, _s_cur_core
    ldr x21, [x2]
    cbnz x21, .Lri_in_def

    // In __main__: check if variable is a shared global
    mov x0, x19
    mov x1, x20
    bl  .Llookup_global
    cmp x0, #0
    b.ge .Lri_emit_glob
    mov x0, x19
    mov x1, x20
    bl  .Llookup_or_add_local
    b   .Lri_emit_local

.Lri_in_def:
    // If declared `global x`, read from global bank
    mov x0, x19
    mov x1, x20
    bl  .Llookup_global
    mov x22, x0
    cmp x22, #0
    b.lt .Lri_def_loc
    ADRP_ADDR x2, _s_def_is_global
    ldrb w3, [x2, x22]
    cbnz w3, .Lri_emit_glob_22
.Lri_def_loc:
    // Else if exists as local/param, read local
    mov x0, x19
    mov x1, x20
    bl  .Lfind_local_only
    cmp x0, #0
    b.ge .Lri_emit_local
    // Else if exists in module globals, implicit Python global read!
    cmp x22, #0
    b.ge .Lri_emit_glob_22
    // Fallback local
    mov x0, x19
    mov x1, x20
    bl  .Llookup_or_add_local

.Lri_emit_local:
    mov x22, x0
    bl  .Lread_var
    ADRP_ADDR x2, _s_var_is_ptr
    ldrb w3, [x2, x22]
    ADRP_ADDR x2, _s_last_id_ptr
    str x3, [x2]
    ADRP_ADDR x2, _s_var_elem_flt
    ldrb w1, [x2, x22]
    b   .Lri_ret

.Lri_emit_glob_22:
    mov x0, x22
.Lri_emit_glob:
    mov x22, x0                     // gslot
    ADRP_ADDR x2, _s_last_id_ptr
    str xzr, [x2]
    mov x1, #FLAG_LIVE              // keep global reads ordered wrt global writes/calls
    ADRP_ADDR x2, _s_glob_float
    ldrb w3, [x2, x22]
    cbz w3, .Lri_g_emit
    orr x1, x1, #FLAG_FLOAT
.Lri_g_emit:
    mov x0, #OP_GLOB_RD
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x22
    bl  .Lemit_node
    ADRP_ADDR x2, _s_glob_elem_flt
    ldrb w1, [x2, x22]
.Lri_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// .Lwrite_ident(x0=ptr, x1=len, x2=wire_id)
.Lwrite_ident:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // ptr
    mov x20, x1                     // len
    mov x21, x2                     // wire_id

    bl  .Llookup_global
    mov x22, x0                     // gslot or -1
    cmp x22, #0
    b.lt .Lwi_local

    ADRP_ADDR x1, _s_cur_core
    ldr x1, [x1]
    cbz x1, .Lwi_global             // in __main__: shared global always writes global bank!
    ADRP_ADDR x2, _s_def_is_global
    ldrb w3, [x2, x22]
    cbz w3, .Lwi_local              // in def without `global x`: writes local!

.Lwi_global:
    // Track float & elem_float metadata on global
    ADRP_ADDR x4, _g_nodes
    add x4, x4, w21, uxtw #4
    ldrb w5, [x4, #NODE_OFF_FLAGS]
    tst w5, #FLAG_FLOAT
    cset w6, ne
    ADRP_ADDR x2, _s_glob_float
    strb w6, [x2, x22]
    ldrb w5, [x4, #NODE_OFF_OP]
    cmp w5, #OP_BRAM_ALLOC
    b.ne .Lwi_g_emit
    ADRP_ADDR x2, _s_last_arr_flt
    ldr x6, [x2]
    ADRP_ADDR x2, _s_glob_elem_flt
    strb w6, [x2, x22]
.Lwi_g_emit:
    mov x0, #OP_GLOB_WR
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x22
    bl  .Lemit_node
    b   .Lwi_ret

.Lwi_local:
    mov x0, x19
    mov x1, x20
    bl  .Llookup_or_add_local
    mov x1, x21
    bl  .Lwrite_var
.Lwi_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// .Lread_var(x0 = slot) -> w0 = wire_id
.Lread_var:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0

    ADRP_ADDR x1, _s_var_wire
    ldrh w0, [x1, x19, lsl #1]
    CMP_WIRE_NONE w0
    b.ne .Lrv_done

    // Emit OP_FFLOP_RD(slot)
    mov x1, #FLAG_PURE
    ADRP_ADDR x2, _s_pinned_nonneg
    ldrb w3, [x2, x19]
    cbz w3, .Lrv_chk_bool
    orr x1, x1, #FLAG_NONNEG
.Lrv_chk_bool:
    ADRP_ADDR x2, _s_var_bool
    ldrb w3, [x2, x19]
    cbz w3, .Lrv_chk_flt
    orr x1, x1, #FLAG_BOOL
.Lrv_chk_flt:
    ADRP_ADDR x2, _s_var_float
    ldrb w3, [x2, x19]
    cbz w3, .Lrv_emit
    orr x1, x1, #FLAG_FLOAT
.Lrv_emit:
    mov x0, #OP_FFLOP_RD
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x19
    bl  .Lemit_node
    ADRP_ADDR x1, _s_var_wire
    strh w0, [x1, x19, lsl #1]
.Lrv_done:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// .Lwrite_var(x0 = slot, x1 = wire_id)
.Lwrite_var:
    ADRP_ADDR x2, _s_var_wire
    strh w1, [x2, x0, lsl #1]
    ADRP_ADDR x2, _s_var_dirty
    mov w3, #1
    strb w3, [x2, x0]
    // Track FLAG_BOOL, FLAG_NONNEG, FLAG_FLOAT, and elem_float from wire node
    ADRP_ADDR x4, _g_nodes
    add x4, x4, w1, uxtw #4
    ldrb w6, [x4, #NODE_OFF_FLAGS]
    tst w6, #FLAG_BOOL
    cset w7, ne
    ADRP_ADDR x2, _s_var_bool
    strb w7, [x2, x0]
    tst w6, #FLAG_NONNEG
    cset w7, ne
    ADRP_ADDR x2, _s_var_nonneg
    strb w7, [x2, x0]
    tst w6, #FLAG_FLOAT
    cset w7, ne
    ADRP_ADDR x2, _s_var_float
    strb w7, [x2, x0]
    ldrb w6, [x4, #NODE_OFF_OP]
    cmp w6, #OP_BRAM_ALLOC
    b.ne .Lwv_done
    ADRP_ADDR x2, _s_last_arr_flt
    ldr x7, [x2]
    ADRP_ADDR x2, _s_var_elem_flt
    strb w7, [x2, x0]
.Lwv_done:
    ret

// .Lflush_dirty_vars: Emit OP_FFLOP_WR for all dirty local variables
.Lflush_dirty_vars:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADRP_ADDR x0, _s_num_locals
    ldr x20, [x0]
    mov x19, #0
.Lfdv_loop:
    cmp x19, x20
    b.ge .Lfdv_done
    ADRP_ADDR x1, _s_var_dirty
    ldrb w2, [x1, x19]
    cbz w2, .Lfdv_next
    strb wzr, [x1, x19]
    ADRP_ADDR x1, _s_var_wire
    ldrh w3, [x1, x19, lsl #1]
    mov x0, #OP_FFLOP_WR
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x19
    bl  .Lemit_node
.Lfdv_next:
    add x19, x19, #1
    b   .Lfdv_loop
.Lfdv_done:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// .Linvalidate_wires: Clear combinational wire cache across control-flow boundary
.Linvalidate_wires:
    ADRP_ADDR x0, _s_num_locals
    ldr x1, [x0]
    ADRP_ADDR x2, _s_var_wire
    ADRP_ADDR x3, _s_var_dirty
    mov x4, #0
    mov w5, #WIRE_NONE
.Liw_loop:
    cmp x4, x1
    b.ge .Liw_done
    strh w5, [x2, x4, lsl #1]
    strb wzr, [x3, x4]
    add x4, x4, #1
    b   .Liw_loop
.Liw_done:
    ret

// ----------------------------------------------------------------------------
// Low-level Token & Node Emission Helpers
// ----------------------------------------------------------------------------
.Lpeek_kind:
    ADRP_ADDR x1, _s_pos
    ldr x1, [x1]
    ADRP_ADDR x2, _g_tokens
    lsl x1, x1, #4
    ldrh w0, [x2, x1]
    ret

// x0 = delta -> w0 = tok kind
.Lpeek_kind_at:
    ADRP_ADDR x1, _s_pos
    ldr x1, [x1]
    add x1, x1, x0
    ADRP_ADDR x2, _g_tok_count
    ldr x2, [x2]
    cmp x1, x2
    b.ge .Lpka_eof
    ADRP_ADDR x2, _g_tokens
    lsl x1, x1, #4
    ldrh w0, [x2, x1]
    ret
.Lpka_eof:
    mov w0, #TOK_EOF
    ret

// Returns x0 = ptr to current Token, increments _s_pos
.Ladvance:
    ADRP_ADDR x1, _s_pos
    ldr x2, [x1]
    add x3, x2, #1
    str x3, [x1]
    ADRP_ADDR x0, _g_tokens
    add x0, x0, x2, lsl #4
    ret

// x0 = expected token kind
.Lexpect:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w9, w0
    bl  .Lpeek_kind
    cmp w0, w9
    b.ne .Lexp_fail
    bl  .Ladvance
    ldp x29, x30, [sp], #16
    ret
.Lexp_fail:
    ADRP_ADDR x0, _str_err_syntax
    bl  .Ldie_at_cur_tok

// Helper: .Ldie_at_cur_tok(x0 = msg_cstr) -> calls _rt_die_line(msg, cur_tok.line)
.Ldie_at_cur_tok:
    ADRP_ADDR x1, _s_pos
    ldr x1, [x1]
    ADRP_ADDR x2, _g_tok_count
    ldr x2, [x2]
    sub x2, x2, #1
    cmp x1, x2
    csel x1, x2, x1, gt
    ADRP_ADDR x3, _g_tokens
    add x3, x3, x1, lsl #4
    ldr w1, [x3, #TOK_OFF_LINE]
    b   _rt_die_line

.Lnew_label:
    ADRP_ADDR x1, _g_label_count
    ldr x0, [x1]
    add x2, x0, #1
    str x2, [x1]
    ret

// .Lemit_node(x0=op, x1=flags, x2=aux, x3=in0, x4=in1, x5=in2, x6=imm) -> w0 = node_id
.Lemit_node:
    ADRP_ADDR x9, _g_node_count
    ldr x10, [x9]
    mov x11, #MAX_NODES
    cmp x10, x11
    b.ge .Len_oom
    add x11, x10, #1
    str x11, [x9]

    ADRP_ADDR x12, _g_nodes
    add x12, x12, x10, lsl #4
    strb w0, [x12, #NODE_OFF_OP]
    strb w1, [x12, #NODE_OFF_FLAGS]
    mov w13, #REG_NONE
    strb w13, [x12, #NODE_OFF_REG]
    strb w2, [x12, #NODE_OFF_AUX]
    strh w3, [x12, #NODE_OFF_IN0]
    strh w4, [x12, #NODE_OFF_IN1]
    strh w5, [x12, #NODE_OFF_IN2]
    strh wzr, [x12, #NODE_OFF_NEXT]
    str  w6, [x12, #NODE_OFF_IMM]
    mov w0, w10
    ret
.Len_oom:
    ADRP_ADDR x0, _str_err_nodes
    bl  _rt_die

// .Lemit_const(x0 = int64/f64 value, x1 = extra flags) -> w0 = node_id
.Lemit_const:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADRP_ADDR x9, _g_const_count
    ldr x10, [x9]
    mov x11, #MAX_CONSTS
    cmp x10, x11
    b.ge .Lec_oom
    add x11, x10, #1
    str x11, [x9]
    ADRP_ADDR x12, _g_const_pool
    str x0, [x12, x10, lsl #3]

    orr x1, x1, #FLAG_PURE
    tst x1, #FLAG_FLOAT
    b.ne .Lec_emit
    cmp x0, #0
    b.lt .Lec_emit
    orr x1, x1, #FLAG_NONNEG
.Lec_emit:
    mov x0, #OP_CONST
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x10
    bl  .Lemit_node
    ldp x29, x30, [sp], #16
    ret
.Lec_oom:
    ADRP_ADDR x0, _str_err_consts
    bl  _rt_die

// ----------------------------------------------------------------------------
// Suite & Statement Parsing
// ----------------------------------------------------------------------------
.Lparse_suite:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl  .Lpeek_kind
    cmp w0, #TOK_NEWLINE
    b.ne .Lps_inline                // single-line suite: `if c: return x`
    bl  .Ladvance                   // consume NEWLINE
    mov x0, #TOK_INDENT
    bl  .Lexpect
.Lps_body:
    bl  .Lpeek_kind
    cmp w0, #TOK_DEDENT
    b.eq .Lps_dedent
    cmp w0, #TOK_EOF
    b.eq .Lps_done
    cmp w0, #TOK_NEWLINE
    b.ne .Lps_stmt
    bl  .Ladvance
    b   .Lps_body
.Lps_stmt:
    bl  .Lparse_stmt
    b   .Lps_body
.Lps_dedent:
    bl  .Ladvance
    b   .Lps_done
.Lps_inline:
    bl  .Lparse_stmt
.Lps_done:
    ldp x29, x30, [sp], #16
    ret

.Lparse_stmt:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]

    bl  .Lpeek_kind
    cmp w0, #TOK_NEWLINE
    b.ne .Lst_pass
    bl  .Ladvance
    b   .Lst_done
.Lst_pass:
    cmp w0, #TOK_KW_PASS
    b.ne .Lst_global
    bl  .Ladvance
    bl  .Lconsume_nl
    b   .Lst_done
.Lst_global:
    cmp w0, #TOK_KW_GLOBAL
    b.ne .Lst_return
    bl  .Ladvance                   // consume 'global'
.Lst_glob_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_IDENT
    b.ne .Lst_glob_done
    bl  .Ladvance
    ldr x1, [x0, #TOK_OFF_VAL]
    ldrh w2, [x0, #TOK_OFF_LEN]
    mov x0, x1
    mov x1, x2
    bl  .Lregister_global
    ADRP_ADDR x1, _s_def_is_global
    mov w2, #1
    strb w2, [x1, x0]
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lst_glob_done
    bl  .Ladvance
    b   .Lst_glob_loop
.Lst_glob_done:
    bl  .Lconsume_nl
    b   .Lst_done
.Lst_return:
    cmp w0, #TOK_KW_RETURN
    b.ne .Lst_if
    bl  .Lparse_return
    b   .Lst_done
.Lst_if:
    cmp w0, #TOK_KW_IF
    b.ne .Lst_while
    bl  .Lparse_if
    b   .Lst_done
.Lst_while:
    cmp w0, #TOK_KW_WHILE
    b.ne .Lst_for
    bl  .Lparse_while
    b   .Lst_done
.Lst_for:
    cmp w0, #TOK_KW_FOR
    b.ne .Lst_break
    bl  .Lparse_for
    b   .Lst_done
.Lst_break:
    cmp w0, #TOK_KW_BREAK
    b.ne .Lst_continue
    bl  .Ladvance
    bl  .Lflush_dirty_vars
    ADRP_ADDR x1, _s_loop_depth
    ldr x2, [x1]
    sub x2, x2, #1
    ADRP_ADDR x1, _s_loop_break
    ldr w6, [x1, x2, lsl #2]
    mov x0, #OP_JMP
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    bl  .Lemit_node
    bl  .Lconsume_nl
    b   .Lst_done
.Lst_continue:
    cmp w0, #TOK_KW_CONTINUE
    b.ne .Lst_simple
    bl  .Ladvance
    bl  .Lflush_dirty_vars
    ADRP_ADDR x1, _s_loop_depth
    ldr x2, [x1]
    sub x2, x2, #1
    ADRP_ADDR x1, _s_loop_cont
    ldr w6, [x1, x2, lsl #2]
    mov x0, #OP_JMP
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    bl  .Lemit_node
    bl  .Lconsume_nl
    b   .Lst_done

.Lst_simple:
    // Check if `print(...)`
    cmp w0, #TOK_IDENT
    b.ne .Lst_expr_stmt
    mov x0, #1
    bl  .Lpeek_kind_at
    cmp w0, #TOK_LPAREN
    b.ne .Lst_chk_assign
    // Check if ident == "print"
    ADRP_ADDR x1, _s_pos
    ldr x1, [x1]
    ADRP_ADDR x2, _g_tokens
    add x2, x2, x1, lsl #4
    ldr x0, [x2, #TOK_OFF_VAL]
    ldrh w1, [x2, #TOK_OFF_LEN]
    ADRP_ADDR x2, _str_bi_print
    mov x3, #5
    bl  _rt_streq
    cbz x0, .Lst_expr_stmt
    bl  .Lparse_print
    b   .Lst_done

.Lst_chk_assign:
    // Check `ident = expr` or `ident op= expr`
    cmp w0, #TOK_ASSIGN
    b.eq .Lst_var_assign
    cmp w0, #TOK_PLUSEQ
    b.lt .Lst_chk_arr_assign
    cmp w0, #TOK_SLASHEQ
    b.le .Lst_var_aug_assign

.Lst_chk_arr_assign:
    // Check `ident [ expr ] = expr` or `ident [ expr ] op= expr`
    cmp w0, #TOK_LBRACK
    b.ne .Lst_expr_stmt
    // Save pos of array ident
    ADRP_ADDR x1, _s_pos
    ldr x19, [x1]
    bl  .Ladvance                   // ident
    // Read array pointer via unified .Lread_ident (supports global arrays too!)
    ADRP_ADDR x1, _g_tokens
    add x1, x1, x19, lsl #4
    ldr x0, [x1, #TOK_OFF_VAL]
    ldrh w1, [x1, #TOK_OFF_LEN]
    bl  .Lread_ident                // w0 = arr wire, w1 = elem_is_float
    ADRP_ADDR x2, _s_last_id_ptr
    ldr x2, [x2]                    // x2 = is_raw_ptr
    stp x1, x2, [sp, #-16]!         // save (elem_is_float, is_raw_ptr)
    mov x20, x0                     // x20 = arr wire!
    mov x0, #TOK_LBRACK
    bl  .Lexpect
    bl  .Lparse_expr
    mov x19, x0                     // idx wire
    mov x0, #TOK_RBRACK
    bl  .Lexpect
    bl  .Lpeek_kind
    cmp w0, #TOK_ASSIGN
    b.eq .Lst_arr_store
    cmp w0, #TOK_PLUSEQ
    b.lt .Lst_arr_expr_done
    cmp w0, #TOK_SLASHEQ
    b.le .Lst_arr_aug_store
.Lst_arr_expr_done:
    add sp, sp, #16
    bl  .Lconsume_nl
    b   .Lst_done

.Lst_arr_store:
    bl  .Ladvance                   // consume '='
    bl  .Lparse_expr                // val wire in w0
    ldp x1, x9, [sp], #16           // x1 = elem_is_float, x9 = is_raw_ptr
    cbz x1, .Lst_arr_st_go
    stp x9, xzr, [sp, #-16]!
    bl  .Lpromote_to_float
    ldp x9, xzr, [sp], #16
.Lst_arr_st_go:
    mov w5, w0                      // in2 = val
    mov w3, w20                     // in0 = arr
    mov w4, w19                     // in1 = idx
    // Check FLAG_NONNEG on idx (or raw ptr -> aux = 3)
    ADRP_ADDR x7, _g_nodes
    add x7, x7, w19, uxtw #4
    ldrb w8, [x7, #NODE_OFF_FLAGS]
    tst w8, #FLAG_NONNEG
    cset w2, ne                     // aux bit0 = nonneg fast path
    cbz x9, .Lst_arr_st_emit
    mov w2, #3                      // raw external C/NumPy ptr: direct access, no [-8] header
.Lst_arr_st_emit:
    mov x0, #OP_BRAM_ST
    mov x1, #FLAG_LIVE
    mov x6, #0
    bl  .Lemit_node
    bl  .Lconsume_nl
    b   .Lst_done

.Lst_arr_aug_store:
    // arr[idx] op= rhs -> tmp = arr[idx] op rhs; arr[idx] = tmp
    stp x21, x22, [sp, #-16]!
    bl  .Ladvance
    ldrh w21, [x0, #TOK_OFF_KIND]   // aug op token
    bl  .Lparse_expr
    mov w22, w0                     // rhs wire
    // Load current arr[idx]
    ADRP_ADDR x7, _g_nodes
    add x7, x7, w19, uxtw #4
    ldrb w8, [x7, #NODE_OFF_FLAGS]
    tst w8, #FLAG_NONNEG
    cset w2, ne
    ldr x10, [sp, #24]              // saved is_raw_ptr
    cbz x10, .Lst_aas_ld_aux
    mov w2, #3
.Lst_aas_ld_aux:
    mov w3, w20                     // in0 = arr
    mov w4, w19                     // in1 = idx
    mov x0, #OP_BRAM_LD
    mov x1, #FLAG_LIVE
    ldr x9, [sp, #16]               // saved elem_is_float
    cbz x9, .Lst_aas_ld
    orr x1, x1, #FLAG_FLOAT
.Lst_aas_ld:
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node                 // w0 = old val
    mov w1, w22                     // rhs
    mov w2, w21                     // aug tok
    bl  .Lapply_aug_op              // w0 = new val
    mov w5, w0                      // in2 = new val
    mov w3, w20                     // in0 = arr
    mov w4, w19                     // in1 = idx
    ADRP_ADDR x7, _g_nodes
    add x7, x7, w19, uxtw #4
    ldrb w8, [x7, #NODE_OFF_FLAGS]
    tst w8, #FLAG_NONNEG
    cset w2, ne
    ldr x10, [sp, #24]              // saved is_raw_ptr
    cbz x10, .Lst_aas_st_emit
    mov w2, #3
.Lst_aas_st_emit:
    mov x0, #OP_BRAM_ST
    mov x1, #FLAG_LIVE
    mov x6, #0
    bl  .Lemit_node
    ldp x21, x22, [sp], #16
    add sp, sp, #16                 // pop elem_is_float
    bl  .Lconsume_nl
    b   .Lst_done

.Lst_var_assign:
    bl  .Ladvance                   // ident
    ldr x19, [x0, #TOK_OFF_VAL]     // name_ptr
    ldrh w20, [x0, #TOK_OFF_LEN]    // name_len
    bl  .Ladvance                   // '='
    bl  .Lparse_expr                // w0 = wire
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl  .Lwrite_ident
    bl  .Lconsume_nl
    b   .Lst_done

.Lst_var_aug_assign:
    stp x21, x22, [sp, #-16]!
    bl  .Ladvance                   // ident
    ldr x19, [x0, #TOK_OFF_VAL]     // name_ptr
    ldrh w20, [x0, #TOK_OFF_LEN]    // name_len
    bl  .Ladvance                   // op=
    ldrh w21, [x0, #TOK_OFF_KIND]
    bl  .Lparse_expr                // rhs wire
    mov w22, w0
    mov x0, x19
    mov x1, x20
    bl  .Lread_ident                // lhs wire in w0
    mov w1, w22                     // rhs wire
    mov w2, w21                     // aug tok
    bl  .Lapply_aug_op              // result wire in w0
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl  .Lwrite_ident
    ldp x21, x22, [sp], #16
    bl  .Lconsume_nl
    b   .Lst_done

.Lst_expr_stmt:
    bl  .Lparse_expr
    bl  .Lconsume_nl

.Lst_done:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Consume optional TOK_NEWLINE
.Lconsume_nl:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl  .Lpeek_kind
    cmp w0, #TOK_NEWLINE
    b.ne .Lcnl_done
    bl  .Ladvance
.Lcnl_done:
    ldp x29, x30, [sp], #16
    ret

// .Lapply_aug_op(w0=lhs, w1=rhs, w2=TOK_*EQ) -> w0 = result wire (float-aware!)
.Lapply_aug_op:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov w19, w0                     // lhs
    mov w20, w1                     // rhs
    mov w21, w2                     // aug tok

    // Check if float promotion applies (+=, -=, *=, /=)
    cmp w21, #TOK_SLASHEQ
    b.eq .Laao_flt_div
    mov w0, w19
    bl  .Lis_float_wire
    mov w22, w0
    mov w0, w20
    bl  .Lis_float_wire
    orr w22, w22, w0
    cbz w22, .Laao_int
    cmp w21, #TOK_PLUSEQ
    b.eq .Laao_flt_add
    cmp w21, #TOK_MINUSEQ
    b.eq .Laao_flt_sub
    cmp w21, #TOK_STAREQ
    b.eq .Laao_flt_mul
    b   .Laao_int

.Laao_flt_add:
    mov x22, #OP_FADD
    b   .Laao_flt_emit
.Laao_flt_sub:
    mov x22, #OP_FSUB
    b   .Laao_flt_emit
.Laao_flt_mul:
    mov x22, #OP_FMUL
    b   .Laao_flt_emit
.Laao_flt_div:
    mov x22, #OP_FDIV
.Laao_flt_emit:
    mov w0, w19
    bl  .Lpromote_to_float
    mov w19, w0
    mov w0, w20
    bl  .Lpromote_to_float
    mov w4, w0
    mov w3, w19
    mov x0, x22
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Laao_done

.Laao_int:
    mov w3, w19
    mov w4, w20
    mov x0, #OP_ADD
    cmp w21, #TOK_PLUSEQ
    b.eq .Laao_emit
    mov x0, #OP_SUB
    cmp w21, #TOK_MINUSEQ
    b.eq .Laao_emit
    mov x0, #OP_MUL
    cmp w21, #TOK_STAREQ
    b.eq .Laao_emit
    mov x0, #OP_DIV
    cmp w21, #TOK_FLOORDIVEQ
    b.eq .Laao_emit
    mov x0, #OP_MOD
    cmp w21, #TOK_PERCENTEQ
    b.eq .Laao_emit
    mov x0, #OP_AND
    cmp w21, #TOK_AMPEQ
    b.eq .Laao_emit
    mov x0, #OP_OR
    cmp w21, #TOK_PIPEEQ
    b.eq .Laao_emit
    mov x0, #OP_XOR
    cmp w21, #TOK_CARETEQ
    b.eq .Laao_emit
    mov x0, #OP_SHL
    cmp w21, #TOK_LSHIFTEQ
    b.eq .Laao_emit
    mov x0, #OP_SHR
.Laao_emit:
    mov x1, #FLAG_PURE
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
.Laao_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ----------------------------------------------------------------------------
// .Lparse_print: print(arg0, arg1, ...)
// ----------------------------------------------------------------------------
.Lparse_print:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]

    bl  .Ladvance                   // 'print'
    mov x0, #TOK_LPAREN
    bl  .Lexpect
    mov x19, #0                     // arg_index = 0

.Lpr_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_RPAREN
    b.eq .Lpr_done
    cbz x19, .Lpr_arg
    // Emit space separator between arguments
    mov x0, #OP_IO_PRINT_SPACE
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
.Lpr_arg:
    bl  .Lpeek_kind
    cmp w0, #TOK_STR
    b.ne .Lpr_expr
    bl  .Ladvance
    ldr w6, [x0, #TOK_OFF_VAL]      // str offset
    ldrh w20, [x0, #TOK_OFF_LEN]    // str len
    mov x0, #OP_IO_PRINT_STR
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    bl  .Lemit_node
    // Store str len in node.next
    ADRP_ADDR x1, _g_nodes
    add x1, x1, x0, lsl #4
    strh w20, [x1, #NODE_OFF_NEXT]
    b   .Lpr_next
.Lpr_expr:
    bl  .Lparse_expr                // w0 = wire
    mov w3, w0
    // Check if wire has FLAG_FLOAT or FLAG_BOOL
    ADRP_ADDR x1, _g_nodes
    add x1, x1, w3, uxtw #4
    ldrb w2, [x1, #NODE_OFF_FLAGS]
    tst w2, #FLAG_FLOAT
    b.ne .Lpr_float
    tst w2, #FLAG_BOOL
    b.ne .Lpr_bool
    mov x0, #OP_IO_PRINT_INT
    b   .Lpr_emit_val
.Lpr_float:
    mov x0, #OP_IO_PRINT_FLOAT
    b   .Lpr_emit_val
.Lpr_bool:
    mov x0, #OP_IO_PRINT_BOOL
.Lpr_emit_val:
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
.Lpr_next:
    add x19, x19, #1
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lpr_loop
    bl  .Ladvance
    b   .Lpr_loop

.Lpr_done:
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_IO_PRINT_NL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    bl  .Lconsume_nl

    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ----------------------------------------------------------------------------
// .Lparse_return: return [expr] with Automatic Tail-Call Detection!
// ----------------------------------------------------------------------------
.Lparse_return:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    bl  .Ladvance                   // consume 'return'
    bl  .Lpeek_kind
    cmp w0, #TOK_NEWLINE
    b.eq .Lret_none
    cmp w0, #TOK_EOF
    b.eq .Lret_none
    cmp w0, #TOK_DEDENT
    b.eq .Lret_none

    // Check Tail-Call: `return <cur_core_name>(args...) <NEWLINE|EOF|DEDENT>`
    cmp w0, #TOK_IDENT
    b.ne .Lret_normal
    mov x0, #1
    bl  .Lpeek_kind_at
    cmp w0, #TOK_LPAREN
    b.ne .Lret_normal

    // Compare ident with current core's name
    ADRP_ADDR x1, _s_cur_core
    ldr x19, [x1]
    cbz x19, .Lret_normal           // not in __main__
    ADRP_ADDR x1, _s_pos
    ldr x20, [x1]                   // save pos
    ADRP_ADDR x2, _g_tokens
    add x2, x2, x20, lsl #4
    ldr x0, [x2, #TOK_OFF_VAL]
    ldrh w1, [x2, #TOK_OFF_LEN]
    mov x3, #CORE_SIZE
    mul x3, x19, x3
    ADRP_ADDR x4, _g_cores
    add x4, x4, x3
    ldr x2, [x4, #CORE_OFF_NAME_PTR]
    ldr w3, [x4, #CORE_OFF_NAME_LEN]
    bl  _rt_streq
    cbz x0, .Lret_normal

    // Scan forward to matching ')' and confirm next token is NEWLINE/EOF/DEDENT
    add x1, x20, #2                 // after '('
    mov x2, #1                      // paren depth
    ADRP_ADDR x3, _g_tokens
    ADRP_ADDR x4, _g_tok_count
    ldr x4, [x4]
.Ltc_scan:
    cmp x1, x4
    b.ge .Lret_normal
    lsl x5, x1, #4
    ldrh w6, [x3, x5]
    cmp w6, #TOK_LPAREN
    b.ne .Ltc_chk_rp
    add x2, x2, #1
    b   .Ltc_next
.Ltc_chk_rp:
    cmp w6, #TOK_RPAREN
    b.ne .Ltc_next
    sub x2, x2, #1
    cbz x2, .Ltc_after_rp
.Ltc_next:
    add x1, x1, #1
    b   .Ltc_scan
.Ltc_after_rp:
    add x1, x1, #1
    cmp x1, x4
    b.ge .Ltc_confirmed
    lsl x5, x1, #4
    ldrh w6, [x3, x5]
    cmp w6, #TOK_NEWLINE
    b.eq .Ltc_confirmed
    cmp w6, #TOK_EOF
    b.eq .Ltc_confirmed
    cmp w6, #TOK_DEDENT
    b.ne .Lret_normal

.Ltc_confirmed:
    // Emit tail-call feedback loop!
    bl  .Ladvance                   // ident
    bl  .Ladvance                   // '('
    sub sp, sp, #64                 // arg_wires[8] (8*8)
    mov x21, #0                     // nargs
.Ltc_args:
    bl  .Lpeek_kind
    cmp w0, #TOK_RPAREN
    b.eq .Ltc_args_done
    bl  .Lparse_expr
    str x0, [sp, x21, lsl #3]
    add x21, x21, #1
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Ltc_args
    bl  .Ladvance
    b   .Ltc_args
.Ltc_args_done:
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    // Emit OP_ARG 0..nargs-1
    mov x22, #0
.Ltc_emit_args:
    cmp x22, x21
    b.ge .Ltc_emit_tail
    ldr x3, [sp, x22, lsl #3]
    mov x0, #OP_ARG
    mov x1, #FLAG_LIVE
    mov x2, x22
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    add x22, x22, #1
    b   .Ltc_emit_args
.Ltc_emit_tail:
    add sp, sp, #64
    mov x0, #OP_CORE_TAIL
    mov x1, #FLAG_LIVE
    mov x2, x21                     // nargs
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x19                     // core_id
    bl  .Lemit_node
    ADRP_ADDR x1, _g_stat_tail_calls
    ldr x2, [x1]
    add x2, x2, #1
    str x2, [x1]
    bl  .Lconsume_nl
    b   .Lret_done

.Lret_none:
    mov x0, #0
    mov x1, #0
    bl  .Lemit_const
    b   .Lret_emit
.Lret_normal:
    bl  .Lparse_expr
    // If enclosing IP Core has `-> float`, promote return wire to float!
    mov w19, w0
    ADRP_ADDR x1, _s_cur_core
    ldr x1, [x1]
    mov x2, #CORE_SIZE
    mul x2, x1, x2
    ADRP_ADDR x3, _g_cores
    add x3, x3, x2
    ldr w4, [x3, #CORE_OFF_RET_FLT]
    mov w0, w19
    cbz w4, .Lret_emit
    bl  .Lpromote_to_float
.Lret_emit:
    mov w3, w0
    mov x0, #OP_RET
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    bl  .Lconsume_nl
.Lret_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ----------------------------------------------------------------------------
// .Lparse_if: Automatic Branchless FPGA MUX Synthesis OR General if/elif/else
// ----------------------------------------------------------------------------
.Lparse_if:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    bl  .Ladvance                   // consume 'if'
    bl  .Lparse_expr                // w19 = cond wire
    mov w19, w0
    mov x0, #TOK_COLON
    bl  .Lexpect

    // Try FPGA Branchless MUX synthesis for pure `if c:\n <assigns>\n else:\n <assigns>`!
    bl  .Lcan_mux_if_else
    cbz x0, .Lif_general

    // === BRANCHLESS FPGA MUX SYNTHESIS ===
    mov w0, w19
    bl  .Lsynth_mux_if_else
    b   .Lif_done

.Lif_general:
    // Standard control-flow if / elif / else
    bl  .Lflush_dirty_vars
    bl  .Lnew_label
    mov w20, w0                     // L_end
    bl  .Lnew_label
    mov w21, w0                     // L_next (else/elif target)

    // BRZ(cond, L_next)
    mov x0, #OP_BRZ
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w19
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node

    bl  .Linvalidate_wires
    bl  .Lparse_suite
    bl  .Lflush_dirty_vars

    // Check if elif or else follows
    bl  .Lpeek_kind
    cmp w0, #TOK_KW_ELIF
    b.eq .Lif_has_more
    cmp w0, #TOK_KW_ELSE
    b.eq .Lif_has_more

    // No else/elif: just emit L_next
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    bl  .Linvalidate_wires
    b   .Lif_done

.Lif_has_more:
    // Jump to L_end after then-branch
    mov x0, #OP_JMP
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w20
    bl  .Lemit_node

    // Emit L_next
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    bl  .Linvalidate_wires

.Lif_elif_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_KW_ELIF
    b.ne .Lif_chk_else
    bl  .Ladvance                   // consume 'elif'
    bl  .Lparse_expr
    mov w19, w0
    mov x0, #TOK_COLON
    bl  .Lexpect
    bl  .Lflush_dirty_vars
    bl  .Lnew_label
    mov w21, w0                     // next label
    mov x0, #OP_BRZ
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w19
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    bl  .Linvalidate_wires
    bl  .Lparse_suite
    bl  .Lflush_dirty_vars
    mov x0, #OP_JMP
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w20
    bl  .Lemit_node
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    bl  .Linvalidate_wires
    b   .Lif_elif_loop

.Lif_chk_else:
    cmp w0, #TOK_KW_ELSE
    b.ne .Lif_emit_end
    bl  .Ladvance                   // consume 'else'
    mov x0, #TOK_COLON
    bl  .Lexpect
    bl  .Lparse_suite
    bl  .Lflush_dirty_vars

.Lif_emit_end:
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w20
    bl  .Lemit_node
    bl  .Linvalidate_wires

.Lif_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ----------------------------------------------------------------------------
// .Lcan_mux_if_else: Lookahead check if current `if` body + `else` body are
// pure combinational assignments (1..4 assignments each, no calls/arrays/cf)
// Returns: x0 = 1 if MUX-synthesizable, 0 otherwise
// ----------------------------------------------------------------------------
.Lcan_mux_if_else:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]

    ADRP_ADDR x19, _g_tokens
    ADRP_ADDR x0, _s_pos
    ldr x20, [x0]                   // scan idx
    ADRP_ADDR x1, _g_tok_count
    ldr x1, [x1]

    // Must start with TOK_NEWLINE, TOK_INDENT
    add x2, x20, #2
    cmp x2, x1
    b.ge .Lcm_no
    add x15, x19, x20, lsl #4
    ldrh w3, [x15]
    cmp w3, #TOK_NEWLINE
    b.ne .Lcm_no
    add x20, x20, #1
    add x15, x19, x20, lsl #4
    ldrh w3, [x15]
    cmp w3, #TOK_INDENT
    b.ne .Lcm_no
    add x20, x20, #1

    // Scan `then` suite (must end at TOK_DEDENT)
    mov x0, x20
    bl  .Lscan_pure_assign_suite
    cmp x0, #0
    b.lt .Lcm_no
    mov x20, x0                     // index right after TOK_DEDENT

    // Must be followed by TOK_KW_ELSE, TOK_COLON, TOK_NEWLINE, TOK_INDENT
    ADRP_ADDR x1, _g_tok_count
    ldr x1, [x1]
    add x2, x20, #4
    cmp x2, x1
    b.ge .Lcm_no
    add x15, x19, x20, lsl #4
    ldrh w3, [x15]
    cmp w3, #TOK_KW_ELSE
    b.ne .Lcm_no
    add x20, x20, #1
    add x15, x19, x20, lsl #4
    ldrh w3, [x15]
    cmp w3, #TOK_COLON
    b.ne .Lcm_no
    add x20, x20, #1
    add x15, x19, x20, lsl #4
    ldrh w3, [x15]
    cmp w3, #TOK_NEWLINE
    b.ne .Lcm_no
    add x20, x20, #1
    add x15, x19, x20, lsl #4
    ldrh w3, [x15]
    cmp w3, #TOK_INDENT
    b.ne .Lcm_no
    add x20, x20, #1

    // Scan `else` suite
    mov x0, x20
    bl  .Lscan_pure_assign_suite
    cmp x0, #0
    b.lt .Lcm_no

    mov x0, #1
    b   .Lcm_ret
.Lcm_no:
    mov x0, #0
.Lcm_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// .Lscan_pure_assign_suite(x0 = tok_idx) -> x0 = tok_idx after TOK_DEDENT, or -1
.Lscan_pure_assign_suite:
    ADRP_ADDR x9, _g_tokens
    ADRP_ADDR x10, _g_tok_count
    ldr x10, [x10]
    mov x11, #0                     // stmt count
.Lspas_stmt:
    cmp x0, x10
    b.ge .Lspas_fail
    add x15, x9, x0, lsl #4
    ldrh w12, [x15]
    cmp w12, #TOK_DEDENT
    b.eq .Lspas_end
    cmp w12, #TOK_NEWLINE
    b.ne .Lspas_chk_id
    add x0, x0, #1
    b   .Lspas_stmt
.Lspas_chk_id:
    cmp x11, #4                     // max 4 pure assignments per MUX block
    b.ge .Lspas_fail
    cmp w12, #TOK_IDENT
    b.ne .Lspas_fail
    // Skip MUX if this LHS identifier is a module global (global writes must latch via OP_GLOB_WR)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x9, [sp, #16]
    stp x10, x11, [sp, #32]
    ldr x0, [x15, #TOK_OFF_VAL]
    ldrh w1, [x15, #TOK_OFF_LEN]
    bl  .Llookup_global
    mov x14, x0
    ldp x10, x11, [sp, #32]
    ldp x0, x9, [sp, #16]
    ldp x29, x30, [sp], #48
    cmp x14, #0
    b.ge .Lspas_fail
    add x0, x0, #1
    cmp x0, x10
    b.ge .Lspas_fail
    add x15, x9, x0, lsl #4
    ldrh w12, [x15]
    cmp w12, #TOK_ASSIGN
    b.eq .Lspas_rhs
    cmp w12, #TOK_PLUSEQ
    b.lt .Lspas_fail
    cmp w12, #TOK_SLASHEQ
    b.gt .Lspas_fail
.Lspas_rhs:
    add x0, x0, #1
.Lspas_expr:
    cmp x0, x10
    b.ge .Lspas_fail
    add x15, x9, x0, lsl #4
    ldrh w12, [x15]
    cmp w12, #TOK_NEWLINE
    b.eq .Lspas_stmt_done
    // Disallow brackets, calls (except abs/min/max - simplest: disallow '(' after IDENT), keywords (except True/False/not)
    cmp w12, #TOK_LBRACK
    b.eq .Lspas_fail
    cmp w12, #TOK_RBRACK
    b.eq .Lspas_fail
    cmp w12, #TOK_STR
    b.eq .Lspas_fail
    cmp w12, #TOK_INDENT
    b.eq .Lspas_fail
    cmp w12, #TOK_DEDENT
    b.eq .Lspas_fail
    cmp w12, #TOK_IDENT
    b.ne .Lspas_chk_kw
    // Check if followed by '(' -> disallow calls inside speculative MUX
    add x13, x0, #1
    cmp x13, x10
    b.ge .Lspas_next_tok
    add x15, x9, x13, lsl #4
    ldrh w14, [x15]
    cmp w14, #TOK_LPAREN
    b.eq .Lspas_fail
    b   .Lspas_next_tok
.Lspas_chk_kw:
    cmp w12, #TOK_KW_DEF
    b.lt .Lspas_next_tok
    cmp w12, #TOK_KW_GLOBAL
    b.gt .Lspas_next_tok
    cmp w12, #TOK_KW_NOT
    b.eq .Lspas_next_tok
    cmp w12, #TOK_KW_TRUE
    b.eq .Lspas_next_tok
    cmp w12, #TOK_KW_FALSE
    b.eq .Lspas_next_tok
    b   .Lspas_fail
.Lspas_next_tok:
    add x0, x0, #1
    b   .Lspas_expr
.Lspas_stmt_done:
    add x0, x0, #1                  // consume NEWLINE
    add x11, x11, #1
    b   .Lspas_stmt
.Lspas_end:
    cbz x11, .Lspas_fail
    add x0, x0, #1                  // consume DEDENT
    ret
.Lspas_fail:
    mov x0, #-1
    ret

// ----------------------------------------------------------------------------
// .Lsynth_mux_if_else(w0 = cond_wire): Synthesize branchless OP_MUX gates!
// ----------------------------------------------------------------------------
.Lsynth_mux_if_else:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov w19, w0                     // cond_wire

    // Allocate stack snapshot:
    //   [sp+0..127]   = saved_wire[64]  (128B)
    //   [sp+128..191] = saved_dirty[64] (64B)
    //   [sp+192..319] = then_wire[64]   (128B)
    //   [sp+320..383] = then_mod[64]    (64B)
    //   [sp+384..511] = else_wire[64]   (128B)
    //   [sp+512..575] = else_mod[64]    (64B)
    sub sp, sp, #576

    // 1. Snapshot current _s_var_wire and _s_var_dirty; clear then_mod/else_mod
    ADRP_ADDR x1, _s_var_wire
    ADRP_ADDR x2, _s_var_dirty
    mov x3, #0
.Lmux_snap:
    ldrh w4, [x1, x3, lsl #1]
    strh w4, [sp, x3, lsl #1]       // saved_wire[i]
    ldrb w5, [x2, x3]
    add x6, sp, #128
    strb w5, [x6, x3]               // saved_dirty[i]
    add x6, sp, #320
    strb wzr, [x6, x3]              // then_mod[i] = 0
    add x6, sp, #512
    strb wzr, [x6, x3]              // else_mod[i] = 0
    add x3, x3, #1
    cmp x3, #MAX_LOCALS
    b.lt .Lmux_snap

    // 2. Parse `then` suite (clear dirty temporarily to detect touched slots)
    ADRP_ADDR x2, _s_var_dirty
    mov x3, #0
.Lmux_clr_d1:
    strb wzr, [x2, x3]
    add x3, x3, #1
    cmp x3, #MAX_LOCALS
    b.lt .Lmux_clr_d1

    bl  .Lparse_suite

    // Record `then` results and restore pre-branch wires
    ADRP_ADDR x1, _s_var_wire
    ADRP_ADDR x2, _s_var_dirty
    mov x3, #0
.Lmux_rec_then:
    ldrh w4, [x1, x3, lsl #1]
    add x6, sp, #192
    strh w4, [x6, x3, lsl #1]       // then_wire[i]
    ldrb w5, [x2, x3]
    add x6, sp, #320
    strb w5, [x6, x3]               // then_mod[i]
    // Restore saved_wire[i] & clear dirty
    ldrh w4, [sp, x3, lsl #1]
    strh w4, [x1, x3, lsl #1]
    strb wzr, [x2, x3]
    add x3, x3, #1
    cmp x3, #MAX_LOCALS
    b.lt .Lmux_rec_then

    // 3. Consume `else:` and parse `else` suite
    mov x0, #TOK_KW_ELSE
    bl  .Lexpect
    mov x0, #TOK_COLON
    bl  .Lexpect
    bl  .Lparse_suite

    // Record `else` results and restore pre-branch wires & dirty
    ADRP_ADDR x1, _s_var_wire
    ADRP_ADDR x2, _s_var_dirty
    mov x3, #0
.Lmux_rec_else:
    ldrh w4, [x1, x3, lsl #1]
    add x6, sp, #384
    strh w4, [x6, x3, lsl #1]       // else_wire[i]
    ldrb w5, [x2, x3]
    add x6, sp, #512
    strb w5, [x6, x3]               // else_mod[i]
    // Restore saved_wire and saved_dirty
    ldrh w4, [sp, x3, lsl #1]
    strh w4, [x1, x3, lsl #1]
    add x6, sp, #128
    ldrb w5, [x6, x3]
    strb w5, [x2, x3]
    add x3, x3, #1
    cmp x3, #MAX_LOCALS
    b.lt .Lmux_rec_else

    // 4. For every slot touched in `then` OR `else`, emit OP_MUX(w_then, w_else, cond)!
    ADRP_ADDR x0, _s_num_locals
    ldr x20, [x0]
    mov x21, #0                     // slot i
.Lmux_emit_loop:
    cmp x21, x20
    b.ge .Lmux_done
    add x6, sp, #320
    ldrb w22, [x6, x21]             // then_mod[i]
    add x6, sp, #512
    ldrb w23, [x6, x21]             // else_mod[i]
    orr w24, w22, w23
    cbz w24, .Lmux_next

    // w_then
    cbz w22, .Lmux_need_pre_t
    add x6, sp, #192
    ldrh w22, [x6, x21, lsl #1]
    b   .Lmux_get_e
.Lmux_need_pre_t:
    mov x0, x21
    bl  .Lread_var
    mov w22, w0

.Lmux_get_e:
    cbz w23, .Lmux_need_pre_e
    add x6, sp, #384
    ldrh w23, [x6, x21, lsl #1]
    b   .Lmux_emit_gate
.Lmux_need_pre_e:
    mov x0, x21
    bl  .Lread_var
    mov w23, w0

.Lmux_emit_gate:
    // Propagate float promotion if either arm is float
    mov w0, w22
    bl  .Lis_float_wire
    mov w9, w0
    mov w0, w23
    bl  .Lis_float_wire
    orr w9, w9, w0
    mov x1, #FLAG_PURE
    cbz w9, .Lmux_emit_go
    mov w0, w22
    bl  .Lpromote_to_float
    mov w22, w0
    mov w0, w23
    bl  .Lpromote_to_float
    mov w23, w0
    orr x1, x1, #FLAG_FLOAT
.Lmux_emit_go:
    // Emit OP_MUX(in0=w_then, in1=w_else, in2=w_cond)
    mov x0, #OP_MUX
    mov x2, #0
    mov w3, w22
    mov w4, w23
    mov w5, w19
    mov x6, #0
    bl  .Lemit_node
    mov x1, x0
    mov x0, x21
    bl  .Lwrite_var

    // Telemetry: increment _g_stat_mux_gates
    ADRP_ADDR x1, _g_stat_mux_gates
    ldr x2, [x1]
    add x2, x2, #1
    str x2, [x1]

.Lmux_next:
    add x21, x21, #1
    b   .Lmux_emit_loop

.Lmux_done:
    add sp, sp, #576
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ----------------------------------------------------------------------------
// .Lparse_while: Clocked Flip-Flop Feedback Loop
// ----------------------------------------------------------------------------
.Lparse_while:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    bl  .Ladvance                   // consume 'while'
    bl  .Lflush_dirty_vars
    bl  .Linvalidate_wires

    bl  .Lnew_label
    mov w19, w0                     // L_head
    bl  .Lnew_label
    mov w20, w0                     // L_end

    // Emit L_head
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w19
    bl  .Lemit_node

    bl  .Lparse_expr                // cond wire
    mov w21, w0
    mov x0, #TOK_COLON
    bl  .Lexpect

    mov x0, #OP_BRZ
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w20
    bl  .Lemit_node

    // Push loop labels (cont=L_head, break=L_end)
    ADRP_ADDR x1, _s_loop_depth
    ldr x2, [x1]
    ADRP_ADDR x3, _s_loop_cont
    str w19, [x3, x2, lsl #2]
    ADRP_ADDR x3, _s_loop_break
    str w20, [x3, x2, lsl #2]
    add x2, x2, #1
    str x2, [x1]

    bl  .Lparse_suite
    bl  .Lflush_dirty_vars

    // Back-edge jump to L_head
    mov x0, #OP_JMP
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w19
    bl  .Lemit_node

    // Emit L_end
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w20
    bl  .Lemit_node

    // Pop loop depth
    ADRP_ADDR x1, _s_loop_depth
    ldr x2, [x1]
    sub x2, x2, #1
    str x2, [x1]

    bl  .Linvalidate_wires

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ----------------------------------------------------------------------------
// .Lparse_for: `for i in range(n | a, b | a, b, step):`
// Proves FLAG_NONNEG for standard positive range loops (enables 1-insn BRAM!)
// ----------------------------------------------------------------------------
.Lparse_for:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    bl  .Ladvance                   // consume 'for'
    mov x0, #TOK_IDENT
    bl  .Lexpect
    // Note: .Lexpect consumed ident; grab previous token for loop var name
    ADRP_ADDR x1, _s_pos
    ldr x1, [x1]
    sub x1, x1, #1
    ADRP_ADDR x2, _g_tokens
    add x2, x2, x1, lsl #4
    ldr x0, [x2, #TOK_OFF_VAL]
    ldrh w1, [x2, #TOK_OFF_LEN]
    bl  .Llookup_or_add_local
    mov x19, x0                     // x19 = loop var slot

    mov x0, #TOK_KW_IN
    bl  .Lexpect
    mov x0, #TOK_IDENT              // 'range'
    bl  .Lexpect
    mov x0, #TOK_LPAREN
    bl  .Lexpect

    // Parse 1..3 range args onto stack [sp-32]: arg0, arg1, arg2
    sub sp, sp, #32
    bl  .Lparse_expr
    str x0, [sp, #0]
    mov x20, #1                     // nargs = 1
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lfor_args_done
    bl  .Ladvance
    bl  .Lparse_expr
    str x0, [sp, #8]
    mov x20, #2
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lfor_args_done
    bl  .Ladvance
    bl  .Lparse_expr
    str x0, [sp, #16]
    mov x20, #3
.Lfor_args_done:
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #TOK_COLON
    bl  .Lexpect

    // Resolve w_start (x21), w_stop (x22), step_is_const (x23: 1=pos, -1=neg, 0=dyn), step_val_or_slot (x24)
    cmp x20, #1
    b.ne .Lfor_2args
    mov x0, #0
    mov x1, #0
    bl  .Lemit_const
    mov x21, x0                     // start = 0
    ldr x22, [sp, #0]               // stop = arg0
    mov x23, #1                     // pos const step
    mov x24, #1                     // step = 1
    b   .Lfor_setup
.Lfor_2args:
    cmp x20, #2
    b.ne .Lfor_3args
    ldr x21, [sp, #0]               // start = arg0
    ldr x22, [sp, #8]               // stop = arg1
    mov x23, #1
    mov x24, #1
    b   .Lfor_setup
.Lfor_3args:
    ldr x21, [sp, #0]               // start
    ldr x22, [sp, #8]               // stop
    ldr x25, [sp, #16]              // step wire
    // Check if step wire is OP_CONST
    ADRP_ADDR x1, _g_nodes
    add x1, x1, x25, lsl #4
    ldrb w2, [x1, #NODE_OFF_OP]
    cmp w2, #OP_CONST
    b.ne .Lfor_dyn_step
    ldr w3, [x1, #NODE_OFF_IMM]
    ADRP_ADDR x4, _g_const_pool
    ldr x24, [x4, x3, lsl #3]       // const step value
    cmp x24, #0
    b.gt .Lfor_pos_step
    mov x23, #-1
    b   .Lfor_setup
.Lfor_pos_step:
    mov x23, #1
    b   .Lfor_setup
.Lfor_dyn_step:
    mov x23, #0
    bl  .Lalloc_temp_slot
    mov x24, x0                     // slot_step
    mov x1, x25
    bl  .Lwrite_var

.Lfor_setup:
    add sp, sp, #32

    // Determine if start is nonneg AND step > 0 -> pin FLAG_NONNEG on loop var!
    mov x25, #0                     // is_pinned_nonneg = 0
    cmp x23, #1
    b.ne .Lfor_init_slots
    ADRP_ADDR x1, _g_nodes
    add x1, x1, x21, lsl #4
    ldrb w2, [x1, #NODE_OFF_FLAGS]
    tst w2, #FLAG_NONNEG
    b.eq .Lfor_init_slots
    mov x25, #1

.Lfor_init_slots:
    // Allocate temp Flip-Flop for stop bound
    bl  .Lalloc_temp_slot
    mov x26, x0                     // slot_stop
    mov x1, x22
    bl  .Lwrite_var
    // Initialize loop var = start
    mov x0, x19
    mov x1, x21
    bl  .Lwrite_var

    bl  .Lflush_dirty_vars
    bl  .Linvalidate_wires

    // Pin nonneg flag if proven
    cbz x25, .Lfor_labels
    ADRP_ADDR x1, _s_pinned_nonneg
    ldrb w2, [x1, x19]
    add w2, w2, #1
    strb w2, [x1, x19]

.Lfor_labels:
    // Reuse x21 = L_head, x22 = L_step, push L_end on stack
    bl  .Lnew_label
    mov w21, w0                     // L_head
    bl  .Lnew_label
    mov w22, w0                     // L_step
    bl  .Lnew_label
    stp x0, x25, [sp, #-16]!        // [sp+0] = L_end, [sp+8] = is_pinned_nonneg

    // Emit L_head
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node

    // Emit loop condition check
    mov x0, x19
    bl  .Lread_var
    mov w25, w0                     // w_i
    mov x0, x26
    bl  .Lread_var
    mov w4, w0                      // w_stop

    cmp x23, #1
    b.eq .Lfor_cmp_lt
    cmp x23, #-1
    b.eq .Lfor_cmp_gt

    // Dynamic step: MUX(i < stop, i > stop, step > 0)
    stp x25, x4, [sp, #-16]!
    mov x0, #OP_CMP
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #CC_LT
    mov w3, w25
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w9, w0                      // w_lt
    ldp x25, x4, [sp], #16
    stp x9, xzr, [sp, #-16]!
    mov x0, #OP_CMP
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #CC_GT
    mov w3, w25
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w10, w0                     // w_gt
    stp x10, xzr, [sp, #-16]!
    mov x0, x24
    bl  .Lread_var                  // w_step
    mov w25, w0
    mov x0, #0
    mov x1, #0
    bl  .Lemit_const                // w_0
    mov w4, w0
    mov x0, #OP_CMP
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #CC_GT
    mov w3, w25
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w5, w0                      // cond = step > 0
    ldp x4, xzr, [sp], #16          // in1 = w_gt
    ldp x3, xzr, [sp], #16          // in0 = w_lt
    mov x0, #OP_MUX
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #0
    mov x6, #0
    bl  .Lemit_node
    b   .Lfor_brz

.Lfor_cmp_lt:
    mov x0, #OP_CMP
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #CC_LT
    mov w3, w25
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lfor_brz

.Lfor_cmp_gt:
    mov x0, #OP_CMP
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #CC_GT
    mov w3, w25
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node

.Lfor_brz:
    mov w3, w0                      // cond wire
    ldr x6, [sp, #0]                // L_end
    mov x0, #OP_BRZ
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    bl  .Lemit_node

    // Push loop labels (cont=L_step, break=L_end)
    ADRP_ADDR x1, _s_loop_depth
    ldr x2, [x1]
    ADRP_ADDR x3, _s_loop_cont
    str w22, [x3, x2, lsl #2]
    ldr w4, [sp, #0]                // L_end
    ADRP_ADDR x3, _s_loop_break
    str w4, [x3, x2, lsl #2]
    add x2, x2, #1
    str x2, [x1]

    // Parse loop body
    bl  .Lparse_suite
    bl  .Lflush_dirty_vars

    // Emit L_step
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w22
    bl  .Lemit_node
    bl  .Linvalidate_wires

    // i = i + step
    mov x0, x19
    bl  .Lread_var
    mov w25, w0
    cbz x23, .Lfor_read_dyn_step
    mov x0, x24
    mov x1, #0
    bl  .Lemit_const
    b   .Lfor_add_step
.Lfor_read_dyn_step:
    mov x0, x24
    bl  .Lread_var
.Lfor_add_step:
    mov w4, w0
    mov x0, #OP_ADD
    mov x1, #FLAG_PURE
    mov x2, #0
    mov w3, w25
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov x1, x0
    mov x0, x19
    bl  .Lwrite_var
    bl  .Lflush_dirty_vars

    // Jump back to L_head
    mov x0, #OP_JMP
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node

    // Emit L_end
    ldp x6, x25, [sp], #16          // x6 = L_end, x25 = is_pinned_nonneg
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    bl  .Lemit_node

    // Pop loop depth & unpin nonneg
    ADRP_ADDR x1, _s_loop_depth
    ldr x2, [x1]
    sub x2, x2, #1
    str x2, [x1]

    cbz x25, .Lfor_end
    ADRP_ADDR x1, _s_pinned_nonneg
    ldrb w2, [x1, x19]
    sub w2, w2, #1
    strb w2, [x1, x19]

.Lfor_end:
    bl  .Linvalidate_wires

    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Expression Parsing (Full Python Precedence)
// ============================================================================

// .Lparse_expr: or_expr [ 'if' or_expr 'else' expr ]
.Lparse_expr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    bl  .Lparse_or
    mov w19, w0                     // true_val wire

    bl  .Lpeek_kind
    cmp w0, #TOK_KW_IF
    b.ne .Lpe_ret_orig

    bl  .Ladvance                   // consume 'if'
    bl  .Lparse_or
    mov w20, w0                     // cond wire
    mov x0, #TOK_KW_ELSE
    bl  .Lexpect

    // Check if `else` expression is pure (no calls/arrays) -> branchless OP_MUX!
    // Otherwise emit short-circuit control flow (safe for recursive ternaries!)
    ADRP_ADDR x1, _s_pos
    ldr x0, [x1]
    bl  .Lis_simple_pure_expr
    cbz x0, .Lpe_branch_ternary

    bl  .Lparse_expr
    mov w21, w0                     // false_val
    // Float promotion if either arm is float
    mov w0, w19
    bl  .Lis_float_wire
    mov w22, w0
    mov w0, w21
    bl  .Lis_float_wire
    orr w22, w22, w0
    mov x1, #FLAG_PURE
    cbz w22, .Lpe_mux_emit
    mov w0, w19
    bl  .Lpromote_to_float
    mov w19, w0
    mov w0, w21
    bl  .Lpromote_to_float
    mov w21, w0
    orr x1, x1, #FLAG_FLOAT
.Lpe_mux_emit:
    mov x0, #OP_MUX
    mov x2, #0
    mov w3, w19                     // true_val
    mov w4, w21                     // false_val
    mov w5, w20                     // cond
    mov x6, #0
    bl  .Lemit_node
    ADRP_ADDR x1, _g_stat_mux_gates
    ldr x2, [x1]
    add x2, x2, #1
    str x2, [x1]
    b   .Lpe_done

.Lpe_branch_ternary:
    // Short-circuit ternary via temp Flip-Flop
    bl  .Lalloc_temp_slot
    mov x21, x0
    mov x1, x19
    bl  .Lwrite_var
    bl  .Lflush_dirty_vars
    bl  .Lnew_label
    mov w22, w0                     // L_done
    mov x0, #OP_BRNZ
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w20
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w22
    bl  .Lemit_node
    bl  .Linvalidate_wires
    bl  .Lparse_expr
    mov x1, x0
    mov x0, x21
    bl  .Lwrite_var
    bl  .Lflush_dirty_vars
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w22
    bl  .Lemit_node
    bl  .Linvalidate_wires
    mov x0, x21
    bl  .Lread_var
    b   .Lpe_done

.Lpe_ret_orig:
    mov w0, w19

.Lpe_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// Quick check if expression starting at tok idx x0 has no calls/subscripts before NL/RPAREN/COMMA
.Lis_simple_pure_expr:
    ADRP_ADDR x9, _g_tokens
    ADRP_ADDR x10, _g_tok_count
    ldr x10, [x10]
    mov x11, #0                     // paren depth
.Lisp_loop:
    cmp x0, x10
    b.ge .Lisp_yes
    add x15, x9, x0, lsl #4
    ldrh w12, [x15]
    cmp w12, #TOK_NEWLINE
    b.eq .Lisp_yes
    cmp w12, #TOK_EOF
    b.eq .Lisp_yes
    cmp w12, #TOK_COLON
    b.eq .Lisp_yes
    cmp w12, #TOK_LBRACK
    b.eq .Lisp_no
    cmp w12, #TOK_LPAREN
    b.ne .Lisp_rp
    add x11, x11, #1
    b   .Lisp_next
.Lisp_rp:
    cmp w12, #TOK_RPAREN
    b.ne .Lisp_comma
    cbz x11, .Lisp_yes
    sub x11, x11, #1
    b   .Lisp_next
.Lisp_comma:
    cmp w12, #TOK_COMMA
    b.ne .Lisp_id
    cbz x11, .Lisp_yes
    b   .Lisp_next
.Lisp_id:
    cmp w12, #TOK_IDENT
    b.ne .Lisp_next
    add x13, x0, #1
    cmp x13, x10
    b.ge .Lisp_yes
    add x15, x9, x13, lsl #4
    ldrh w14, [x15]
    cmp w14, #TOK_LPAREN
    b.eq .Lisp_no
.Lisp_next:
    add x0, x0, #1
    b   .Lisp_loop
.Lisp_yes:
    mov x0, #1
    ret
.Lisp_no:
    mov x0, #0
    ret

// Short-circuit `or`
.Lparse_or:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    bl  .Lparse_and
    mov w19, w0
.Lpor_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_KW_OR
    b.ne .Lpor_done
    bl  .Ladvance
    bl  .Lalloc_temp_slot
    mov x20, x0
    mov x1, x19
    bl  .Lwrite_var
    bl  .Lflush_dirty_vars
    bl  .Lnew_label
    mov w21, w0
    mov x0, #OP_BRNZ
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w19
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    bl  .Linvalidate_wires
    bl  .Lparse_and
    mov x1, x0
    mov x0, x20
    bl  .Lwrite_var
    bl  .Lflush_dirty_vars
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    bl  .Linvalidate_wires
    mov x0, x20
    bl  .Lread_var
    mov w19, w0
    b   .Lpor_loop
.Lpor_done:
    mov w0, w19
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// Short-circuit `and`
.Lparse_and:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    bl  .Lparse_not
    mov w19, w0
.Lpand_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_KW_AND
    b.ne .Lpand_done
    bl  .Ladvance
    bl  .Lalloc_temp_slot
    mov x20, x0
    mov x1, x19
    bl  .Lwrite_var
    bl  .Lflush_dirty_vars
    bl  .Lnew_label
    mov w21, w0
    mov x0, #OP_BRZ
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w19
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    bl  .Linvalidate_wires
    bl  .Lparse_not
    mov x1, x0
    mov x0, x20
    bl  .Lwrite_var
    bl  .Lflush_dirty_vars
    mov x0, #OP_LABEL
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    bl  .Linvalidate_wires
    mov x0, x20
    bl  .Lread_var
    mov w19, w0
    b   .Lpand_loop
.Lpand_done:
    mov w0, w19
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.Lparse_not:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl  .Lpeek_kind
    cmp w0, #TOK_KW_NOT
    b.ne .Lpnot_cmp
    bl  .Ladvance
    bl  .Lparse_not
    mov w3, w0
    mov x0, #OP_LNOT
    mov x1, #(FLAG_PURE | FLAG_BOOL | FLAG_NONNEG)
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    ldp x29, x30, [sp], #16
    ret
.Lpnot_cmp:
    bl  .Lparse_cmp
    ldp x29, x30, [sp], #16
    ret

// Comparison (supports chained comparisons: a < b < c -> (a < b) & (b < c))
.Lparse_cmp:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    bl  .Lparse_bitor
    mov w19, w0                     // prev operand
    mov w21, #WIRE_NONE             // accumulated bool result

.Lpcmp_loop:
    bl  .Lpeek_kind
    mov x20, #CC_EQ
    cmp w0, #TOK_EQ
    b.eq .Lpcmp_do
    mov x20, #CC_NE
    cmp w0, #TOK_NE
    b.eq .Lpcmp_do
    mov x20, #CC_LT
    cmp w0, #TOK_LT
    b.eq .Lpcmp_do
    mov x20, #CC_LE
    cmp w0, #TOK_LE
    b.eq .Lpcmp_do
    mov x20, #CC_GT
    cmp w0, #TOK_GT
    b.eq .Lpcmp_do
    mov x20, #CC_GE
    cmp w0, #TOK_GE
    b.ne .Lpcmp_done
.Lpcmp_do:
    bl  .Ladvance
    bl  .Lparse_bitor
    mov w22, w0                     // rhs
    // Check if either operand is float -> OP_FCMP with float CCs!
    mov w0, w19
    bl  .Lis_float_wire
    mov w9, w0
    mov w0, w22
    bl  .Lis_float_wire
    orr w9, w9, w0
    cbz w9, .Lpcmp_int

    mov w0, w19
    bl  .Lpromote_to_float
    mov w19, w0
    mov w0, w22
    bl  .Lpromote_to_float
    mov w22, w0
    // Remap signed CC_LT->CC_MI, CC_LE->CC_LS for IEEE-754 fcmp
    mov x2, x20
    cmp x2, #CC_LT
    b.ne .Lpcmp_f_le
    mov x2, #CC_MI
    b   .Lpcmp_f_emit
.Lpcmp_f_le:
    cmp x2, #CC_LE
    b.ne .Lpcmp_f_emit
    mov x2, #CC_LS
.Lpcmp_f_emit:
    mov x0, #OP_FCMP
    b   .Lpcmp_emit

.Lpcmp_int:
    mov x0, #OP_CMP
    mov x2, x20
.Lpcmp_emit:
    mov x1, #(FLAG_PURE | FLAG_BOOL | FLAG_NONNEG)
    mov w3, w19
    mov w4, w22
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    CMP_WIRE_NONE w21
    b.eq .Lpcmp_first
    mov w4, w0
    mov w3, w21
    mov x0, #OP_AND
    mov x1, #(FLAG_PURE | FLAG_BOOL | FLAG_NONNEG)
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
.Lpcmp_first:
    mov w21, w0
    mov w19, w22
    b   .Lpcmp_loop

.Lpcmp_done:
    CMP_WIRE_NONE w21
    csel w0, w19, w21, eq
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.Lparse_bitor:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl  .Lparse_bitxor
    mov w19, w0
.Lpbo_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_PIPE
    b.ne .Lpbo_done
    bl  .Ladvance
    bl  .Lparse_bitxor
    mov w4, w0
    mov w3, w19
    mov x0, #OP_OR
    mov x1, #FLAG_PURE
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w19, w0
    b   .Lpbo_loop
.Lpbo_done:
    mov w0, w19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.Lparse_bitxor:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl  .Lparse_bitand
    mov w19, w0
.Lpbx_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_CARET
    b.ne .Lpbx_done
    bl  .Ladvance
    bl  .Lparse_bitand
    mov w4, w0
    mov w3, w19
    mov x0, #OP_XOR
    mov x1, #FLAG_PURE
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w19, w0
    b   .Lpbx_loop
.Lpbx_done:
    mov w0, w19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.Lparse_bitand:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl  .Lparse_shift
    mov w19, w0
.Lpba_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_AMP
    b.ne .Lpba_done
    bl  .Ladvance
    bl  .Lparse_shift
    mov w4, w0
    mov w3, w19
    mov x0, #OP_AND
    mov x1, #FLAG_PURE
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w19, w0
    b   .Lpba_loop
.Lpba_done:
    mov w0, w19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.Lparse_shift:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl  .Lparse_add
    mov w19, w0
.Lpsh_loop:
    bl  .Lpeek_kind
    mov x20, #OP_SHL
    cmp w0, #TOK_LSHIFT
    b.eq .Lpsh_do
    mov x20, #OP_SHR
    cmp w0, #TOK_RSHIFT
    b.ne .Lpsh_done
.Lpsh_do:
    bl  .Ladvance
    bl  .Lparse_add
    mov w4, w0
    mov w3, w19
    mov x0, x20
    mov x1, #FLAG_PURE
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w19, w0
    b   .Lpsh_loop
.Lpsh_done:
    mov w0, w19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.Lparse_add:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl  .Lparse_mul
    mov w19, w0
.Lpadd_loop:
    bl  .Lpeek_kind
    mov x20, #OP_ADD
    cmp w0, #TOK_PLUS
    b.eq .Lpadd_do
    mov x20, #OP_SUB
    cmp w0, #TOK_MINUS
    b.ne .Lpadd_done
.Lpadd_do:
    bl  .Ladvance
    bl  .Lparse_mul
    stp x0, xzr, [sp, #-16]!        // save rhs
    mov w0, w19
    bl  .Lis_float_wire
    mov w9, w0
    ldr x0, [sp]
    bl  .Lis_float_wire
    orr w9, w9, w0
    cbz w9, .Lpadd_int
    mov w0, w19
    bl  .Lpromote_to_float
    mov w19, w0
    ldr x0, [sp]
    bl  .Lpromote_to_float
    mov w4, w0
    add sp, sp, #16
    mov w3, w19
    cmp x20, #OP_ADD
    mov x0, #OP_FADD
    mov x1, #OP_FSUB
    csel x0, x0, x1, eq
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
    b   .Lpadd_emit
.Lpadd_int:
    ldp x4, xzr, [sp], #16
    mov w3, w19
    mov x0, x20
    mov x1, #FLAG_PURE
.Lpadd_emit:
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w19, w0
    b   .Lpadd_loop
.Lpadd_done:
    mov w0, w19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.Lparse_mul:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl  .Lparse_unary
    mov w19, w0
.Lpmul_loop:
    bl  .Lpeek_kind
    mov x20, #OP_MUL
    cmp w0, #TOK_STAR
    b.eq .Lpmul_do
    mov x20, #OP_DIV
    cmp w0, #TOK_FLOORDIV
    b.eq .Lpmul_do
    mov x20, #OP_FDIV
    cmp w0, #TOK_SLASH
    b.eq .Lpmul_do
    mov x20, #OP_MOD
    cmp w0, #TOK_PERCENT
    b.ne .Lpmul_done
.Lpmul_do:
    bl  .Ladvance
    bl  .Lparse_unary
    stp x0, xzr, [sp, #-16]!        // save rhs
    cmp x20, #OP_FDIV
    b.eq .Lpmul_flt
    cmp x20, #OP_MUL
    b.ne .Lpmul_int
    mov w0, w19
    bl  .Lis_float_wire
    mov w9, w0
    ldr x0, [sp]
    bl  .Lis_float_wire
    orr w9, w9, w0
    cbz w9, .Lpmul_int
    mov x20, #OP_FMUL
.Lpmul_flt:
    mov w0, w19
    bl  .Lpromote_to_float
    mov w19, w0
    ldr x0, [sp]
    bl  .Lpromote_to_float
    mov w4, w0
    add sp, sp, #16
    mov w3, w19
    mov x0, x20
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
    b   .Lpmul_emit
.Lpmul_int:
    ldp x4, xzr, [sp], #16
    mov w3, w19
    mov x0, x20
    mov x1, #FLAG_PURE
.Lpmul_emit:
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w19, w0
    b   .Lpmul_loop
.Lpmul_done:
    mov w0, w19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.Lparse_unary:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl  .Lpeek_kind
    cmp w0, #TOK_MINUS
    b.ne .Lpun_plus
    bl  .Ladvance
    bl  .Lparse_unary
    mov w3, w0
    // Constant-fold negative literal directly (both int64 and IEEE-754 f64!)
    ADRP_ADDR x1, _g_nodes
    add x1, x1, w3, uxtw #4
    ldrb w2, [x1, #NODE_OFF_OP]
    ldrb w6, [x1, #NODE_OFF_FLAGS]
    cmp w2, #OP_CONST
    b.ne .Lpun_emit_neg
    ldr w4, [x1, #NODE_OFF_IMM]
    ADRP_ADDR x5, _g_const_pool
    ldr x0, [x5, x4, lsl #3]
    tst w6, #FLAG_FLOAT
    b.ne .Lpun_neg_flt_c
    neg x0, x0
    mov x1, #0
    bl  .Lemit_const
    ldp x29, x30, [sp], #16
    ret
.Lpun_neg_flt_c:
    mov x7, #1
    lsl x7, x7, #63
    eor x0, x0, x7                  // flip IEEE-754 sign bit!
    mov x1, #FLAG_FLOAT
    bl  .Lemit_const
    ldp x29, x30, [sp], #16
    ret
.Lpun_emit_neg:
    tst w6, #FLAG_FLOAT
    b.ne .Lpun_fneg
    mov x0, #OP_NEG
    mov x1, #FLAG_PURE
    b   .Lpun_neg_go
.Lpun_fneg:
    mov x0, #OP_FNEG
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
.Lpun_neg_go:
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    ldp x29, x30, [sp], #16
    ret
.Lpun_plus:
    cmp w0, #TOK_PLUS
    b.ne .Lpun_tilde
    bl  .Ladvance
    bl  .Lparse_unary
    ldp x29, x30, [sp], #16
    ret
.Lpun_tilde:
    cmp w0, #TOK_TILDE
    b.ne .Lpun_post
    bl  .Ladvance
    bl  .Lparse_unary
    mov w3, w0
    mov x0, #OP_BITNOT
    mov x1, #FLAG_PURE
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    ldp x29, x30, [sp], #16
    ret
.Lpun_post:
    bl  .Lparse_postfix
    ldp x29, x30, [sp], #16
    ret

// Postfix subscript: primary ( '[' expr ']' )*
.Lparse_postfix:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADRP_ADDR x0, _s_last_id_eflt
    str xzr, [x0]
    ADRP_ADDR x0, _s_last_id_ptr
    str xzr, [x0]
    bl  .Lparse_primary
    mov w19, w0
    ADRP_ADDR x0, _s_last_id_eflt
    ldr x21, [x0]                   // 1 if array elements are float
    ADRP_ADDR x0, _s_last_id_ptr
    ldr x22, [x0]                   // 1 if raw external C/NumPy pointer
.Lpp_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_LBRACK
    b.ne .Lpp_done
    bl  .Ladvance
    bl  .Lparse_expr
    mov w20, w0                     // idx wire
    mov x0, #TOK_RBRACK
    bl  .Lexpect
    // Check FLAG_NONNEG on idx (or raw ptr -> aux = 3)
    ADRP_ADDR x1, _g_nodes
    add x1, x1, w20, uxtw #4
    ldrb w2, [x1, #NODE_OFF_FLAGS]
    tst w2, #FLAG_NONNEG
    cset w2, ne                     // aux = 1 -> 1-insn BRAM read!
    cbz x22, .Lpp_mk_ld
    mov w2, #3                      // raw C/NumPy ptr: direct access, no [-8] header
.Lpp_mk_ld:
    mov x0, #OP_BRAM_LD
    mov x1, #FLAG_LIVE              // keep loads ordered wrt stores
    cbz x21, .Lpp_emit_ld
    orr x1, x1, #FLAG_FLOAT
.Lpp_emit_ld:
    mov w3, w19                     // in0 = arr
    mov w4, w20                     // in1 = idx
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w19, w0
    mov x21, #0
    mov x22, #0
    b   .Lpp_loop
.Lpp_done:
    mov w0, w19
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// Primary: INT, True, False, (expr), [list] / [v]*N, builtin/user call, ident
.Lparse_primary:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    bl  .Lpeek_kind
    cmp w0, #TOK_INT
    b.ne .Lprim_float
    bl  .Ladvance
    ldr x0, [x0, #TOK_OFF_VAL]
    mov x1, #0
    bl  .Lemit_const
    b   .Lprim_done

.Lprim_float:
    cmp w0, #TOK_FLOAT
    b.ne .Lprim_true
    bl  .Ladvance
    ldr x0, [x0, #TOK_OFF_VAL]      // IEEE-754 f64 raw bits
    mov x1, #FLAG_FLOAT
    bl  .Lemit_const
    b   .Lprim_done

.Lprim_true:
    cmp w0, #TOK_KW_TRUE
    b.ne .Lprim_false
    bl  .Ladvance
    mov x0, #1
    mov x1, #FLAG_BOOL
    bl  .Lemit_const
    b   .Lprim_done

.Lprim_false:
    cmp w0, #TOK_KW_FALSE
    b.ne .Lprim_lparen
    bl  .Ladvance
    mov x0, #0
    mov x1, #FLAG_BOOL
    bl  .Lemit_const
    b   .Lprim_done

.Lprim_lparen:
    cmp w0, #TOK_LPAREN
    b.ne .Lprim_list
    bl  .Ladvance
    bl  .Lparse_expr
    mov w19, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov w0, w19
    b   .Lprim_done

.Lprim_list:
    cmp w0, #TOK_LBRACK
    b.ne .Lprim_ident
    bl  .Ladvance                   // consume '['
    bl  .Lpeek_kind
    cmp w0, #TOK_RBRACK
    b.ne .Llist_nonempty
    bl  .Ladvance                   // empty list []
    mov x0, #0
    mov x1, #0
    bl  .Lemit_const
    mov w3, w0
    mov x0, #OP_BRAM_ALLOC
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w4, w3
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Llist_nonempty:
    // Collect up to 64 literal elements on stack [sp-512] (with explicit bounds check!)
    sub sp, sp, #512
    mov x19, #0                     // count = 0
.Llist_el_loop:
    cmp x19, #64
    b.ge .Llist_too_big
    bl  .Lparse_expr
    str x0, [sp, x19, lsl #3]
    add x19, x19, #1
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Llist_el_done
    bl  .Ladvance
    bl  .Lpeek_kind
    cmp w0, #TOK_RBRACK
    b.ne .Llist_el_loop
.Llist_el_done:
    mov x0, #TOK_RBRACK
    bl  .Lexpect

    // Track whether first element is float (propagates to BRAM elem_is_float!)
    ldr x0, [sp, #0]
    bl  .Lis_float_wire
    ADRP_ADDR x1, _s_last_arr_flt
    str x0, [x1]

    // Check `[val] * N` BRAM bank allocation pattern!
    cmp x19, #1
    b.ne .Llist_literal_alloc
    bl  .Lpeek_kind
    cmp w0, #TOK_STAR
    b.ne .Llist_literal_alloc
    bl  .Ladvance                   // consume '*'
    bl  .Lparse_unary               // count wire in w0
    mov w3, w0                      // in0 = count
    ldr x4, [sp, #0]                // in1 = init_val
    add sp, sp, #512
    mov x0, #OP_BRAM_ALLOC
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done
.Llist_too_big:
    ADRP_ADDR x0, _str_err_list_lit
    bl  _rt_die

.Llist_literal_alloc:
    // Allocate BRAM of size x19 initialized to 0, then store each element
    mov x0, x19
    mov x1, #0
    bl  .Lemit_const
    mov w20, w0                     // w_count
    mov x0, #0
    mov x1, #0
    bl  .Lemit_const
    mov w4, w0                      // w_zero
    mov x0, #OP_BRAM_ALLOC
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w20
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w21, w0                     // w_arr

    mov x22, #0
.Llist_st_loop:
    cmp x22, x19
    b.ge .Llist_lit_done
    mov x0, x22
    mov x1, #0
    bl  .Lemit_const
    mov w4, w0                      // idx = const(i)
    ldr x5, [sp, x22, lsl #3]       // val
    mov x0, #OP_BRAM_ST
    mov x1, #FLAG_LIVE
    mov x2, #1                      // aux=1 (nonneg constant idx!)
    mov w3, w21                     // arr
    mov x6, #0
    bl  .Lemit_node
    add x22, x22, #1
    b   .Llist_st_loop
.Llist_lit_done:
    add sp, sp, #512
    mov w0, w21
    b   .Lprim_done

.Lprim_ident:
    cmp w0, #TOK_IDENT
    b.ne .Lprim_err
    bl  .Ladvance                   // ident token
    ldr x19, [x0, #TOK_OFF_VAL]     // name_ptr
    ldrh w20, [x0, #TOK_OFF_LEN]    // name_len

    bl  .Lpeek_kind
    cmp w0, #TOK_LPAREN
    b.eq .Lprim_call

    // Variable read (unified local + module-global!)
    mov x0, x19
    mov x1, x20
    bl  .Lread_ident                // w0 = wire, w1 = elem_is_float
    ADRP_ADDR x2, _s_last_id_eflt
    str x1, [x2]
    b   .Lprim_done

.Lprim_call:
    bl  .Ladvance                   // consume '('

    // Check built-in `abs(x)` (int or float!)
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_abs
    mov x3, #3
    bl  _rt_streq
    cbz x0, .Lcall_chk_len
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov w0, w21
    bl  .Lis_float_wire
    cbnz w0, .Lcall_fabs
    mov x0, #OP_ABS
    mov x1, #(FLAG_PURE | FLAG_NONNEG)
    b   .Lcall_abs_emit
.Lcall_fabs:
    mov x0, #OP_FABS
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
.Lcall_abs_emit:
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_len:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_len
    mov x3, #3
    bl  _rt_streq
    cbz x0, .Lcall_chk_min
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_BRAM_LEN
    mov x1, #(FLAG_PURE | FLAG_NONNEG)
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_min:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_min
    mov x3, #3
    bl  _rt_streq
    cbz x0, .Lcall_chk_max
    bl  .Lparse_expr
    mov w21, w0                     // a
    mov x0, #TOK_COMMA
    bl  .Lexpect
    bl  .Lparse_expr
    mov w22, w0                     // b
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov w0, w21
    bl  .Lis_float_wire
    mov w9, w0
    mov w0, w22
    bl  .Lis_float_wire
    orr w9, w9, w0
    cbnz w9, .Lcall_min_flt
    mov x0, #OP_CMP
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #CC_LT
    mov w3, w21
    mov w4, w22
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w5, w0
    mov x0, #OP_MUX
    mov x1, #FLAG_PURE
    b   .Lcall_minmax_mux
.Lcall_min_flt:
    mov w0, w21
    bl  .Lpromote_to_float
    mov w21, w0
    mov w0, w22
    bl  .Lpromote_to_float
    mov w22, w0
    mov x0, #OP_FCMP
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #CC_MI
    mov w3, w21
    mov w4, w22
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w5, w0
    mov x0, #OP_MUX
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
.Lcall_minmax_mux:
    mov x2, #0
    mov w3, w21
    mov w4, w22
    mov x6, #0
    bl  .Lemit_node
    ADRP_ADDR x1, _g_stat_mux_gates
    ldr x2, [x1]
    add x2, x2, #1
    str x2, [x1]
    b   .Lprim_done

.Lcall_chk_max:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_max
    mov x3, #3
    bl  _rt_streq
    cbz x0, .Lcall_chk_int
    bl  .Lparse_expr
    mov w21, w0                     // a
    mov x0, #TOK_COMMA
    bl  .Lexpect
    bl  .Lparse_expr
    mov w22, w0                     // b
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov w0, w21
    bl  .Lis_float_wire
    mov w9, w0
    mov w0, w22
    bl  .Lis_float_wire
    orr w9, w9, w0
    cbnz w9, .Lcall_max_flt
    mov x0, #OP_CMP
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #CC_GT
    mov w3, w21
    mov w4, w22
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w5, w0
    mov x0, #OP_MUX
    mov x1, #FLAG_PURE
    b   .Lcall_minmax_mux
.Lcall_max_flt:
    mov w0, w21
    bl  .Lpromote_to_float
    mov w21, w0
    mov w0, w22
    bl  .Lpromote_to_float
    mov w22, w0
    mov x0, #OP_FCMP
    mov x1, #(FLAG_PURE | FLAG_BOOL)
    mov x2, #CC_GT
    mov w3, w21
    mov w4, w22
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w5, w0
    mov x0, #OP_MUX
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
    b   .Lcall_minmax_mux

.Lcall_chk_int:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_int
    mov x3, #3
    bl  _rt_streq
    cbz x0, .Lcall_chk_float
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov w0, w21
    bl  .Lis_float_wire
    cbnz w0, .Lcall_ftoi
    mov x0, #OP_COPY
    mov x1, #FLAG_PURE
    b   .Lcall_int_emit
.Lcall_ftoi:
    mov x0, #OP_FTOI
    mov x1, #FLAG_PURE
.Lcall_int_emit:
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_float:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_float
    mov x3, #5
    bl  _rt_streq
    cbz x0, .Lcall_chk_sqrt
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov w0, w21
    bl  .Lpromote_to_float
    b   .Lprim_done

.Lcall_chk_sqrt:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_sqrt
    mov x3, #4
    bl  _rt_streq
    cbz x0, .Lcall_chk_bool
    bl  .Lparse_expr
    bl  .Lpromote_to_float
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_FSQRT
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_bool:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_bool
    mov x3, #4
    bl  _rt_streq
    cbz x0, .Lcall_chk_putchar
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #0
    mov x1, #0
    bl  .Lemit_const
    mov w4, w0
    mov x0, #OP_CMP
    mov x1, #(FLAG_PURE | FLAG_BOOL | FLAG_NONNEG)
    mov x2, #CC_NE
    mov w3, w21
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_putchar:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_putchar
    mov x3, #8
    bl  _rt_streq
    cbz x0, .Lcall_chk_wbytes
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_IO_PUT_CHAR
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_wbytes:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_wbytes
    mov x3, #11
    bl  _rt_streq
    cbz x0, .Lcall_chk_rfile
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_IO_WRITE_BYTES
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_rfile:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_rfile
    mov x3, #9
    bl  _rt_streq
    cbz x0, .Lcall_chk_wfile
    bl  .Lpeek_kind
    cmp w0, #TOK_STR
    b.ne .Lprim_err
    bl  .Ladvance
    ldr w21, [x0, #TOK_OFF_VAL]     // path str_pool offset
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_IO_READ_FILE
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_wfile:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_wfile
    mov x3, #10
    bl  _rt_streq
    cbz x0, .Lcall_chk_rstdin
    bl  .Lpeek_kind
    cmp w0, #TOK_STR
    b.ne .Lprim_err
    bl  .Ladvance
    ldr w21, [x0, #TOK_OFF_VAL]     // path str_pool offset
    mov x0, #TOK_COMMA
    bl  .Lexpect
    bl  .Lparse_expr
    mov w22, w0                     // BRAM array wire
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_IO_WRITE_FILE
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w22
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov w6, w21
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_rstdin:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_rstdin
    mov x3, #10
    bl  _rt_streq
    cbz x0, .Lcall_chk_argc
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_IO_READ_STDIN
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_argc:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_argc
    mov x3, #9
    bl  _rt_streq
    cbz x0, .Lcall_chk_argi
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_IO_ARG_COUNT
    mov x1, #(FLAG_LIVE | FLAG_NONNEG)
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_argi:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_argi
    mov x3, #7
    bl  _rt_streq
    cbz x0, .Lcall_chk_peek8
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_IO_ARG_INT
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_peek8:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_peek8
    mov x3, #5
    bl  _rt_streq
    cbz x0, .Lcall_chk_peek32
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_PEEK8
    mov x1, #(FLAG_LIVE | FLAG_NONNEG)
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_peek32:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_peek32
    mov x3, #6
    bl  _rt_streq
    cbz x0, .Lcall_chk_peek64
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_PEEK32
    mov x1, #(FLAG_LIVE | FLAG_NONNEG)
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_peek64:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_peek64
    mov x3, #6
    bl  _rt_streq
    cbz x0, .Lcall_chk_poke8
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_PEEK64
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_poke8:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_poke8
    mov x3, #5
    bl  _rt_streq
    cbz x0, .Lcall_chk_poke32
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_COMMA
    bl  .Lexpect
    bl  .Lparse_expr
    mov w22, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_POKE8
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w21
    mov w4, w22
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_poke32:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_poke32
    mov x3, #6
    bl  _rt_streq
    cbz x0, .Lcall_chk_poke64
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_COMMA
    bl  .Lexpect
    bl  .Lparse_expr
    mov w22, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_POKE32
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w21
    mov w4, w22
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_poke64:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_poke64
    mov x3, #6
    bl  _rt_streq
    cbz x0, .Lcall_chk_ticks
    bl  .Lparse_expr
    mov w21, w0
    mov x0, #TOK_COMMA
    bl  .Lexpect
    bl  .Lparse_expr
    mov w22, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_POKE64
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w21
    mov w4, w22
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_ticks:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_ticks
    mov x3, #11
    bl  _rt_streq
    cbz x0, .Lcall_chk_freq
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_TIMER_TICKS
    mov x1, #(FLAG_LIVE | FLAG_NONNEG)
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_freq:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_freq
    mov x3, #10
    bl  _rt_streq
    cbz x0, .Lcall_chk_el
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_TIMER_FREQ
    mov x1, #(FLAG_LIVE | FLAG_NONNEG)
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_el:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_el
    mov x3, #10
    bl  _rt_streq
    cbz x0, .Lcall_chk_wfi
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_CURRENT_EL
    mov x1, #(FLAG_LIVE | FLAG_NONNEG)
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_wfi:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_wfi
    mov x3, #3
    bl  _rt_streq
    cbz x0, .Lcall_chk_pwroff
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_WFI
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_chk_pwroff:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_pwroff
    mov x3, #8
    bl  _rt_streq
    cbz x0, .Lcall_user_core
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    mov x0, #OP_POWEROFF
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_user_core:
    mov x0, x19
    mov x1, x20
    bl  .Llookup_core
    cmp x0, #0
    b.lt .Lcall_unknown
    mov x19, x0                     // target core_id

    // Parse up to 8 arguments onto stack first (with explicit bounds check!)
    sub sp, sp, #64
    mov x21, #0                     // nargs
.Lcall_args_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_RPAREN
    b.eq .Lcall_args_done
    cmp x21, #8
    b.ge .Lcall_too_many_args
    bl  .Lparse_expr
    // Auto-promote int arg to float if target core param expects float!
    mov w22, w0
    mov x1, #CORE_SIZE
    mul x1, x19, x1
    ADRP_ADDR x2, _g_cores
    add x2, x2, x1
    ldr w3, [x2, #CORE_OFF_PFLT_MSK]
    lsr w3, w3, w21
    tst w3, #1
    mov w0, w22
    b.eq .Lcall_arg_st
    bl  .Lpromote_to_float
.Lcall_arg_st:
    str x0, [sp, x21, lsl #3]
    add x21, x21, #1
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lcall_args_loop
    bl  .Ladvance
    b   .Lcall_args_loop
.Lcall_args_done:
    mov x0, #TOK_RPAREN
    bl  .Lexpect

    // Emit contiguous OP_ARG nodes right before OP_CORE_CALL
    mov x22, #0
.Lcall_emit_args:
    cmp x22, x21
    b.ge .Lcall_emit_call
    ldr x3, [sp, x22, lsl #3]
    mov x0, #OP_ARG
    mov x1, #FLAG_LIVE
    mov x2, x22
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    add x22, x22, #1
    b   .Lcall_emit_args
.Lcall_emit_call:
    add sp, sp, #64
    // Set FLAG_FLOAT on OP_CORE_CALL if target core returns float!
    mov x1, #CORE_SIZE
    mul x1, x19, x1
    ADRP_ADDR x2, _g_cores
    add x2, x2, x1
    ldr w3, [x2, #CORE_OFF_RET_FLT]
    mov x1, #FLAG_LIVE
    cbz w3, .Lcall_emit_go
    orr x1, x1, #FLAG_FLOAT
.Lcall_emit_go:
    mov x0, #OP_CORE_CALL
    mov x2, x21                     // nargs
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x19                     // core_id
    bl  .Lemit_node
    b   .Lprim_done

.Lcall_too_many_args:
    ADRP_ADDR x0, _str_err_args
    bl  _rt_die

.Lcall_unknown:
    ADRP_ADDR x0, _str_err_unknown_fn
    bl  .Ldie_at_cur_tok
.Lprim_err:
    ADRP_ADDR x0, _str_err_expr
    bl  .Ldie_at_cur_tok

.Lprim_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Strings & Static Synthesizer State
// ============================================================================
RODATA_SEC
_str_core_main:     .asciz "__main__"
_str_bi_print:      .asciz "print"
_str_bi_abs:        .asciz "abs"
_str_bi_len:        .asciz "len"
_str_bi_min:        .asciz "min"
_str_bi_max:        .asciz "max"
_str_bi_int:        .asciz "int"
_str_bi_bool:       .asciz "bool"
_str_bi_float:      .asciz "float"
_str_ty_ptr:        .asciz "ptr"
_str_ty_fptr:       .asciz "fptr"
_str_bi_sqrt:       .asciz "sqrt"
_str_bi_putchar:    .asciz "put_char"
_str_bi_wbytes:     .asciz "write_bytes"
_str_bi_rfile:      .asciz "read_file"
_str_bi_wfile:      .asciz "write_file"
_str_bi_rstdin:     .asciz "read_stdin"
_str_bi_argc:       .asciz "arg_count"
_str_bi_argi:       .asciz "arg_int"
_str_bi_peek8:      .asciz "peek8"
_str_bi_peek32:     .asciz "peek32"
_str_bi_peek64:     .asciz "peek64"
_str_bi_poke8:      .asciz "poke8"
_str_bi_poke32:     .asciz "poke32"
_str_bi_poke64:     .asciz "poke64"
_str_bi_ticks:      .asciz "timer_ticks"
_str_bi_freq:       .asciz "timer_freq"
_str_bi_el:         .asciz "current_el"
_str_bi_wfi:        .asciz "wfi"
_str_bi_pwroff:     .asciz "poweroff"
_str_err_syntax:    .asciz "pyfabric: syntax error"
_str_err_expr:      .asciz "pyfabric: invalid expression"
_str_err_unknown_fn:.asciz "pyfabric: undefined IP core (function)"
_str_err_locals:    .asciz "pyfabric: too many local flip-flops (max 64)\n"
_str_err_globals:   .asciz "pyfabric: too many module globals (max 128)\n"
_str_err_nodes:     .asciz "pyfabric: netlist node capacity exceeded (max 65534)\n"
_str_err_consts:    .asciz "pyfabric: constant pool capacity exceeded (max 32768)\n"
_str_err_cores:     .asciz "pyfabric: too many IP cores (max 512)\n"
_str_err_args:      .asciz "pyfabric: too many call arguments (max 8)\n"
_str_err_list_lit:  .asciz "pyfabric: list literal too long (max 64; use [0]*N)\n"

BSS_SEC
.align 3
_s_pos:             .space 8
_s_cur_core:        .space 8
_s_num_locals:      .space 8
_s_num_globals:     .space 8
_s_loop_depth:      .space 8
_s_last_arr_flt:    .space 8
_s_last_id_eflt:    .space 8
_s_last_id_ptr:     .space 8
_s_local_ptrs:      .space (MAX_LOCALS * 8)
_s_local_lens:      .space (MAX_LOCALS * 8)
_s_var_wire:        .space (MAX_LOCALS * 2)
_s_var_dirty:       .space MAX_LOCALS
_s_var_bool:        .space MAX_LOCALS
_s_var_nonneg:      .space MAX_LOCALS
_s_var_float:       .space MAX_LOCALS
_s_var_elem_flt:    .space MAX_LOCALS
_s_var_is_ptr:      .space MAX_LOCALS
_s_pinned_nonneg:   .space MAX_LOCALS
_s_glob_ptrs:       .space (MAX_GLOBALS * 8)
_s_glob_lens:       .space (MAX_GLOBALS * 8)
_s_cand_ptrs:       .space (MAX_GLOBALS * 8)
_s_cand_lens:       .space (MAX_GLOBALS * 8)
_s_glob_float:      .space MAX_GLOBALS
_s_glob_elem_flt:   .space MAX_GLOBALS
_s_def_is_global:   .space MAX_GLOBALS
_s_loop_break:      .space (16 * 4)
_s_loop_cont:       .space (16 * 4)
_s_core_tok_idx:    .space (MAX_CORES * 4)
