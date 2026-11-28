// ============================================================================
// PyFabric — Direct ARM64 Machine-Code Bitstream Generator (Pure ARM64 Asm)
// Emits raw 32-bit AArch64 instruction words straight into _g_jit_buf (MAP_JIT)
// ============================================================================
.include "defs.inc"

TEXT_SEC
.align 2

// Fixup kinds
.equ FIX_LABEL_B26,     0
.equ FIX_LABEL_CBZ19,   1
.equ FIX_CORE_BL26,     2
.equ FIX_CORE_TAIL_B26, 3

// ----------------------------------------------------------------------------
// _bitstream_emit: Emit all IP Cores into _g_jit_buf and patch branches/calls
// Caller MUST have called _fabric_write_enable before calling this!
// Sets _g_jit_len to total emitted byte count.
// ----------------------------------------------------------------------------
.globl _bitstream_emit
_bitstream_emit:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    // Reset code cursor and fixup count
    ADRP_ADDR x0, _g_jit_buf
    ldr x0, [x0]
    ADRP_ADDR x1, _bs_buf
    str x0, [x1]
    ADRP_ADDR x1, _bs_off
    str xzr, [x1]
    ADRP_ADDR x1, _bs_fix_cnt
    str xzr, [x1]

    // Cache bare-metal and bounds-check flags
    ADRP_ADDR x0, _g_cli_flags
    ldr x0, [x0]
    tst x0, #CLI_BOUNDS_CHECK
    cset x1, ne
    ADRP_ADDR x2, _bs_bounds_chk
    str x1, [x2]
    tst x0, #CLI_BARE_METAL
    cset x1, ne
    ADRP_ADDR x2, _bs_is_bm
    str x1, [x2]
    cbz x1, .Lbe_emit_cores

    ADRP_ADDR x2, _bm_blob_start
    ADRP_ADDR x3, _bm_blob_end
    sub x4, x3, x2                  // blob_size
    ADRP_ADDR x5, _bs_buf
    ldr x5, [x5]
    mov x6, #0
.Lbm_cp_blob:
    cmp x6, x4
    b.ge .Lbm_cp_done
    ldr w7, [x2, x6]
    str w7, [x5, x6]
    add x6, x6, #4
    b   .Lbm_cp_blob
