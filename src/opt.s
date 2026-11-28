// ============================================================================
// PyFabric — FPGA Logic Synthesis Optimizer (Pure ARM64 Assembly)
// Passes:
//   1. Constant Propagation, Algebraic Simplification & Power-of-2 Strength Reduction
//   2. DSP Slice Fusion (MADD, MSUB, Shifted-ADD)
//   3. Dead-Wire Pruning (Backwards Liveness DCE)
// ============================================================================
.include "defs.inc"

TEXT_SEC
.align 2

// ----------------------------------------------------------------------------
// _opt_netlist: Optimize all IP Cores in _g_cores[0.._g_core_count-1]
// ----------------------------------------------------------------------------
.globl _opt_netlist
_opt_netlist:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    // Reset optimizer telemetry counters
    ADRP_ADDR x0, _g_stat_const_fold
    str xzr, [x0]
    ADRP_ADDR x0, _g_stat_dsp_fusions
    str xzr, [x0]
    ADRP_ADDR x0, _g_stat_dead_pruned
    str xzr, [x0]
    ADRP_ADDR x0, _g_stat_nodes_live
    str xzr, [x0]

    ADRP_ADDR x19, _g_cores
    ADRP_ADDR x0, _g_core_count
    ldr x20, [x0]
    mov x21, #0                     // core_id

