// ============================================================================
// PyFabric — Position-Independent Bare-Metal ARM64 Kernel Boot Stub & Drivers
// Embedded verbatim at offset 0 of every `--bare-metal -o kernel.bin` image!
// Target: QEMU aarch64 `virt` (PL011 UART0 @ 0x09000000, RAM @ 0x40000000+)
// ============================================================================
.include "defs.inc"

TEXT_SEC
.align 4

.globl _bm_blob_start
_bm_blob_start:
    // === 64-byte Standard ARM64 Linux Boot Image Header (offsets 0x00..0x3F) ===
    b   .Lbm_entry                  // 0x00: code0 (branch over header to entry)
    nop                             // 0x04: code1
    .quad 0x00080000                // 0x08: text_offset (512 KB into RAM)
    .quad 0x00200000                // 0x10: image_size (2 MB reserved)
    .quad 0x000000000000000A        // 0x18: flags (LE, 4K pages, anywhere)
    .quad 0                         // 0x20: res2
    .quad 0                         // 0x28: res3
    .quad 0                         // 0x30: res4
    .long 0x644D5241                // 0x38: magic = "ARM\x64"
    .long 0                         // 0x3C: res5

// === Offset 0x40: Bare-Metal EL1 Kernel Entry ===
.Lbm_entry:
    // 1. Compute runtime physical load address (100% position-independent!)
    adr x10, _bm_blob_start

    // 2. Enable FP/SIMD in EL1 (CPACR_EL1.FPEN = 0b11 at bits [21:20])
    mrs x1, cpacr_el1
    orr x1, x1, #(3 << 20)
    msr cpacr_el1, x1
    isb

    // 3. Initialize 8 MB kernel stack at 0x41800000
    movz x1, #0x4180, lsl #16
    mov sp, x1

    // 4. Zero module-level Global Flip-Flop RAM (0x41000000 .. 0x41000FFF)
    movz x2, #0x4100, lsl #16
    mov x3, #512                    // 512 * 8 = 4096 bytes
