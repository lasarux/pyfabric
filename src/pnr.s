// ============================================================================
// PyFabric — Place & Route (Linear-Scan Register Pinning & Spill Allocation)
// Register Fabric Partition:
//   x19..x28 : 10 Pinned Flip-Flop Registers (local slots 0..9, callee-saved)
//   x9..x15  : 7 Fast Combinational Wire Registers (caller-saved)
//   x8,x16,x17 : Dedicated Bitstream Emitter Scratch (never allocated)
//   x0..x7   : ABI Call Arguments & Return Value
//   x18      : Untouched (Apple Darwin reserved)
// ============================================================================
.include "defs.inc"

TEXT_SEC
.align 2

.globl _pnr_allocate
_pnr_allocate:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    ADRP_ADDR x19, _g_cores
    ADRP_ADDR x0, _g_core_count
    ldr x20, [x0]
    mov x21, #0                     // core_id

.Lpnr_core_loop:
    cmp x21, x20
    b.ge .Lpnr_done
    mov x0, #CORE_SIZE
    mul x0, x21, x0
    add x22, x19, x0                // core_ptr
    mov x0, x22
    bl  .Lpnr_one_core
    add x21, x21, #1
    b   .Lpnr_core_loop

.Lpnr_done:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ----------------------------------------------------------------------------
// .Lpnr_one_core(x0 = core_ptr)
// ----------------------------------------------------------------------------
.Lpnr_one_core:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    mov x19, x0                     // core_ptr
    ldr w20, [x19, #CORE_OFF_START] // start_node
    ldr w21, [x19, #CORE_OFF_END]   // end_node
    ADRP_ADDR x22, _g_nodes
    ADRP_ADDR x23, _pnr_last_use
    ADRP_ADDR x24, _pnr_call_pref

    // --- Step 1: Compute last_use[i] and call_prefix[i] ---
    mov x25, #0                     // call_count
    mov x26, #0                     // has_calls
    mov x1, x20                     // i = start
.Llu_loop:
    cmp x1, x21
    b.ge .Llu_done
    str w1, [x23, x1, lsl #2]       // default last_use[i] = i
    add x2, x22, x1, lsl #4
    ldrb w3, [x2, #NODE_OFF_FLAGS]
    tst w3, #FLAG_DEAD
    b.ne .Llu_store_cp

    // Update last_use of in0, in1, in2
    ldrh w4, [x2, #NODE_OFF_IN0]
    CMP_WIRE_NONE w4
    b.eq .Llu_in1
    str w1, [x23, w4, uxtw #2]
.Llu_in1:
    ldrh w4, [x2, #NODE_OFF_IN1]
    CMP_WIRE_NONE w4
    b.eq .Llu_in2
    str w1, [x23, w4, uxtw #2]
.Llu_in2:
    ldrh w4, [x2, #NODE_OFF_IN2]
    CMP_WIRE_NONE w4
    b.eq .Llu_chk_call
    str w1, [x23, w4, uxtw #2]

.Llu_chk_call:
    ldrb w5, [x2, #NODE_OFF_OP]
    cmp w5, #OP_CORE_CALL
    b.eq .Llu_is_call
    cmp w5, #OP_BRAM_ALLOC
    b.eq .Llu_is_call
    cmp w5, #OP_OBJ_ALLOC
    b.eq .Llu_is_call
    cmp w5, #OP_IO_PRINT_FLOAT
    b.eq .Llu_is_call
    cmp w5, #OP_IO_PUT_CHAR
    b.lt .Llu_chk_io_old
    cmp w5, #OP_IO_ARG_INT
    b.le .Llu_is_call               // 59..65 are runtime I/O helper calls
    b   .Llu_store_cp
.Llu_chk_io_old:
    cmp w5, #OP_IO_PRINT_INT
    b.lt .Llu_store_cp
    cmp w5, #OP_IO_PRINT_NL
    b.gt .Llu_store_cp
.Llu_is_call:
    add x25, x25, #1
    mov x26, #1
.Llu_store_cp:
    str w25, [x24, x1, lsl #2]
    add x1, x1, #1
    b   .Llu_loop

.Llu_done:
    str w26, [x19, #CORE_OFF_HASCALLS]

    // --- Step 2: Linear-Scan Register Allocation (x9..x15 + pinned x19..x28) ---
    // Stack array reg_free_at[7] at [sp-32] (7 * 4 bytes = 28, rounded to 32)
    sub sp, sp, #32
    mov w0, #-1
    mov x1, #0
.Lrf_init:
    str w0, [sp, x1, lsl #2]
    add x1, x1, #1
    cmp x1, #7
    b.lt .Lrf_init

    mov x25, #0                     // num_spills = 0
    mov x26, x20                    // i = start

.Lalloc_loop:
    cmp x26, x21
    b.ge .Lalloc_done
    add x27, x22, x26, lsl #4       // node_ptr
    ldrb w3, [x27, #NODE_OFF_FLAGS]
    tst w3, #FLAG_DEAD
    b.ne .Lalloc_next

    ldrb w4, [x27, #NODE_OFF_OP]
    // Skip nodes that do NOT produce a value wire
    cmp w4, #OP_NOP
    b.eq .Lalloc_next
    cmp w4, #OP_FFLOP_WR
    b.eq .Lalloc_next
    cmp w4, #OP_BRAM_ST
    b.eq .Lalloc_next
    cmp w4, #OP_LABEL
    b.lt .Lalloc_val
    cmp w4, #OP_ARG
    b.le .Lalloc_next
    cmp w4, #OP_CORE_CALL
    b.eq .Lalloc_val
    cmp w4, #OP_IO_PRINT_NL
    b.le .Lalloc_next               // TAIL(37), RET(38), IO_PRINT_INT..NL(39..43)
    cmp w4, #OP_IO_PRINT_FLOAT
    b.eq .Lalloc_next
    cmp w4, #OP_GLOB_WR
    b.eq .Lalloc_next
    cmp w4, #OP_IO_PUT_CHAR
    b.eq .Lalloc_next
    cmp w4, #OP_IO_WRITE_BYTES
    b.eq .Lalloc_next
    cmp w4, #OP_POKE8
    b.lt .Lalloc_val
    cmp w4, #OP_POKE64
    b.le .Lalloc_next
    cmp w4, #OP_WFI
    b.lt .Lalloc_val
    cmp w4, #OP_POWEROFF
    b.le .Lalloc_next               // OP_WFI(75), OP_POWEROFF(76) produce no wire
    cmp w4, #OP_BR_CMP
    b.eq .Lalloc_next
    cmp w4, #OP_BR_CMP_IMM
    b.eq .Lalloc_next               // fused branches produce no wire!
    cmp w4, #OP_OBJ_ST
    b.eq .Lalloc_next
    cmp w4, #OP_RET_MULTI
    b.eq .Lalloc_next
    cmp w4, #OP_BR_FCMP
    b.eq .Lalloc_next

.Lalloc_val:
    ldr w28, [x23, x26, lsl #2]     // end_use = last_use[i]

    // Zero-cost Flip-Flop Pinning: if OP_FFLOP_RD(slot) with slot < 10
    // and NO OP_FFLOP_WR(slot) occurs in (i, end_use - 1], pin directly to x19 + slot!
    cmp w4, #OP_FFLOP_RD
    b.ne .Lalloc_check_call
    ldr w5, [x27, #NODE_OFF_IMM]    // slot
    cmp w5, #MAX_PINNED_FLOPS
    b.ge .Lalloc_check_call

    // Check if any live OP_FFLOP_WR(slot) occurs strictly between i+1 and end_use-1
    add x6, x26, #1
.Lpin_chk:
    cmp x6, x28
    b.ge .Lpin_ok
    add x7, x22, x6, lsl #4
    ldrb w8, [x7, #NODE_OFF_OP]
    cmp w8, #OP_FFLOP_WR
    b.ne .Lpin_chk_next
    ldr w9, [x7, #NODE_OFF_IMM]
    cmp w9, w5
    b.eq .Lalloc_check_call         // clobbered before last_use -> allocate scratch reg!
.Lpin_chk_next:
    add x6, x6, #1
    b   .Lpin_chk

.Lpin_ok:
    add w6, w5, #19                 // physical reg x19 + slot!
    strb w6, [x27, #NODE_OFF_REG]
    ldrb w7, [x27, #NODE_OFF_FLAGS]
    orr w7, w7, #FLAG_PINNED
    strb w7, [x27, #NODE_OFF_FLAGS]
    b   .Lalloc_next

.Lalloc_check_call:
    // --- Flip-Flop Destination Coalescing! ---
    // If last_use[i] is OP_FFLOP_WR(slot < 10, in0=i), compute directly into x19+slot
    // (eliminates trailing `mov x19, x9`!), provided x19+slot isn't live/clobbered in [i..end_use).
    cmp x28, x26
    b.le .Lcoal_skip
    add x6, x22, w28, uxtw #4
    ldrb w7, [x6, #NODE_OFF_OP]
    cmp w7, #OP_FFLOP_WR
    b.ne .Lcoal_skip
    ldrh w8, [x6, #NODE_OFF_IN0]
    cmp w8, w26
    b.ne .Lcoal_skip
    ldr w5, [x6, #NODE_OFF_IMM]     // target Flip-Flop slot
    cmp w5, #MAX_PINNED_FLOPS
    b.ge .Lcoal_skip
    add w10, w5, #19                // target physical reg x19 + slot

    // Safety check 1: No earlier live wire k in [start..i-1] with reg == x10 has last_use[k] > i
    mov x6, x20
.Lcoal_chk1:
    cmp x6, x26
    b.ge .Lcoal_chk2_start
    add x7, x22, x6, lsl #4
    ldrb w8, [x7, #NODE_OFF_FLAGS]
    tst w8, #FLAG_DEAD
    b.ne .Lcoal_chk1_next
    ldrb w8, [x7, #NODE_OFF_REG]
    cmp w8, w10
    b.ne .Lcoal_chk1_next
    ldr w9, [x23, x6, lsl #2]       // last_use[k]
    cmp w9, w26
    b.gt .Lcoal_skip                // still live after i -> cannot overwrite x10 yet!
.Lcoal_chk1_next:
    add x6, x6, #1
    b   .Lcoal_chk1

    // Safety check 2: No intervening node k in [i+1..end_use-1] reads/writes slot or branches
.Lcoal_chk2_start:
    add x6, x26, #1
.Lcoal_chk2:
    cmp x6, x28
    b.ge .Lcoal_take
    add x7, x22, x6, lsl #4
    ldrb w8, [x7, #NODE_OFF_FLAGS]
    tst w8, #FLAG_DEAD
    b.ne .Lcoal_chk2_next
    ldrb w8, [x7, #NODE_OFF_OP]
    cmp w8, #OP_FFLOP_RD
    b.eq .Lcoal_chk_slot
    cmp w8, #OP_FFLOP_WR
    b.eq .Lcoal_chk_slot
    cmp w8, #OP_LABEL
    b.lt .Lcoal_chk2_next
    cmp w8, #OP_BRNZ
    b.le .Lcoal_skip                // control flow in between
    cmp w8, #OP_BR_CMP
    b.eq .Lcoal_skip
    cmp w8, #OP_BR_CMP_IMM
    b.eq .Lcoal_skip
    b   .Lcoal_chk2_next
.Lcoal_chk_slot:
    ldr w9, [x7, #NODE_OFF_IMM]
    cmp w9, w5
    b.eq .Lcoal_skip
.Lcoal_chk2_next:
    add x6, x6, #1
    b   .Lcoal_chk2

.Lcoal_take:
    // Safe! Pin output directly to target Flip-Flop register x19+slot!
    strb w10, [x27, #NODE_OFF_REG]
    b   .Lalloc_next

.Lcoal_skip:
    // If wire lifetime crosses a call (call_pref[end_use] > call_pref[i]), spill it!
    ldr w6, [x24, x26, lsl #2]      // call_pref[i]
    ldr w7, [x24, x28, lsl #2]      // call_pref[end_use]
    cmp w7, w6
    b.gt .Lalloc_spill

    // Try to find a free combinational register r in 0..6 (x9..x15)
    mov x6, #0
.Lfind_reg:
    ldr w7, [sp, x6, lsl #2]        // reg_free_at[r]
    cmp w7, w26
    b.le .Lgot_reg                  // free if reg_free_at[r] <= i
    add x6, x6, #1
    cmp x6, #7
    b.lt .Lfind_reg
    b   .Lalloc_spill

.Lgot_reg:
    str w28, [sp, x6, lsl #2]       // reg_free_at[r] = end_use
    add w8, w6, #9                  // physical reg x9 + r
    strb w8, [x27, #NODE_OFF_REG]
    b   .Lalloc_next

.Lalloc_spill:
    mov w8, #REG_SPILLED
    strb w8, [x27, #NODE_OFF_REG]
    strh w25, [x27, #NODE_OFF_NEXT] // store spill slot index in node.next!
    add x25, x25, #1

.Lalloc_next:
    add x26, x26, #1
    b   .Lalloc_loop

.Lalloc_done:
    add sp, sp, #32
    str w25, [x19, #CORE_OFF_NSPILLS]

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

BSS_SEC
.align 2
_pnr_last_use:  .space (MAX_NODES * 4)
_pnr_call_pref: .space (MAX_NODES * 4)