.Lopt_core_loop:
    cmp x21, x20
    b.ge .Lopt_done
    mov x0, #CORE_SIZE
    mul x0, x21, x0
    add x0, x19, x0
    ldr w22, [x0, #CORE_OFF_START]  // start_node
    ldr w23, [x0, #CORE_OFF_END]    // end_node

    // Pass 1: Constant Propagation & Strength Reduction
    mov x0, x22
    mov x1, x23
    bl  .Lpass_const_and_sr

    // Pass 2: DSP Slice Fusion (MADD, MSUB, ADD_SHL)
    mov x0, x22
    mov x1, x23
    bl  .Lpass_dsp_fusion

    // Pass 3: Dead-Wire Pruning (Backwards Liveness DCE)
    mov x0, x22
    mov x1, x23
    bl  .Lpass_dce

    add x21, x21, #1
    b   .Lopt_core_loop

.Lopt_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ----------------------------------------------------------------------------
// Helper: .Lresolve_copy(w0 = wire_id) -> w0 = underlying wire after OP_COPY chain
// ----------------------------------------------------------------------------
.Lresolve_copy:
    CMP_WIRE_NONE w0
    b.eq .Lrc_ret
    ADRP_ADDR x9, _g_nodes
.Lrc_loop:
    add x10, x9, w0, uxtw #4
    ldrb w11, [x10, #NODE_OFF_OP]
    cmp w11, #OP_COPY
    b.ne .Lrc_ret
    ldrh w0, [x10, #NODE_OFF_IN0]
    CMP_WIRE_NONE w0
    b.ne .Lrc_loop
.Lrc_ret:
    ret

// Helper: .Ladd_const_val(x0 = int64 val) -> w0 = const_pool index
.Ladd_const_val:
    ADRP_ADDR x9, _g_const_count
    ldr x10, [x9]
    mov x11, #MAX_CONSTS
    cmp x10, x11
    b.ge .Lacv_oom
    add x11, x10, #1
    str x11, [x9]
    ADRP_ADDR x12, _g_const_pool
    str x0, [x12, x10, lsl #3]
    mov w0, w10
    ret
.Lacv_oom:
    ADRP_ADDR x0, _str_err_opt_consts
    bl  _rt_die

// Helper: .Lis_pow2(x0 = val) -> x0 = k (0..62) if val == 2^k, else -1
.Lis_pow2:
    cmp x0, #0
    b.le .Lp2_no
    sub x1, x0, #1
    tst x0, x1
    b.ne .Lp2_no
    rbit x2, x0
    clz x0, x2
    ret
.Lp2_no:
    mov x0, #-1
    ret

// Helper: .Lrewrite_const(x0 = node_ptr, x1 = int64 val, x2 = extra_flags)
.Lrewrite_const:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x2
    mov x0, x1
    cmp x1, #0
    b.lt .Lrwc_add
    orr x20, x20, #FLAG_NONNEG
.Lrwc_add:
    orr x20, x20, #FLAG_PURE
    bl  .Ladd_const_val
    mov w1, #OP_CONST
    strb w1, [x19, #NODE_OFF_OP]
    strb w20, [x19, #NODE_OFF_FLAGS]
    mov w2, #WIRE_NONE
    strh w2, [x19, #NODE_OFF_IN0]
    strh w2, [x19, #NODE_OFF_IN1]
    strh w2, [x19, #NODE_OFF_IN2]
    str  w0, [x19, #NODE_OFF_IMM]
    // Increment stat
    ADRP_ADDR x3, _g_stat_const_fold
    ldr x4, [x3]
    add x4, x4, #1
    str x4, [x3]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ----------------------------------------------------------------------------
// Pass 1: Constant Propagation, Copy Bypass, Algebraic & Power-of-2 SR
// x0 = start_node, x1 = end_node
// ----------------------------------------------------------------------------
.Lpass_const_and_sr:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    mov x19, x0                     // i = start
    mov x20, x1                     // end
    ADRP_ADDR x21, _g_nodes
    ADRP_ADDR x22, _g_const_pool

.Lp1_loop:
    cmp x19, x20
    b.ge .Lp1_done
    add x23, x21, x19, lsl #4       // node_ptr = &_g_nodes[i]

    // First bypass OP_COPY chains on in0, in1, in2
    ldrh w0, [x23, #NODE_OFF_IN0]
    bl  .Lresolve_copy
    strh w0, [x23, #NODE_OFF_IN0]
    mov w24, w0                     // in0

    ldrh w0, [x23, #NODE_OFF_IN1]
    bl  .Lresolve_copy
    strh w0, [x23, #NODE_OFF_IN1]
    mov w25, w0                     // in1

    ldrh w0, [x23, #NODE_OFF_IN2]
    bl  .Lresolve_copy
    strh w0, [x23, #NODE_OFF_IN2]
    mov w26, w0                     // in2

    ldrb w8, [x23, #NODE_OFF_OP]

    // --- Unary constant folding (NEG, BITNOT, LNOT, ABS) ---
    cmp w8, #OP_NEG
    b.lt .Lp1_chk_bin
    cmp w8, #OP_ABS
    b.gt .Lp1_chk_mux
    add x1, x21, w24, uxtw #4
    ldrb w2, [x1, #NODE_OFF_OP]
    cmp w2, #OP_CONST
    b.ne .Lp1_next
    ldr w3, [x1, #NODE_OFF_IMM]
    ldr x4, [x22, x3, lsl #3]       // val0
    mov x2, #0
    cmp w8, #OP_NEG
    b.ne .Lp1_un_not
    neg x1, x4
    b   .Lp1_un_fold
.Lp1_un_not:
    cmp w8, #OP_BITNOT
    b.ne .Lp1_un_lnot
    mvn x1, x4
    b   .Lp1_un_fold
.Lp1_un_lnot:
    cmp w8, #OP_LNOT
    b.ne .Lp1_un_abs
    cmp x4, #0
    cset x1, eq
    mov x2, #FLAG_BOOL
    b   .Lp1_un_fold
.Lp1_un_abs:
    cmp x4, #0
    csneg x1, x4, x4, ge
.Lp1_un_fold:
    mov x0, x23
    bl  .Lrewrite_const
    b   .Lp1_next

    // --- MUX with constant selector ---
.Lp1_chk_mux:
    cmp w8, #OP_MUX
    b.ne .Lp1_chk_bin
    add x1, x21, w26, uxtw #4       // cond node (in2)
    ldrb w2, [x1, #NODE_OFF_OP]
    cmp w2, #OP_CONST
    b.ne .Lp1_next
    ldr w3, [x1, #NODE_OFF_IMM]
    ldr x4, [x22, x3, lsl #3]
    mov w5, #OP_COPY
    strb w5, [x23, #NODE_OFF_OP]
    cmp x4, #0
    csel w6, w24, w25, ne           // in0 if cond != 0 else in1
    strh w6, [x23, #NODE_OFF_IN0]
    mov w7, #WIRE_NONE
    strh w7, [x23, #NODE_OFF_IN1]
    strh w7, [x23, #NODE_OFF_IN2]
    ADRP_ADDR x3, _g_stat_const_fold
    ldr x4, [x3]
    add x4, x4, #1
    str x4, [x3]
    b   .Lp1_next

    // --- Binary pure ops (OP_ADD..OP_SHR, OP_CMP) ---
.Lp1_chk_bin:
    cmp w8, #OP_ADD
    b.lt .Lp1_next
    cmp w8, #OP_SHR
    b.le .Lp1_is_bin
    cmp w8, #OP_CMP
    b.ne .Lp1_next

.Lp1_is_bin:
    add x9, x21, w24, uxtw #4       // node(in0)
    add x10, x21, w25, uxtw #4      // node(in1)
    ldrb w11, [x9, #NODE_OFF_OP]
    ldrb w12, [x10, #NODE_OFF_OP]

    // Case A: BOTH in0 and in1 are OP_CONST -> compile-time evaluation!
    cmp w11, #OP_CONST
    b.ne .Lp1_chk_sr
    cmp w12, #OP_CONST
    b.ne .Lp1_chk_sr

    ldr w3, [x9, #NODE_OFF_IMM]
    ldr x4, [x22, x3, lsl #3]       // lhs
    ldr w3, [x10, #NODE_OFF_IMM]
    ldr x5, [x22, x3, lsl #3]       // rhs
    mov x2, #0                      // extra flags

    cmp w8, #OP_ADD
    b.ne .Lcf_sub
    add x1, x4, x5
    b   .Lcf_apply
.Lcf_sub:
    cmp w8, #OP_SUB
    b.ne .Lcf_mul
    sub x1, x4, x5
    b   .Lcf_apply
.Lcf_mul:
    cmp w8, #OP_MUL
    b.ne .Lcf_div
    mul x1, x4, x5
    b   .Lcf_apply
.Lcf_div:
    cmp w8, #OP_DIV
    b.ne .Lcf_mod
    cbz x5, .Lp1_next               // don't fold div by 0
    sdiv x6, x4, x5
    msub x7, x6, x5, x4
    eor x13, x7, x5
    cmp x7, #0
    ccmp x13, #0, #0, ne
    cset x14, lt
    sub x1, x6, x14
    b   .Lcf_apply
.Lcf_mod:
    cmp w8, #OP_MOD
    b.ne .Lcf_and
    cbz x5, .Lp1_next
    sdiv x6, x4, x5
    msub x7, x6, x5, x4
    eor x13, x7, x5
    cmp x7, #0
    ccmp x13, #0, #0, ne
    add x14, x7, x5
    csel x1, x14, x7, lt
    b   .Lcf_apply
.Lcf_and:
    cmp w8, #OP_AND
    b.ne .Lcf_or
    and x1, x4, x5
    b   .Lcf_apply
.Lcf_or:
    cmp w8, #OP_OR
    b.ne .Lcf_xor
    orr x1, x4, x5
    b   .Lcf_apply
.Lcf_xor:
    cmp w8, #OP_XOR
    b.ne .Lcf_shl
    eor x1, x4, x5
    b   .Lcf_apply
.Lcf_shl:
    cmp w8, #OP_SHL
    b.ne .Lcf_shr
    lsl x1, x4, x5
    b   .Lcf_apply
.Lcf_shr:
    cmp w8, #OP_SHR
    b.ne .Lcf_cmp
    asr x1, x4, x5
    b   .Lcf_apply
.Lcf_cmp:
    ldrb w6, [x23, #NODE_OFF_AUX]
    mov x2, #FLAG_BOOL
    cmp x4, x5
    mov x1, #0
    cmp w6, #CC_EQ
    b.ne .Lcfc_ne
    cmp x4, x5
    cset x1, eq
    b   .Lcf_apply
.Lcfc_ne:
    cmp w6, #CC_NE
    b.ne .Lcfc_lt
    cmp x4, x5
    cset x1, ne
    b   .Lcf_apply
.Lcfc_lt:
    cmp w6, #CC_LT
    b.ne .Lcfc_le
    cmp x4, x5
    cset x1, lt
    b   .Lcf_apply
.Lcfc_le:
    cmp w6, #CC_LE
    b.ne .Lcfc_gt
    cmp x4, x5
    cset x1, le
    b   .Lcf_apply
.Lcfc_gt:
    cmp w6, #CC_GT
    b.ne .Lcfc_ge
    cmp x4, x5
    cset x1, gt
    b   .Lcf_apply
.Lcfc_ge:
    cmp x4, x5
    cset x1, ge
.Lcf_apply:
    mov x0, x23
    bl  .Lrewrite_const
    b   .Lp1_next

    // Case B: Algebraic identity & Power-of-2 Strength Reduction (when in1 is CONST)
.Lp1_chk_sr:
    // If commutative ADD/MUL and in0 is CONST (not in1), swap in0 <-> in1 so const is on RHS!
    cmp w11, #OP_CONST
    b.ne .Lp1_rhs_const
    cmp w8, #OP_ADD
    b.eq .Lp1_swap_lr
    cmp w8, #OP_MUL
    b.ne .Lp1_rhs_const
.Lp1_swap_lr:
    mov w0, w24
    mov w24, w25
    mov w25, w0
    strh w24, [x23, #NODE_OFF_IN0]
    strh w25, [x23, #NODE_OFF_IN1]
    mov x9, x10
    add x10, x21, w25, uxtw #4
    ldrb w12, [x10, #NODE_OFF_OP]

.Lp1_rhs_const:
    cmp w12, #OP_CONST
    b.ne .Lp1_next
    ldr w3, [x10, #NODE_OFF_IMM]
    ldr x5, [x22, x3, lsl #3]       // rhs constant C

    // x + 0 -> x, x - 0 -> x, or immediate ADD/SUB (#imm12 in 0..4095!)
    cmp w8, #OP_ADD
    b.eq .Lsr_add
    cmp w8, #OP_SUB
    b.eq .Lsr_sub
    b   .Lsr_mul

.Lsr_add:
    cbz x5, .Lsr_copy_lhs
    // If 0 < C <= 4095: OP_ADD_IMM(x, C) (skip if LHS is OP_MUL so DSP_MADD can still fuse!)
    add x6, x21, w24, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_MUL
    b.eq .Lp1_next
    cmp x5, #0
    b.gt .Lsr_add_pos
    // Negative C in [-4095, -1] -> OP_SUB_IMM(x, -C)
    neg x6, x5
    cmp x6, #4095
    b.gt .Lp1_next
    mov w1, #OP_SUB_IMM
    strb w1, [x23, #NODE_OFF_OP]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    str  w6, [x23, #NODE_OFF_IMM]
    b   .Lp1_next
.Lsr_add_pos:
    cmp x5, #4095
    b.gt .Lp1_next
    mov w1, #OP_ADD_IMM
    strb w1, [x23, #NODE_OFF_OP]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    str  w5, [x23, #NODE_OFF_IMM]
    b   .Lp1_next

.Lsr_sub:
    cbz x5, .Lsr_copy_lhs
    cmp x5, #0
    b.gt .Lsr_sub_pos
    neg x6, x5
    cmp x6, #4095
    b.gt .Lp1_next
    mov w1, #OP_ADD_IMM
    strb w1, [x23, #NODE_OFF_OP]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    str  w6, [x23, #NODE_OFF_IMM]
    b   .Lp1_next
.Lsr_sub_pos:
    cmp x5, #4095
    b.gt .Lp1_next
    mov w1, #OP_SUB_IMM
    strb w1, [x23, #NODE_OFF_OP]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    str  w5, [x23, #NODE_OFF_IMM]
    b   .Lp1_next

.Lsr_mul:
    cmp w8, #OP_MUL
    b.ne .Lsr_div
    cbz x5, .Lsr_zero
    cmp x5, #1
    b.eq .Lsr_copy_lhs
    // Small odd-multiplier shifted-add (1 cycle instead of 3-4 cycle MUL/MADD!):
    //   x * 3 -> add x, x, lsl #1
    //   x * 5 -> add x, x, lsl #2
    //   x * 9 -> add x, x, lsl #3
    mov w6, #1
    cmp x5, #3
    b.eq .Lsr_mul_addshl
    mov w6, #2
    cmp x5, #5
    b.eq .Lsr_mul_addshl
    mov w6, #3
    cmp x5, #9
    b.eq .Lsr_mul_addshl
    mov x0, x5
    bl  .Lis_pow2
    cmp x0, #0
    b.lt .Lp1_next
    // x * 2^k -> OP_SHL_IMM(x, k)
    mov w1, #OP_SHL_IMM
    strb w1, [x23, #NODE_OFF_OP]
    strb w0, [x23, #NODE_OFF_AUX]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    b   .Lp1_next
.Lsr_mul_addshl:
    mov w1, #OP_DSP_ADD_SHL
    strb w1, [x23, #NODE_OFF_OP]
    strb w6, [x23, #NODE_OFF_AUX]
    strh w24, [x23, #NODE_OFF_IN1]  // in1 = x (same as in0!)
    ADRP_ADDR x11, _g_stat_dsp_fusions
    ldr x12, [x11]
    add x12, x12, #1
    str x12, [x11]
    b   .Lp1_next

.Lsr_div:
    cmp w8, #OP_DIV
    b.ne .Lsr_mod
    cmp x5, #1
    b.eq .Lsr_copy_lhs
    mov x0, x5
    bl  .Lis_pow2
    cmp x0, #0
    b.lt .Lp1_next
    // Python floor div x // 2^k == arithmetic shift right x >> k (exact for ALL signed ints!)
    mov w1, #OP_SHR_IMM
    strb w1, [x23, #NODE_OFF_OP]
    strb w0, [x23, #NODE_OFF_AUX]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    b   .Lp1_next

.Lsr_mod:
    cmp w8, #OP_MOD
    b.ne .Lsr_shl
    mov x0, x5
    bl  .Lis_pow2
    cmp x0, #0
    b.lt .Lp1_next
    // Python mod x % 2^k == x & (2^k - 1) (exact for ALL signed ints, result is NONNEG!)
    sub x0, x5, #1
    bl  .Ladd_const_val
    mov w1, #OP_AND_IMM
    strb w1, [x23, #NODE_OFF_OP]
    ldrb w2, [x23, #NODE_OFF_FLAGS]
    orr w2, w2, #FLAG_NONNEG
    strb w2, [x23, #NODE_OFF_FLAGS]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    str  w0, [x23, #NODE_OFF_IMM]
    b   .Lp1_next

.Lsr_shl:
    cmp w8, #OP_SHL
    b.ne .Lsr_shr
    cmp x5, #0
    b.lt .Lp1_next
    cmp x5, #63
    b.gt .Lp1_next
    mov w1, #OP_SHL_IMM
    strb w1, [x23, #NODE_OFF_OP]
    strb w5, [x23, #NODE_OFF_AUX]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    b   .Lp1_next

.Lsr_shr:
    cmp w8, #OP_SHR
    b.ne .Lsr_cmp_imm
    cmp x5, #0
    b.lt .Lp1_next
    cmp x5, #63
    b.gt .Lp1_next
    mov w1, #OP_SHR_IMM
    strb w1, [x23, #NODE_OFF_OP]
    strb w5, [x23, #NODE_OFF_AUX]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    b   .Lp1_next

.Lsr_cmp_imm:
    cmp w8, #OP_CMP
    b.ne .Lp1_next
    cmp x5, #0
    b.lt .Lp1_next
    cmp x5, #4095
    b.gt .Lp1_next
    mov w1, #OP_CMP_IMM
    strb w1, [x23, #NODE_OFF_OP]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    str  w5, [x23, #NODE_OFF_IMM]
    b   .Lp1_next

.Lsr_zero:
    mov x0, x23
    mov x1, #0
    mov x2, #0
    bl  .Lrewrite_const
    b   .Lp1_next

.Lsr_copy_lhs:
    mov w1, #OP_COPY
    strb w1, [x23, #NODE_OFF_OP]
    mov w2, #WIRE_NONE
    strh w2, [x23, #NODE_OFF_IN1]
    ADRP_ADDR x3, _g_stat_const_fold
    ldr x4, [x3]
    add x4, x4, #1
    str x4, [x3]

.Lp1_next:
    add x19, x19, #1
    b   .Lp1_loop

.Lp1_done:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ----------------------------------------------------------------------------
// Pass 2: DSP Slice Fusion (MADD, MSUB, Shifted-ADD)
// x0 = start_node, x1 = end_node
// ----------------------------------------------------------------------------
.Lpass_dsp_fusion:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    mov x19, x0                     // i = start
    mov x20, x1                     // end
    mov x22, x0                     // block_start = start
    ADRP_ADDR x21, _g_nodes

.Lp2_loop:
    cmp x19, x20
    b.ge .Lp2_done
    add x2, x21, x19, lsl #4
    ldrb w3, [x2, #NODE_OFF_OP]

    // Track basic-block boundaries for safe domination
    cmp w3, #OP_LABEL
    b.eq .Lp2_new_bb
    cmp w3, #OP_JMP
    b.eq .Lp2_new_bb
    cmp w3, #OP_BRZ
    b.eq .Lp2_try_br
    cmp w3, #OP_BRNZ
    b.eq .Lp2_try_br

    cmp w3, #OP_ADD
    b.eq .Lp2_try_add
    cmp w3, #OP_SUB
    b.eq .Lp2_try_sub
    cmp w3, #OP_FADD
    b.eq .Lp2_try_fadd
    cmp w3, #OP_FSUB
    b.eq .Lp2_try_fsub
    cmp w3, #OP_MUX
    b.eq .Lp2_try_mux
    b   .Lp2_next

    // Fuse OP_BRZ / OP_BRNZ consuming OP_CMP or OP_CMP_IMM -> OP_BR_CMP / OP_BR_CMP_IMM!
.Lp2_try_br:
    ldrh w4, [x2, #NODE_OFF_IN0]    // cond wire
    cmp x4, x22
    b.lt .Lp2_new_bb
    add x6, x21, w4, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_CMP
    b.eq .Lp2_fuse_brcmp
    cmp w7, #OP_FCMP
    b.eq .Lp2_fuse_brfcmp
    cmp w7, #OP_CMP_IMM
    b.ne .Lp2_new_bb
    // OP_BR_CMP_IMM: in0 = cmp.in0, next = cmp.imm (u12), aux = cc (inverted for BRZ), imm = label
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldr  w9, [x6, #NODE_OFF_IMM]
    ldrb w10, [x6, #NODE_OFF_AUX]
    cmp w3, #OP_BRZ
    b.ne .Lp2_bci_go
    eor w10, w10, #1                // negate CC for BRZ!
.Lp2_bci_go:
    mov w11, #OP_BR_CMP_IMM
    strb w11, [x2, #NODE_OFF_OP]
    strb w10, [x2, #NODE_OFF_AUX]
    strh w8,  [x2, #NODE_OFF_IN0]
    mov w12, #WIRE_NONE
    strh w12, [x2, #NODE_OFF_IN1]
    strh w9,  [x2, #NODE_OFF_NEXT]
    b   .Lp2_new_bb

.Lp2_fuse_brcmp:
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrh w9, [x6, #NODE_OFF_IN1]
    ldrb w10, [x6, #NODE_OFF_AUX]
    cmp w3, #OP_BRZ
    b.ne .Lp2_bc_go
    eor w10, w10, #1
.Lp2_bc_go:
    mov w11, #OP_BR_CMP
    strb w11, [x2, #NODE_OFF_OP]
    strb w10, [x2, #NODE_OFF_AUX]
    strh w8,  [x2, #NODE_OFF_IN0]
    strh w9,  [x2, #NODE_OFF_IN1]
    b   .Lp2_new_bb

.Lp2_fuse_brfcmp:
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrh w9, [x6, #NODE_OFF_IN1]
    ldrb w10, [x6, #NODE_OFF_AUX]
    cmp w3, #OP_BRZ
    b.ne .Lp2_bfc_go
    eor w10, w10, #1
.Lp2_bfc_go:
    mov w11, #OP_BR_FCMP
    strb w11, [x2, #NODE_OFF_OP]
    strb w10, [x2, #NODE_OFF_AUX]
    strh w8,  [x2, #NODE_OFF_IN0]
    strh w9,  [x2, #NODE_OFF_IN1]
    b   .Lp2_new_bb

    // Fuse OP_MUX consuming OP_CMP_IMM -> OP_MUX_CMP_IMM (eliminates cset in Collatz!)
.Lp2_try_mux:
    ldrh w4, [x2, #NODE_OFF_IN2]    // cond wire
    cmp x4, x22
    b.lt .Lp2_next
    add x6, x21, w4, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_CMP_IMM
    b.ne .Lp2_next
    ldrh w8, [x6, #NODE_OFF_IN0]    // lhs of cmp
    ldr  w9, [x6, #NODE_OFF_IMM]    // imm12
    ldrb w10, [x6, #NODE_OFF_AUX]   // cc
    mov w11, #OP_MUX_CMP_IMM
    strb w11, [x2, #NODE_OFF_OP]
    strb w10, [x2, #NODE_OFF_AUX]
    strh w8,  [x2, #NODE_OFF_IN2]
    str  w9,  [x2, #NODE_OFF_IMM]
    b   .Lp2_next

.Lp2_new_bb:
    add x22, x19, #1
    b   .Lp2_next

.Lp2_try_add:
    ldrh w4, [x2, #NODE_OFF_IN0]    // a
    ldrh w5, [x2, #NODE_OFF_IN1]    // b

    // Check if a is OP_MUL in same block -> DSP_MADD(a.in0, a.in1, b)
    cmp x4, x22
    b.lt .Lp2_add_chk_b_mul
    add x6, x21, w4, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_MUL
    b.ne .Lp2_add_chk_b_mul
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrh w9, [x6, #NODE_OFF_IN1]
    mov w10, #OP_DSP_MADD
    strb w10, [x2, #NODE_OFF_OP]
    strh w8, [x2, #NODE_OFF_IN0]
    strh w9, [x2, #NODE_OFF_IN1]
    strh w5, [x2, #NODE_OFF_IN2]
    b   .Lp2_fused

.Lp2_add_chk_b_mul:
    // Check if b is OP_MUL in same block -> DSP_MADD(b.in0, b.in1, a)
    cmp x5, x22
    b.lt .Lp2_add_chk_b_shl
    add x6, x21, w5, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_MUL
    b.ne .Lp2_add_chk_b_shl
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrh w9, [x6, #NODE_OFF_IN1]
    mov w10, #OP_DSP_MADD
    strb w10, [x2, #NODE_OFF_OP]
    strh w8, [x2, #NODE_OFF_IN0]
    strh w9, [x2, #NODE_OFF_IN1]
    strh w4, [x2, #NODE_OFF_IN2]
    b   .Lp2_fused

.Lp2_add_chk_b_shl:
    // Check if b is OP_SHL_IMM in same block -> DSP_ADD_SHL(a, b.in0, b.aux)
    cmp x5, x22
    b.lt .Lp2_add_chk_a_shl
    add x6, x21, w5, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_SHL_IMM
    b.ne .Lp2_add_chk_a_shl
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrb w9, [x6, #NODE_OFF_AUX]
    mov w10, #OP_DSP_ADD_SHL
    strb w10, [x2, #NODE_OFF_OP]
    strb w9, [x2, #NODE_OFF_AUX]
    strh w4, [x2, #NODE_OFF_IN0]
    strh w8, [x2, #NODE_OFF_IN1]
    b   .Lp2_fused

.Lp2_add_chk_a_shl:
    cmp x4, x22
    b.lt .Lp2_next
    add x6, x21, w4, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_SHL_IMM
    b.ne .Lp2_next
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrb w9, [x6, #NODE_OFF_AUX]
    mov w10, #OP_DSP_ADD_SHL
    strb w10, [x2, #NODE_OFF_OP]
    strb w9, [x2, #NODE_OFF_AUX]
    strh w5, [x2, #NODE_OFF_IN0]
    strh w8, [x2, #NODE_OFF_IN1]
    b   .Lp2_fused

.Lp2_try_sub:
    // SUB(a, MUL(m0, m1)) -> DSP_MSUB(m0, m1, a) = a - m0 * m1
    ldrh w4, [x2, #NODE_OFF_IN0]    // a
    ldrh w5, [x2, #NODE_OFF_IN1]    // b
    cmp x5, x22
    b.lt .Lp2_next
    add x6, x21, w5, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_MUL
    b.ne .Lp2_next
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrh w9, [x6, #NODE_OFF_IN1]
    mov w10, #OP_DSP_MSUB
    strb w10, [x2, #NODE_OFF_OP]
    strh w8, [x2, #NODE_OFF_IN0]
    strh w9, [x2, #NODE_OFF_IN1]
    strh w4, [x2, #NODE_OFF_IN2]
    b   .Lp2_fused

.Lp2_try_fadd:
    // FADD(FMUL(a,b), c) or FADD(c, FMUL(a,b)) -> DSP_FMADD(a, b, c)
    ldrh w4, [x2, #NODE_OFF_IN0]
    ldrh w5, [x2, #NODE_OFF_IN1]
    cmp x4, x22
    b.lt .Lp2_fadd_chk_b
    add x6, x21, w4, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_FMUL
    b.ne .Lp2_fadd_chk_b
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrh w9, [x6, #NODE_OFF_IN1]
    mov w10, #OP_DSP_FMADD
    strb w10, [x2, #NODE_OFF_OP]
    strh w8, [x2, #NODE_OFF_IN0]
    strh w9, [x2, #NODE_OFF_IN1]
    strh w5, [x2, #NODE_OFF_IN2]
    b   .Lp2_fused
.Lp2_fadd_chk_b:
    cmp x5, x22
    b.lt .Lp2_next
    add x6, x21, w5, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_FMUL
    b.ne .Lp2_next
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrh w9, [x6, #NODE_OFF_IN1]
    mov w10, #OP_DSP_FMADD
    strb w10, [x2, #NODE_OFF_OP]
    strh w8, [x2, #NODE_OFF_IN0]
    strh w9, [x2, #NODE_OFF_IN1]
    strh w4, [x2, #NODE_OFF_IN2]
    b   .Lp2_fused

.Lp2_try_fsub:
    // FSUB(c, FMUL(a,b)) -> DSP_FMSUB(a, b, c)
    ldrh w4, [x2, #NODE_OFF_IN0]
    ldrh w5, [x2, #NODE_OFF_IN1]
    cmp x5, x22
    b.lt .Lp2_next
    add x6, x21, w5, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_FMUL
    b.ne .Lp2_next
    ldrh w8, [x6, #NODE_OFF_IN0]
    ldrh w9, [x6, #NODE_OFF_IN1]
    mov w10, #OP_DSP_FMSUB
    strb w10, [x2, #NODE_OFF_OP]
    strh w8, [x2, #NODE_OFF_IN0]
    strh w9, [x2, #NODE_OFF_IN1]
    strh w4, [x2, #NODE_OFF_IN2]

.Lp2_fused:
    ADRP_ADDR x11, _g_stat_dsp_fusions
    ldr x12, [x11]
    add x12, x12, #1
    str x12, [x11]

.Lp2_next:
    add x19, x19, #1
    b   .Lp2_loop

.Lp2_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ----------------------------------------------------------------------------
// Pass 3: Dead-Wire Pruning (Backwards Liveness DCE)
// x0 = start_node, x1 = end_node
// ----------------------------------------------------------------------------
.Lpass_dce:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    mov x19, x0                     // start
    mov x20, x1                     // end
    ADRP_ADDR x21, _g_nodes

    // Step 1: Clear FLAG_LIVE on pure combinational nodes; keep LIVE on side-effecting roots
    mov x2, x19
.Ldce_init:
    cmp x2, x20
    b.ge .Ldce_mark
    add x3, x21, x2, lsl #4
    ldrb w4, [x3, #NODE_OFF_FLAGS]
    bic w4, w4, #FLAG_DEAD
    tst w4, #FLAG_PURE
    b.eq .Ldce_keep_root
    bic w4, w4, #FLAG_LIVE
    b   .Ldce_store_init
.Ldce_keep_root:
    orr w4, w4, #FLAG_LIVE
.Ldce_store_init:
    strb w4, [x3, #NODE_OFF_FLAGS]
    add x2, x2, #1
    b   .Ldce_init

    // Step 2: Backward propagation from end-1 down to start
.Ldce_mark:
    cmp x20, x19
    b.le .Ldce_done
    sub x2, x20, #1
    mov x22, #0                     // live_count
    mov x14, #0                     // dead_count
.Ldce_back:
    add x3, x21, x2, lsl #4
    ldrb w4, [x3, #NODE_OFF_FLAGS]
    tst w4, #FLAG_LIVE
    b.eq .Ldce_is_dead

    add x22, x22, #1
    // Mark inputs live
    ldrh w5, [x3, #NODE_OFF_IN0]
    CMP_WIRE_NONE w5
    b.eq .Ldce_in1
    add x6, x21, w5, uxtw #4
    ldrb w7, [x6, #NODE_OFF_FLAGS]
    orr w7, w7, #FLAG_LIVE
    strb w7, [x6, #NODE_OFF_FLAGS]
.Ldce_in1:
    ldrh w5, [x3, #NODE_OFF_IN1]
    CMP_WIRE_NONE w5
    b.eq .Ldce_in2
    add x6, x21, w5, uxtw #4
    ldrb w7, [x6, #NODE_OFF_FLAGS]
    orr w7, w7, #FLAG_LIVE
    strb w7, [x6, #NODE_OFF_FLAGS]
.Ldce_in2:
    ldrh w5, [x3, #NODE_OFF_IN2]
    CMP_WIRE_NONE w5
    b.eq .Ldce_step
    add x6, x21, w5, uxtw #4
    ldrb w7, [x6, #NODE_OFF_FLAGS]
    orr w7, w7, #FLAG_LIVE
    strb w7, [x6, #NODE_OFF_FLAGS]
    b   .Ldce_step

.Ldce_is_dead:
    orr w4, w4, #FLAG_DEAD
    strb w4, [x3, #NODE_OFF_FLAGS]
    add x14, x14, #1

.Ldce_step:
    cmp x2, x19
    b.eq .Ldce_stats
    sub x2, x2, #1
    b   .Ldce_back

.Ldce_stats:
    ADRP_ADDR x5, _g_stat_nodes_live
    ldr x6, [x5]
    add x6, x6, x22
    str x6, [x5]
    ADRP_ADDR x5, _g_stat_dead_pruned
    ldr x6, [x5]
    add x6, x6, x14
    str x6, [x5]

.Ldce_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

RODATA_SEC
_str_err_opt_consts: .asciz "pyfabric: constant pool capacity exceeded in opt\n"
