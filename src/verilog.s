// ============================================================================
// PyFabric — Synthesizable Verilog-2001 HLS RTL Backend (--verilog)
// Lowers PyFabric's FPGA Circuit Netlist (_g_nodes[]) directly into a clean
// 2-process FSMD (combinational LUT/DSP/MUX fabric + clocked Flip-Flop bank)
// with zero-latch, Verilator-clean synthesizable Verilog-2001!
// ============================================================================
.include "defs.inc"

.equ MAX_VERILOG_BB,    4096
.equ V_OUT_BUF_SIZE,    4096

TEXT_SEC
.align 2

// ----------------------------------------------------------------------------
// _verilog_emit(x0 = out_fd): Emit Verilog-2001 RTL for synthesized IP Cores
// ----------------------------------------------------------------------------
.globl _verilog_emit
_verilog_emit:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    ADRP_ADDR x1, _v_fd
    str x0, [x1]
    ADRP_ADDR x1, _v_buf_len
    str xzr, [x1]

    ADRP_ADDR x0, _vstr_hdr
    bl  .Lv_puts

    ADRP_ADDR x19, _g_cores
    ADRP_ADDR x0, _g_core_count
    ldr x20, [x0]

    // If user defined `def` IP Cores (>1), emit cores 1..core_count-1; else emit Core 0 (__main__)
    mov x21, #1
    cmp x20, #1
    b.gt .Lve_loop
    mov x21, #0
.Lve_loop:
    cmp x21, x20
    b.ge .Lve_done
    mov x0, #CORE_SIZE
    mul x0, x21, x0
    add x0, x19, x0
    bl  .Lv_emit_core
    add x21, x21, #1
    b   .Lve_loop

.Lve_done:
    bl  .Lv_flush
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ----------------------------------------------------------------------------
// .Lv_emit_core(x0 = core_ptr): Emit one Verilog module (2-process FSMD)
// ----------------------------------------------------------------------------
.Lv_emit_core:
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

    // ========================================================================
    // Pass 1: Partition live nodes into Basic Blocks (FSM states 1..num_bb)
    //         and detect cross-block SSA wires (_v_cross_bb[i] = 1)
    // ========================================================================
    ADRP_ADDR x23, _v_bb_start
    ADRP_ADDR x24, _v_bb_end
    ADRP_ADDR x25, _v_lbl_to_bb
    mov x26, #0                     // cur_bb = 0
    mov x27, #0                     // cur_has_nodes = 0
    mov x28, #0                     // has_tail_args = 0

    // Clear _v_cross_bb[start_node..end_node-1]
    ADRP_ADDR x9, _v_cross_bb
    mov w10, w20
.Lv_clr_cbb:
    cmp w10, w21
    b.ge .Lv_p1_go
    strb wzr, [x9, w10, uxtw]
    add w10, w10, #1
    b   .Lv_clr_cbb

.Lv_p1_go:
    mov w10, w20                    // node i
