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
    ADRP_ADDR x0, _s_num_classes
    str xzr, [x0]
    ADRP_ADDR x0, _s_last_arr_flt
    str xzr, [x0]
    mov x1, #-1
    ADRP_ADDR x0, _s_last_arr_cls
    str x1, [x0]
    ADRP_ADDR x0, _s_last_id_ecls
    str x1, [x0]
    ADRP_ADDR x0, _s_last_call_core
    str x1, [x0]

    // Clear global type & class flags
    ADRP_ADDR x1, _s_glob_float
    ADRP_ADDR x2, _s_glob_elem_flt
    ADRP_ADDR x4, _s_glob_cls
    ADRP_ADDR x5, _s_glob_elem_cls
    mov w6, #-1
    mov x3, #0
.Lclr_glob_t:
    strb wzr, [x1, x3]
    strb wzr, [x2, x3]
    strb w6,  [x4, x3]
    strb w6,  [x5, x3]
    add x3, x3, #1
    cmp x3, #MAX_GLOBALS
    b.lt .Lclr_glob_t

    // Clear core side tables (_s_core_owner_cls, _s_core_ret_cls, _s_core_ret_fmask, _s_core_pcls, _s_core_ret_lcls)
    ADRP_ADDR x1, _s_core_owner_cls
    ADRP_ADDR x2, _s_core_ret_cls
    ADRP_ADDR x4, _s_core_ret_fmask
    mov x3, #0