.Lbm_cp_done:
    ADRP_ADDR x1, _bs_off
    str x4, [x1]

    // Record FIX_CORE_BL26 fixup at (_bm_main_bl_patch - _bm_blob_start) -> Core 0 (__main__)!
    ADRP_ADDR x3, _bm_main_bl_patch
    sub x3, x3, x2                  // patch_off in _g_jit_buf
    ADRP_ADDR x5, _bs_buf
    ldr x5, [x5]
    mov w0, #0
    movk w0, #0x9400, lsl #16       // clean BL #0 placeholder
    str w0, [x5, x3]
    ADRP_ADDR x9, _bs_fix_cnt
    ldr x10, [x9]
    add x11, x10, #1
    str x11, [x9]
    ADRP_ADDR x12, _bs_fixups
    add x12, x12, x10, lsl #4
    str w3, [x12, #0]               // patch_off
    mov w0, #FIX_CORE_BL26
    str w0, [x12, #4]               // kind
    str wzr, [x12, #8]              // target core_id = 0 (__main__)

    // Emit every IP Core 0 .. _g_core_count - 1
.Lbe_emit_cores:
    ADRP_ADDR x19, _g_cores
    ADRP_ADDR x0, _g_core_count
    ldr x20, [x0]
    mov x21, #0
.Lbe_core_loop:
    cmp x21, x20
    b.ge .Lbe_patch
    mov x0, #CORE_SIZE
    mul x0, x21, x0
    add x0, x19, x0
    bl  .Lemit_one_core
    add x21, x21, #1
    b   .Lbe_core_loop

    // --- Patch all branch / call fixups ---
.Lbe_patch:
    ADRP_ADDR x19, _bs_buf
    ldr x19, [x19]                  // jit_buf base
    ADRP_ADDR x20, _bs_fixups
    ADRP_ADDR x0, _bs_fix_cnt
    ldr x21, [x0]
    mov x22, #0
.Lfix_loop:
    cmp x22, x21
    b.ge .Lbe_done
    add x23, x20, x22, lsl #4       // fixup ptr
    ldr w0, [x23, #0]               // patch_off
    ldr w1, [x23, #4]               // kind
    ldr w2, [x23, #8]               // target_id

    cmp w1, #FIX_LABEL_B26
    b.eq .Lfix_lbl26
    cmp w1, #FIX_LABEL_CBZ19
    b.eq .Lfix_lbl19
    cmp w1, #FIX_CORE_BL26
    b.eq .Lfix_core_bl

    // FIX_CORE_TAIL_B26 -> target = cores[target_id].body_offset
    mov x3, #CORE_SIZE
    mul x3, x2, x3
    ADRP_ADDR x4, _g_cores
    add x4, x4, x3
    ldr w5, [x4, #CORE_OFF_BODY_OFF]
    b   .Lfix_patch26

.Lfix_core_bl:
    mov x3, #CORE_SIZE
    mul x3, x2, x3
    ADRP_ADDR x4, _g_cores
    add x4, x4, x3
    ldr w5, [x4, #CORE_OFF_JIT_OFF]
    b   .Lfix_patch26

.Lfix_lbl26:
    ADRP_ADDR x4, _g_label_off
    ldr w5, [x4, x2, lsl #2]
.Lfix_patch26:
    sub w6, w5, w0                  // byte delta
    asr w6, w6, #2                  // word delta
    and w6, w6, #0x03FFFFFF
    ldr w7, [x19, w0, uxtw]
    orr w7, w7, w6
    str w7, [x19, w0, uxtw]
    b   .Lfix_next

.Lfix_lbl19:
    ADRP_ADDR x4, _g_label_off
    ldr w5, [x4, x2, lsl #2]
    sub w6, w5, w0
    asr w6, w6, #2
    mov w8, #0x7FFFF
    and w6, w6, w8
    lsl w6, w6, #5
    ldr w7, [x19, w0, uxtw]
    orr w7, w7, w6
    str w7, [x19, w0, uxtw]

.Lfix_next:
    add x22, x22, #1
    b   .Lfix_loop

.Lbe_done:
    // In bare-metal mode, append _g_str_pool at end of image & patch _bm_str_off_patch!
    ADRP_ADDR x0, _bs_is_bm
    ldr x0, [x0]
    cbz x0, .Lbe_store_len

    ADRP_ADDR x1, _bs_off
    ldr x2, [x1]                    // str_pool_off in kernel.bin
    ADRP_ADDR x3, _bs_buf
    ldr x3, [x3]
    // Patch _bm_str_off_patch word inside blob
    ADRP_ADDR x4, _bm_blob_start
    ADRP_ADDR x5, _bm_str_off_patch
    sub x5, x5, x4
    str w2, [x3, x5]

    // Copy _g_str_pool[0.._g_str_used-1] to _g_jit_buf[str_pool_off..]
    ADRP_ADDR x4, _g_str_pool
    ADRP_ADDR x5, _g_str_used
    ldr x5, [x5]
    mov x6, #0
.Lbm_cp_str:
    cmp x6, x5
    b.ge .Lbm_str_pad
    ldrb w7, [x4, x6]
    add x8, x2, x6
    strb w7, [x3, x8]
    add x6, x6, #1
    b   .Lbm_cp_str
.Lbm_str_pad:
    add x2, x2, x5
    add x2, x2, #7
    and x2, x2, #~7                 // 8-byte align final kernel image
    str x2, [x1]

.Lbe_store_len:
    ADRP_ADDR x0, _bs_off
    ldr x0, [x0]
    ADRP_ADDR x1, _g_jit_len
    str x0, [x1]

    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ----------------------------------------------------------------------------
// Low-level Instruction Emission & Fixup Helpers
// ----------------------------------------------------------------------------

// .Lemit32(w0 = 32-bit ARM64 instruction word)
.Lemit32:
    ADRP_ADDR x9, _bs_buf
    ldr x10, [x9]
    ADRP_ADDR x11, _bs_off
    ldr x12, [x11]
    mov x13, #JIT_BUF_SIZE
    cmp x12, x13
    b.ge .Ljit_oom
    str w0, [x10, x12]
    add x12, x12, #4
    str x12, [x11]
    ret
.Ljit_oom:
    ADRP_ADDR x0, _str_err_jit_oom
    bl  _rt_die

// .Ladd_fixup(w0 = kind, w1 = target_id) at current _bs_off (call BEFORE .Lemit32!)
.Ladd_fixup:
    ADRP_ADDR x9, _bs_fix_cnt
    ldr x10, [x9]
    add x11, x10, #1
    str x11, [x9]
    ADRP_ADDR x12, _bs_fixups
    add x12, x12, x10, lsl #4
    ADRP_ADDR x13, _bs_off
    ldr w14, [x13]
    str w14, [x12, #0]              // patch_off
    str w0,  [x12, #4]              // kind
    str w1,  [x12, #8]              // target_id
    ret

// .Lemit_mov_reg(w0 = Rd, w1 = Rm): ORR Xd, XZR, Xm (skip if Rd == Rm!)
.Lemit_mov_reg:
    cmp w0, w1
    b.eq .Lemr_ret
    mov w2, #0x03E0
    movk w2, #0xAA00, lsl #16
    orr w0, w2, w0
    orr w0, w0, w1, lsl #16
    b   .Lemit32
.Lemr_ret:
    ret

// .Lemit_mov_imm64(w0 = Rd, x1 = int64 imm): Minimal MOVZ/MOVN + MOVK sequence
.Lemit_mov_imm64:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov w19, w0                     // Rd
    mov x20, x1                     // imm64

    // Fast path: small negative (-65536 .. -1) -> single MOVN!
    cmp x20, #0
    b.ge .Lmi_pos
    mvn x2, x20
    lsr x3, x2, #16
    cbnz x3, .Lmi_pos
    // MOVN Xd, #(~imm & 0xFFFF)
    and w2, w2, #0xFFFF
    mov w0, #0x0000
    movk w0, #0x9280, lsl #16
    orr w0, w0, w19
    orr w0, w0, w2, lsl #5
    bl  .Lemit32
    b   .Lmi_done

.Lmi_pos:
    // MOVZ Xd, #(imm & 0xFFFF), LSL #0
    and w2, w20, #0xFFFF
    mov w0, #0
    movk w0, #0xD280, lsl #16
    orr w0, w0, w19
    orr w0, w0, w2, lsl #5
    bl  .Lemit32

    // Emit MOVK only for non-zero 16-bit chunks hw=1, 2, 3
    lsr x2, x20, #16
    and w3, w2, #0xFFFF
    cbz w3, .Lmi_hw2
    mov w0, #0
    movk w0, #0xF2A0, lsl #16       // MOVK hw=1
    orr w0, w0, w19
    orr w0, w0, w3, lsl #5
    bl  .Lemit32
.Lmi_hw2:
    lsr x2, x20, #32
    and w3, w2, #0xFFFF
    cbz w3, .Lmi_hw3
    mov w0, #0
    movk w0, #0xF2C0, lsl #16       // MOVK hw=2
    orr w0, w0, w19
    orr w0, w0, w3, lsl #5
    bl  .Lemit32
.Lmi_hw3:
    lsr x2, x20, #48
    and w3, w2, #0xFFFF
    cbz w3, .Lmi_done
    mov w0, #0
    movk w0, #0xF2E0, lsl #16       // MOVK hw=3
    orr w0, w0, w19
    orr w0, w0, w3, lsl #5
    bl  .Lemit32
.Lmi_done:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// .Lemit_ldr_sp(w0 = Rt, w1 = byte_offset): LDR Xt, [SP, #byte_offset]
.Lemit_ldr_sp:
    lsr w1, w1, #3                  // uimm12 = byte_offset / 8
    mov w2, #0x03E0
    movk w2, #0xF940, lsl #16
    orr w0, w2, w0
    orr w0, w0, w1, lsl #10
    b   .Lemit32

// .Lemit_str_sp(w0 = Rt, w1 = byte_offset): STR Xt, [SP, #byte_offset]
.Lemit_str_sp:
    lsr w1, w1, #3
    mov w2, #0x03E0
    movk w2, #0xF900, lsl #16
    orr w0, w2, w0
    orr w0, w0, w1, lsl #10
    b   .Lemit32

// .Lemit_call_bm(x0 = target symbol inside _bm_blob): emit direct PC-relative BL!
.Lemit_call_bm:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADRP_ADDR x1, _bm_blob_start
    sub x1, x0, x1                  // target_off in _g_jit_buf
    ADRP_ADDR x2, _bs_off
    ldr x2, [x2]                    // cur_off
    sub x3, x1, x2                  // signed byte delta (negative!)
    asr w3, w3, #2                  // word delta
    and w3, w3, #0x03FFFFFF
    mov w0, #0
    movk w0, #0x9400, lsl #16       // BL #imm26
    orr w0, w0, w3
    bl  .Lemit32
    ldp x29, x30, [sp], #16
    ret

// .Lemit_call_rt(x0 = host function address): mov_imm64 x16, addr; blr x16
.Lemit_call_rt:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x1, x0
    mov w0, #16                     // x16
    bl  .Lemit_mov_imm64
    // BLR X16 = 0xD63F0000 | (16 << 5) = 0xD63F0200
    mov w0, #0x0200
    movk w0, #0xD63F, lsl #16
    bl  .Lemit32
    ldp x29, x30, [sp], #16
    ret

// .Lload_wire(w0 = wire_id, w1 = fallback_scratch_reg) -> w0 = physical reg holding value
// If wire is in a physical reg, returns that reg directly (0 insns!).
// If wire is REG_SPILLED, emits LDR scratch, [SP, #spill_off] and returns scratch!
.Lload_wire:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADRP_ADDR x9, _g_nodes
    add x9, x9, w0, uxtw #4
    ldrb w2, [x9, #NODE_OFF_REG]
    cmp w2, #REG_SPILLED
    b.ne .Llw_in_reg
    // Compute spill offset = _bs_spill_base + spill_slot * 8
    ldrh w3, [x9, #NODE_OFF_NEXT]
    ADRP_ADDR x4, _bs_spill_base
    ldr w4, [x4]
    add w3, w4, w3, lsl #3
    mov w4, w1                      // save scratch reg
    mov w0, w1
    mov w1, w3
    bl  .Lemit_ldr_sp
    mov w0, w4
    ldp x29, x30, [sp], #16
    ret
.Llw_in_reg:
    mov w0, w2
    ldp x29, x30, [sp], #16
    ret

// .Lget_dst_reg(x0 = node_ptr) -> w0 = physical reg to compute into (uses x8 if spilled!)
.Lget_dst_reg:
    ldrb w1, [x0, #NODE_OFF_REG]
    cmp w1, #REG_SPILLED
    b.eq .Lgdr_spilled
    mov w0, w1
    ret
.Lgdr_spilled:
    mov w0, #8                      // compute into scratch x8, then .Lstore_dst spills x8!
    ret

// .Lstore_dst(x0 = node_ptr, w1 = computed_reg): If spilled, STR computed_reg -> spill slot!
.Lstore_dst:
    ldrb w2, [x0, #NODE_OFF_REG]
    cmp w2, #REG_SPILLED
    b.ne .Lsd_ret
    ldrh w3, [x0, #NODE_OFF_NEXT]
    ADRP_ADDR x4, _bs_spill_base
    ldr w4, [x4]
    add w3, w4, w3, lsl #3
    mov w0, w1
    mov w1, w3
    b   .Lemit_str_sp
.Lsd_ret:
    ret

// ----------------------------------------------------------------------------
// .Lemit_one_core(x0 = core_ptr): Emit Prologue + Nodes + Shared Epilogue
// ----------------------------------------------------------------------------
.Lemit_one_core:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    mov x19, x0                     // core_ptr

    // Record core entry offset in _g_jit_buf
    ADRP_ADDR x1, _bs_off
    ldr w2, [x1]
    str w2, [x19, #CORE_OFF_JIT_OFF]

    // Allocate a dedicated epilogue label ID for this core
    ADRP_ADDR x1, _g_label_count
    ldr w20, [x1]                   // w20 = epilogue_label
    add x2, x20, #1
    str x2, [x1]

    // Compute frame layout:
    //   num_locals = core.num_locals
    //   num_pinned = min(num_locals, 10)
    //   saved_pairs = (num_pinned + 1) / 2  -> bytes = saved_pairs * 16
    //   extra_locals = max(0, num_locals - 10)
    //   spill_base = saved_pairs * 16 + extra_locals * 8
    //   frame_size = (spill_base + num_spills * 8 + 15) & ~15
    ldr w21, [x19, #CORE_OFF_NLOCALS]
    mov w22, #MAX_PINNED_FLOPS
    cmp w21, w22
    csel w22, w21, w22, lt          // num_pinned
    add w23, w22, #1
    lsr w23, w23, #1                // saved_pairs (0..5)
    lsl w24, w23, #4                // extra_base = saved_pairs * 16
    ADRP_ADDR x1, _bs_extra_base
    str w24, [x1]

    subs w25, w21, #MAX_PINNED_FLOPS
    csel w25, wzr, w25, lt          // extra_locals
    add w26, w24, w25, lsl #3       // spill_base
    ADRP_ADDR x1, _bs_spill_base
    str w26, [x1]

    ldr w27, [x19, #CORE_OFF_NSPILLS]
    add w28, w26, w27, lsl #3
    add w28, w28, #15
    and w28, w28, #~15              // frame_size (16-byte aligned!)

    // --- Prologue ---
    // stp x29, x30, [sp, #-16]! = 0xA9BF7BFD
    mov w0, #0x7BFD
    movk w0, #0xA9BF, lsl #16
    bl  .Lemit32
    // mov x29, sp = 0x910003FD
    mov w0, #0x03FD
    movk w0, #0x9100, lsl #16
    bl  .Lemit32

    // sub sp, sp, #frame_size (if > 0; check < 4096 for imm12)
    cbz w28, .Lpro_save_regs
    cmp w28, #4096
    b.ge .Lframe_oom
    mov w0, #0x03FF
    movk w0, #0xD100, lsl #16       // SUB SP, SP, #imm12
    orr w0, w0, w28, lsl #10
    bl  .Lemit32
    b   .Lpro_save_regs
.Lframe_oom:
    ADRP_ADDR x0, _str_err_frame_oom
    bl  _rt_die

.Lpro_save_regs:
    // Save callee-saved Flip-Flop pairs x19+2k, x20+2k at [sp, #16*k]
    mov w2, #0                      // k = 0
.Lpro_sv_loop:
    cmp w2, w23
    b.ge .Lpro_body_mark
    add w3, w2, w2
    add w3, w3, #19                 // Rt1 = 19 + 2k
    add w4, w3, #1                  // Rt2 = 20 + 2k
    lsl w5, w2, #1                  // imm7 = (16*k)/8 = 2*k
    mov w0, #0x03E0
    movk w0, #0xA900, lsl #16       // STP Rt1, Rt2, [SP, #imm7*8]
    orr w0, w0, w3
    orr w0, w0, w4, lsl #10
    orr w0, w0, w5, lsl #15
    bl  .Lemit32
    add w2, w2, #1
    b   .Lpro_sv_loop

.Lpro_body_mark:
    // Record body_offset (target for zero-stack OP_CORE_TAIL feedback!)
    ADRP_ADDR x1, _bs_off
    ldr w2, [x1]
    str w2, [x19, #CORE_OFF_BODY_OFF]

    // Copy ABI parameter registers x0..x(nparams-1) into Flip-Flops x19..
    ldr w24, [x19, #CORE_OFF_NPARAMS]
    mov w25, #0
.Lpro_param_loop:
    cmp w25, w24
    b.ge .Lcore_nodes
    add w0, w25, #19                // Rd = x19 + i
    mov w1, w25                     // Rm = x0 + i
    bl  .Lemit_mov_reg
    add w25, w25, #1
    b   .Lpro_param_loop

    // --- Emit all LIVE nodes in core.start_node .. core.end_node - 1 ---
.Lcore_nodes:
    ldr w24, [x19, #CORE_OFF_START] // node idx
    ldr w25, [x19, #CORE_OFF_END]
    ADRP_ADDR x26, _g_nodes

.Lnode_loop:
    cmp w24, w25
    b.ge .Lcore_epilogue
    add x27, x26, w24, uxtw #4      // node_ptr
    ldrb w0, [x27, #NODE_OFF_FLAGS]
    tst w0, #FLAG_DEAD
    b.ne .Lnode_next

    mov x0, x27
    mov w1, w20                     // epilogue_label
    bl  .Lemit_one_node

.Lnode_next:
    add w24, w24, #1
    b   .Lnode_loop

    // --- Shared Epilogue ---
.Lcore_epilogue:
    // Bind epilogue_label offset
    ADRP_ADDR x1, _bs_off
    ldr w2, [x1]
    ADRP_ADDR x3, _g_label_off
    str w2, [x3, w20, uxtw #2]

    // Restore callee-saved pairs
    mov w2, #0
.Lepi_ld_loop:
    cmp w2, w23
    b.ge .Lepi_ret
    add w3, w2, w2
    add w3, w3, #19
    add w4, w3, #1
    lsl w5, w2, #1
    mov w0, #0x03E0
    movk w0, #0xA940, lsl #16       // LDP Rt1, Rt2, [SP, #imm7*8]
    orr w0, w0, w3
    orr w0, w0, w4, lsl #10
    orr w0, w0, w5, lsl #15
    bl  .Lemit32
    add w2, w2, #1
    b   .Lepi_ld_loop

.Lepi_ret:
    // mov sp, x29 = 0x910003BF
    mov w0, #0x03BF
    movk w0, #0x9100, lsl #16
    bl  .Lemit32
    // ldp x29, x30, [sp], #16 = 0xA8C17BFD
    mov w0, #0x7BFD
    movk w0, #0xA8C1, lsl #16
    bl  .Lemit32
    // ret = 0xD65F03C0
    mov w0, #0x03C0
    movk w0, #0xD65F, lsl #16
    bl  .Lemit32

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ----------------------------------------------------------------------------
// .Lemit_one_node(x0 = node_ptr, w1 = epilogue_label)
// ----------------------------------------------------------------------------
.Lemit_one_node:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    mov x19, x0                     // node_ptr
    mov w20, w1                     // epilogue_label
    ldrb w21, [x19, #NODE_OFF_OP]   // opcode

    // --- OP_CONST ---
    cmp w21, #OP_CONST
    b.ne .Ln_copy
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldr w2, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x3, _g_const_pool
    ldr x1, [x3, x2, lsl #3]
    mov w0, w22
    bl  .Lemit_mov_imm64
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_COPY ---
.Ln_copy:
    cmp w21, #OP_COPY
    b.ne .Ln_add
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w1, w23
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_ADD ---
.Ln_add:
    cmp w21, #OP_ADD
    b.ne .Ln_sub
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0                     // Rn
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0                     // Rm
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0                     // Rd
    mov w0, #0
    movk w0, #0x8B00, lsl #16       // ADD Xd, Xn, Xm
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_SUB ---
.Ln_sub:
    cmp w21, #OP_SUB
    b.ne .Ln_mul
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w0, #0
    movk w0, #0xCB00, lsl #16       // SUB Xd, Xn, Xm
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_MUL ---
.Ln_mul:
    cmp w21, #OP_MUL
    b.ne .Ln_div
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w0, #0x7C00
    movk w0, #0x9B00, lsl #16       // MUL Xd, Xn, Xm (MADD Ra=31)
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_DIV & OP_MOD (100% Python-Exact Branchless Floor Division & Modulo!) ---
.Ln_div:
    cmp w21, #OP_DIV
    b.eq .Ln_divmod
    cmp w21, #OP_MOD
    b.ne .Ln_and
.Ln_divmod:
    // Load Rn into x16, Rm into x17? Careful: preserve Rn & Rm during sdiv/msub!
    // Use x0=Rn_safe, x1=Rm_safe if needed, or load in0->x0, in1->x1!
    // Remember x0..x7 are ALWAYS free during non-call ops!
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #0
    bl  .Lload_wire
    mov w23, w0                     // Rn (cannot be x16/x17/x8!)
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #1
    bl  .Lload_wire
    mov w24, w0                     // Rm (cannot be x16/x17/x8!)
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0                     // Rd

    // 1. sdiv x16, Rn, Rm
    mov w0, #0x0C00
    movk w0, #0x9AC0, lsl #16
    orr w0, w0, #16
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    // 2. msub x17, x16, Rm, Rn  (r = a - q*b)
    //    0x9B008000 | (16<<5) | 17 = 0x9B008211
    mov w0, #0x8211
    movk w0, #0x9B00, lsl #16
    orr w0, w0, w24, lsl #16        // Rm = divisor
    orr w0, w0, w23, lsl #10        // Ra = dividend
    bl  .Lemit32
    // 3. eor x8, x17, Rm  (r ^ b)
    //    0xCA000000 | (17<<5) | 8 = 0xCA000228
    mov w0, #0x0228
    movk w0, #0xCA00, lsl #16
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    // 4. cmp x17, #0
    //    0xF100001F | (17<<5) = 0xF100023F
    mov w0, #0x023F
    movk w0, #0xF100, lsl #16
    bl  .Lemit32
    // 5. ccmp x8, #0, #0, NE  (0xFA401800 | (8 << 5) = 0xFA401900)
    mov w0, #0x1900
    movk w0, #0xFA40, lsl #16
    bl  .Lemit32

    cmp w21, #OP_MOD
    b.eq .Ln_mod_fin
    // OP_DIV: cset x8, LT; sub Rd, x16, x8
    //    0x9A9F07E0 | ((CC_LT^1)<<12) | 8 = 0x9A9FA7E8
    mov w0, #0xA7E8
    movk w0, #0x9A9F, lsl #16
    bl  .Lemit32
    mov w0, #0x0200
    movk w0, #0xCB08, lsl #16       // SUB Rd, x16, x8
    orr w0, w0, w22
    bl  .Lemit32
    b   .Ln_divmod_st

.Ln_mod_fin:
    // OP_MOD: add x8, x17, Rm; csel Rd, x8, x17, LT
    //    ADD x8, x17, Rm: 0x8B000228 | (Rm << 16)
    mov w0, #0x0228
    movk w0, #0x8B00, lsl #16
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    //    CSEL Rd, x8, x17, LT (CC_LT=0xB): 0x9A800000 | (17<<16) | (0xB<<12) | (8<<5) = 0x9A91B100
    mov w0, #0xB100
    movk w0, #0x9A91, lsl #16
    orr w0, w0, w22
    bl  .Lemit32

.Ln_divmod_st:
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_AND / OP_OR / OP_XOR / OP_SHL / OP_SHR ---
.Ln_and:
    cmp w21, #OP_AND
    b.lt .Ln_neg
    cmp w21, #OP_SHR
    b.gt .Ln_neg
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0

    cmp w21, #OP_AND
    b.ne .Ln_or
    mov w0, #0
    movk w0, #0x8A00, lsl #16
    b   .Ln_bit_emit
.Ln_or:
    cmp w21, #OP_OR
    b.ne .Ln_xor
    mov w0, #0
    movk w0, #0xAA00, lsl #16
    b   .Ln_bit_emit
.Ln_xor:
    cmp w21, #OP_XOR
    b.ne .Ln_shl
    mov w0, #0
    movk w0, #0xCA00, lsl #16
    b   .Ln_bit_emit
.Ln_shl:
    cmp w21, #OP_SHL
    b.ne .Ln_shr
    mov w0, #0x2000
    movk w0, #0x9AC0, lsl #16       // LSLV
    b   .Ln_bit_emit
.Ln_shr:
    mov w0, #0x2800
    movk w0, #0x9AC0, lsl #16       // ASRV
.Ln_bit_emit:
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_NEG / OP_BITNOT / OP_LNOT / OP_ABS ---
.Ln_neg:
    cmp w21, #OP_NEG
    b.lt .Ln_cmp
    cmp w21, #OP_ABS
    b.gt .Ln_cmp
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0

    cmp w21, #OP_NEG
    b.ne .Ln_bnot
    mov w0, #0x03E0
    movk w0, #0xCB00, lsl #16       // SUB Rd, XZR, Rn
    orr w0, w0, w22
    orr w0, w0, w23, lsl #16
    bl  .Lemit32
    b   .Ln_un_st
.Ln_bnot:
    cmp w21, #OP_BITNOT
    b.ne .Ln_lnot
    mov w0, #0x03E0
    movk w0, #0xAA20, lsl #16       // ORN Rd, XZR, Rn (MVN)
    orr w0, w0, w22
    orr w0, w0, w23, lsl #16
    bl  .Lemit32
    b   .Ln_un_st
.Ln_lnot:
    cmp w21, #OP_LNOT
    b.ne .Ln_abs
    // cmp Rn, #0; cset Rd, EQ
    mov w0, #0x001F
    movk w0, #0xF100, lsl #16
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    mov w0, #0x07E0
    movk w0, #0x9A9F, lsl #16
    orr w0, w0, w22
    orr w0, w0, #((CC_EQ ^ 1) << 12)
    bl  .Lemit32
    b   .Ln_un_st
.Ln_abs:
    // Branchless abs(x): cmp Rn, #0; csneg Rd, Rn, Rn, GE
    mov w0, #0x001F
    movk w0, #0xF100, lsl #16
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    // CSNEG Rd, Rn, Rn, GE (CC_GE=0xA): 0xDA80A400
    mov w0, #0xA400
    movk w0, #0xDA80, lsl #16       // CSNEG GE
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w23, lsl #16
    bl  .Lemit32
.Ln_un_st:
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_CMP ---
.Ln_cmp:
    cmp w21, #OP_CMP
    b.ne .Ln_mux
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    // CMP Rn, Rm
    mov w0, #0x001F
    movk w0, #0xEB00, lsl #16
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    // CSET Rd, cc
    ldrb w2, [x19, #NODE_OFF_AUX]
    eor w2, w2, #1
    mov w0, #0x07E0
    movk w0, #0x9A9F, lsl #16
    orr w0, w0, w22
    orr w0, w0, w2, lsl #12
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_MUX (Branchless FPGA 2:1 Multiplexer: cmp + csel!) ---
.Ln_mux:
    cmp w21, #OP_MUX
    b.ne .Ln_dsp_madd
    ldrh w0, [x19, #NODE_OFF_IN0]   // true_val
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]   // false_val
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    ldrh w0, [x19, #NODE_OFF_IN2]   // cond
    mov w1, #0
    bl  .Lload_wire
    mov w2, w0                      // cond reg
    // CMP cond, #0
    mov w0, #0x001F
    movk w0, #0xF100, lsl #16
    orr w0, w0, w2, lsl #5
    bl  .Lemit32
    // CSEL Rd, true_reg, false_reg, NE
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w0, #0
    movk w0, #0x9A80, lsl #16
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    orr w0, w0, #(CC_NE << 12)
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_DSP_MADD & OP_DSP_MSUB (Hardware Fused Multiply-Add/Sub!) ---
.Ln_dsp_madd:
    cmp w21, #OP_DSP_MADD
    b.eq .Ln_dsp_mac
    cmp w21, #OP_DSP_MSUB
    b.ne .Ln_dsp_add_shl
.Ln_dsp_mac:
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0                     // Rn
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0                     // Rm
    ldrh w0, [x19, #NODE_OFF_IN2]
    mov w1, #0
    bl  .Lload_wire
    mov w2, w0                      // Ra
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w0, #0
    cmp w21, #OP_DSP_MSUB
    b.ne .Ln_madd_enc
    mov w0, #0x8000                 // MSUB bit 15 = 1
.Ln_madd_enc:
    movk w0, #0x9B00, lsl #16
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    orr w0, w0, w2, lsl #10
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_DSP_ADD_SHL: ADD Xd, Xn, Xm, LSL #aux ---
.Ln_dsp_add_shl:
    cmp w21, #OP_DSP_ADD_SHL
    b.ne .Ln_shl_imm
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldrb w2, [x19, #NODE_OFF_AUX]
    and w2, w2, #63
    mov w0, #0
    movk w0, #0x8B00, lsl #16
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    orr w0, w0, w2, lsl #10
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_SHL_IMM: LSL Xd, Xn, #aux (UBFM) ---
.Ln_shl_imm:
    cmp w21, #OP_SHL_IMM
    b.ne .Ln_shr_imm
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldrb w2, [x19, #NODE_OFF_AUX]
    and w2, w2, #63
    cbz w2, .Ln_shl_zero
    mov w3, #64
    sub w3, w3, w2                  // immr = 64 - sh
    mov w4, #63
    sub w4, w4, w2                  // imms = 63 - sh
    mov w0, #0
    movk w0, #0xD340, lsl #16       // UBFM 64-bit
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w4, lsl #10
    orr w0, w0, w3, lsl #16
    bl  .Lemit32
    b   .Ln_shl_st
.Ln_shl_zero:
    mov w0, w22
    mov w1, w23
    bl  .Lemit_mov_reg
.Ln_shl_st:
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_SHR_IMM: ASR Xd, Xn, #aux (SBFM) ---
.Ln_shr_imm:
    cmp w21, #OP_SHR_IMM
    b.ne .Ln_and_imm
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldrb w2, [x19, #NODE_OFF_AUX]
    and w2, w2, #63
    mov w0, #0xFC00
    movk w0, #0x9340, lsl #16       // SBFM Xd, Xn, #sh, #63
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w2, lsl #16
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_AND_IMM: 1-cycle AND Xd, Xn, #(2^k - 1) bitmask immediate! ---
.Ln_and_imm:
    cmp w21, #OP_AND_IMM
    b.ne .Ln_fflop_rd
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldr w2, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x3, _g_const_pool
    ldr x1, [x3, x2, lsl #3]        // mask = 2^k - 1
    // Check if mask is (2^k - 1) for 1 <= k <= 63 -> single AND immediate!
    add x2, x1, #1
    tst x2, x1
    b.ne .Ln_and_imm_slow
    cbz x1, .Ln_and_imm_slow
    // k = ctz(mask + 1), imms = k - 1
    rbit x3, x2
    clz x3, x3
    sub w3, w3, #1                  // imms = k - 1 (0..62)
    // AND Xd, Xn, #imm (sf=1, opc=00, 100100, N=1, immr=0, imms): 0x92400000 | (imms<<10) | (Rn<<5) | Rd
    mov w0, #0
    movk w0, #0x9240, lsl #16
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w3, lsl #10
    bl  .Lemit32
    b   .Ln_and_imm_st
.Ln_and_imm_slow:
    mov w0, #17
    bl  .Lemit_mov_imm64
    mov w0, #0
    movk w0, #0x8A11, lsl #16       // AND Xd, Xn, X17
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
.Ln_and_imm_st:
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_FFLOP_RD: Zero-cost if pinned, else MOV or stack load ---
.Ln_fflop_rd:
    cmp w21, #OP_FFLOP_RD
    b.ne .Ln_fflop_wr
    ldrb w0, [x19, #NODE_OFF_FLAGS]
    tst w0, #FLAG_PINNED
    b.ne .Ln_done                   // ZERO instructions emitted for pinned Flip-Flop!

    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldr w2, [x19, #NODE_OFF_IMM]    // slot
    cmp w2, #MAX_PINNED_FLOPS
    b.ge .Ln_ffrd_stack
    add w1, w2, #19
    mov w0, w22
    bl  .Lemit_mov_reg
    b   .Ln_ffrd_st
.Ln_ffrd_stack:
    sub w2, w2, #MAX_PINNED_FLOPS
    ADRP_ADDR x3, _bs_extra_base
    ldr w3, [x3]
    add w1, w3, w2, lsl #3
    mov w0, w22
    bl  .Lemit_ldr_sp
.Ln_ffrd_st:
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_FFLOP_WR: Latch wire into Flip-Flop register (x19..x28) or stack ---
.Ln_fflop_wr:
    cmp w21, #OP_FFLOP_WR
    b.ne .Ln_bram_alloc
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0                     // src reg
    ldr w2, [x19, #NODE_OFF_IMM]    // slot
    cmp w2, #MAX_PINNED_FLOPS
    b.ge .Ln_ffwr_stack
    add w0, w2, #19
    mov w1, w23
    bl  .Lemit_mov_reg
    b   .Ln_done
.Ln_ffwr_stack:
    sub w2, w2, #MAX_PINNED_FLOPS
    ADRP_ADDR x3, _bs_extra_base
    ldr w3, [x3]
    add w1, w3, w2, lsl #3
    mov w0, w23
    bl  .Lemit_str_sp
    b   .Ln_done

    // --- OP_BRAM_ALLOC: call _rt_bram_alloc(count=in0, init_val=in1) ---
.Ln_bram_alloc:
    cmp w21, #OP_BRAM_ALLOC
    b.ne .Ln_bram_ld
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    mov w0, #0
    mov w1, w23
    bl  .Lemit_mov_reg
    mov w0, #1
    mov w1, w24
    bl  .Lemit_mov_reg
    ADRP_ADDR x0, _bs_is_bm
    ldr x0, [x0]
    cbnz x0, .Ln_ba_bm
    ADRP_ADDR x0, _rt_bram_alloc
    bl  .Lemit_call_rt
    b   .Ln_ba_ret
.Ln_ba_bm:
    ADRP_ADDR x0, _bm_fn_bram_alloc
    bl  .Lemit_call_bm
.Ln_ba_ret:
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w1, #0
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_BRAM_LD: 1-insn fast path if aux=1 (NONNEG), else 4-insn branchless neg-idx ---
.Ln_bram_ld:
    cmp w21, #OP_BRAM_LD
    b.ne .Ln_bram_st
    ldrh w0, [x19, #NODE_OFF_IN0]   // arr ptr
    mov w1, #0
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]   // idx
    mov w1, #1
    bl  .Lload_wire
    mov w24, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0

    ldrb w2, [x19, #NODE_OFF_AUX]
    tst w2, #2                      // raw external C/NumPy ptr (: ptr / : fptr) -> never touch [-8]
    b.ne .Ln_bram_ld_fast
    tst w2, #1
    b.ne .Ln_bram_ld_chk

    // Branchless negative-index mux: len=[arr-8]; tmp=idx+len; idx<0 ? tmp : idx
    // ldur x16, [xarr, #-8] = 0xF85F8000 | (Rn<<5) | 16
    mov w0, #0x8010
    movk w0, #0xF85F, lsl #16
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    // add x17, xidx, x16 (0x8B100011 | (Rn<<5))
    mov w0, #0x0011
    movk w0, #0x8B10, lsl #16
    orr w0, w0, w24, lsl #5
    bl  .Lemit32
    // cmp xidx, #0
    mov w0, #0x001F
    movk w0, #0xF100, lsl #16
    orr w0, w0, w24, lsl #5
    bl  .Lemit32
    // csel x16, x17, xidx, LT (0x9A800000 | (0xB<<12) | (17<<5) | 16 = 0x9A80B230)
    mov w0, #0xB230
    movk w0, #0x9A80, lsl #16
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    mov w24, #16

.Ln_bram_ld_chk:
    ADRP_ADDR x0, _bs_bounds_chk
    ldr x0, [x0]
    cbz x0, .Ln_bram_ld_fast
    mov w0, w23
    mov w1, w24
    bl  .Lemit_bounds_check

.Ln_bram_ld_fast:
    // LDR Rd, [xarr, xidx, LSL #3] = 0xF8607800 | (Rm<<16) | (Rn<<5) | Rd
    mov w0, #0x7800
    movk w0, #0xF860, lsl #16
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_BRAM_ST ---
.Ln_bram_st:
    cmp w21, #OP_BRAM_ST
    b.ne .Ln_bram_len
    ldrh w0, [x19, #NODE_OFF_IN0]   // arr
    mov w1, #0
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]   // idx
    mov w1, #1
    bl  .Lload_wire
    mov w24, w0
    ldrh w0, [x19, #NODE_OFF_IN2]   // val
    mov w1, #2
    bl  .Lload_wire
    mov w22, w0

    ldrb w2, [x19, #NODE_OFF_AUX]
    tst w2, #2                      // raw external C/NumPy ptr -> never touch [-8]
    b.ne .Ln_bram_st_fast
    tst w2, #1
    b.ne .Ln_bram_st_chk

    // Branchless negative-index mux
    mov w0, #0x8010
    movk w0, #0xF85F, lsl #16
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    mov w0, #0x0011
    movk w0, #0x8B10, lsl #16
    orr w0, w0, w24, lsl #5
    bl  .Lemit32
    mov w0, #0x001F
    movk w0, #0xF100, lsl #16
    orr w0, w0, w24, lsl #5
    bl  .Lemit32
    mov w0, #0xB230
    movk w0, #0x9A80, lsl #16
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    mov w24, #16

.Ln_bram_st_chk:
    ADRP_ADDR x0, _bs_bounds_chk
    ldr x0, [x0]
    cbz x0, .Ln_bram_st_fast
    mov w0, w23
    mov w1, w24
    bl  .Lemit_bounds_check

.Ln_bram_st_fast:
    // STR val, [xarr, xidx, LSL #3] = 0xF8207800 | (Rm<<16) | (Rn<<5) | Rt
    mov w0, #0x7800
    movk w0, #0xF820, lsl #16
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    b   .Ln_done

    // --- OP_BRAM_LEN: LDUR Rd, [xarr, #-8] ---
.Ln_bram_len:
    cmp w21, #OP_BRAM_LEN
    b.ne .Ln_label
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w0, #0x8000
    movk w0, #0xF85F, lsl #16
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_LABEL ---
.Ln_label:
    cmp w21, #OP_LABEL
    b.ne .Ln_jmp
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x2, _bs_off
    ldr w3, [x2]
    ADRP_ADDR x4, _g_label_off
    str w3, [x4, w1, uxtw #2]
    b   .Ln_done

    // --- OP_JMP ---
.Ln_jmp:
    cmp w21, #OP_JMP
    b.ne .Ln_brz
    mov w0, #FIX_LABEL_B26
    ldr w1, [x19, #NODE_OFF_IMM]
    bl  .Ladd_fixup
    mov w0, #0
    movk w0, #0x1400, lsl #16       // B #0 (patched)
    bl  .Lemit32
    b   .Ln_done

    // --- OP_BRZ / OP_BRNZ ---
.Ln_brz:
    cmp w21, #OP_BRZ
    b.eq .Ln_br_cond
    cmp w21, #OP_BRNZ
    b.ne .Ln_arg
.Ln_br_cond:
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov w0, #FIX_LABEL_CBZ19
    ldr w1, [x19, #NODE_OFF_IMM]
    bl  .Ladd_fixup
    mov w0, #0
    cmp w21, #OP_BRNZ
    b.eq .Ln_cbnz
    movk w0, #0xB400, lsl #16       // CBZ
    b   .Ln_cb_emit
.Ln_cbnz:
    movk w0, #0xB500, lsl #16       // CBNZ
.Ln_cb_emit:
    orr w0, w0, w23
    bl  .Lemit32
    b   .Ln_done

    // --- OP_ARG: Move wire into ABI arg register x0..x7 ---
.Ln_arg:
    cmp w21, #OP_ARG
    b.ne .Ln_call
    ldrh w0, [x19, #NODE_OFF_IN0]
    ldrb w22, [x19, #NODE_OFF_AUX]  // arg index 0..7
    mov w1, w22
    bl  .Lload_wire
    mov w1, w0
    mov w0, w22
    bl  .Lemit_mov_reg
    b   .Ln_done

    // --- OP_CORE_CALL: Direct PC-relative BL to target IP Core! ---
.Ln_call:
    cmp w21, #OP_CORE_CALL
    b.ne .Ln_tail
    mov w0, #FIX_CORE_BL26
    ldr w1, [x19, #NODE_OFF_IMM]
    bl  .Ladd_fixup
    mov w0, #0
    movk w0, #0x9400, lsl #16       // BL #0 (patched)
    bl  .Lemit32
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w1, #0                      // return value in x0
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_CORE_TAIL: Zero-Stack Feedback Jump to Core Body! ---
.Ln_tail:
    cmp w21, #OP_CORE_TAIL
    b.ne .Ln_ret
    mov w0, #FIX_CORE_TAIL_B26
    ldr w1, [x19, #NODE_OFF_IMM]
    bl  .Ladd_fixup
    mov w0, #0
    movk w0, #0x1400, lsl #16       // B body_offset (patched)
    bl  .Lemit32
    b   .Ln_done

    // --- OP_RET ---
.Ln_ret:
    cmp w21, #OP_RET
    b.ne .Ln_io_int
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #0
    bl  .Lload_wire
    mov w1, w0
    mov w0, #0
    bl  .Lemit_mov_reg
    mov w0, #FIX_LABEL_B26
    mov w1, w20                     // epilogue_label
    bl  .Ladd_fixup
    mov w0, #0
    movk w0, #0x1400, lsl #16       // B epilogue
    bl  .Lemit32
    b   .Ln_done

    // --- I/O Pins ---
.Ln_io_int:
    cmp w21, #OP_IO_PRINT_INT
    b.ne .Ln_io_bool
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #0
    bl  .Lload_wire
    mov w1, w0
    mov w0, #0
    bl  .Lemit_mov_reg
    ADRP_ADDR x0, _bs_is_bm
    ldr x0, [x0]
    cbnz x0, .Ln_io_int_bm
    ADRP_ADDR x0, _rt_print_int
    bl  .Lemit_call_rt
    b   .Ln_done
.Ln_io_int_bm:
    ADRP_ADDR x0, _bm_fn_print_int
    bl  .Lemit_call_bm
    b   .Ln_done

.Ln_io_bool:
    cmp w21, #OP_IO_PRINT_BOOL
    b.ne .Ln_io_str
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #0
    bl  .Lload_wire
    mov w1, w0
    mov w0, #0
    bl  .Lemit_mov_reg
    ADRP_ADDR x0, _bs_is_bm
    ldr x0, [x0]
    cbnz x0, .Ln_io_bool_bm
    ADRP_ADDR x0, _rt_print_bool
    bl  .Lemit_call_rt
    b   .Ln_done
.Ln_io_bool_bm:
    ADRP_ADDR x0, _bm_fn_print_bool
    bl  .Lemit_call_bm
    b   .Ln_done

.Ln_io_str:
    cmp w21, #OP_IO_PRINT_STR
    b.ne .Ln_io_space
    ADRP_ADDR x0, _bs_is_bm
    ldr x0, [x0]
    cbnz x0, .Ln_io_str_bm
    ldr w1, [x19, #NODE_OFF_IMM]    // offset in _g_str_pool
    ADRP_ADDR x2, _g_str_pool
    add x1, x2, w1, uxtw
    mov w0, #0
    bl  .Lemit_mov_imm64
    ldrh w1, [x19, #NODE_OFF_NEXT]  // length
    mov w0, #1
    bl  .Lemit_mov_imm64
    ADRP_ADDR x0, _rt_print_str
    bl  .Lemit_call_rt
    b   .Ln_done
.Ln_io_str_bm:
    ldr w1, [x19, #NODE_OFF_IMM]    // raw offset in appended str_pool
    mov w0, #0
    bl  .Lemit_mov_imm64
    ldrh w1, [x19, #NODE_OFF_NEXT]  // length
    mov w0, #1
    bl  .Lemit_mov_imm64
    ADRP_ADDR x0, _bm_fn_print_str
    bl  .Lemit_call_bm
    b   .Ln_done

.Ln_io_space:
    cmp w21, #OP_IO_PRINT_SPACE
    b.ne .Ln_io_nl
    ADRP_ADDR x0, _bs_is_bm
    ldr x0, [x0]
    cbnz x0, .Ln_io_spc_bm
    ADRP_ADDR x0, _rt_print_space
    bl  .Lemit_call_rt
    b   .Ln_done
.Ln_io_spc_bm:
    ADRP_ADDR x0, _bm_fn_print_space
    bl  .Lemit_call_bm
    b   .Ln_done

.Ln_io_nl:
    cmp w21, #OP_IO_PRINT_NL
    b.ne .Ln_fp_bin
    ADRP_ADDR x0, _bs_is_bm
    ldr x0, [x0]
    cbnz x0, .Ln_io_nl_bm
    ADRP_ADDR x0, _rt_print_nl
    bl  .Lemit_call_rt
    b   .Ln_done
.Ln_io_nl_bm:
    ADRP_ADDR x0, _bm_fn_print_nl
    bl  .Lemit_call_bm
    b   .Ln_done

    // --- IEEE-754 f64 Binary Hardware Ops (FADD, FSUB, FMUL, FDIV) ---
.Ln_fp_bin:
    cmp w21, #OP_FADD
    b.lt .Ln_done
    cmp w21, #OP_FDIV
    b.gt .Ln_fp_un
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0                     // Rn
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0                     // Rm
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0                     // Rd
    // fmov d0, Rn
    mov w0, #0
    movk w0, #0x9E67, lsl #16
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    // fmov d1, Rm
    mov w0, #1
    movk w0, #0x9E67, lsl #16
    orr w0, w0, w24, lsl #5
    bl  .Lemit32
    cmp w21, #OP_FADD
    b.ne .Ln_fsub
    mov w0, #0x2800
    movk w0, #0x1E61, lsl #16       // FADD D0, D0, D1
    b   .Ln_fp_bin_go
.Ln_fsub:
    cmp w21, #OP_FSUB
    b.ne .Ln_fmul
    mov w0, #0x3800
    movk w0, #0x1E61, lsl #16       // FSUB D0, D0, D1
    b   .Ln_fp_bin_go
.Ln_fmul:
    cmp w21, #OP_FMUL
    b.ne .Ln_fdiv
    mov w0, #0x0800
    movk w0, #0x1E61, lsl #16       // FMUL D0, D0, D1
    b   .Ln_fp_bin_go
.Ln_fdiv:
    mov w0, #0x1800
    movk w0, #0x1E61, lsl #16       // FDIV D0, D0, D1
.Ln_fp_bin_go:
    bl  .Lemit32
    // fmov Rd, d0
    mov w0, #0
    movk w0, #0x9E66, lsl #16
    orr w0, w0, w22
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- IEEE-754 f64 Unary Hardware Ops (FNEG, FABS, FSQRT) ---
.Ln_fp_un:
    cmp w21, #OP_FSQRT
    b.gt .Ln_fcmp
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    // fmov d0, Rn
    mov w0, #0
    movk w0, #0x9E67, lsl #16
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    cmp w21, #OP_FNEG
    b.ne .Ln_fabs
    mov w0, #0x4000
    movk w0, #0x1E61, lsl #16       // FNEG D0, D0
    b   .Ln_fp_un_go
.Ln_fabs:
    cmp w21, #OP_FABS
    b.ne .Ln_fsqrt
    mov w0, #0xC000
    movk w0, #0x1E60, lsl #16       // FABS D0, D0
    b   .Ln_fp_un_go
.Ln_fsqrt:
    mov w0, #0xC000
    movk w0, #0x1E61, lsl #16       // FSQRT D0, D0
.Ln_fp_un_go:
    bl  .Lemit32
    // fmov Rd, d0
    mov w0, #0
    movk w0, #0x9E66, lsl #16
    orr w0, w0, w22
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_FCMP ---
.Ln_fcmp:
    cmp w21, #OP_FCMP
    b.ne .Ln_itof
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w0, #0
    movk w0, #0x9E67, lsl #16       // fmov d0, Rn
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    mov w0, #1
    movk w0, #0x9E67, lsl #16       // fmov d1, Rm
    orr w0, w0, w24, lsl #5
    bl  .Lemit32
    mov w0, #0x2000
    movk w0, #0x1E61, lsl #16       // fcmp d0, d1
    bl  .Lemit32
    ldrb w2, [x19, #NODE_OFF_AUX]
    eor w2, w2, #1
    mov w0, #0x07E0
    movk w0, #0x9A9F, lsl #16       // cset Rd, cc
    orr w0, w0, w22
    orr w0, w0, w2, lsl #12
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_ITOF (scvtf d0, Rn; fmov Rd, d0) ---
.Ln_itof:
    cmp w21, #OP_ITOF
    b.ne .Ln_ftoi
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w0, #0
    movk w0, #0x9E62, lsl #16       // SCVTF D0, Rn
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    mov w0, #0
    movk w0, #0x9E66, lsl #16       // FMOV Rd, D0
    orr w0, w0, w22
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_FTOI (fmov d0, Rn; fcvtzs Rd, d0) ---
.Ln_ftoi:
    cmp w21, #OP_FTOI
    b.ne .Ln_dsp_fmadd
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w0, #0
    movk w0, #0x9E67, lsl #16       // FMOV D0, Rn
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    mov w0, #0
    movk w0, #0x9E78, lsl #16       // FCVTZS Rd, D0
    orr w0, w0, w22
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_DSP_FMADD & OP_DSP_FMSUB (Hardware FP Fused Multiply-Add/Sub!) ---
.Ln_dsp_fmadd:
    cmp w21, #OP_DSP_FMADD
    b.eq .Ln_dsp_fmac
    cmp w21, #OP_DSP_FMSUB
    b.ne .Ln_io_flt
.Ln_dsp_fmac:
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    ldrh w0, [x19, #NODE_OFF_IN2]
    mov w1, #0
    bl  .Lload_wire
    mov w2, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    // fmov d0, Rn; fmov d1, Rm; fmov d2, Ra
    mov w0, #0
    movk w0, #0x9E67, lsl #16
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    mov w0, #1
    movk w0, #0x9E67, lsl #16
    orr w0, w0, w24, lsl #5
    bl  .Lemit32
    mov w0, #2
    movk w0, #0x9E67, lsl #16
    orr w0, w0, w2, lsl #5
    bl  .Lemit32
    cmp w21, #OP_DSP_FMSUB
    b.eq .Ln_fmsub_enc
    mov w0, #0x0800
    movk w0, #0x1F41, lsl #16       // FMADD D0, D0, D1, D2
    b   .Ln_fmac_go
.Ln_fmsub_enc:
    mov w0, #0x8800
    movk w0, #0x1F41, lsl #16       // FMSUB D0, D0, D1, D2
.Ln_fmac_go:
    bl  .Lemit32
    mov w0, #0
    movk w0, #0x9E66, lsl #16       // FMOV Rd, D0
    orr w0, w0, w22
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_IO_PRINT_FLOAT ---
.Ln_io_flt:
    cmp w21, #OP_IO_PRINT_FLOAT
    b.ne .Ln_glob_rd
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #0
    bl  .Lload_wire
    mov w1, w0
    mov w0, #0
    bl  .Lemit_mov_reg
    ADRP_ADDR x0, _rt_print_float
    bl  .Lemit_call_rt
    b   .Ln_done

    // --- OP_GLOB_RD: Load 64-bit value from _g_globals[imm] (or BM_GLOBALS_ADDR) ---
.Ln_glob_rd:
    cmp w21, #OP_GLOB_RD
    b.ne .Ln_glob_wr
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x3, _bs_is_bm
    ldr x3, [x3]
    cbnz x3, .Ln_grd_bm
    ADRP_ADDR x2, _g_globals
    b   .Ln_grd_go
.Ln_grd_bm:
    movz x2, #0x4100, lsl #16       // BM_GLOBALS_ADDR
.Ln_grd_go:
    add x1, x2, w1, uxtw #3
    mov w0, #16                     // x16 = &_g_globals[slot]
    bl  .Lemit_mov_imm64
    mov w0, #0x0200
    movk w0, #0xF940, lsl #16       // LDR Rd, [X16]
    orr w0, w0, w22
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_GLOB_WR: Store 64-bit wire into _g_globals[imm] (or BM_GLOBALS_ADDR) ---
.Ln_glob_wr:
    cmp w21, #OP_GLOB_WR
    b.ne .Ln_io_putchar
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #17                     // use x17 so x16 is free for address!
    bl  .Lload_wire
    mov w23, w0
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x3, _bs_is_bm
    ldr x3, [x3]
    cbnz x3, .Ln_gwr_bm
    ADRP_ADDR x2, _g_globals
    b   .Ln_gwr_go
.Ln_gwr_bm:
    movz x2, #0x4100, lsl #16
.Ln_gwr_go:
    add x1, x2, w1, uxtw #3
    mov w0, #16
    bl  .Lemit_mov_imm64
    mov w0, #0x0200
    movk w0, #0xF900, lsl #16       // STR Rn, [X16]
    orr w0, w0, w23
    bl  .Lemit32
    b   .Ln_done

    // --- OP_IO_PUT_CHAR / OP_IO_WRITE_BYTES / File & CLI I/O ---
.Ln_io_putchar:
    cmp w21, #OP_IO_PUT_CHAR
    b.ne .Ln_io_wbytes
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #0
    bl  .Lload_wire
    mov w1, w0
    mov w0, #0
    bl  .Lemit_mov_reg
    ADRP_ADDR x0, _bs_is_bm
    ldr x0, [x0]
    cbnz x0, .Ln_io_pc_bm
    ADRP_ADDR x0, _rt_put_char
    bl  .Lemit_call_rt
    b   .Ln_done
.Ln_io_pc_bm:
    ADRP_ADDR x0, _bm_fn_putc
    bl  .Lemit_call_bm
    b   .Ln_done

.Ln_io_wbytes:
    cmp w21, #OP_IO_WRITE_BYTES
    b.ne .Ln_io_rfile
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #0
    bl  .Lload_wire
    mov w1, w0
    mov w0, #0
    bl  .Lemit_mov_reg
    ADRP_ADDR x0, _rt_write_bytes
    bl  .Lemit_call_rt
    b   .Ln_done

.Ln_io_rfile:
    cmp w21, #OP_IO_READ_FILE
    b.ne .Ln_io_wfile
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x2, _g_str_pool
    add x1, x2, w1, uxtw
    mov w0, #0
    bl  .Lemit_mov_imm64
    ADRP_ADDR x0, _rt_read_file
    bl  .Lemit_call_rt
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w1, #0
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

.Ln_io_wfile:
    cmp w21, #OP_IO_WRITE_FILE
    b.ne .Ln_io_rstdin
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #1
    bl  .Lload_wire
    mov w1, w0
    mov w0, #1                      // arg1 = BRAM array
    bl  .Lemit_mov_reg
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x2, _g_str_pool
    add x1, x2, w1, uxtw
    mov w0, #0                      // arg0 = path cstr
    bl  .Lemit_mov_imm64
    ADRP_ADDR x0, _rt_write_file
    bl  .Lemit_call_rt
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w1, #0
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

.Ln_io_rstdin:
    cmp w21, #OP_IO_READ_STDIN
    b.ne .Ln_io_argc
    ADRP_ADDR x0, _rt_read_stdin
    bl  .Lemit_call_rt
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w1, #0
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

.Ln_io_argc:
    cmp w21, #OP_IO_ARG_COUNT
    b.ne .Ln_io_argi
    ADRP_ADDR x0, _rt_arg_count
    bl  .Lemit_call_rt
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w1, #0
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

.Ln_io_argi:
    cmp w21, #OP_IO_ARG_INT
    b.ne .Ln_mmio_peek
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #0
    bl  .Lload_wire
    mov w1, w0
    mov w0, #0
    bl  .Lemit_mov_reg
    ADRP_ADDR x0, _rt_arg_int
    bl  .Lemit_call_rt
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w1, #0
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- Bare-Metal MMIO Reads: OP_PEEK8 / OP_PEEK32 / OP_PEEK64 ---
.Ln_mmio_peek:
    cmp w21, #OP_PEEK8
    b.lt .Ln_done
    cmp w21, #OP_PEEK64
    b.gt .Ln_mmio_poke
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0                     // addr reg
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0                     // dst reg
    cmp w21, #OP_PEEK8
    b.ne .Ln_pk32
    mov w0, #0
    movk w0, #0x3940, lsl #16       // LDRB Wd, [Xn, #0]
    b   .Ln_pk_go
.Ln_pk32:
    cmp w21, #OP_PEEK32
    b.ne .Ln_pk64
    mov w0, #0
    movk w0, #0xB940, lsl #16       // LDR Wd, [Xn, #0]
    b   .Ln_pk_go
.Ln_pk64:
    mov w0, #0
    movk w0, #0xF940, lsl #16       // LDR Xd, [Xn, #0]
.Ln_pk_go:
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    // DMB SY = 0xD5033FBF
    mov w0, #0x3FBF
    movk w0, #0xD503, lsl #16
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- Bare-Metal MMIO Writes: OP_POKE8 / OP_POKE32 / OP_POKE64 ---
.Ln_mmio_poke:
    cmp w21, #OP_POKE64
    b.gt .Ln_sys_regs
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0                     // addr reg
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0                     // val reg
    // DMB SY
    mov w0, #0x3FBF
    movk w0, #0xD503, lsl #16
    bl  .Lemit32
    cmp w21, #OP_POKE8
    b.ne .Ln_po32
    mov w0, #0
    movk w0, #0x3900, lsl #16       // STRB Wt, [Xn, #0]
    b   .Ln_po_go
.Ln_po32:
    cmp w21, #OP_POKE32
    b.ne .Ln_po64
    mov w0, #0
    movk w0, #0xB900, lsl #16       // STR Wt, [Xn, #0]
    b   .Ln_po_go
.Ln_po64:
    mov w0, #0
    movk w0, #0xF900, lsl #16       // STR Xt, [Xn, #0]
.Ln_po_go:
    orr w0, w0, w24
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    // DMB SY
    mov w0, #0x3FBF
    movk w0, #0xD503, lsl #16
    bl  .Lemit32
    b   .Ln_done

    // --- ARM64 System Register & Bare-Metal Control Intrinsics ---
.Ln_sys_regs:
    cmp w21, #OP_TIMER_TICKS
    b.ne .Ln_sys_freq
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    // MRS Rd, CNTPCT_EL0 = 0xD53BE020 | Rd
    mov w0, #0xE020
    movk w0, #0xD53B, lsl #16
    orr w0, w0, w22
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

.Ln_sys_freq:
    cmp w21, #OP_TIMER_FREQ
    b.ne .Ln_sys_el
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    // MRS Rd, CNTFRQ_EL0 = 0xD53BE000 | Rd
    mov w0, #0xE000
    movk w0, #0xD53B, lsl #16
    orr w0, w0, w22
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

.Ln_sys_el:
    cmp w21, #OP_CURRENT_EL
    b.ne .Ln_sys_wfi
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    // MRS Rd, CurrentEL = 0xD5384240 | Rd
    mov w0, #0x4240
    movk w0, #0xD538, lsl #16
    orr w0, w0, w22
    bl  .Lemit32
    // LSR Rd, Rd, #2 (UBFM Rd, Rd, #2, #63 = 0xD342FC00 | (Rd<<5) | Rd)
    mov w0, #0xFC00
    movk w0, #0xD342, lsl #16
    orr w0, w0, w22
    orr w0, w0, w22, lsl #5
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

.Ln_sys_wfi:
    cmp w21, #OP_WFI
    b.ne .Ln_sys_pwroff
    mov w0, #0x207F
    movk w0, #0xD503, lsl #16       // WFI
    bl  .Lemit32
    b   .Ln_done

.Ln_sys_pwroff:
    cmp w21, #OP_POWEROFF
    b.ne .Ln_add_imm
    // PSCI SYSTEM_OFF: movz w0, #0x0008; movk w0, #0x8400, lsl #16; hvc #0
    mov w0, #0x0100
    movk w0, #0x5280, lsl #16
    bl  .Lemit32
    mov w0, #0x8000
    movk w0, #0x72B0, lsl #16
    bl  .Lemit32
    mov w0, #0x0002
    movk w0, #0xD400, lsl #16
    bl  .Lemit32
    b   .Ln_done

    // --- OP_ADD_IMM / OP_SUB_IMM: ADD/SUB Xd, Xn, #imm12 ---
.Ln_add_imm:
    cmp w21, #OP_ADD_IMM
    b.eq .Ln_addsub_imm
    cmp w21, #OP_SUB_IMM
    b.ne .Ln_cmp_imm
.Ln_addsub_imm:
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldr w2, [x19, #NODE_OFF_IMM]
    and w2, w2, #0xFFF
    mov w0, #0
    cmp w21, #OP_SUB_IMM
    b.eq .Ln_sub_imm_enc
    movk w0, #0x9100, lsl #16       // ADD Xd, Xn, #imm12
    b   .Ln_asi_go
.Ln_sub_imm_enc:
    movk w0, #0xD100, lsl #16       // SUB Xd, Xn, #imm12
.Ln_asi_go:
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w2, lsl #10
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_CMP_IMM: CMP Xn, #imm12; CSET Rd, cc ---
.Ln_cmp_imm:
    cmp w21, #OP_CMP_IMM
    b.ne .Ln_br_cmp
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldr w2, [x19, #NODE_OFF_IMM]
    and w2, w2, #0xFFF
    mov w0, #0x001F
    movk w0, #0xF100, lsl #16       // CMP Xn, #imm12
    orr w0, w0, w23, lsl #5
    orr w0, w0, w2, lsl #10
    bl  .Lemit32
    ldrb w2, [x19, #NODE_OFF_AUX]
    eor w2, w2, #1
    mov w0, #0x07E0
    movk w0, #0x9A9F, lsl #16       // CSET Rd, cc
    orr w0, w0, w22
    orr w0, w0, w2, lsl #12
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_BR_CMP: CMP Rn, Rm; B.cond label ---
.Ln_br_cmp:
    cmp w21, #OP_BR_CMP
    b.ne .Ln_br_cmp_imm
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    // CMP Rn, Rm
    mov w0, #0x001F
    movk w0, #0xEB00, lsl #16
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    bl  .Lemit32
    // B.cond label (same imm19<<5 layout as CBZ -> FIX_LABEL_CBZ19!)
    mov w0, #FIX_LABEL_CBZ19
    ldr w1, [x19, #NODE_OFF_IMM]
    bl  .Ladd_fixup
    ldrb w2, [x19, #NODE_OFF_AUX]
    mov w0, #0
    movk w0, #0x5400, lsl #16       // B.cond #0 (patched)
    orr w0, w0, w2
    bl  .Lemit32
    b   .Ln_done

    // --- OP_BR_CMP_IMM: CMP Rn, #imm12; B.cond label ---
.Ln_br_cmp_imm:
    cmp w21, #OP_BR_CMP_IMM
    b.ne .Ln_mux_cmp_imm
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w2, [x19, #NODE_OFF_NEXT]
    and w2, w2, #0xFFF
    mov w0, #0x001F
    movk w0, #0xF100, lsl #16       // CMP Rn, #imm12
    orr w0, w0, w23, lsl #5
    orr w0, w0, w2, lsl #10
    bl  .Lemit32
    mov w0, #FIX_LABEL_CBZ19
    ldr w1, [x19, #NODE_OFF_IMM]
    bl  .Ladd_fixup
    ldrb w2, [x19, #NODE_OFF_AUX]
    mov w0, #0
    movk w0, #0x5400, lsl #16       // B.cond #0 (patched)
    orr w0, w0, w2
    bl  .Lemit32
    b   .Ln_done

    // --- OP_MUX_CMP_IMM: CMP in2, #imm12; CSEL Rd, in0, in1, cc ---
.Ln_mux_cmp_imm:
    cmp w21, #OP_MUX_CMP_IMM
    b.ne .Ln_ffloor
    ldrh w0, [x19, #NODE_OFF_IN0]   // true_val
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]   // false_val
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    ldrh w0, [x19, #NODE_OFF_IN2]   // cmp lhs
    mov w1, #0
    bl  .Lload_wire
    mov w2, w0
    ldr w3, [x19, #NODE_OFF_IMM]
    and w3, w3, #0xFFF
    // CMP lhs, #imm12
    mov w0, #0x001F
    movk w0, #0xF100, lsl #16
    orr w0, w0, w2, lsl #5
    orr w0, w0, w3, lsl #10
    bl  .Lemit32
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldrb w3, [x19, #NODE_OFF_AUX]   // cc
    mov w0, #0
    movk w0, #0x9A80, lsl #16       // CSEL Rd, true_reg, false_reg, cc
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w24, lsl #16
    orr w0, w0, w3, lsl #12
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_FFLOOR (83): math.floor(f64) -> int64 (fmov + frintm + fcvtzs) ---
.Ln_ffloor:
    cmp w21, #OP_FFLOOR
    b.ne .Ln_obj_alloc
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w0, #0
    movk w0, #0x9E67, lsl #16       // FMOV D0, Rn
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    mov w0, #0x4000
    movk w0, #0x1E65, lsl #16       // FRINTM D0, D0 (round toward -inf)
    bl  .Lemit32
    mov w0, #0
    movk w0, #0x9E78, lsl #16       // FCVTZS Rd, D0
    orr w0, w0, w22
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_OBJ_ALLOC (84): fast 5-insn bump allocator _rt_obj_alloc(imm) ---
.Ln_obj_alloc:
    cmp w21, #OP_OBJ_ALLOC
    b.ne .Ln_obj_ld
    ldr w1, [x19, #NODE_OFF_IMM]    // byte size
    mov w0, #0
    bl  .Lemit_mov_imm64
    ADRP_ADDR x0, _rt_obj_alloc
    bl  .Lemit_call_rt
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    mov w1, #0
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_OBJ_LD (85): 1-insn field load LDR Rd, [xobj, #off] ---
.Ln_obj_ld:
    cmp w21, #OP_OBJ_LD
    b.ne .Ln_obj_st
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0                     // obj ptr reg
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0                     // Rd
    ldr w2, [x19, #NODE_OFF_IMM]    // byte offset (multiple of 8)
    lsr w2, w2, #3                  // uimm12 = off / 8
    mov w0, #0
    movk w0, #0xF940, lsl #16       // LDR Xd, [Xn, #uimm12*8]
    orr w0, w0, w22
    orr w0, w0, w23, lsl #5
    orr w0, w0, w2, lsl #10
    bl  .Lemit32
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_OBJ_ST (86): 1-insn field store STR Rval, [xobj, #off] ---
.Ln_obj_st:
    cmp w21, #OP_OBJ_ST
    b.ne .Ln_ret_multi
    ldrh w0, [x19, #NODE_OFF_IN0]   // obj ptr
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]   // val
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    ldr w2, [x19, #NODE_OFF_IMM]    // byte offset
    lsr w2, w2, #3
    mov w0, #0
    movk w0, #0xF900, lsl #16       // STR Xt, [Xn, #uimm12*8]
    orr w0, w0, w24
    orr w0, w0, w23, lsl #5
    orr w0, w0, w2, lsl #10
    bl  .Lemit32
    b   .Ln_done

    // --- OP_RET_MULTI (87): jump to epilogue preserving return lanes x0..x(n-1) ---
.Ln_ret_multi:
    cmp w21, #OP_RET_MULTI
    b.ne .Ln_ret_lane
    mov w0, #FIX_LABEL_B26
    mov w1, w20                     // epilogue_label
    bl  .Ladd_fixup
    mov w0, #0
    movk w0, #0x1400, lsl #16       // B epilogue
    bl  .Lemit32
    b   .Ln_done

    // --- OP_RET_LANE (88): capture return register x(aux) after OP_CORE_CALL ---
.Ln_ret_lane:
    cmp w21, #OP_RET_LANE
    b.ne .Ln_br_fcmp
    mov x0, x19
    bl  .Lget_dst_reg
    mov w22, w0
    ldrb w1, [x19, #NODE_OFF_AUX]   // lane 0..7 -> x0..x7
    mov w0, w22
    bl  .Lemit_mov_reg
    mov x0, x19
    mov w1, w22
    bl  .Lstore_dst
    b   .Ln_done

    // --- OP_BR_FCMP (89): fmov d0/d1; fcmp d0, d1; b.cond label ---
.Ln_br_fcmp:
    cmp w21, #OP_BR_FCMP
    b.ne .Ln_done
    ldrh w0, [x19, #NODE_OFF_IN0]
    mov w1, #16
    bl  .Lload_wire
    mov w23, w0
    ldrh w0, [x19, #NODE_OFF_IN1]
    mov w1, #17
    bl  .Lload_wire
    mov w24, w0
    mov w0, #0
    movk w0, #0x9E67, lsl #16       // FMOV D0, Rn
    orr w0, w0, w23, lsl #5
    bl  .Lemit32
    mov w0, #1
    movk w0, #0x9E67, lsl #16       // FMOV D1, Rm
    orr w0, w0, w24, lsl #5
    bl  .Lemit32
    mov w0, #0x2000
    movk w0, #0x1E61, lsl #16       // FCMP D0, D1
    bl  .Lemit32
    mov w0, #FIX_LABEL_CBZ19
    ldr w1, [x19, #NODE_OFF_IMM]
    bl  .Ladd_fixup
    ldrb w2, [x19, #NODE_OFF_AUX]
    mov w0, #0
    movk w0, #0x5400, lsl #16       // B.cond #0 (patched)
    orr w0, w0, w2
    bl  .Lemit32

.Ln_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ----------------------------------------------------------------------------
// .Lemit_bounds_check(w0 = arr_reg, w1 = idx_reg):
// Emits 3-instruction hot-path unsigned range check:
//   ldur x17, [xarr, #-8]; cmp xidx, x17; b.lo .Lok; <cold OOB trap>
// ----------------------------------------------------------------------------
.Lemit_bounds_check:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov w19, w0                     // arr_reg
    mov w20, w1                     // idx_reg

    // 1. ldur x17, [arr_reg, #-8] = 0xF85F8011 | (arr_reg << 5)
    mov w0, #0x8011
    movk w0, #0xF85F, lsl #16
    orr w0, w0, w19, lsl #5
    bl  .Lemit32

    // 2. cmp idx_reg, x17 (SUBS XZR, idx_reg, X17) = 0xEB11001F | (idx_reg << 5)
    mov w0, #0x001F
    movk w0, #0xEB11, lsl #16
    orr w0, w0, w20, lsl #5
    bl  .Lemit32

    // 3. Save offset & emit placeholder B.LO #0 (0x54000003)
    ADRP_ADDR x0, _bs_off
    ldr x21, [x0]                   // patch_off
    mov w0, #0x0003
    movk w0, #0x5400, lsl #16
    bl  .Lemit32

    // 4. Cold trap path: _rt_oob_die(idx, len) or _bm_fn_oob_die(idx, len)
    mov w0, #0
    mov w1, w20                     // idx -> x0 (before overwriting x1!)
    bl  .Lemit_mov_reg
    mov w0, #1
    mov w1, #17                     // len -> x1
    bl  .Lemit_mov_reg
    ADRP_ADDR x0, _bs_is_bm
    ldr x0, [x0]
    cbnz x0, .Lbc_bm
    ADRP_ADDR x0, _rt_oob_die
    bl  .Lemit_call_rt
    b   .Lbc_patch
.Lbc_bm:
    ADRP_ADDR x0, _bm_fn_oob_die
    bl  .Lemit_call_bm

.Lbc_patch:
    // Inline patch B.LO imm19 at patch_off (x21)
    ADRP_ADDR x0, _bs_off
    ldr x1, [x0]
    sub x2, x1, x21
    lsr x2, x2, #2                  // word delta
    and w2, w2, #0x7FFFF
    ADRP_ADDR x3, _bs_buf
    ldr x3, [x3]
    ldr w4, [x3, x21]
    orr w4, w4, w2, lsl #5
    str w4, [x3, x21]

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

RODATA_SEC
_str_err_jit_oom:   .asciz "pyfabric: JIT bitstream buffer exceeded (4 MB)\n"
_str_err_frame_oom: .asciz "pyfabric: stack frame size exceeded (4 KB)\n"

BSS_SEC
.align 3
_bs_buf:        .space 8
_bs_off:        .space 8
_bs_fix_cnt:    .space 8
_bs_is_bm:      .space 8
_bs_bounds_chk: .space 8
_bs_extra_base: .space 4
_bs_spill_base: .space 4
.align 4
_bs_fixups:     .space (MAX_FIXUPS * 16)