.Lv_p1_loop:
    cmp w10, w21
    b.ge .Lv_p1_end
    add x11, x22, w10, uxtw #4
    ldrb w12, [x11, #NODE_OFF_FLAGS]
    tst w12, #FLAG_DEAD
    b.ne .Lv_p1_next
    ldrb w13, [x11, #NODE_OFF_OP]

    cmp w13, #OP_ARG
    b.ne .Lv_p1_chk_lbl
    mov x28, #1                     // core uses OP_ARG / OP_CORE_TAIL
.Lv_p1_chk_lbl:
    cmp w13, #OP_LABEL
    b.ne .Lv_p1_body
    // Label starts a new block if current block already has non-label nodes
    cbz x27, .Lv_p1_lbl_map
    str w10, [x24, x26, lsl #2]     // bb_end[cur_bb] = i
    add x26, x26, #1
    mov x27, #0
.Lv_p1_lbl_map:
    str w10, [x23, x26, lsl #2]     // bb_start[cur_bb] = i
    ldr w14, [x11, #NODE_OFF_IMM]   // label_id
    add w15, w26, #1                // FSM state = cur_bb + 1 (0 = S_IDLE)
    str w15, [x25, w14, uxtw #2]
    b   .Lv_p1_next

.Lv_p1_body:
    cbnz x27, .Lv_p1_rec_bb
    str w10, [x23, x26, lsl #2]     // bb_start[cur_bb] = i
    mov x27, #1
.Lv_p1_rec_bb:
    // Record _v_node_bb[i] = cur_bb, and mark any input from a different BB as cross-BB!
    ADRP_ADDR x9, _v_node_bb
    str w26, [x9, w10, uxtw #2]
    ADRP_ADDR x8, _v_cross_bb

    ldrh w14, [x11, #NODE_OFF_IN0]
    CMP_WIRE_NONE w14
    b.eq .Lv_p1_i1
    ldr w15, [x9, w14, uxtw #2]
    cmp w15, w26
    b.eq .Lv_p1_i1
    mov w15, #1
    strb w15, [x8, w14, uxtw]
.Lv_p1_i1:
    ldrh w14, [x11, #NODE_OFF_IN1]
    CMP_WIRE_NONE w14
    b.eq .Lv_p1_i2
    ldr w15, [x9, w14, uxtw #2]
    cmp w15, w26
    b.eq .Lv_p1_i2
    mov w15, #1
    strb w15, [x8, w14, uxtw]
.Lv_p1_i2:
    ldrh w14, [x11, #NODE_OFF_IN2]
    CMP_WIRE_NONE w14
    b.eq .Lv_p1_chk_term
    ldr w15, [x9, w14, uxtw #2]
    cmp w15, w26
    b.eq .Lv_p1_chk_term
    mov w15, #1
    strb w15, [x8, w14, uxtw]

.Lv_p1_chk_term:
    // Terminator opcodes close the current basic block
    cmp w13, #OP_JMP
    b.eq .Lv_p1_close
    cmp w13, #OP_BRZ
    b.eq .Lv_p1_close
    cmp w13, #OP_BRNZ
    b.eq .Lv_p1_close
    cmp w13, #OP_BR_CMP
    b.eq .Lv_p1_close
    cmp w13, #OP_BR_CMP_IMM
    b.eq .Lv_p1_close
    cmp w13, #OP_RET
    b.eq .Lv_p1_close
    cmp w13, #OP_CORE_TAIL
    b.ne .Lv_p1_next
.Lv_p1_close:
    add w14, w10, #1
    str w14, [x24, x26, lsl #2]     // bb_end[cur_bb] = i + 1
    add x26, x26, #1
    mov x27, #0

.Lv_p1_next:
    add w10, w10, #1
    b   .Lv_p1_loop

.Lv_p1_end:
    cbz x27, .Lv_p1_done
    str w21, [x24, x26, lsl #2]
    add x26, x26, #1
.Lv_p1_done:
    // x26 = num_bb, x28 = has_tail_args

    // ========================================================================
    // Pass 2: Module Header & Ports
    // ========================================================================
    ADRP_ADDR x0, _vstr_mod
    bl  .Lv_puts
    ldr x0, [x19, #CORE_OFF_NAME_PTR]
    ldr w1, [x19, #CORE_OFF_NAME_LEN]
    // Rename "__main__" -> "pyfabric_main" for valid/clean Verilog identifier
    stp x0, x1, [sp, #-16]!
    ADRP_ADDR x2, _vstr_dunder_main
    mov x3, #8
    bl  _rt_streq
    mov x9, x0
    ldp x0, x1, [sp], #16
    cbz x9, .Lv_mod_nm
    ADRP_ADDR x0, _vstr_pf_main
    bl  .Lv_puts
    b   .Lv_mod_ports
.Lv_mod_nm:
    bl  .Lv_putn

.Lv_mod_ports:
    ADRP_ADDR x0, _vstr_ports_hdr
    bl  .Lv_puts

    // Emit parameter ports p0 .. p(nparams-1)
    ldr w27, [x19, #CORE_OFF_NPARAMS]
    mov w23, #0
.Lv_port_loop:
    cmp w23, w27
    b.ge .Lv_ports_end
    ADRP_ADDR x0, _vstr_port_p
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_comma_nl
    bl  .Lv_puts
    add w23, w23, #1
    b   .Lv_port_loop
.Lv_ports_end:
    ADRP_ADDR x0, _vstr_ports_ftr
    bl  .Lv_puts

    // ========================================================================
    // Pass 3: State, Flip-Flop & Combinational Wire Declarations
    // ========================================================================
    ADRP_ADDR x0, _vstr_decl_state
    bl  .Lv_puts

    // Flip-Flops ff_0..ff_(nlocals-1)
    ldr w27, [x19, #CORE_OFF_NLOCALS]
    mov w23, #0
.Lv_decl_ff:
    cmp w23, w27
    b.ge .Lv_decl_args
    ADRP_ADDR x0, _vstr_decl_ff1
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_decl_ff2
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    add w23, w23, #1
    b   .Lv_decl_ff

    // Optional tail-call argument wires arg_0..arg_(nparams-1)
.Lv_decl_args:
    cbz x28, .Lv_decl_wires
    ldr w27, [x19, #CORE_OFF_NPARAMS]
    mov w23, #0
.Lv_da_loop:
    cmp w23, w27
    b.ge .Lv_decl_wires
    ADRP_ADDR x0, _vstr_decl_arg
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    add w23, w23, #1
    b   .Lv_da_loop

    // Combinational wire regs w_<id> (plus pipeline reg r_w_<id> if cross-BB!)
.Lv_decl_wires:
    mov w23, w20
.Lv_dw_loop:
    cmp w23, w21
    b.ge .Lv_comb_start
    add x0, x22, w23, uxtw #4
    bl  .Lv_node_has_val
    cbz x0, .Lv_dw_next
    ADRP_ADDR x0, _vstr_decl_w
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x1, _v_cross_bb
    ldrb w1, [x1, w23, uxtw]
    cbz w1, .Lv_dw_end
    ADRP_ADDR x0, _vstr_decl_rw
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
.Lv_dw_end:
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
.Lv_dw_next:
    add w23, w23, #1
    b   .Lv_dw_loop

    // ========================================================================
    // Pass 4: Process 1 — Combinational LUT/DSP/MUX Fabric (`always @(*)`)
    // ========================================================================
.Lv_comb_start:
    ADRP_ADDR x0, _vstr_comb_hdr
    bl  .Lv_puts

    // Default Flip-Flop holds (zero inferred latches!)
    ldr w27, [x19, #CORE_OFF_NLOCALS]
    mov w23, #0
.Lv_def_ff:
    cmp w23, w27
    b.ge .Lv_def_args
    ADRP_ADDR x0, _vstr_def_ff1
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_def_ff2
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    add w23, w23, #1
    b   .Lv_def_ff

.Lv_def_args:
    cbz x28, .Lv_def_wires
    ldr w27, [x19, #CORE_OFF_NPARAMS]
    mov w23, #0
.Lv_defa_loop:
    cmp w23, w27
    b.ge .Lv_def_wires
    ADRP_ADDR x0, _vstr_def_arg
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_eq_z64
    bl  .Lv_puts
    add w23, w23, #1
    b   .Lv_defa_loop

.Lv_def_wires:
    mov w23, w20
.Lv_defw_loop:
    cmp w23, w21
    b.ge .Lv_case_start
    add x0, x22, w23, uxtw #4
    bl  .Lv_node_has_val
    cbz x0, .Lv_defw_next
    ADRP_ADDR x0, _vstr_def_w
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x1, _v_cross_bb
    ldrb w1, [x1, w23, uxtw]
    cbz w1, .Lv_defw_z
    ADRP_ADDR x0, _vstr_eq_rw
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lv_defw_next
.Lv_defw_z:
    ADRP_ADDR x0, _vstr_eq_z64
    bl  .Lv_puts
.Lv_defw_next:
    add w23, w23, #1
    b   .Lv_defw_loop

    // `case (state)` — S_IDLE (16'd0)
.Lv_case_start:
    ADRP_ADDR x0, _vstr_case_idle
    bl  .Lv_puts
    ldr w27, [x19, #CORE_OFF_NPARAMS]
    mov w23, #0
.Lv_idle_p:
    cmp w23, w27
    b.ge .Lv_idle_end
    ADRP_ADDR x0, _vstr_idle_ff
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_eq_p
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    add w23, w23, #1
    b   .Lv_idle_p
.Lv_idle_end:
    ADRP_ADDR x0, _vstr_idle_go
    bl  .Lv_puts

    // Emit each Basic Block state 16'd1 .. 16'd<num_bb>
    mov x24, #0                     // bb idx (0..num_bb-1)
.Lv_bb_loop:
    cmp x24, x26
    b.ge .Lv_case_end
    ADRP_ADDR x0, _vstr_st_pfx
    bl  .Lv_puts
    add x0, x24, #1
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_st_begin
    bl  .Lv_puts

    ADRP_ADDR x1, _v_bb_start
    ldr w23, [x1, x24, lsl #2]      // node i
    ADRP_ADDR x1, _v_bb_end
    ldr w25, [x1, x24, lsl #2]      // bb_end
    mov x27, #0                     // has_term = 0

.Lv_bb_nloop:
    cmp w23, w25
    b.ge .Lv_bb_after
    add x0, x22, w23, uxtw #4
    ldrb w1, [x0, #NODE_OFF_FLAGS]
    tst w1, #FLAG_DEAD
    b.ne .Lv_bb_nnext
    ldrb w1, [x0, #NODE_OFF_OP]
    cmp w1, #OP_LABEL
    b.eq .Lv_bb_nnext

    // Emit node i: .Lv_emit_node(x0 = node_ptr, w1 = node_idx, x2 = bb_idx, x3 = num_bb, x4 = core_ptr) -> x0 = is_term
    mov w1, w23
    mov x2, x24
    mov x3, x26
    mov x4, x19
    bl  .Lv_emit_node
    orr x27, x27, x0

.Lv_bb_nnext:
    add w23, w23, #1
    b   .Lv_bb_nloop

.Lv_bb_after:
    cbnz x27, .Lv_bb_close
    // Fall-through to next basic block (or S_IDLE if last)
    ADRP_ADDR x0, _vstr_ns_pfx
    bl  .Lv_puts
    add x0, x24, #2
    cmp x0, x26
    b.le .Lv_bb_ft_ok
    mov x0, #0
.Lv_bb_ft_ok:
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
.Lv_bb_close:
    ADRP_ADDR x0, _vstr_st_end
    bl  .Lv_puts
    add x24, x24, #1
    b   .Lv_bb_loop

.Lv_case_end:
    ADRP_ADDR x0, _vstr_comb_end
    bl  .Lv_puts

    // ========================================================================
    // Pass 5: Process 2 — Clocked Flip-Flop Bank (`always @(posedge clk)`)
    // ========================================================================
    ADRP_ADDR x0, _vstr_seq_rst
    bl  .Lv_puts
    ldr w27, [x19, #CORE_OFF_NLOCALS]
    mov w23, #0
.Lv_rst_ff:
    cmp w23, w27
    b.ge .Lv_rst_rw
    ADRP_ADDR x0, _vstr_rst_ff
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_nb_z64
    bl  .Lv_puts
    add w23, w23, #1
    b   .Lv_rst_ff

.Lv_rst_rw:
    mov w23, w20
.Lv_rrw_loop:
    cmp w23, w21
    b.ge .Lv_seq_clk
    ADRP_ADDR x1, _v_cross_bb
    ldrb w1, [x1, w23, uxtw]
    cbz w1, .Lv_rrw_next
    add x0, x22, w23, uxtw #4
    bl  .Lv_node_has_val
    cbz x0, .Lv_rrw_next
    ADRP_ADDR x0, _vstr_rst_rw
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_nb_z64
    bl  .Lv_puts
.Lv_rrw_next:
    add w23, w23, #1
    b   .Lv_rrw_loop

.Lv_seq_clk:
    ADRP_ADDR x0, _vstr_seq_else
    bl  .Lv_puts
    mov w23, #0
.Lv_clk_ff:
    cmp w23, w27
    b.ge .Lv_clk_rw
    ADRP_ADDR x0, _vstr_clk_ff1
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_clk_ff2
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    add w23, w23, #1
    b   .Lv_clk_ff

.Lv_clk_rw:
    mov w23, w20
.Lv_crw_loop:
    cmp w23, w21
    b.ge .Lv_mod_end
    ADRP_ADDR x1, _v_cross_bb
    ldrb w1, [x1, w23, uxtw]
    cbz w1, .Lv_crw_next
    add x0, x22, w23, uxtw #4
    bl  .Lv_node_has_val
    cbz x0, .Lv_crw_next
    ADRP_ADDR x0, _vstr_clk_rw1
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_clk_rw2
    bl  .Lv_puts
    mov x0, x23
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
.Lv_crw_next:
    add w23, w23, #1
    b   .Lv_crw_loop

.Lv_mod_end:
    ADRP_ADDR x0, _vstr_mod_end
    bl  .Lv_puts

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ----------------------------------------------------------------------------
// .Lv_node_has_val(x0 = node_ptr) -> x0 = 1 if node produces a live wire w_<id>
// ----------------------------------------------------------------------------
.Lv_node_has_val:
    ldrb w1, [x0, #NODE_OFF_FLAGS]
    tst w1, #FLAG_DEAD
    b.ne .Lvnhv_no
    ldrb w1, [x0, #NODE_OFF_OP]
    cbz w1, .Lvnhv_no               // OP_NOP
    cmp w1, #OP_FFLOP_WR
    b.eq .Lvnhv_no
    cmp w1, #OP_BRAM_ST
    b.eq .Lvnhv_no
    cmp w1, #OP_LABEL
    b.lt .Lvnhv_yes
    cmp w1, #OP_CORE_CALL
    b.eq .Lvnhv_yes
    cmp w1, #OP_IO_PRINT_NL
    b.le .Lvnhv_no
    cmp w1, #OP_DSP_FMSUB
    b.le .Lvnhv_yes
    cmp w1, #OP_GLOB_RD
    b.eq .Lvnhv_yes
    cmp w1, #OP_ADD_IMM
    b.lt .Lvnhv_no
    cmp w1, #OP_CMP_IMM
    b.le .Lvnhv_yes
    cmp w1, #OP_MUX_CMP_IMM
    b.eq .Lvnhv_yes
.Lvnhv_no:
    mov x0, #0
    ret
.Lvnhv_yes:
    mov x0, #1
    ret

// ----------------------------------------------------------------------------
// .Lv_emit_node(x0=node_ptr, w1=node_idx, x2=bb_idx, x3=num_bb, x4=core_ptr)
// Returns x0 = 1 if node was a control-flow terminator, else 0.
// ----------------------------------------------------------------------------
.Lv_emit_node:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    mov x19, x0                     // node_ptr
    mov w20, w1                     // node_idx
    mov x21, x2                     // bb_idx
    mov x22, x3                     // num_bb
    mov x23, x4                     // core_ptr
    ldrb w24, [x19, #NODE_OFF_OP]   // opcode
    mov x25, #0                     // is_term = 0

    // --- OP_CONST ---
    cmp w24, #OP_CONST
    b.ne .Lvn_copy
    mov x0, x20
    bl  .Lv_put_w_eq
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x2, _g_const_pool
    ldr x0, [x2, x1, lsl #3]
    bl  .Lv_put_i64
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

    // --- OP_COPY ---
.Lvn_copy:
    cmp w24, #OP_COPY
    b.ne .Lvn_bin
    mov x0, x20
    bl  .Lv_put_w_eq
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

    // --- Simple Binary Ops: ADD, SUB, MUL, AND, OR, XOR, SHL, SHR ---
.Lvn_bin:
    cmp w24, #OP_ADD
    b.eq .Lvn_b_add
    cmp w24, #OP_SUB
    b.eq .Lvn_b_sub
    cmp w24, #OP_MUL
    b.eq .Lvn_b_mul
    cmp w24, #OP_AND
    b.eq .Lvn_b_and
    cmp w24, #OP_OR
    b.eq .Lvn_b_or
    cmp w24, #OP_XOR
    b.eq .Lvn_b_xor
    cmp w24, #OP_SHL
    b.eq .Lvn_b_shl
    cmp w24, #OP_SHR
    b.eq .Lvn_b_shr
    b   .Lvn_divmod

.Lvn_b_add:
    ADRP_ADDR x26, _vstr_op_add
    b   .Lvn_bin_emit
.Lvn_b_sub:
    ADRP_ADDR x26, _vstr_op_sub
    b   .Lvn_bin_emit
.Lvn_b_mul:
    ADRP_ADDR x26, _vstr_op_mul
    b   .Lvn_bin_emit
.Lvn_b_and:
    ADRP_ADDR x26, _vstr_op_and
    b   .Lvn_bin_emit
.Lvn_b_or:
    ADRP_ADDR x26, _vstr_op_or
    b   .Lvn_bin_emit
.Lvn_b_xor:
    ADRP_ADDR x26, _vstr_op_xor
    b   .Lvn_bin_emit
.Lvn_b_shl:
    ADRP_ADDR x26, _vstr_op_shl
    b   .Lvn_bin_emit
.Lvn_b_shr:
    ADRP_ADDR x26, _vstr_op_shr
.Lvn_bin_emit:
    mov x0, x20
    bl  .Lv_put_w_eq
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    mov x0, x26
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

    // --- OP_DIV / OP_MOD (exact Python signed floor semantics) ---
.Lvn_divmod:
    cmp w24, #OP_DIV
    b.eq .Lvn_dm_go
    cmp w24, #OP_MOD
    b.ne .Lvn_un
.Lvn_dm_go:
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_dm_1
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_mod
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_dm_2
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_xor
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_dm_3
    bl  .Lv_puts
    // True branch (adjust floor)
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    cmp w24, #OP_DIV
    b.ne .Lvn_dm_t_mod
    ADRP_ADDR x0, _vstr_op_div
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_dm_sub1
    bl  .Lv_puts
    b   .Lvn_dm_false
.Lvn_dm_t_mod:
    ADRP_ADDR x0, _vstr_op_mod
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_dm_addb
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_dm_colon
    bl  .Lv_puts
.Lvn_dm_false:
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    cmp w24, #OP_DIV
    b.ne .Lvn_dm_f_mod
    ADRP_ADDR x0, _vstr_op_div
    b   .Lvn_dm_f_op
.Lvn_dm_f_mod:
    ADRP_ADDR x0, _vstr_op_mod
.Lvn_dm_f_op:
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_rp_semi
    bl  .Lv_puts
    b   .Lvn_done

    // --- Unary Ops: NEG, BITNOT, LNOT, ABS ---
.Lvn_un:
    cmp w24, #OP_NEG
    b.ne .Lvn_bnot
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_neg
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done
.Lvn_bnot:
    cmp w24, #OP_BITNOT
    b.ne .Lvn_lnot
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_bnot
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done
.Lvn_lnot:
    cmp w24, #OP_LNOT
    b.ne .Lvn_abs
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_lnot_sfx
    bl  .Lv_puts
    b   .Lvn_done
.Lvn_abs:
    cmp w24, #OP_ABS
    b.ne .Lvn_cmp
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_abs_mid
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_colon_sp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

    // --- OP_CMP / OP_CMP_IMM ---
.Lvn_cmp:
    cmp w24, #OP_CMP
    b.eq .Lvn_cmp_go
    cmp w24, #OP_CMP_IMM
    b.ne .Lvn_mux
.Lvn_cmp_go:
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ldrb w0, [x19, #NODE_OFF_AUX]
    bl  .Lv_put_cc
    cmp w24, #OP_CMP_IMM
    b.eq .Lvn_cmp_i
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    b   .Lvn_cmp_fin
.Lvn_cmp_i:
    ldr w0, [x19, #NODE_OFF_IMM]
    bl  .Lv_put_i64
.Lvn_cmp_fin:
    ADRP_ADDR x0, _vstr_bool_sfx
    bl  .Lv_puts
    b   .Lvn_done

    // --- OP_MUX / OP_MUX_CMP_IMM (Literal FPGA 2:1 MUX!) ---
.Lvn_mux:
    cmp w24, #OP_MUX
    b.ne .Lvn_mux_ci
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN2]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_mux_mid
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_colon_sp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

.Lvn_mux_ci:
    cmp w24, #OP_MUX_CMP_IMM
    b.ne .Lvn_dsp_madd
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN2]
    bl  .Lv_put_w
    ldrb w0, [x19, #NODE_OFF_AUX]
    bl  .Lv_put_cc
    ldr w0, [x19, #NODE_OFF_IMM]
    bl  .Lv_put_i64
    ADRP_ADDR x0, _vstr_qmark
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_colon_sp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

    // --- OP_DSP_MADD / OP_DSP_MSUB / OP_DSP_ADD_SHL (Literal FPGA DSP48 Slices!) ---
.Lvn_dsp_madd:
    cmp w24, #OP_DSP_MADD
    b.ne .Lvn_dsp_msub
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_mul
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_rp_add
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN2]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

.Lvn_dsp_msub:
    cmp w24, #OP_DSP_MSUB
    b.ne .Lvn_dsp_add_shl
    mov x0, x20
    bl  .Lv_put_w_eq
    ldrh w0, [x19, #NODE_OFF_IN2]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_sub_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_mul
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_rp_semi
    bl  .Lv_puts
    b   .Lvn_done

.Lvn_dsp_add_shl:
    cmp w24, #OP_DSP_ADD_SHL
    b.ne .Lvn_sh_imm
    mov x0, x20
    bl  .Lv_put_w_eq
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_add_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_shl
    bl  .Lv_puts
    ldrb w0, [x19, #NODE_OFF_AUX]
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_rp_semi
    bl  .Lv_puts
    b   .Lvn_done

    // --- OP_SHL_IMM / OP_SHR_IMM / OP_AND_IMM / OP_ADD_IMM / OP_SUB_IMM ---
.Lvn_sh_imm:
    cmp w24, #OP_SHL_IMM
    b.eq .Lvn_shl_i
    cmp w24, #OP_SHR_IMM
    b.eq .Lvn_shr_i
    cmp w24, #OP_AND_IMM
    b.eq .Lvn_and_i
    cmp w24, #OP_ADD_IMM
    b.eq .Lvn_add_i
    cmp w24, #OP_SUB_IMM
    b.eq .Lvn_sub_i
    b   .Lvn_fflop

.Lvn_shl_i:
    mov x0, x20
    bl  .Lv_put_w_eq
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_shl
    bl  .Lv_puts
    ldrb w0, [x19, #NODE_OFF_AUX]
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done
.Lvn_shr_i:
    mov x0, x20
    bl  .Lv_put_w_eq
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_shr
    bl  .Lv_puts
    ldrb w0, [x19, #NODE_OFF_AUX]
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done
.Lvn_and_i:
    mov x0, x20
    bl  .Lv_put_w_eq
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_and
    bl  .Lv_puts
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x2, _g_const_pool
    ldr x0, [x2, x1, lsl #3]
    bl  .Lv_put_i64
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done
.Lvn_add_i:
    mov x0, x20
    bl  .Lv_put_w_eq
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_add
    bl  .Lv_puts
    ldr w0, [x19, #NODE_OFF_IMM]
    bl  .Lv_put_i64
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done
.Lvn_sub_i:
    mov x0, x20
    bl  .Lv_put_w_eq
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_op_sub
    bl  .Lv_puts
    ldr w0, [x19, #NODE_OFF_IMM]
    bl  .Lv_put_i64
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

    // --- OP_FFLOP_RD / OP_FFLOP_WR ---
.Lvn_fflop:
    cmp w24, #OP_FFLOP_RD
    b.ne .Lvn_ff_wr
    mov x0, x20
    bl  .Lv_put_w_eq
    ADRP_ADDR x0, _vstr_ff_pfx
    bl  .Lv_puts
    ldr w0, [x19, #NODE_OFF_IMM]
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

.Lvn_ff_wr:
    cmp w24, #OP_FFLOP_WR
    b.ne .Lvn_ctrl
    ADRP_ADDR x0, _vstr_nff_pfx
    bl  .Lv_puts
    ldr w0, [x19, #NODE_OFF_IMM]
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_eq_sp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

    // --- Control Flow: JMP, BRZ, BRNZ, BR_CMP, BR_CMP_IMM, ARG, CORE_TAIL, RET ---
.Lvn_ctrl:
    cmp w24, #OP_JMP
    b.ne .Lvn_brz
    mov x25, #1
    ADRP_ADDR x0, _vstr_ns_pfx
    bl  .Lv_puts
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x2, _v_lbl_to_bb
    ldr w0, [x2, w1, uxtw #2]
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

.Lvn_brz:
    cmp w24, #OP_BRZ
    b.eq .Lvn_br_z_nz
    cmp w24, #OP_BRNZ
    b.ne .Lvn_br_cmp
.Lvn_br_z_nz:
    mov x25, #1
    ADRP_ADDR x0, _vstr_if_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    cmp w24, #OP_BRZ
    b.ne .Lvn_br_nz_op
    ADRP_ADDR x0, _vstr_eq_z_rp
    b   .Lvn_br_tgt
.Lvn_br_nz_op:
    ADRP_ADDR x0, _vstr_ne_z_rp
.Lvn_br_tgt:
    bl  .Lv_puts
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x2, _v_lbl_to_bb
    ldr w0, [x2, w1, uxtw #2]
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_else_ns
    bl  .Lv_puts
    add x0, x21, #2
    cmp x0, x22
    b.le .Lvn_br_ft
    mov x0, #0
.Lvn_br_ft:
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

.Lvn_br_cmp:
    cmp w24, #OP_BR_CMP
    b.eq .Lvn_brc_go
    cmp w24, #OP_BR_CMP_IMM
    b.ne .Lvn_arg
.Lvn_brc_go:
    mov x25, #1
    ADRP_ADDR x0, _vstr_if_lp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ldrb w0, [x19, #NODE_OFF_AUX]
    bl  .Lv_put_cc
    cmp w24, #OP_BR_CMP_IMM
    b.eq .Lvn_brc_imm
    ldrh w0, [x19, #NODE_OFF_IN1]
    bl  .Lv_put_w
    b   .Lvn_brc_tail
.Lvn_brc_imm:
    ldrh w0, [x19, #NODE_OFF_NEXT]
    bl  .Lv_put_i64
.Lvn_brc_tail:
    ADRP_ADDR x0, _vstr_rp_ns
    bl  .Lv_puts
    ldr w1, [x19, #NODE_OFF_IMM]
    ADRP_ADDR x2, _v_lbl_to_bb
    ldr w0, [x2, w1, uxtw #2]
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_else_ns
    bl  .Lv_puts
    add x0, x21, #2
    cmp x0, x22
    b.le .Lvn_brc_ft
    mov x0, #0
.Lvn_brc_ft:
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

.Lvn_arg:
    cmp w24, #OP_ARG
    b.ne .Lvn_tail
    ADRP_ADDR x0, _vstr_arg_pfx
    bl  .Lv_puts
    ldrb w0, [x19, #NODE_OFF_AUX]
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_eq_sp
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    b   .Lvn_done

.Lvn_tail:
    cmp w24, #OP_CORE_TAIL
    b.ne .Lvn_ret
    mov x25, #1
    // Hardware feedback wire: latch arg_0..arg_(nparams-1) into next_ff_0.. and jump to state 1!
    ldr w26, [x23, #CORE_OFF_NPARAMS]
    mov w24, #0
.Lvn_tail_lp:
    cmp w24, w26
    b.ge .Lvn_tail_jmp
    ADRP_ADDR x0, _vstr_nff_pfx
    bl  .Lv_puts
    mov x0, x24
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_eq_arg
    bl  .Lv_puts
    mov x0, x24
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_semi_nl
    bl  .Lv_puts
    add w24, w24, #1
    b   .Lvn_tail_lp
.Lvn_tail_jmp:
    ADRP_ADDR x0, _vstr_tail_go
    bl  .Lv_puts
    b   .Lvn_done

.Lvn_ret:
    cmp w24, #OP_RET
    b.ne .Lvn_done
    mov x25, #1
    ADRP_ADDR x0, _vstr_ret_pfx
    bl  .Lv_puts
    ldrh w0, [x19, #NODE_OFF_IN0]
    bl  .Lv_put_w
    ADRP_ADDR x0, _vstr_ret_sfx
    bl  .Lv_puts

.Lvn_done:
    mov x0, x25
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ----------------------------------------------------------------------------
// Verilog Formatting & Buffered Output Helpers
// ----------------------------------------------------------------------------
.Lv_put_w:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, xzr, [sp, #16]
    mov x19, x0
    ADRP_ADDR x0, _vstr_w
    bl  .Lv_puts
    mov x0, x19
    bl  .Lv_putu
    ldp x19, xzr, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.Lv_put_w_eq:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, xzr, [sp, #16]
    mov x19, x0
    ADRP_ADDR x0, _vstr_ind_w
    bl  .Lv_puts
    mov x0, x19
    bl  .Lv_putu
    ADRP_ADDR x0, _vstr_eq_sp
    bl  .Lv_puts
    ldp x19, xzr, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.Lv_put_i64:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, xzr, [sp, #16]
    mov x19, x0
    cmp x19, #0
    b.ge .Lvpi_pos
    // Check INT64_MIN (0x8000000000000000)
    mov x1, #1
    lsl x1, x1, #63
    cmp x19, x1
    b.ne .Lvpi_neg
    ADRP_ADDR x0, _vstr_i64_min
    bl  .Lv_puts
    b   .Lvpi_done
.Lvpi_neg:
    ADRP_ADDR x0, _vstr_neg_sd64
    bl  .Lv_puts
    neg x0, x19
    bl  .Lv_putu
    b   .Lvpi_done
.Lvpi_pos:
    ADRP_ADDR x0, _vstr_sd64
    bl  .Lv_puts
    mov x0, x19
    bl  .Lv_putu
.Lvpi_done:
    ldp x19, xzr, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.Lv_put_cc:
    cmp w0, #CC_EQ
    b.eq .Lvcc_eq
    cmp w0, #CC_NE
    b.eq .Lvcc_ne
    cmp w0, #CC_GE
    b.eq .Lvcc_ge
    cmp w0, #CC_LT
    b.eq .Lvcc_lt
    cmp w0, #CC_GT
    b.eq .Lvcc_gt
    ADRP_ADDR x0, _vstr_cc_le
    b   .Lv_puts
.Lvcc_eq:
    ADRP_ADDR x0, _vstr_cc_eq
    b   .Lv_puts
.Lvcc_ne:
    ADRP_ADDR x0, _vstr_cc_ne
    b   .Lv_puts
.Lvcc_ge:
    ADRP_ADDR x0, _vstr_cc_ge
    b   .Lv_puts
.Lvcc_lt:
    ADRP_ADDR x0, _vstr_cc_lt
    b   .Lv_puts
.Lvcc_gt:
    ADRP_ADDR x0, _vstr_cc_gt
    b   .Lv_puts

.Lv_putu:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x4, sp, #48
    mov x5, x4
    mov x7, #10
    cbnz x0, .Lvpu_loop
    mov w2, #'0'
    strb w2, [x5, #-1]!
    b   .Lvpu_emit
.Lvpu_loop:
    udiv x2, x0, x7
    msub x3, x2, x7, x0
    add w3, w3, #'0'
    strb w3, [x5, #-1]!
    mov x0, x2
    cbnz x0, .Lvpu_loop
.Lvpu_emit:
    mov x0, x5
    sub x1, x4, x5
    bl  .Lv_putn
    ldp x29, x30, [sp], #48
    ret

.Lv_puts:
    mov x1, #0
.Lvps_len:
    ldrb w2, [x0, x1]
    cbz w2, .Lv_putn
    add x1, x1, #1
    b   .Lvps_len

.Lv_putn:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // src
    mov x20, x1                     // len
    mov x21, #0
.Lvpn_loop:
    cmp x21, x20
    b.ge .Lvpn_done
    ADRP_ADDR x2, _v_buf_len
    ldr x3, [x2]
    cmp x3, #V_OUT_BUF_SIZE
    b.lt .Lvpn_store
    bl  .Lv_flush
    ADRP_ADDR x2, _v_buf_len
    ldr x3, [x2]
.Lvpn_store:
    ADRP_ADDR x4, _v_out_buf
    ldrb w5, [x19, x21]
    strb w5, [x4, x3]
    add x3, x3, #1
    str x3, [x2]
    add x21, x21, #1
    b   .Lvpn_loop
.Lvpn_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.Lv_flush:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADRP_ADDR x3, _v_buf_len
    ldr x2, [x3]
    cbz x2, .Lvfl_ret
    str xzr, [x3]
    ADRP_ADDR x0, _v_fd
    ldr x0, [x0]
    ADRP_ADDR x1, _v_out_buf
    bl  _write
.Lvfl_ret:
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Verilog Templates & Static Buffers
// ============================================================================
RODATA_SEC
_vstr_hdr:        .asciz "// Synthesized by PyFabric HLS (--verilog, 2-process FSMD)\n\n"
_vstr_mod:        .asciz "module "
_vstr_dunder_main:.asciz "__main__"
_vstr_pf_main:    .asciz "pyfabric_main"
_vstr_ports_hdr:  .asciz " (\n    input  wire               clk,\n    input  wire               rst,\n    input  wire               start,\n"
_vstr_port_p:     .asciz "    input  wire signed [63:0] p"
_vstr_comma_nl:   .asciz ",\n"
_vstr_ports_ftr:  .asciz "    output reg                done,\n    output reg  signed [63:0] result\n);\n"
_vstr_decl_state: .asciz "    reg [15:0] state, next_state;\n    reg next_done;\n    reg signed [63:0] next_result;\n"
_vstr_decl_ff1:   .asciz "    reg signed [63:0] ff_"
_vstr_decl_ff2:   .asciz ", next_ff_"
_vstr_decl_arg:   .asciz "    reg signed [63:0] arg_"
_vstr_decl_w:     .asciz "    reg signed [63:0] w_"
_vstr_decl_rw:    .asciz ", r_w_"
_vstr_semi_nl:    .asciz ";\n"

_vstr_comb_hdr:   .asciz "\n    // Combinational LUT / DSP / MUX Fabric\n    always @(*) begin\n        next_state  = state;\n        next_done   = done;\n        next_result = result;\n"
_vstr_def_ff1:    .asciz "        next_ff_"
_vstr_def_ff2:    .asciz " = ff_"
_vstr_def_arg:    .asciz "        arg_"
_vstr_def_w:      .asciz "        w_"
_vstr_eq_rw:      .asciz " = r_w_"
_vstr_eq_z64:     .asciz " = 64'sd0;\n"
_vstr_case_idle:  .asciz "        case (state)\n            16'd0: begin\n                if (start) begin\n                    next_done = 1'b0;\n"
_vstr_idle_ff:    .asciz "                    next_ff_"
_vstr_eq_p:       .asciz " = p"
_vstr_idle_go:    .asciz "                    next_state = 16'd1;\n                end\n            end\n"
_vstr_st_pfx:     .asciz "            16'd"
_vstr_st_begin:   .asciz ": begin\n"
_vstr_st_end:     .asciz "            end\n"
_vstr_ns_pfx:     .asciz "                next_state = 16'd"
_vstr_comb_end:   .asciz "            default: next_state = 16'd0;\n        endcase\n    end\n"

_vstr_seq_rst:    .asciz "\n    // Clocked Flip-Flop Register Bank\n    always @(posedge clk) begin\n        if (rst) begin\n            state  <= 16'd0;\n            done   <= 1'b0;\n            result <= 64'sd0;\n"
_vstr_rst_ff:     .asciz "            ff_"
_vstr_rst_rw:     .asciz "            r_w_"
_vstr_nb_z64:     .asciz " <= 64'sd0;\n"
_vstr_seq_else:   .asciz "        end else begin\n            state  <= next_state;\n            done   <= next_done;\n            result <= next_result;\n"
_vstr_clk_ff1:    .asciz "            ff_"
_vstr_clk_ff2:    .asciz " <= next_ff_"
_vstr_clk_rw1:    .asciz "            r_w_"
_vstr_clk_rw2:    .asciz " <= w_"
_vstr_mod_end:    .asciz "        end\n    end\nendmodule\n\n"

_vstr_ind_w:      .asciz "                w_"
_vstr_w:          .asciz "w_"
_vstr_eq_sp:      .asciz " = "
_vstr_ff_pfx:     .asciz "ff_"
_vstr_nff_pfx:    .asciz "                next_ff_"
_vstr_arg_pfx:    .asciz "                arg_"
_vstr_eq_arg:     .asciz " = arg_"
_vstr_tail_go:    .asciz "                next_state = 16'd1;\n"
_vstr_ret_pfx:    .asciz "                next_result = "
_vstr_ret_sfx:    .asciz ";\n                next_done = 1'b1;\n                next_state = 16'd0;\n"

_vstr_sd64:       .asciz "64'sd"
_vstr_neg_sd64:   .asciz "-64'sd"
_vstr_i64_min:    .asciz "64'sh8000000000000000"
_vstr_op_add:     .asciz " + "
_vstr_op_sub:     .asciz " - "
_vstr_op_mul:     .asciz " * "
_vstr_op_div:     .asciz " / "
_vstr_op_mod:     .asciz " % "
_vstr_op_and:     .asciz " & "
_vstr_op_or:      .asciz " | "
_vstr_op_xor:     .asciz " ^ "
_vstr_op_shl:     .asciz " <<< "
_vstr_op_shr:     .asciz " >>> "
_vstr_neg:        .asciz "-"
_vstr_bnot:       .asciz "~"
_vstr_lp:         .asciz "("
_vstr_lnot_sfx:   .asciz " == 64'sd0) ? 64'sd1 : 64'sd0;\n"
_vstr_abs_mid:    .asciz " < 64'sd0) ? -"
_vstr_colon_sp:   .asciz " : "
_vstr_bool_sfx:   .asciz ") ? 64'sd1 : 64'sd0;\n"
_vstr_mux_mid:    .asciz " != 64'sd0) ? "
_vstr_qmark:      .asciz ") ? "
_vstr_rp_add:     .asciz ") + "
_vstr_sub_lp:     .asciz " - ("
_vstr_add_lp:     .asciz " + ("
_vstr_rp_semi:    .asciz ");\n"
_vstr_if_lp:      .asciz "                if ("
_vstr_eq_z_rp:    .asciz " == 64'sd0) next_state = 16'd"
_vstr_ne_z_rp:    .asciz " != 64'sd0) next_state = 16'd"
_vstr_rp_ns:      .asciz ") next_state = 16'd"
_vstr_else_ns:    .asciz "; else next_state = 16'd"

_vstr_dm_1:       .asciz "((("
_vstr_dm_2:       .asciz ") != 64'sd0) && (("
_vstr_dm_3:       .asciz ") < 64'sd0)) ? (("
_vstr_dm_sub1:    .asciz ") - 64'sd1) : ("
_vstr_dm_addb:    .asciz ") + "
_vstr_dm_colon:   .asciz ") : ("

_vstr_cc_eq:      .asciz " == "
_vstr_cc_ne:      .asciz " != "
_vstr_cc_ge:      .asciz " >= "
_vstr_cc_lt:      .asciz " < "
_vstr_cc_gt:      .asciz " > "
_vstr_cc_le:      .asciz " <= "

BSS_SEC
.align 3
_v_fd:            .space 8
_v_buf_len:       .space 8
_v_out_buf:       .space V_OUT_BUF_SIZE
_v_bb_start:      .space (MAX_VERILOG_BB * 4)
_v_bb_end:        .space (MAX_VERILOG_BB * 4)
_v_lbl_to_bb:     .space (MAX_LABELS * 4)
_v_node_bb:       .space (MAX_NODES * 4)
_v_cross_bb:      .space MAX_NODES