.Lclr_core_t:
    str w6,  [x1, x3, lsl #2]
    str w6,  [x2, x3, lsl #2]
    str wzr, [x4, x3, lsl #2]
    add x3, x3, #1
    cmp x3, #MAX_CORES
    b.lt .Lclr_core_t

    ADRP_ADDR x1, _s_core_pcls
    ADRP_ADDR x2, _s_core_ret_lcls
    mov x3, #0
    mov x4, #(MAX_CORES * 8)
.Lclr_core_b:
    strb w6, [x1, x3]
    strb w6, [x2, x3]
    add x3, x3, #1
    cmp x3, x4
    b.lt .Lclr_core_b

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

    // --- Pass A0: Pre-register all top-level `class Name:` names (enables forward & self-refs!) ---
    ADRP_ADDR x21, _g_tokens
    ADRP_ADDR x0, _g_tok_count
    ldr x22, [x0]
    mov x1, #0
    mov x2, #0
.Lps_cls0_loop:
    cmp x1, x22
    b.ge .Lps_cls0_done
    lsl x3, x1, #4
    ldrh w4, [x21, x3]
    cmp w4, #TOK_INDENT
    b.ne .Lps_c0_ded
    add x2, x2, #1
    b   .Lps_c0_next
.Lps_c0_ded:
    cmp w4, #TOK_DEDENT
    b.ne .Lps_c0_chk
    sub x2, x2, #1
    b   .Lps_c0_next
.Lps_c0_chk:
    cbnz x2, .Lps_c0_next
    cmp w4, #TOK_KW_CLASS
    b.ne .Lps_c0_next
    add x5, x1, #1
    cmp x5, x22
    b.ge .Lps_c0_next
    add x6, x21, x5, lsl #4
    ldr x0, [x6, #TOK_OFF_VAL]      // class name_ptr
    ldrh w7, [x6, #TOK_OFF_LEN]     // class name_len
    ADRP_ADDR x8, _s_num_classes
    ldr x9, [x8]
    cmp x9, #MAX_CLASSES
    b.ge .Lps_c0_next
    add x10, x9, #1
    str x10, [x8]
    mov x10, #CLASS_SIZE
    mul x10, x9, x10
    ADRP_ADDR x11, _s_classes
    add x11, x11, x10
    str x0,  [x11, #0]              // name_ptr
    str w7,  [x11, #8]              // name_len
    str wzr, [x11, #12]             // num_fields = 0
    mov w12, #-1
    str w12, [x11, #16]             // init_core_id = -1
    str w12, [x11, #312]            // dunder_add = -1
    str w12, [x11, #316]            // dunder_sub = -1
    str w12, [x11, #320]            // dunder_mul = -1
    str w12, [x11, #324]            // dunder_neg = -1
.Lps_c0_next:
    add x1, x1, #1
    b   .Lps_cls0_loop
.Lps_cls0_done:

    // --- Pass A1: Pre-scan top-level `def` & `class` method headers + `__init__` fields ---
    mov x1, #0                      // tok idx
    mov x2, #0                      // indent depth
    mov x3, #-1
    ADRP_ADDR x0, _s_ps_cur_cls
    str x3, [x0]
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
    b.ne .Lps_chk_class
    sub x2, x2, #1
    cbnz x2, .Lps_next
    mov x5, #-1
    ADRP_ADDR x6, _s_ps_cur_cls
    str x5, [x6]                    // exited class body
    b   .Lps_next
.Lps_chk_class:
    cbnz x2, .Lps_chk_def
    cmp w4, #TOK_KW_CLASS
    b.ne .Lps_chk_def
    // Entering class body: look up class id and record in _s_ps_cur_cls
    add x5, x1, #1
    add x6, x21, x5, lsl #4
    stp x1, x2, [sp, #-16]!
    ldr x0, [x6, #TOK_OFF_VAL]
    ldrh w1, [x6, #TOK_OFF_LEN]
    bl  .Llookup_class
    ADRP_ADDR x6, _s_ps_cur_cls
    str x0, [x6]
    ldp x1, x2, [sp], #16
    b   .Lps_next
.Lps_chk_def:
    // Accept `def` at indent==0 (top-level) OR indent==1 inside a `class`!
    cmp w4, #TOK_KW_DEF
    b.ne .Lps_next
    cbz x2, .Lps_def_ok
    cmp x2, #1
    b.ne .Lps_next
    ADRP_ADDR x5, _s_ps_cur_cls
    ldr x5, [x5]
    cmp x5, #0
    b.lt .Lps_next
.Lps_def_ok:

    // Bounds check MAX_CORES
    cmp x20, #MAX_CORES
    b.ge .Lerr_too_many_cores

    // Record def token index in _s_core_tok_idx[x20] and owner_cls
    ADRP_ADDR x5, _s_core_tok_idx
    str w1, [x5, x20, lsl #2]
    mov x5, #-1
    cbz x2, .Lps_set_owner
    ADRP_ADDR x6, _s_ps_cur_cls
    ldr x5, [x6]
.Lps_set_owner:
    ADRP_ADDR x6, _s_core_owner_cls
    str w5, [x6, x20, lsl #2]
    // If inside a class, param 0 (`self`) automatically has class = owner_cls!
    cmp x5, #0
    b.lt .Lps_read_fn_nm
    lsl x6, x20, #3
    ADRP_ADDR x7, _s_core_pcls
    strb w5, [x7, x6]

.Lps_read_fn_nm:
    // Next token is function/method name
    add x6, x1, #1
    lsl x7, x6, #4
    add x7, x21, x7
    ldr x8, [x7, #TOK_OFF_VAL]      // name_ptr
    ldrh w9, [x7, #TOK_OFF_LEN]     // name_len

    // Count parameters & parse optional `: float` / `: ptr` / `: fptr` / `: ClassName` annotations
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
    // Parse type token at x14 via .Lparse_type_tok -> x0=kind (0..4), x1=cid
    lsl x7, x14, #4
    add x0, x21, x7
    stp x1, x2, [sp, #-64]!
    stp x6, x8, [sp, #16]
    stp x9, x10, [sp, #32]
    stp x13, x14, [sp, #48]
    bl  .Lparse_type_tok            // x0 = kind, x1 = cid
    mov x15, x1                     // save cid in x15
    ldp x13, x14, [sp, #48]
    ldp x9, x10, [sp, #32]
    ldp x6, x8, [sp, #16]
    ldp x1, x2, [sp], #64
    cbz x0, .Lps_param_skip_ann
    cmp x0, #4
    b.eq .Lps_ann_set_cls
    mov w11, #1
    lsl w11, w11, w10
    cmp x0, #1
    b.ne .Lps_ann_set_ptr
    orr w13, w13, w11               // float param
    b   .Lps_param_skip_ann
.Lps_ann_set_ptr:
    ldr x12, [sp, #0]
    orr x12, x12, x11
    str x12, [sp, #0]
    cmp x0, #3
    b.ne .Lps_param_skip_ann
    ldr x12, [sp, #8]
    orr x12, x12, x11
    str x12, [sp, #8]
    b   .Lps_param_skip_ann
.Lps_ann_set_cls:
    cmp w10, #8
    b.ge .Lps_param_skip_ann
    lsl x11, x20, #3
    add x11, x11, w10, uxtw
    ADRP_ADDR x12, _s_core_pcls
    strb w15, [x12, x11]            // param w10 has class cid (x15)
.Lps_param_skip_ann:
    mov x6, x14                     // advance past type token
.Lps_param_inc:
    add w10, w10, #1
.Lps_param_next:
    add x6, x6, #1
    b   .Lps_param_loop

.Lps_param_done:
    // Parse optional `-> float` / `-> ClassName` / `-> tuple[t0, t1, ...]` right after ')'
    mov w14, #0                     // ret_is_float = 0
    add x6, x6, #1                  // token after ')'
    add x15, x6, #1
    cmp x15, x22
    b.ge .Lps_store_core
    lsl x7, x6, #4
    ldrh w11, [x21, x7]
    cmp w11, #TOK_ARROW
    b.ne .Lps_store_core

    // Check `tuple[...]`
    add x7, x21, x15, lsl #4
    ldrh w11, [x7, #TOK_OFF_KIND]
    cmp w11, #TOK_IDENT
    b.ne .Lps_ret_single
    stp x1, x2, [sp, #-64]!
    stp x6, x8, [sp, #16]
    stp x9, x10, [sp, #32]
    stp x13, x15, [sp, #48]
    ldr x0, [x7, #TOK_OFF_VAL]
    ldrh w1, [x7, #TOK_OFF_LEN]
    ADRP_ADDR x2, _str_ty_tuple
    mov x3, #5
    bl  _rt_streq
    ldp x13, x15, [sp, #48]
    ldp x9, x10, [sp, #32]
    ldp x6, x8, [sp, #16]
    ldp x1, x2, [sp], #64
    cbz x0, .Lps_ret_single

    // Parse `tuple[t0, t1, ...]` lanes 0..7!
    add x6, x15, #2                 // skip 'tuple' and '['
    mov w11, #0                     // lane = 0
    mov w12, #0                     // ret_fmask = 0
.Lps_tup_loop:
    cmp x6, x22
    b.ge .Lps_tup_done
    add x7, x21, x6, lsl #4
    ldrh w15, [x7, #TOK_OFF_KIND]
    cmp w15, #TOK_RBRACK
    b.eq .Lps_tup_done
    cmp w15, #TOK_COMMA
    b.ne .Lps_tup_elem
    add x6, x6, #1
    b   .Lps_tup_loop
.Lps_tup_elem:
    stp x1, x2, [sp, #-64]!
    stp x6, x8, [sp, #16]
    stp x9, x10, [sp, #32]
    stp x11, x12, [sp, #48]
    stp x13, xzr, [sp, #-16]!
    mov x0, x7
    bl  .Lparse_type_tok            // x0 = kind, x1 = cid
    mov x15, x1
    ldp x13, xzr, [sp], #16
    ldp x11, x12, [sp, #48]
    ldp x9, x10, [sp, #32]
    ldp x6, x8, [sp, #16]
    ldp x1, x2, [sp], #64
    cmp w11, #8
    b.ge .Lps_tup_next
    cmp x0, #1
    b.ne .Lps_tup_cls
    mov w7, #1
    lsl w7, w7, w11
    orr w12, w12, w7
    b   .Lps_tup_next
.Lps_tup_cls:
    cmp x0, #4
    b.ne .Lps_tup_next
    lsl x7, x20, #3
    add x7, x7, w11, uxtw
    ADRP_ADDR x14, _s_core_ret_lcls
    strb w15, [x14, x7]
    cbnz w11, .Lps_tup_next
    ADRP_ADDR x14, _s_core_ret_cls
    str w15, [x14, x20, lsl #2]
.Lps_tup_next:
    add w11, w11, #1
    add x6, x6, #1
    b   .Lps_tup_loop
.Lps_tup_done:
    ADRP_ADDR x7, _s_core_ret_fmask
    str w12, [x7, x20, lsl #2]
    and w14, w12, #1                // ret_is_float = lane 0 float bit
    b   .Lps_store_core

.Lps_ret_single:
    add x0, x21, x15, lsl #4
    stp x1, x2, [sp, #-48]!
    stp x8, x9, [sp, #16]
    stp x10, x13, [sp, #32]
    bl  .Lparse_type_tok            // x0 = kind, x1 = cid
    mov x15, x1
    ldp x10, x13, [sp, #32]
    ldp x8, x9, [sp, #16]
    ldp x1, x2, [sp], #48
    cmp x0, #1
    b.ne .Lps_ret_chk_cls
    mov w14, #1
    ADRP_ADDR x7, _s_core_ret_fmask
    str w14, [x7, x20, lsl #2]
    b   .Lps_store_core
.Lps_ret_chk_cls:
    cmp x0, #4
    b.ne .Lps_store_core
    ADRP_ADDR x7, _s_core_ret_cls
    str w15, [x7, x20, lsl #2]
    lsl x7, x20, #3
    ADRP_ADDR x11, _s_core_ret_lcls
    strb w15, [x11, x7]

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

    // If this core belongs to a class, hook __init__ / dunders & pre-scan fields!
    ADRP_ADDR x7, _s_core_owner_cls
    ldr w11, [x7, x20, lsl #2]
    cmp w11, #0
    b.lt .Lps_inc_core
    stp x1, x2, [sp, #-48]!
    stp x8, x9, [sp, #16]
    stp x11, x20, [sp, #32]
    mov x0, x11                     // cid
    mov x1, x20                     // core_id
    mov x2, x8                      // method name_ptr
    mov x3, x9                      // method name_len
    ldr x4, [sp, #0]                // def tok idx (x1)
    bl  .Lregister_class_method
    ldp x11, x20, [sp, #32]
    ldp x8, x9, [sp, #16]
    ldp x1, x2, [sp], #48

.Lps_inc_core:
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
    b.eq .Lmain_skip_blk
    cmp w0, #TOK_KW_CLASS
    b.ne .Lmain_parse_stmt
.Lmain_skip_blk:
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
    // Mark param class ID from _s_core_pcls[core_id*8 + param_idx]
    cmp x20, #8
    b.ge .Ldef_p_inc
    lsl x3, x19, #3
    add x3, x3, x20
    ADRP_ADDR x4, _s_core_pcls
    ldrsb w3, [x4, x3]
    ADRP_ADDR x4, _s_var_cls
    strb w3, [x4, x0]
.Ldef_p_inc:
    add x20, x20, #1
    // Skip optional `: type` annotation
    bl  .Lpeek_kind
    cmp w0, #TOK_COLON
    b.ne .Ldef_param_comma
    bl  .Ladvance                   // ':'
    bl  .Ladvance                   // type ident or str
.Ldef_param_comma:
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Ldef_params
    bl  .Ladvance
    b   .Ldef_params

.Ldef_params_done:
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    // Skip optional `-> type` (including `-> tuple[t0, t1, ...]`) until ':'
    bl  .Lpeek_kind
    cmp w0, #TOK_ARROW
    b.ne .Ldef_colon
    bl  .Ladvance                   // '->'
.Ldef_skip_ret:
    bl  .Lpeek_kind
    cmp w0, #TOK_COLON
    b.eq .Ldef_colon
    cmp w0, #TOK_EOF
    b.eq .Ldef_colon
    bl  .Ladvance
    b   .Ldef_skip_ret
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
    ADRP_ADDR x11, _s_var_cls
    ADRP_ADDR x12, _s_var_elem_cls
    mov x6, #0
    mov w7, #WIRE_NONE
    mov w13, #-1
.Lbc_clr:
    strh w7, [x1, x6, lsl #1]
    strb wzr, [x2, x6]
    strb wzr, [x3, x6]
    strb wzr, [x4, x6]
    strb wzr, [x5, x6]
    strb wzr, [x8, x6]
    strb wzr, [x9, x6]
    strb wzr, [x10, x6]
    strb w13, [x11, x6]
    strb w13, [x12, x6]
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
    // Skip class methods (owner_cls >= 0) when looking up top-level functions
    ADRP_ADDR x3, _s_core_owner_cls
    ldr w2, [x3, x22, lsl #2]
    cmp w2, #0
    b.ge .Llc_next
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
.Llc_next:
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
    ADRP_ADDR x2, _s_var_elem_cls
    ldrsb w3, [x2, x22]
    ADRP_ADDR x2, _s_last_id_ecls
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
    ADRP_ADDR x2, _s_glob_elem_cls
    ldrsb w3, [x2, x22]
    ADRP_ADDR x2, _s_last_id_ecls
    str x3, [x2]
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
    // Propagate global's class ID onto emitted wire!
    ADRP_ADDR x2, _s_glob_cls
    ldrsb w3, [x2, x22]
    ADRP_ADDR x2, _s_wire_cls
    strb w3, [x2, w0, uxtw]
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
    // Track float, class, elem_float & elem_class metadata on global
    ADRP_ADDR x4, _g_nodes
    add x4, x4, w21, uxtw #4
    ldrb w5, [x4, #NODE_OFF_FLAGS]
    tst w5, #FLAG_FLOAT
    cset w6, ne
    ADRP_ADDR x2, _s_glob_float
    strb w6, [x2, x22]
    ADRP_ADDR x2, _s_wire_cls
    ldrsb w6, [x2, w21, uxtw]
    ADRP_ADDR x2, _s_glob_cls
    strb w6, [x2, x22]
    ldrb w5, [x4, #NODE_OFF_OP]
    cmp w5, #OP_BRAM_ALLOC
    b.ne .Lwi_g_emit
    ADRP_ADDR x2, _s_last_arr_flt
    ldr x6, [x2]
    ADRP_ADDR x2, _s_glob_elem_flt
    strb w6, [x2, x22]
    ADRP_ADDR x2, _s_last_arr_cls
    ldr x6, [x2]
    ADRP_ADDR x2, _s_glob_elem_cls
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
    // Propagate local Flip-Flop's class ID onto emitted wire!
    ADRP_ADDR x2, _s_var_cls
    ldrsb w3, [x2, x19]
    ADRP_ADDR x2, _s_wire_cls
    strb w3, [x2, w0, uxtw]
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
    ADRP_ADDR x2, _s_wire_cls
    ldrsb w7, [x2, w1, uxtw]
    ADRP_ADDR x2, _s_var_cls
    strb w7, [x2, x0]
    ldrb w6, [x4, #NODE_OFF_OP]
    cmp w6, #OP_BRAM_ALLOC
    b.ne .Lwv_done
    ADRP_ADDR x2, _s_last_arr_flt
    ldr x7, [x2]
    ADRP_ADDR x2, _s_var_elem_flt
    strb w7, [x2, x0]
    ADRP_ADDR x2, _s_last_arr_cls
    ldr x7, [x2]
    ADRP_ADDR x2, _s_var_elem_cls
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
    // Initialize wire class ID to -1 (non-object)
    ADRP_ADDR x12, _s_wire_cls
    mov w13, #-1
    strb w13, [x12, x10]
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
    b.ne .Lst_import
    bl  .Ladvance
    bl  .Lconsume_nl
    b   .Lst_done
.Lst_import:
    cmp w0, #TOK_KW_IMPORT
    b.ne .Lst_global
    bl  .Ladvance                   // consume 'import'
    mov x0, #TOK_IDENT
    bl  .Lexpect                    // module name token
    ldr w19, [x0, #TOK_OFF_LINE]    // save exact line number for error reporting
    ldr x1, [x0, #TOK_OFF_VAL]
    ldrh w2, [x0, #TOK_OFF_LEN]
    mov x0, x1
    mov x1, x2
    ADRP_ADDR x2, _str_mod_math
    mov x3, #4
    bl  _rt_streq
    cbz x0, .Lst_bad_import
    bl  .Lconsume_nl
    b   .Lst_done
.Lst_bad_import:
    ADRP_ADDR x0, _str_err_import
    mov x1, x19
    bl  _rt_die_line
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
    // Check `a, b, ... = ...` (parallel tuple assign or multi-return unpack!)
    cmp w0, #TOK_COMMA
    b.eq .Lst_multi_assign
    // Check `obj.field = expr`
    cmp w0, #TOK_DOT
    b.ne .Lst_chk_var_eq
    mov x0, #2
    bl  .Lpeek_kind_at
    cmp w0, #TOK_IDENT
    b.ne .Lst_expr_stmt
    mov x0, #3
    bl  .Lpeek_kind_at
    cmp w0, #TOK_ASSIGN
    b.ne .Lst_expr_stmt
    b   .Lst_attr_store
.Lst_chk_var_eq:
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

// Attribute store: `obj.field = expr` -> OP_OBJ_ST(obj, val, field_idx * 8)
.Lst_attr_store:
    stp x21, x22, [sp, #-32]!
    stp x23, x24, [sp, #16]
    bl  .Ladvance                   // obj ident
    ldr x1, [x0, #TOK_OFF_VAL]
    ldrh w2, [x0, #TOK_OFF_LEN]
    mov x0, x1
    mov x1, x2
    bl  .Lread_ident                // w0 = w_obj
    mov w19, w0
    bl  .Ladvance                   // '.'
    bl  .Ladvance                   // field ident
    ldr x20, [x0, #TOK_OFF_VAL]     // field_ptr
    ldrh w21, [x0, #TOK_OFF_LEN]    // field_len
    bl  .Ladvance                   // '='
    bl  .Lparse_expr                // w0 = rhs wire
    mov w22, w0

    ADRP_ADDR x1, _s_wire_cls
    ldrsb w23, [x1, w19, uxtw]      // cid
    cmp w23, #0
    b.lt .Lst_as_err
    mov x0, x23
    mov x1, x20
    mov x2, x21
    bl  .Lfind_or_add_field
    mov x24, x0                     // fidx
    mov x1, #CLASS_SIZE
    mul x1, x23, x1
    ADRP_ADDR x2, _s_classes
    add x2, x2, x1                  // class_ptr
    // Auto-promote rhs to float if field_is_flt[fidx] == 1; else record field type if unset!
    add x3, x2, #280
    ldrb w4, [x3, x24]
    cbz w4, .Lst_as_chk_inf
    mov w0, w22
    bl  .Lpromote_to_float
    mov w22, w0
    b   .Lst_as_emit
.Lst_as_chk_inf:
    mov w0, w22
    bl  .Lis_float_wire
    cbz w0, .Lst_as_chk_cls
    mov x1, #CLASS_SIZE
    mul x1, x23, x1
    ADRP_ADDR x2, _s_classes
    add x2, x2, x1
    add x3, x2, #280
    mov w4, #1
    strb w4, [x3, x24]
    b   .Lst_as_emit
.Lst_as_chk_cls:
    ADRP_ADDR x1, _s_wire_cls
    ldrsb w4, [x1, w22, uxtw]
    cmp w4, #0
    b.lt .Lst_as_emit
    mov x1, #CLASS_SIZE
    mul x1, x23, x1
    ADRP_ADDR x2, _s_classes
    add x2, x2, x1
    add x3, x2, #296
    strb w4, [x3, x24]
.Lst_as_emit:
    mov x0, #OP_OBJ_ST
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w19                     // in0 = obj_ptr
    mov w4, w22                     // in1 = val
    mov x5, #WIRE_NONE
    lsl x6, x24, #3                 // imm = fidx * 8
    bl  .Lemit_node
    ldp x23, x24, [sp, #16]
    ldp x21, x22, [sp], #32
    bl  .Lconsume_nl
    b   .Lst_done
.Lst_as_err:
    ldp x23, x24, [sp, #16]
    ldp x21, x22, [sp], #32
    ADRP_ADDR x0, _str_err_attr
    bl  .Ldie_at_cur_tok

// Multi-target assignment:
//   Case A: `a, b, c = e0, e1, e2`  (parallel tuple assign, handles `a, b = b, a`!)
//   Case B: `a, b, c = func(...)`   (zero-alloc multi-register return via OP_RET_LANE!)
.Lst_multi_assign:
    stp x21, x22, [sp, #-32]!
    stp x23, x24, [sp, #16]
    // Stack layout: [sp+0..63] name_ptrs[8], [sp+64..127] name_lens[8], [sp+128..191] rhs_wires[8]
    sub sp, sp, #192
    mov x19, #0                     // ntargets = 0
.Lma_lhs:
    cmp x19, #8
    b.ge .Lma_eq
    mov x0, #TOK_IDENT
    bl  .Lexpect
    ldr x1, [x0, #TOK_OFF_VAL]
    ldrh w2, [x0, #TOK_OFF_LEN]
    str x1, [sp, x19, lsl #3]
    add x3, sp, #64
    str x2, [x3, x19, lsl #3]
    add x19, x19, #1
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lma_eq
    bl  .Ladvance
    b   .Lma_lhs
.Lma_eq:
    mov x0, #TOK_ASSIGN
    bl  .Lexpect

    // Parse first RHS expr (reset _s_last_call_core so we know if it was a multi-return call!)
    mov x1, #-1
    ADRP_ADDR x0, _s_last_call_core
    str x1, [x0]
    bl  .Lparse_expr
    add x3, sp, #128
    str x0, [x3, #0]                // rhs_wires[0]

    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lma_call_unpack

    // Case A: parallel tuple assignment `a, b, ... = e0, e1, ...`
    mov x20, #1
.Lma_rhs_lp:
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lma_store_all
    bl  .Ladvance
    cmp x20, #8
    b.ge .Lma_store_all
    bl  .Lparse_expr
    add x3, sp, #128
    str x0, [x3, x20, lsl #3]
    add x20, x20, #1
    b   .Lma_rhs_lp

.Lma_call_unpack:
    // Case B: multi-return call unpacking -> emit OP_RET_LANE(1..ntargets-1)
    ADRP_ADDR x0, _s_last_call_core
    ldr x21, [x0]                   // callee core_id (or -1)
    mov w22, #0                     // ret_fmask
    cmp x21, #0
    b.lt .Lma_lanes
    ADRP_ADDR x0, _s_core_ret_fmask
    ldr w22, [x0, x21, lsl #2]
.Lma_lanes:
    mov x20, #1
.Lma_lane_lp:
    cmp x20, x19
    b.ge .Lma_store_all
    mov x0, #OP_RET_LANE
    mov x1, #FLAG_LIVE
    lsr w2, w22, w20
    tst w2, #1
    b.eq .Lma_lane_em
    orr x1, x1, #FLAG_FLOAT
.Lma_lane_em:
    mov x2, x20                     // aux = lane index (1..7)
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov w23, w0
    // Propagate return-lane class ID if callee annotated `-> tuple[..., Vec3, ...]`!
    cmp x21, #0
    b.lt .Lma_lane_st
    lsl x1, x21, #3
    add x1, x1, x20
    ADRP_ADDR x2, _s_core_ret_lcls
    ldrsb w24, [x2, x1]
    ADRP_ADDR x2, _s_wire_cls
    strb w24, [x2, w23, uxtw]
.Lma_lane_st:
    add x3, sp, #128
    str x23, [x3, x20, lsl #3]
    add x20, x20, #1
    b   .Lma_lane_lp

.Lma_store_all:
    mov x20, #0
.Lma_wr_lp:
    cmp x20, x19
    b.ge .Lma_done
    ldr x0, [sp, x20, lsl #3]       // name_ptr
    add x3, sp, #64
    ldr x1, [x3, x20, lsl #3]       // name_len
    add x3, sp, #128
    ldr x2, [x3, x20, lsl #3]       // wire_id
    bl  .Lwrite_ident
    add x20, x20, #1
    b   .Lma_wr_lp

.Lma_done:
    add sp, sp, #192
    ldp x23, x24, [sp, #16]
    ldp x21, x22, [sp], #32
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
    mov w19, w0
    // Check for multi-value return: `return e0, e1, ...` (up to 8 register lanes x0..x7!)
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.eq .Lret_multi_vals

    // Single-value return: if enclosing IP Core has `-> float`, promote return wire to float!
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
    b   .Lret_emit

.Lret_multi_vals:
    sub sp, sp, #64                 // ret_wires[8]
    ADRP_ADDR x1, _s_cur_core
    ldr x20, [x1]
    ADRP_ADDR x1, _s_core_ret_fmask
    ldr w22, [x1, x20, lsl #2]      // ret_fmask
    mov w0, w19
    tst w22, #1
    b.eq .Lrm_st0
    bl  .Lpromote_to_float
.Lrm_st0:
    str x0, [sp, #0]
    mov x21, #1                     // nret = 1
.Lrm_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lrm_emit
    bl  .Ladvance                   // consume ','
    cmp x21, #8
    b.ge .Lrm_emit
    bl  .Lparse_expr
    lsr w2, w22, w21
    tst w2, #1
    b.eq .Lrm_st_k
    bl  .Lpromote_to_float
.Lrm_st_k:
    str x0, [sp, x21, lsl #3]
    add x21, x21, #1
    b   .Lrm_loop
.Lrm_emit:
    mov x20, #0
.Lrm_arg_lp:
    cmp x20, x21
    b.ge .Lrm_go
    ldr x3, [sp, x20, lsl #3]
    mov x0, #OP_ARG
    mov x1, #FLAG_LIVE
    mov x2, x20                     // lane 0..7 -> x0..x7
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    add x20, x20, #1
    b   .Lrm_arg_lp
.Lrm_go:
    add sp, sp, #64
    mov x0, #OP_RET_MULTI
    mov x1, #FLAG_LIVE
    mov x2, x21                     // aux = nret
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    bl  .Lconsume_nl
    b   .Lret_done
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
    // Check class operator overloading (__add__ / __sub__)!
    ADRP_ADDR x1, _s_wire_cls
    ldrsb w2, [x1, w19, uxtw]
    cmp w2, #0
    b.lt .Lpadd_scalar
    mov x3, #CLASS_SIZE
    mul x3, x2, x3
    ADRP_ADDR x4, _s_classes
    add x4, x4, x3
    cmp x20, #OP_ADD
    b.eq .Lpadd_d_add
    ldr w5, [x4, #316]              // dunder_sub
    b   .Lpadd_d_chk
.Lpadd_d_add:
    ldr w5, [x4, #312]              // dunder_add
.Lpadd_d_chk:
    cmp w5, #0
    b.lt .Lpadd_scalar
    // Emit dunder call: OP_ARG(0, lhs), OP_ARG(1, rhs), OP_CORE_CALL(dunder)
    ldp x4, xzr, [sp], #16          // rhs
    mov w0, w19                     // lhs
    mov w1, w4                      // rhs
    mov w2, w5                      // core_id
    bl  .Lemit_dunder_bin
    mov w19, w0
    b   .Lpadd_loop
.Lpadd_scalar:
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
    // Check class operator overloading (__mul__) when op == OP_MUL!
    cmp x20, #OP_MUL
    b.ne .Lpmul_scalar
    ADRP_ADDR x1, _s_wire_cls
    ldrsb w2, [x1, w19, uxtw]
    cmp w2, #0
    b.lt .Lpmul_scalar
    mov x3, #CLASS_SIZE
    mul x3, x2, x3
    ADRP_ADDR x4, _s_classes
    add x4, x4, x3
    ldr w5, [x4, #320]              // dunder_mul
    cmp w5, #0
    b.lt .Lpmul_scalar
    ldp x4, xzr, [sp], #16
    mov w0, w19
    mov w1, w4
    mov w2, w5
    bl  .Lemit_dunder_bin
    mov w19, w0
    b   .Lpmul_loop
.Lpmul_scalar:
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
    // Check class __neg__ dunder!
    ADRP_ADDR x1, _s_wire_cls
    ldrsb w2, [x1, w3, uxtw]
    cmp w2, #0
    b.lt .Lpun_neg_scalar
    mov x4, #CLASS_SIZE
    mul x4, x2, x4
    ADRP_ADDR x5, _s_classes
    add x5, x5, x4
    ldr w5, [x5, #324]              // dunder_neg
    cmp w5, #0
    b.lt .Lpun_neg_scalar
    stp x5, xzr, [sp, #-16]!
    mov x0, #OP_ARG
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    ldp x6, xzr, [sp], #16          // core_id
    mov x0, #OP_CORE_CALL
    mov x1, #FLAG_LIVE
    mov x2, #1
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    stp x6, xzr, [sp, #-16]!
    bl  .Lemit_node
    ldp x6, xzr, [sp], #16
    ADRP_ADDR x1, _s_core_ret_cls
    ldr w2, [x1, x6, lsl #2]
    ADRP_ADDR x1, _s_wire_cls
    strb w2, [x1, w0, uxtw]
    ldp x29, x30, [sp], #16
    ret
.Lpun_neg_scalar:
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

// Postfix: primary ( '[' expr ']' | '.' attr | '.' method '(' args ')' )*
.Lparse_postfix:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ADRP_ADDR x0, _s_last_id_eflt
    str xzr, [x0]
    ADRP_ADDR x0, _s_last_id_ptr
    str xzr, [x0]
    mov x1, #-1
    ADRP_ADDR x0, _s_last_id_ecls
    str x1, [x0]
    bl  .Lparse_primary
    mov w19, w0
    ADRP_ADDR x0, _s_last_id_eflt
    ldr x21, [x0]                   // 1 if array elements are float
    ADRP_ADDR x0, _s_last_id_ptr
    ldr x22, [x0]                   // 1 if raw external C/NumPy pointer
    ADRP_ADDR x0, _s_last_id_ecls
    ldr x23, [x0]                   // elem class ID (-1 if not object list)
.Lpp_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_LBRACK
    b.eq .Lpp_sub
    cmp w0, #TOK_DOT
    b.eq .Lpp_dot
    b   .Lpp_done

.Lpp_sub:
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
    // Propagate list element class ID (e.g. `sp = SPHERES[i]` -> Sphere!)
    cmp x23, #0
    b.lt .Lpp_sub_clr
    ADRP_ADDR x1, _s_wire_cls
    strb w23, [x1, w19, uxtw]
.Lpp_sub_clr:
    mov x21, #0
    mov x22, #0
    mov x23, #-1
    b   .Lpp_loop

.Lpp_dot:
    bl  .Ladvance                   // consume '.'
    mov x0, #TOK_IDENT
    bl  .Lexpect                    // attr / method name token
    ldr x20, [x0, #TOK_OFF_VAL]     // attr_ptr
    ldrh w24, [x0, #TOK_OFF_LEN]    // attr_len
    ADRP_ADDR x1, _s_wire_cls
    ldrsb w21, [x1, w19, uxtw]      // obj class ID
    cmp w21, #0
    b.lt .Lpp_bad_attr

    bl  .Lpeek_kind
    cmp w0, #TOK_LPAREN
    b.eq .Lpp_method_call

    // Field load: `obj.field` -> 1-insn OP_OBJ_LD(w19, fidx * 8)
    mov x0, x21
    mov x1, x20
    mov x2, x24
    bl  .Llookup_field
    cmp x0, #0
    b.lt .Lpp_bad_attr
    mov x22, x0                     // field_idx
    mov x1, #CLASS_SIZE
    mul x1, x21, x1
    ADRP_ADDR x2, _s_classes
    add x2, x2, x1                  // class_ptr
    add x3, x2, #280
    ldrb w4, [x3, x22]              // field_is_flt
    add x3, x2, #296
    ldrsb w24, [x3, x22]            // field_cls (-1 or nested class ID)
    mov x0, #OP_OBJ_LD
    mov x1, #FLAG_LIVE
    cbz w4, .Lpp_fld_emit
    orr x1, x1, #FLAG_FLOAT
.Lpp_fld_emit:
    mov x2, #0
    mov w3, w19                     // in0 = obj_ptr
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    lsl x6, x22, #3                 // imm = field_idx * 8
    bl  .Lemit_node
    mov w19, w0
    ADRP_ADDR x1, _s_wire_cls
    strb w24, [x1, w19, uxtw]       // propagate nested object class (e.g. sp.c -> Vec3!)
    mov x21, #0
    mov x22, #0
    mov x23, #-1
    b   .Lpp_loop

.Lpp_method_call:
    bl  .Ladvance                   // consume '('
    mov x0, x21                     // cid
    mov x1, x20                     // method ptr
    mov x2, x24                     // method len
    bl  .Llookup_method
    cmp x0, #0
    b.lt .Lpp_bad_attr
    mov x20, x0                     // target method core_id

    // Collect args 1..7 onto stack [sp-64], with arg 0 = w19 (self)!
    sub sp, sp, #64
    str x19, [sp, #0]
    mov x22, #1                     // nargs = 1 (self)
.Lpp_mc_loop:
    bl  .Lpeek_kind
    cmp w0, #TOK_RPAREN
    b.eq .Lpp_mc_done
    cmp x22, #8
    b.ge .Lpp_bad_attr
    bl  .Lparse_expr
    // Auto-promote float arg if method param expects float
    mov w24, w0
    mov x1, #CORE_SIZE
    mul x1, x20, x1
    ADRP_ADDR x2, _g_cores
    add x2, x2, x1
    ldr w3, [x2, #CORE_OFF_PFLT_MSK]
    lsr w3, w3, w22
    tst w3, #1
    mov w0, w24
    b.eq .Lpp_mc_st
    bl  .Lpromote_to_float
.Lpp_mc_st:
    str x0, [sp, x22, lsl #3]
    add x22, x22, #1
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lpp_mc_loop
    bl  .Ladvance
    b   .Lpp_mc_loop
.Lpp_mc_done:
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    // Emit OP_ARG 0..nargs-1
    mov x24, #0
.Lpp_mc_emit_a:
    cmp x24, x22
    b.ge .Lpp_mc_call
    ldr x3, [sp, x24, lsl #3]
    mov x0, #OP_ARG
    mov x1, #FLAG_LIVE
    mov x2, x24
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    add x24, x24, #1
    b   .Lpp_mc_emit_a
.Lpp_mc_call:
    add sp, sp, #64
    mov x1, #CORE_SIZE
    mul x1, x20, x1
    ADRP_ADDR x2, _g_cores
    add x2, x2, x1
    ldr w3, [x2, #CORE_OFF_RET_FLT]
    mov x1, #FLAG_LIVE
    cbz w3, .Lpp_mc_go
    orr x1, x1, #FLAG_FLOAT
.Lpp_mc_go:
    mov x0, #OP_CORE_CALL
    mov x2, x22
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x20
    bl  .Lemit_node
    mov w19, w0
    ADRP_ADDR x1, _s_last_call_core
    str x20, [x1]
    ADRP_ADDR x1, _s_core_ret_cls
    ldr w2, [x1, x20, lsl #2]
    ADRP_ADDR x1, _s_wire_cls
    strb w2, [x1, w19, uxtw]
    mov x21, #0
    mov x22, #0
    mov x23, #-1
    b   .Lpp_loop

.Lpp_bad_attr:
    ADRP_ADDR x0, _str_err_attr
    bl  .Ldie_at_cur_tok

.Lpp_done:
    mov w0, w19
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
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

    // Track whether first element is float or a class instance!
    ldr x0, [sp, #0]
    ADRP_ADDR x1, _s_wire_cls
    ldrsb w2, [x1, w0, uxtw]
    ADRP_ADDR x1, _s_last_arr_cls
    str x2, [x1]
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
    // Check `math.sqrt(x)` / `math.fabs(x)` / `math.floor(x)`!
    cmp w0, #TOK_DOT
    b.ne .Lprim_var_rd
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_mod_math
    mov x3, #4
    bl  _rt_streq
    cbz x0, .Lprim_var_rd
    bl  .Ladvance                   // consume '.'
    mov x0, #TOK_IDENT
    bl  .Lexpect
    ldr x19, [x0, #TOK_OFF_VAL]
    ldrh w20, [x0, #TOK_OFF_LEN]
    mov x0, #TOK_LPAREN
    bl  .Lexpect
    bl  .Lparse_expr
    bl  .Lpromote_to_float
    mov w21, w0
    mov x0, #TOK_RPAREN
    bl  .Lexpect
    // Dispatch math.sqrt / math.fabs / math.floor
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_sqrt
    mov x3, #4
    bl  _rt_streq
    cbnz x0, .Lmath_sqrt
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_math_fabs
    mov x3, #4
    bl  _rt_streq
    cbnz x0, .Lmath_fabs
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_math_floor
    mov x3, #5
    bl  _rt_streq
    cbnz x0, .Lmath_floor
    ADRP_ADDR x0, _str_err_attr
    bl  .Ldie_at_cur_tok
.Lmath_sqrt:
    mov x0, #OP_FSQRT
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
    b   .Lmath_emit
.Lmath_fabs:
    mov x0, #OP_FABS
    mov x1, #(FLAG_PURE | FLAG_FLOAT)
    b   .Lmath_emit
.Lmath_floor:
    mov x0, #OP_FFLOOR
    mov x1, #FLAG_PURE
.Lmath_emit:
    mov x2, #0
    mov w3, w21
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    b   .Lprim_done

.Lprim_var_rd:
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
    // First check if `ClassName(...)` constructor call!
    mov x0, x19
    mov x1, x20
    bl  .Llookup_class
    cmp x0, #0
    b.ge .Lcall_ctor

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
    ADRP_ADDR x1, _s_last_call_core
    str x19, [x1]
    ADRP_ADDR x1, _s_core_ret_cls
    ldr w2, [x1, x19, lsl #2]
    ADRP_ADDR x1, _s_wire_cls
    strb w2, [x1, w0, uxtw]
    b   .Lprim_done

// Class constructor: `ClassName(a0, a1, ...)` -> OP_OBJ_ALLOC + __init__(self, a0, ...)
.Lcall_ctor:
    mov x19, x0                     // cid
    mov x1, #CLASS_SIZE
    mul x1, x19, x1
    ADRP_ADDR x2, _s_classes
    add x2, x2, x1
    ldr w20, [x2, #16]              // init_core_id
    ldr w3,  [x2, #12]              // num_fields
    lsl w3, w3, #3
    add w3, w3, #15
    and w3, w3, #~15                // 16-byte aligned size
    cmp w3, #16
    mov w4, #16
    csel w3, w4, w3, lt

    // Parse constructor arguments (up to 7, since param 0 is self)
    sub sp, sp, #80                 // [sp+0..55] args, [sp+64] alloc_size
    str x3, [sp, #64]
    mov x21, #0                     // user nargs (0..7)
.Lctor_args:
    bl  .Lpeek_kind
    cmp w0, #TOK_RPAREN
    b.eq .Lctor_args_done
    cmp x21, #7
    b.ge .Lcall_too_many_args
    bl  .Lparse_expr
    mov w22, w0
    cmp w20, #0
    b.lt .Lctor_arg_st
    // Auto-promote float arg for __init__ param (x21 + 1)!
    mov x1, #CORE_SIZE
    mul x1, x20, x1
    ADRP_ADDR x2, _g_cores
    add x2, x2, x1
    ldr w3, [x2, #CORE_OFF_PFLT_MSK]
    add x4, x21, #1
    lsr w3, w3, w4
    tst w3, #1
    mov w0, w22
    b.eq .Lctor_arg_st
    bl  .Lpromote_to_float
.Lctor_arg_st:
    str x0, [sp, x21, lsl #3]
    add x21, x21, #1
    bl  .Lpeek_kind
    cmp w0, #TOK_COMMA
    b.ne .Lctor_args
    bl  .Ladvance
    b   .Lctor_args
.Lctor_args_done:
    mov x0, #TOK_RPAREN
    bl  .Lexpect

    // Allocate object in BRAM scratchpad (5-insn bump allocator!)
    ldr x6, [sp, #64]               // aligned byte size
    mov x0, #OP_OBJ_ALLOC
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    bl  .Lemit_node
    mov w22, w0                     // w_obj
    ADRP_ADDR x1, _s_wire_cls
    strb w19, [x1, w22, uxtw]

    cmp w20, #0
    b.lt .Lctor_done
    // Emit OP_ARG(0, w_obj) and OP_ARG(1..n, args), then OP_CORE_CALL(init_core_id)
    mov x0, #OP_ARG
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w22
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov x19, #0
.Lctor_emit_a:
    cmp x19, x21
    b.ge .Lctor_call
    ldr x3, [sp, x19, lsl #3]
    mov x0, #OP_ARG
    mov x1, #FLAG_LIVE
    add x2, x19, #1
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    add x19, x19, #1
    b   .Lctor_emit_a
.Lctor_call:
    mov x0, #OP_CORE_CALL
    mov x1, #FLAG_LIVE
    add x2, x21, #1                 // nargs = 1 + user_args
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x20                     // init_core_id
    bl  .Lemit_node
.Lctor_done:
    add sp, sp, #80
    mov w0, w22                     // return w_obj!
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
// Class, Method, Field, Type-Annotation & Operator-Overload Helpers
// ============================================================================

// .Lemit_dunder_bin(w0 = lhs, w1 = rhs, w2 = core_id) -> w0 = result wire
.Lemit_dunder_bin:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov w19, w0                     // lhs
    mov w20, w1                     // rhs
    mov w21, w2                     // core_id

    // Promote rhs if dunder param 1 expects float!
    mov x1, #CORE_SIZE
    mul x1, x21, x1
    ADRP_ADDR x2, _g_cores
    add x2, x2, x1
    ldr w3, [x2, #CORE_OFF_PFLT_MSK]
    tst w3, #2                      // bit 1 = param 1 (rhs)
    b.eq .Ledb_args
    mov w0, w20
    bl  .Lpromote_to_float
    mov w20, w0
.Ledb_args:
    mov x0, #OP_ARG
    mov x1, #FLAG_LIVE
    mov x2, #0
    mov w3, w19
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node
    mov x0, #OP_ARG
    mov x1, #FLAG_LIVE
    mov x2, #1
    mov w3, w20
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, #0
    bl  .Lemit_node

    mov x1, #CORE_SIZE
    mul x1, x21, x1
    ADRP_ADDR x2, _g_cores
    add x2, x2, x1
    ldr w3, [x2, #CORE_OFF_RET_FLT]
    mov x1, #FLAG_LIVE
    cbz w3, .Ledb_call
    orr x1, x1, #FLAG_FLOAT
.Ledb_call:
    mov x0, #OP_CORE_CALL
    mov x2, #2
    mov x3, #WIRE_NONE
    mov x4, #WIRE_NONE
    mov x5, #WIRE_NONE
    mov x6, x21
    bl  .Lemit_node
    ADRP_ADDR x1, _s_core_ret_cls
    ldr w2, [x1, x21, lsl #2]
    ADRP_ADDR x1, _s_wire_cls
    strb w2, [x1, w0, uxtw]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// .Llookup_class(x0 = ptr, x1 = len) -> x0 = cid (0..MAX_CLASSES-1) or -1
.Llookup_class:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADRP_ADDR x0, _s_num_classes
    ldr x21, [x0]
    mov x22, #0
.Llcls_lp:
    cmp x22, x21
    b.ge .Llcls_no
    mov x2, #CLASS_SIZE
    mul x2, x22, x2
    ADRP_ADDR x3, _s_classes
    add x3, x3, x2
    ldr x2, [x3, #0]
    ldr w3, [x3, #8]
    mov x0, x19
    mov x1, x20
    bl  _rt_streq
    cbnz x0, .Llcls_yes
    add x22, x22, #1
    b   .Llcls_lp
.Llcls_yes:
    mov x0, x22
    b   .Llcls_ret
.Llcls_no:
    mov x0, #-1
.Llcls_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// .Llookup_method(x0 = cid, x1 = name_ptr, x2 = name_len) -> x0 = core_id or -1
.Llookup_method:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // cid
    mov x20, x1                     // ptr
    mov x21, x2                     // len
    ADRP_ADDR x0, _g_core_count
    ldr x22, [x0]
    mov x23, #1
.Llm_lp:
    cmp x23, x22
    b.ge .Llm_no
    ADRP_ADDR x0, _s_core_owner_cls
    ldr w1, [x0, x23, lsl #2]
    cmp w1, w19
    b.ne .Llm_next
    mov x2, #CORE_SIZE
    mul x2, x23, x2
    ADRP_ADDR x3, _g_cores
    add x3, x3, x2
    ldr x2, [x3, #CORE_OFF_NAME_PTR]
    ldr w3, [x3, #CORE_OFF_NAME_LEN]
    mov x0, x20
    mov x1, x21
    bl  _rt_streq
    cbnz x0, .Llm_yes
.Llm_next:
    add x23, x23, #1
    b   .Llm_lp
.Llm_yes:
    mov x0, x23
    b   .Llm_ret
.Llm_no:
    mov x0, #-1
.Llm_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// .Llookup_field(x0 = cid, x1 = ptr, x2 = len) -> x0 = fidx (0..15) or -1
.Llookup_field:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x3, #CLASS_SIZE
    mul x3, x0, x3
    ADRP_ADDR x4, _s_classes
    add x19, x4, x3                 // class_ptr
    mov x20, x1                     // ptr
    mov x21, x2                     // len
    ldr w22, [x19, #12]             // num_fields
    mov x23, #0
.Llf_lp:
    cmp x23, x22
    b.ge .Llf_no
    add x4, x19, #24
    ldr x2, [x4, x23, lsl #3]
    add x4, x19, #152
    ldr x3, [x4, x23, lsl #3]
    mov x0, x20
    mov x1, x21
    bl  _rt_streq
    cbnz x0, .Llf_yes
    add x23, x23, #1
    b   .Llf_lp
.Llf_yes:
    mov x0, x23
    b   .Llf_ret
.Llf_no:
    mov x0, #-1
.Llf_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// .Lfind_or_add_field(x0 = cid, x1 = ptr, x2 = len) -> x0 = fidx (0..15)
.Lfind_or_add_field:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl  .Llookup_field
    cmp x0, #0
    b.ge .Lfoaf_ret
    mov x3, #CLASS_SIZE
    mul x3, x19, x3
    ADRP_ADDR x4, _s_classes
    add x4, x4, x3
    ldr w0, [x4, #12]               // fidx = num_fields
    cmp w0, #MAX_FIELDS
    b.ge .Lfoaf_full
    add w5, w0, #1
    str w5, [x4, #12]
    add x5, x4, #24
    str x20, [x5, x0, lsl #3]       // field_ptrs[fidx]
    add x5, x4, #152
    str x21, [x5, x0, lsl #3]       // field_lens[fidx]
    add x5, x4, #280
    strb wzr, [x5, x0]              // field_is_flt[fidx] = 0
    add x5, x4, #296
    mov w6, #-1
    strb w6, [x5, x0]               // field_cls[fidx] = -1
.Lfoaf_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
.Lfoaf_full:
    ADRP_ADDR x0, _str_err_fields
    bl  _rt_die

// .Lparse_type_tok(x0 = tok_ptr) -> x0 = kind (0=int/other, 1=float, 2=ptr, 3=fptr, 4=class), x1 = cid
// Supports BOTH plain identifiers (`float`, `ptr`, `fptr`, `Vec3`) AND quoted forward refs (`'Vec3'`)!
.Lparse_type_tok:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldrh w1, [x0, #TOK_OFF_KIND]
    cmp w1, #TOK_IDENT
    b.eq .Lptt_id
    cmp w1, #TOK_STR
    b.ne .Lptt_none
    // String forward-ref `'Vec3'`: ptr = _g_str_pool + val, len = tok.len
    ldr x2, [x0, #TOK_OFF_VAL]
    ADRP_ADDR x3, _g_str_pool
    add x19, x3, x2
    ldrh w20, [x0, #TOK_OFF_LEN]
    b   .Lptt_match
.Lptt_id:
    ldr x19, [x0, #TOK_OFF_VAL]
    ldrh w20, [x0, #TOK_OFF_LEN]
.Lptt_match:
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_bi_float
    mov x3, #5
    bl  _rt_streq
    cbnz x0, .Lptt_flt
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_ty_ptr
    mov x3, #3
    bl  _rt_streq
    cbnz x0, .Lptt_ptr
    mov x0, x19
    mov x1, x20
    ADRP_ADDR x2, _str_ty_fptr
    mov x3, #4
    bl  _rt_streq
    cbnz x0, .Lptt_fptr
    mov x0, x19
    mov x1, x20
    bl  .Llookup_class
    cmp x0, #0
    b.lt .Lptt_none
    mov x1, x0                      // cid
    mov x0, #4
    b   .Lptt_ret
.Lptt_flt:
    mov x0, #1
    mov x1, #-1
    b   .Lptt_ret
.Lptt_ptr:
    mov x0, #2
    mov x1, #-1
    b   .Lptt_ret
.Lptt_fptr:
    mov x0, #3
    mov x1, #-1
    b   .Lptt_ret
.Lptt_none:
    mov x0, #0
    mov x1, #-1
.Lptt_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// .Lregister_class_method(x0=cid, x1=core_id, x2=name_ptr, x3=name_len, x4=def_tok_idx)
// Hooks __init__ (and scans `self.f = ...` to pre-register fields!) and __add__/__sub__/__mul__/__neg__!
.Lregister_class_method:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // cid
    mov x20, x1                     // core_id
    mov x21, x2                     // name_ptr
    mov x22, x3                     // name_len
    mov x23, x4                     // def_tok_idx

    mov x5, #CLASS_SIZE
    mul x5, x19, x5
    ADRP_ADDR x6, _s_classes
    add x24, x6, x5                 // class_ptr

    // Check __add__
    mov x0, x21
    mov x1, x22
    ADRP_ADDR x2, _str_dunder_add
    mov x3, #7
    bl  _rt_streq
    cbz x0, .Lrcm_sub
    str w20, [x24, #312]
    b   .Lrcm_done
.Lrcm_sub:
    mov x0, x21
    mov x1, x22
    ADRP_ADDR x2, _str_dunder_sub
    mov x3, #7
    bl  _rt_streq
    cbz x0, .Lrcm_mul
    str w20, [x24, #316]
    b   .Lrcm_done
.Lrcm_mul:
    mov x0, x21
    mov x1, x22
    ADRP_ADDR x2, _str_dunder_mul
    mov x3, #7
    bl  _rt_streq
    cbz x0, .Lrcm_neg
    str w20, [x24, #320]
    b   .Lrcm_done
.Lrcm_neg:
    mov x0, x21
    mov x1, x22
    ADRP_ADDR x2, _str_dunder_neg
    mov x3, #7
    bl  _rt_streq
    cbz x0, .Lrcm_init
    str w20, [x24, #324]
    b   .Lrcm_done
.Lrcm_init:
    mov x0, x21
    mov x1, x22
    ADRP_ADDR x2, _str_dunder_init
    mov x3, #8
    bl  _rt_streq
    cbz x0, .Lrcm_done
    str w20, [x24, #16]             // init_core_id = core_id

    // Collect __init__ param names into [sp+0..63] ptrs and [sp+64..127] lens
    sub sp, sp, #128
    ADRP_ADDR x25, _g_tokens
    ADRP_ADDR x0, _g_tok_count
    ldr x26, [x0]
    add x5, x23, #3                 // after `def __init__ (`
    mov x6, #0                      // pidx = 0
.Lrcm_plp:
    cmp x5, x26
    b.ge .Lrcm_body
    add x7, x25, x5, lsl #4
    ldrh w8, [x7, #TOK_OFF_KIND]
    cmp w8, #TOK_RPAREN
    b.eq .Lrcm_body
    cmp w8, #TOK_IDENT
    b.ne .Lrcm_pnext
    cmp x6, #8
    b.ge .Lrcm_pnext
    ldr x9, [x7, #TOK_OFF_VAL]
    ldrh w10, [x7, #TOK_OFF_LEN]
    str x9, [sp, x6, lsl #3]
    add x11, sp, #64
    str x10, [x11, x6, lsl #3]
    add x6, x6, #1
    // Skip optional `: type`
    add x12, x5, #1
    cmp x12, x26
    b.ge .Lrcm_pnext
    add x13, x25, x12, lsl #4
    ldrh w8, [x13, #TOK_OFF_KIND]
    cmp w8, #TOK_COLON
    b.ne .Lrcm_pnext
    add x5, x5, #2
.Lrcm_pnext:
    add x5, x5, #1
    b   .Lrcm_plp

    // Find TOK_INDENT of __init__ body and scan for `self.<field> = <rhs>`
.Lrcm_body:
    mov x21, x6                     // nparams
.Lrcm_find_ind:
    cmp x5, x26
    b.ge .Lrcm_init_end
    add x7, x25, x5, lsl #4
    ldrh w8, [x7, #TOK_OFF_KIND]
    add x5, x5, #1
    cmp w8, #TOK_INDENT
    b.ne .Lrcm_find_ind

    mov x22, #1                     // depth = 1
.Lrcm_scan:
    cmp x5, x26
    b.ge .Lrcm_init_end
    add x7, x25, x5, lsl #4
    ldrh w8, [x7, #TOK_OFF_KIND]
    cmp w8, #TOK_INDENT
    b.ne .Lrcm_s_ded
    add x22, x22, #1
    add x5, x5, #1
    b   .Lrcm_scan
.Lrcm_s_ded:
    cmp w8, #TOK_DEDENT
    b.ne .Lrcm_s_self
    sub x22, x22, #1
    add x5, x5, #1
    cbz x22, .Lrcm_init_end
    b   .Lrcm_scan
.Lrcm_s_self:
    // Match pattern: IDENT("self") DOT IDENT(field) ASSIGN <rhs>
    cmp w8, #TOK_IDENT
    b.ne .Lrcm_s_next
    add x9, x5, #4
    cmp x9, x26
    b.ge .Lrcm_s_next
    add x10, x25, x5, lsl #4
    ldr x0, [x10, #TOK_OFF_VAL]
    ldrh w1, [x10, #TOK_OFF_LEN]
    stp x5, xzr, [sp, #-16]!
    ADRP_ADDR x2, _str_kw_self
    mov x3, #4
    bl  _rt_streq
    ldp x5, xzr, [sp], #16
    cbz x0, .Lrcm_s_next
    add x10, x5, #1
    add x10, x25, x10, lsl #4
    ldrh w8, [x10, #TOK_OFF_KIND]
    cmp w8, #TOK_DOT
    b.ne .Lrcm_s_next
    add x10, x5, #2
    add x10, x25, x10, lsl #4
    ldrh w8, [x10, #TOK_OFF_KIND]
    cmp w8, #TOK_IDENT
    b.ne .Lrcm_s_next
    add x11, x5, #3
    add x11, x25, x11, lsl #4
    ldrh w8, [x11, #TOK_OFF_KIND]
    cmp w8, #TOK_ASSIGN
    b.ne .Lrcm_s_next

    // Register field!
    stp x5, xzr, [sp, #-16]!
    mov x0, x19                     // cid
    ldr x1, [x10, #TOK_OFF_VAL]     // field ptr
    ldrh w2, [x10, #TOK_OFF_LEN]    // field len
    bl  .Lfind_or_add_field         // x0 = fidx
    mov x12, x0                     // fidx
    ldp x5, xzr, [sp], #16

    // Infer field_is_flt / field_cls from <rhs> at x5+4
    add x10, x5, #4
    add x10, x25, x10, lsl #4
    ldrh w8, [x10, #TOK_OFF_KIND]
    cmp w8, #TOK_FLOAT
    b.ne .Lrcm_rhs_id
    add x11, x24, #280
    mov w8, #1
    strb w8, [x11, x12]
    b   .Lrcm_s_next
.Lrcm_rhs_id:
    cmp w8, #TOK_IDENT
    b.ne .Lrcm_s_next
    // Check if <rhs> matches one of __init__'s params 0..x21-1
    mov x13, #0
.Lrcm_mp_lp:
    cmp x13, x21
    b.ge .Lrcm_rhs_cls
    stp x5, x10, [sp, #-32]!
    stp x12, x13, [sp, #16]
    ldr x0, [x10, #TOK_OFF_VAL]
    ldrh w1, [x10, #TOK_OFF_LEN]
    add x14, sp, #32                // param_ptrs base
    ldr x2, [x14, x13, lsl #3]
    add x14, sp, #96                // param_lens base
    ldr x3, [x14, x13, lsl #3]
    bl  _rt_streq
    ldp x12, x13, [sp, #16]
    ldp x5, x10, [sp], #32
    cbnz x0, .Lrcm_mp_hit
    add x13, x13, #1
    b   .Lrcm_mp_lp
.Lrcm_mp_hit:
    // Copy float bit from core.param_float_mask & class ID from _s_core_pcls[core_id*8 + x13]
    mov x14, #CORE_SIZE
    mul x14, x20, x14
    ADRP_ADDR x15, _g_cores
    add x15, x15, x14
    ldr w8, [x15, #CORE_OFF_PFLT_MSK]
    lsr w8, w8, w13
    and w8, w8, #1
    cbz w8, .Lrcm_mp_cls
    add x11, x24, #280
    strb w8, [x11, x12]
.Lrcm_mp_cls:
    lsl x14, x20, #3
    add x14, x14, x13
    ADRP_ADDR x15, _s_core_pcls
    ldrsb w8, [x15, x14]
    cmp w8, #0
    b.lt .Lrcm_s_next
    add x11, x24, #296
    strb w8, [x11, x12]
    b   .Lrcm_s_next
.Lrcm_rhs_cls:
    // Check if <rhs> is a class constructor `ClassName(...)`
    stp x5, x12, [sp, #-16]!
    ldr x0, [x10, #TOK_OFF_VAL]
    ldrh w1, [x10, #TOK_OFF_LEN]
    bl  .Llookup_class
    ldp x5, x12, [sp], #16
    cmp x0, #0
    b.lt .Lrcm_s_next
    add x11, x24, #296
    strb w0, [x11, x12]
.Lrcm_s_next:
    add x5, x5, #1
    b   .Lrcm_scan

.Lrcm_init_end:
    add sp, sp, #128
.Lrcm_done:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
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
_str_ty_tuple:      .asciz "tuple"
_str_mod_math:      .asciz "math"
_str_math_fabs:     .asciz "fabs"
_str_math_floor:    .asciz "floor"
_str_kw_self:       .asciz "self"
_str_dunder_init:   .asciz "__init__"
_str_dunder_add:    .asciz "__add__"
_str_dunder_sub:    .asciz "__sub__"
_str_dunder_mul:    .asciz "__mul__"
_str_dunder_neg:    .asciz "__neg__"
_str_err_import:    .asciz "pyfabric: only 'import math' is supported"
_str_err_attr:      .asciz "pyfabric: unknown attribute or method"
_str_err_fields:    .asciz "pyfabric: too many class fields (max 16)\n"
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
_s_num_classes:     .space 8
_s_ps_cur_cls:      .space 8
_s_last_arr_cls:    .space 8
_s_last_id_ecls:    .space 8
_s_last_call_core:  .space 8
_s_classes:         .space (MAX_CLASSES * CLASS_SIZE)
_s_core_owner_cls:  .space (MAX_CORES * 4)
_s_core_ret_cls:    .space (MAX_CORES * 4)
_s_core_ret_fmask:  .space (MAX_CORES * 4)
_s_core_pcls:       .space (MAX_CORES * 8)
_s_core_ret_lcls:   .space (MAX_CORES * 8)
_s_var_cls:         .space MAX_LOCALS
_s_var_elem_cls:    .space MAX_LOCALS
_s_glob_cls:        .space MAX_GLOBALS
_s_glob_elem_cls:   .space MAX_GLOBALS
_s_wire_cls:        .space MAX_NODES