.Lbm_zero_g:
    str xzr, [x2], #8
    subs x3, x3, #1
    b.ne .Lbm_zero_g

    // 5. Initialize BM metadata at 0x41001000:
    //      +0:  bram_cur     = 0x42000000
    //      +8:  load_base    = x10
    //      +16: str_pool_off = patched 32-bit offset in .Lbm_str_off_word
    movz x2, #0x4100, lsl #16
    add  x2, x2, #0x1000
    movz x3, #0x4200, lsl #16
    str  x3,  [x2, #0]
    str  x10, [x2, #8]
    ldr  w4,  .Lbm_str_off_word
    str  x4,  [x2, #16]

    // 6. Jump into synthesized Python Core 0 (__main__)! (Patched by bitstream.s!)
.globl _bm_main_bl_patch
_bm_main_bl_patch:
    bl  .Lbm_entry                  // overwritten with `bl <core0_off>`

    // 7. Clean PSCI SYSTEM_OFF shutdown (exits QEMU cleanly!)
.Lbm_poweroff:
    movz w0, #0x0008
    movk w0, #0x8400, lsl #16       // PSCI 0.2 SYSTEM_OFF = 0x84000008
    hvc #0
.Lbm_halt:
    wfi
    b   .Lbm_halt

// 32-bit slot patched by bitstream.s with byte offset of appended _g_str_pool
.align 2
.globl _bm_str_off_patch
_bm_str_off_patch:
.Lbm_str_off_word:
    .long 0

// ============================================================================
// Bare-Metal PL011 UART0 & BRAM Drivers (called via PC-relative BL!)
// Preserves x19..x28 (ABI compliant!)
// ============================================================================

// _bm_putc(x0 = byte): Poll UART0 FR (0x09000018) TXFF bit 5, write DR (0x09000000)
.globl _bm_fn_putc
_bm_fn_putc:
    movz x9, #0x0900, lsl #16
.Lbm_tx_wait:
    ldr w10, [x9, #0x18]
    tst w10, #0x20
    b.ne .Lbm_tx_wait
    str w0, [x9, #0]
    ret

// _bm_print_space()
.globl _bm_fn_print_space
_bm_fn_print_space:
    mov x0, #' '
    b   _bm_fn_putc

// _bm_print_nl()
.globl _bm_fn_print_nl
_bm_fn_print_nl:
    mov x0, #'\n'
    b   _bm_fn_putc

// _bm_print_str(x0 = offset in _g_str_pool, x1 = length)
.globl _bm_fn_print_str
_bm_fn_print_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    movz x2, #0x4100, lsl #16
    add  x2, x2, #0x1000
    ldr  x3, [x2, #8]               // load_base
    ldr  x4, [x2, #16]              // str_pool_off
    add  x19, x3, x4
    add  x19, x19, x0               // string ptr
    mov  x20, x1                    // remaining len
.Lbm_ps_loop:
    cbz  x20, .Lbm_ps_done
    ldrb w0, [x19], #1
    bl   _bm_fn_putc
    sub  x20, x20, #1
    b    .Lbm_ps_loop
.Lbm_ps_done:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// _bm_print_bool(x0 = 0/1)
.globl _bm_fn_print_bool
_bm_fn_print_bool:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz x0, .Lbm_pb_f
    mov x0, #'T'
    bl  _bm_fn_putc
    mov x0, #'r'
    bl  _bm_fn_putc
    mov x0, #'u'
    bl  _bm_fn_putc
    mov x0, #'e'
    bl  _bm_fn_putc
    b   .Lbm_pb_done
.Lbm_pb_f:
    mov x0, #'F'
    bl  _bm_fn_putc
    mov x0, #'a'
    bl  _bm_fn_putc
    mov x0, #'l'
    bl  _bm_fn_putc
    mov x0, #'s'
    bl  _bm_fn_putc
    mov x0, #'e'
    bl  _bm_fn_putc
.Lbm_pb_done:
    ldp x29, x30, [sp], #16
    ret

// _bm_print_int(x0 = signed int64)
.globl _bm_fn_print_int
_bm_fn_print_int:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    add x19, sp, #64                // end of digit buf [sp+32..63]
    mov x20, x19
    mov x6, #0                      // is_neg
    cmp x0, #0
    b.ge .Lbm_pi_pos
    mov x6, #1
    neg x0, x0
.Lbm_pi_pos:
    mov x7, #10
    cbnz x0, .Lbm_pi_loop
    mov w2, #'0'
    strb w2, [x20, #-1]!
    b   .Lbm_pi_sign
.Lbm_pi_loop:
    udiv x2, x0, x7
    msub x3, x2, x7, x0
    add w3, w3, #'0'
    strb w3, [x20, #-1]!
    mov x0, x2
    cbnz x0, .Lbm_pi_loop
.Lbm_pi_sign:
    cbz x6, .Lbm_pi_out
    mov w2, #'-'
    strb w2, [x20, #-1]!
.Lbm_pi_out:
    cmp x20, x19
    b.ge .Lbm_pi_done
    ldrb w0, [x20], #1
    bl  _bm_fn_putc
    b   .Lbm_pi_out
.Lbm_pi_done:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// _bm_bram_alloc(x0 = count, x1 = init_val) -> x0 = ptr to elem[0]
.globl _bm_fn_bram_alloc
_bm_fn_bram_alloc:
    cmp x0, #0
    csel x0, xzr, x0, lt
    add x2, x0, #1
    lsl x2, x2, #3
    add x2, x2, #15
    and x2, x2, #~15

    movz x3, #0x4100, lsl #16
    add  x3, x3, #0x1000
    ldr  x4, [x3, #0]               // bram_cur
    add  x5, x4, x2
    str  x5, [x3, #0]

    str  x0, [x4]                   // store len at header
    add  x6, x4, #8                 // ptr to elem[0]
    mov  x7, x0
    mov  x5, x6
    cbz  x7, .Lbm_ba_done
.Lbm_ba_fill:
    str  x1, [x5], #8
    subs x7, x7, #1
    b.ne .Lbm_ba_fill
.Lbm_ba_done:
    mov  x0, x6
    ret

// _bm_fn_oob_die(x0 = idx, x1 = len): Print "OOB!\n" to UART0 and power off cleanly
.globl _bm_fn_oob_die
_bm_fn_oob_die:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x0, #'O'
    bl  _bm_fn_putc
    mov x0, #'O'
    bl  _bm_fn_putc
    mov x0, #'B'
    bl  _bm_fn_putc
    mov x0, #':'
    bl  _bm_fn_putc
    mov x0, x19
    bl  _bm_fn_print_int
    mov x0, #'\n'
    bl  _bm_fn_putc
    // PSCI SYSTEM_OFF (0x84000008)
    movz x0, #0x0008
    movk x0, #0x8400, lsl #16
    hvc  #0
.Lbm_oob_halt:
    wfi
    b   .Lbm_oob_halt

.align 4
.globl _bm_blob_end
_bm_blob_end:
