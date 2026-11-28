// ============================================================================
// PyFabric — Python Indentation-Aware Lexer (Pure ARM64 Assembly)
// Scans _g_src_buf[_g_src_len] -> _g_tokens[_g_tok_count]
// ============================================================================
.include "defs.inc"

TEXT_SEC
.align 2

// Register plan inside _lex_source:
//   x19 = src_buf base
//   x20 = src_len
//   x21 = current pos (byte index into src_buf)
//   x22 = current line (1-based)
//   x23 = paren_depth (() and [] nesting)
//   x24 = at_bol (1 if at beginning of logical line)
//   x25 = indent_top (index into _lex_indent_stack, starts at 0 with stack[0]=0)
//   x26 = tokens base (_g_tokens)
//   x27 = tok_count
//   x28 = indent_stack base (_lex_indent_stack)

.globl _lex_source
_lex_source:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    ADRP_ADDR x19, _g_src_buf
    ADRP_ADDR x0, _g_src_len
    ldr x20, [x0]
    mov x21, #0                     // pos = 0
    mov x22, #1                     // line = 1
    mov x23, #0                     // paren_depth = 0
    mov x24, #1                     // at_bol = 1
    mov x25, #0                     // indent_top = 0
    ADRP_ADDR x26, _g_tokens
    mov x27, #0                     // tok_count = 0
    ADRP_ADDR x28, _lex_indent_stack
    str wzr, [x28]                  // indent_stack[0] = 0

    // Reset string pool
    ADRP_ADDR x0, _g_str_used
    str xzr, [x0]

.Llex_loop:
    cmp x21, x20
    b.ge .Llex_eof

    // Handle beginning-of-line indentation when paren_depth == 0
    cbz x24, .Llex_skip_ws
    cbnz x23, .Llex_skip_ws

    // Measure leading spaces/tabs on this line
    mov x0, #0                      // indent = 0
    mov x1, x21                     // scan ptr
.Lbol_ws:
    cmp x1, x20
    b.ge .Lbol_eof
    ldrb w2, [x19, x1]
    cmp w2, #' '
    b.eq .Lbol_space
    cmp w2, #'\t'
    b.eq .Lbol_tab
    cmp w2, #'\r'
    b.eq .Lbol_cr
    b   .Lbol_check_blank
.Lbol_space:
    add x0, x0, #1
    add x1, x1, #1
    b   .Lbol_ws
.Lbol_tab:
    add x0, x0, #4
    add x1, x1, #1
    b   .Lbol_ws
.Lbol_cr:
    add x1, x1, #1
    b   .Lbol_ws

.Lbol_eof:
    mov x21, x1
    b   .Llex_eof

.Lbol_check_blank:
    // If '\n' or '#' -> blank or comment-only line, skip without touching indent!
    cmp w2, #'\n'
    b.eq .Lbol_skip_nl
    cmp w2, #'#'
    b.ne .Lbol_apply_indent
.Lbol_skip_comment:
    cmp x1, x20
    b.ge .Lbol_eof
    ldrb w2, [x19, x1]
    cmp w2, #'\n'
    b.eq .Lbol_skip_nl
    add x1, x1, #1
    b   .Lbol_skip_comment
.Lbol_skip_nl:
    add x21, x1, #1
    add x22, x22, #1
    b   .Llex_loop

.Lbol_apply_indent:
    mov x21, x1                     // advance pos past indentation
    mov x24, #0                     // no longer at_bol
    ldr w3, [x28, x25, lsl #2]      // top_indent = indent_stack[indent_top]
    cmp w0, w3
    b.eq .Llex_dispatch
    b.gt .Lbol_push_indent

    // Dedent loop: while indent < top_indent
.Lbol_dedent_loop:
    cbz x25, .Lbol_bad_indent
    sub x25, x25, #1
    // Emit TOK_DEDENT
    mov x4, #TOK_DEDENT
    mov x5, #0
    mov x6, #0
    bl  .Lemit_tok
    ldr w3, [x28, x25, lsl #2]
    cmp w0, w3
    b.lt .Lbol_dedent_loop
    b.ne .Lbol_bad_indent
    b   .Llex_dispatch

.Lbol_push_indent:
    add x25, x25, #1
    str w0, [x28, x25, lsl #2]
    mov x4, #TOK_INDENT
    mov x5, #0
    mov x6, #0
    bl  .Lemit_tok
    b   .Llex_dispatch

.Lbol_bad_indent:
    ADRP_ADDR x0, _str_err_indent
    mov x1, x22
    bl  _rt_die_line

// Skip inline spaces/tabs/CR/comments
.Llex_skip_ws:
    cmp x21, x20
    b.ge .Llex_eof
    ldrb w2, [x19, x21]
    cmp w2, #' '
    b.eq .Lskip_one
    cmp w2, #'\t'
    b.eq .Lskip_one
    cmp w2, #'\r'
    b.eq .Lskip_one
    cmp w2, #'#'
    b.eq .Lskip_inline_comment
    // Line continuation backslash
    cmp w2, #'\\'
    b.ne .Llex_dispatch
    add x1, x21, #1
    cmp x1, x20
    b.ge .Llex_dispatch
    ldrb w3, [x19, x1]
    cmp w3, #'\n'
    b.ne .Llex_dispatch
    add x21, x21, #2
    add x22, x22, #1
    b   .Llex_skip_ws

.Lskip_one:
    add x21, x21, #1
    b   .Llex_skip_ws

.Lskip_inline_comment:
    add x21, x21, #1
    cmp x21, x20
    b.ge .Llex_eof
    ldrb w2, [x19, x21]
    cmp w2, #'\n'
    b.ne .Lskip_inline_comment
    // Fall through to handle '\n'

// Main character dispatch (w2 = current char at x19[x21])
.Llex_dispatch:
    cmp x21, x20
    b.ge .Llex_eof
    ldrb w2, [x19, x21]

    // Newline
    cmp w2, #'\n'
    b.ne .Lchk_digit
    add x21, x21, #1
    add x22, x22, #1
    cbnz x23, .Llex_loop            // ignore newline inside () / []
    mov x24, #1                     // at_bol = 1
    // Avoid duplicate TOK_NEWLINE
    cbz x27, .Llex_loop
    sub x0, x27, #1
    lsl x0, x0, #4
    ldrh w1, [x26, x0]
    cmp w1, #TOK_NEWLINE
    b.eq .Llex_loop
    cmp w1, #TOK_INDENT
    b.eq .Llex_loop
    mov x4, #TOK_NEWLINE
    mov x5, #0
    mov x6, #0
    bl  .Lemit_tok
    b   .Llex_loop

// Integer literal (decimal, 0x hex, 0b binary, '_' separator)
.Lchk_digit:
    cmp w2, #'0'
    b.lt .Lchk_str
    cmp w2, #'9'
    b.gt .Lchk_str

    mov x6, #0                      // acc = 0
    cmp w2, #'0'
    b.ne .Lint_dec
    add x1, x21, #1
    cmp x1, x20
    b.ge .Lint_dec
    ldrb w3, [x19, x1]
    cmp w3, #'x'
    b.eq .Lint_hex_start
    cmp w3, #'X'
    b.eq .Lint_hex_start
    cmp w3, #'b'
    b.eq .Lint_bin_start
    cmp w3, #'B'
    b.eq .Lint_bin_start
    b   .Lint_dec

.Lint_hex_start:
    add x21, x21, #2
.Lint_hex_loop:
    cmp x21, x20
    b.ge .Lint_done
    ldrb w2, [x19, x21]
    cmp w2, #'_'
    b.eq .Lint_hex_skip
    cmp w2, #'0'
    b.lt .Lint_done
    cmp w2, #'9'
    b.le .Lint_hex_d
    orr w3, w2, #0x20               // lowercase
    cmp w3, #'a'
    b.lt .Lint_done
    cmp w3, #'f'
    b.gt .Lint_done
    sub w3, w3, #('a' - 10)
    b   .Lint_hex_acc
.Lint_hex_d:
    sub w3, w2, #'0'
.Lint_hex_acc:
    lsl x6, x6, #4
    orr x6, x6, x3
.Lint_hex_skip:
    add x21, x21, #1
    b   .Lint_hex_loop

.Lint_bin_start:
    add x21, x21, #2
.Lint_bin_loop:
    cmp x21, x20
    b.ge .Lint_done
    ldrb w2, [x19, x21]
    cmp w2, #'_'
    b.eq .Lint_bin_skip
    cmp w2, #'0'
    b.eq .Lint_bin_acc
    cmp w2, #'1'
    b.ne .Lint_done
.Lint_bin_acc:
    sub w3, w2, #'0'
    lsl x6, x6, #1
    orr x6, x6, x3
.Lint_bin_skip:
    add x21, x21, #1
    b   .Lint_bin_loop

.Lint_dec:
    mov x14, x21                    // save start pos for float parsing if '.' or 'e'/'E' seen
    mov x7, #10
.Lint_dec_loop:
    cmp x21, x20
    b.ge .Lint_done
    ldrb w2, [x19, x21]
    cmp w2, #'_'
    b.eq .Lint_dec_skip
    cmp w2, #'.'
    b.eq .Lfloat_dot
    cmp w2, #'e'
    b.eq .Lfloat_exp
    cmp w2, #'E'
    b.eq .Lfloat_exp
    cmp w2, #'0'
    b.lt .Lint_done
    cmp w2, #'9'
    b.gt .Lint_done
    sub w3, w2, #'0'
    mul x6, x6, x7
    add x6, x6, w3, uxtw
.Lint_dec_skip:
    add x21, x21, #1
    b   .Lint_dec_loop

.Lfloat_dot:
    add x21, x21, #1
.Lfloat_frac_loop:
    cmp x21, x20
    b.ge .Lfloat_done
    ldrb w2, [x19, x21]
    cmp w2, #'_'
    b.eq .Lfloat_frac_next
    cmp w2, #'e'
    b.eq .Lfloat_exp
    cmp w2, #'E'
    b.eq .Lfloat_exp
    cmp w2, #'0'
    b.lt .Lfloat_done
    cmp w2, #'9'
    b.gt .Lfloat_done
.Lfloat_frac_next:
    add x21, x21, #1
    b   .Lfloat_frac_loop

.Lfloat_exp:
    add x21, x21, #1
    cmp x21, x20
    b.ge .Lfloat_done
    ldrb w2, [x19, x21]
    cmp w2, #'+'
    b.eq .Lfloat_exp_sign
    cmp w2, #'-'
    b.ne .Lfloat_exp_loop
.Lfloat_exp_sign:
    add x21, x21, #1
.Lfloat_exp_loop:
    cmp x21, x20
    b.ge .Lfloat_done
    ldrb w2, [x19, x21]
    cmp w2, #'_'
    b.eq .Lfloat_exp_next
    cmp w2, #'0'
    b.lt .Lfloat_done
    cmp w2, #'9'
    b.gt .Lfloat_done
.Lfloat_exp_next:
    add x21, x21, #1
    b   .Lfloat_exp_loop

.Lfloat_done:
    add x0, x19, x14                // ptr to float text
    sub x1, x21, x14                // length
    bl  _rt_parse_f64               // returns IEEE-754 f64 bits in x0
    mov x6, x0
    mov x4, #TOK_FLOAT
    mov x5, #0
    bl  .Lemit_tok
    b   .Llex_loop

.Lint_done:
    mov x4, #TOK_INT
    mov x5, #0
    bl  .Lemit_tok
    b   .Llex_loop

// String literal ("..." or '...')
.Lchk_str:
    cmp w2, #'"'
    b.eq .Lstr_start
    cmp w2, #'\''
    b.ne .Lchk_ident
.Lstr_start:
    mov w8, w2                      // quote char
    add x21, x21, #1
    ADRP_ADDR x9, _g_str_used
    ldr x6, [x9]                    // start offset in _g_str_pool
    ADRP_ADDR x10, _g_str_pool
    add x11, x10, x6                // write cursor
    mov x5, #0                      // decoded length
.Lstr_loop:
    cmp x21, x20
    b.ge .Lstr_done
    ldrb w2, [x19, x21]
    add x21, x21, #1
    cmp w2, w8
    b.eq .Lstr_done
    cmp w2, #'\\'
    b.ne .Lstr_store
    cmp x21, x20
    b.ge .Lstr_done
    ldrb w2, [x19, x21]
    add x21, x21, #1
    cmp w2, #'n'
    b.ne .Lstr_esc_t
    mov w2, #'\n'
    b   .Lstr_store
.Lstr_esc_t:
    cmp w2, #'t'
    b.ne .Lstr_store
    mov w2, #'\t'
.Lstr_store:
    strb w2, [x11, x5]
    add x5, x5, #1
    b   .Lstr_loop
.Lstr_done:
    strb wzr, [x11, x5]             // NUL terminator
    add x12, x6, x5
    add x12, x12, #1
    str x12, [x9]                   // update _g_str_used
    mov x4, #TOK_STR
    bl  .Lemit_tok
    b   .Llex_loop

// Identifier or Keyword
.Lchk_ident:
    // Check [A-Za-z_]
    cmp w2, #'_'
    b.eq .Lident_start
    orr w3, w2, #0x20
    cmp w3, #'a'
    b.lt .Lchk_ops
    cmp w3, #'z'
    b.gt .Lchk_ops

.Lident_start:
    add x6, x19, x21                // ptr to start in _g_src_buf
    mov x1, x21
.Lident_loop:
    add x21, x21, #1
    cmp x21, x20
    b.ge .Lident_end
    ldrb w2, [x19, x21]
    cmp w2, #'_'
    b.eq .Lident_loop
    cmp w2, #'0'
    b.lt .Lident_end
    cmp w2, #'9'
    b.le .Lident_loop
    orr w3, w2, #0x20
    cmp w3, #'a'
    b.lt .Lident_end
    cmp w3, #'z'
    b.le .Lident_loop
.Lident_end:
    sub x5, x21, x1                 // len
    // Match against keyword table
    mov x0, x6                      // ptr
    mov x1, x5                      // len
    bl  .Lmatch_keyword             // returns tok_kind in x4 (TOK_IDENT if not kw)
    cmp x4, #TOK_KW_UNSUP
    b.eq .Llex_unsup_kw
    bl  .Lemit_tok
    b   .Llex_loop
.Llex_unsup_kw:
    ADRP_ADDR x0, _str_err_unsup
    mov x1, x22
    bl  _rt_die_line

// Operators & punctuation
.Lchk_ops:
    // Peek next 2 bytes safely into w8 (next1) and w9 (next2)
    mov w8, #0
    mov w9, #0
    add x0, x21, #1
    cmp x0, x20
    b.ge .Lops_go
    ldrb w8, [x19, x0]
    add x0, x21, #2
    cmp x0, x20
    b.ge .Lops_go
    ldrb w9, [x19, x0]

.Lops_go:
    mov x5, #0
    mov x6, #0

    cmp w2, #'('
    b.ne .Lop_rparen
    add x23, x23, #1
    mov x4, #TOK_LPAREN
    b   .Lop_adv1
.Lop_rparen:
    cmp w2, #')'
    b.ne .Lop_lbrack
    cbz x23, .Lop_rp_emit
    sub x23, x23, #1
.Lop_rp_emit:
    mov x4, #TOK_RPAREN
    b   .Lop_adv1
.Lop_lbrack:
    cmp w2, #'['
    b.ne .Lop_rbrack
    add x23, x23, #1
    mov x4, #TOK_LBRACK
    b   .Lop_adv1
.Lop_rbrack:
    cmp w2, #']'
    b.ne .Lop_colon
    cbz x23, .Lop_rb_emit
    sub x23, x23, #1
.Lop_rb_emit:
    mov x4, #TOK_RBRACK
    b   .Lop_adv1
.Lop_colon:
    cmp w2, #':'
    b.ne .Lop_comma
    mov x4, #TOK_COLON
    b   .Lop_adv1
.Lop_comma:
    cmp w2, #','
    b.ne .Lop_tilde
    mov x4, #TOK_COMMA
    b   .Lop_adv1
.Lop_tilde:
    cmp w2, #'~'
    b.ne .Lop_plus
    mov x4, #TOK_TILDE
    b   .Lop_adv1
.Lop_plus:
    cmp w2, #'+'
    b.ne .Lop_minus
    cmp w8, #'='
    b.eq .Lop_pluseq
    mov x4, #TOK_PLUS
    b   .Lop_adv1
.Lop_pluseq:
    mov x4, #TOK_PLUSEQ
    b   .Lop_adv2
.Lop_minus:
    cmp w2, #'-'
    b.ne .Lop_star
    cmp w8, #'='
    b.eq .Lop_minuseq
    cmp w8, #'>'
    b.eq .Lop_arrow
    mov x4, #TOK_MINUS
    b   .Lop_adv1
.Lop_minuseq:
    mov x4, #TOK_MINUSEQ
    b   .Lop_adv2
.Lop_arrow:
    mov x4, #TOK_ARROW
    b   .Lop_adv2
.Lop_star:
    cmp w2, #'*'
    b.ne .Lop_slash
    cmp w8, #'='
    b.eq .Lop_stareq
    mov x4, #TOK_STAR
    b   .Lop_adv1
.Lop_stareq:
    mov x4, #TOK_STAREQ
    b   .Lop_adv2
.Lop_slash:
    cmp w2, #'/'
    b.ne .Lop_percent
    cmp w8, #'/'
    b.ne .Lop_slash1
    cmp w9, #'='
    b.eq .Lop_floordiveq
    mov x4, #TOK_FLOORDIV
    b   .Lop_adv2
.Lop_floordiveq:
    mov x4, #TOK_FLOORDIVEQ
    b   .Lop_adv3
.Lop_slash1:
    cmp w8, #'='
    b.eq .Lop_slasheq
    mov x4, #TOK_SLASH
    b   .Lop_adv1
.Lop_slasheq:
    mov x4, #TOK_SLASHEQ
    b   .Lop_adv2
.Lop_percent:
    cmp w2, #'%'
    b.ne .Lop_amp
    cmp w8, #'='
    b.eq .Lop_percenteq
    mov x4, #TOK_PERCENT
    b   .Lop_adv1
.Lop_percenteq:
    mov x4, #TOK_PERCENTEQ
    b   .Lop_adv2
.Lop_amp:
    cmp w2, #'&'
    b.ne .Lop_pipe
    cmp w8, #'='
    b.eq .Lop_ampeq
    mov x4, #TOK_AMP
    b   .Lop_adv1
.Lop_ampeq:
    mov x4, #TOK_AMPEQ
    b   .Lop_adv2
.Lop_pipe:
    cmp w2, #'|'
    b.ne .Lop_caret
    cmp w8, #'='
    b.eq .Lop_pipeeq
    mov x4, #TOK_PIPE
    b   .Lop_adv1
.Lop_pipeeq:
    mov x4, #TOK_PIPEEQ
    b   .Lop_adv2
.Lop_caret:
    cmp w2, #'^'
    b.ne .Lop_eq
    cmp w8, #'='
    b.eq .Lop_careteq
    mov x4, #TOK_CARET
    b   .Lop_adv1
.Lop_careteq:
    mov x4, #TOK_CARETEQ
    b   .Lop_adv2
.Lop_eq:
    cmp w2, #'='
    b.ne .Lop_bang
    cmp w8, #'='
    b.eq .Lop_eqeq
    mov x4, #TOK_ASSIGN
    b   .Lop_adv1
.Lop_eqeq:
    mov x4, #TOK_EQ
    b   .Lop_adv2
.Lop_bang:
    cmp w2, #'!'
    b.ne .Lop_lt
    cmp w8, #'='
    b.ne .Lop_unknown
    mov x4, #TOK_NE
    b   .Lop_adv2
.Lop_lt:
    cmp w2, #'<'
    b.ne .Lop_gt
    cmp w8, #'<'
    b.eq .Lop_lshift
    cmp w8, #'='
    b.eq .Lop_le
    mov x4, #TOK_LT
    b   .Lop_adv1
.Lop_lshift:
    cmp w9, #'='
    b.eq .Lop_lshifteq
    mov x4, #TOK_LSHIFT
    b   .Lop_adv2
.Lop_lshifteq:
    mov x4, #TOK_LSHIFTEQ
    b   .Lop_adv3
.Lop_le:
    mov x4, #TOK_LE
    b   .Lop_adv2
.Lop_gt:
    cmp w2, #'>'
    b.ne .Lop_semi
    cmp w8, #'>'
    b.eq .Lop_rshift
    cmp w8, #'='
    b.eq .Lop_ge
    mov x4, #TOK_GT
    b   .Lop_adv1
.Lop_rshift:
    cmp w9, #'='
    b.eq .Lop_rshifteq
    mov x4, #TOK_RSHIFT
    b   .Lop_adv2
.Lop_rshifteq:
    mov x4, #TOK_RSHIFTEQ
    b   .Lop_adv3
.Lop_ge:
    mov x4, #TOK_GE
    b   .Lop_adv2
.Lop_semi:
    cmp w2, #';'
    b.ne .Lop_dot
    mov x4, #TOK_NEWLINE
    b   .Lop_adv1
.Lop_dot:
    cmp w2, #'.'
    b.ne .Lop_unknown
    mov x4, #TOK_DOT
    b   .Lop_adv1

.Lop_unknown:
    ADRP_ADDR x0, _str_err_char
    mov x1, x22
    bl  _rt_die_line

.Lop_adv3:
    add x21, x21, #3
    bl  .Lemit_tok
    b   .Llex_loop
.Lop_adv2:
    add x21, x21, #2
    bl  .Lemit_tok
    b   .Llex_loop
.Lop_adv1:
    add x21, x21, #1
    bl  .Lemit_tok
    b   .Llex_loop

// EOF: close trailing newline and all open indents
.Llex_eof:
    cbz x27, .Llex_eof_dedent
    sub x0, x27, #1
    lsl x0, x0, #4
    ldrh w1, [x26, x0]
    cmp w1, #TOK_NEWLINE
    b.eq .Llex_eof_dedent
    cmp w1, #TOK_DEDENT
    b.eq .Llex_eof_dedent
    mov x4, #TOK_NEWLINE
    mov x5, #0
    mov x6, #0
    bl  .Lemit_tok
.Llex_eof_dedent:
    cbz x25, .Llex_emit_eof
    sub x25, x25, #1
    mov x4, #TOK_DEDENT
    mov x5, #0
    mov x6, #0
    bl  .Lemit_tok
    b   .Llex_eof_dedent
.Llex_emit_eof:
    mov x4, #TOK_EOF
    mov x5, #0
    mov x6, #0
    bl  .Lemit_tok

    ADRP_ADDR x0, _g_tok_count
    str x27, [x0]

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// Helper: emit token (x4=kind, x5=len, x6=val) using x26=_g_tokens, x27=count, x22=line
.Lemit_tok:
    mov x13, #MAX_TOKENS
    cmp x27, x13
    b.ge .Ltok_oom
    lsl x13, x27, #4
    add x13, x26, x13
    strh w4, [x13, #TOK_OFF_KIND]
    strh w5, [x13, #TOK_OFF_LEN]
    str  w22, [x13, #TOK_OFF_LINE]
    str  x6, [x13, #TOK_OFF_VAL]
    add x27, x27, #1
    ret
.Ltok_oom:
    ADRP_ADDR x0, _str_err_toks
    bl  _rt_die

// Helper: match keyword (x0=ptr, x1=len) -> x4=TOK_KW_* or TOK_IDENT
// Preserves x5, x6
.Lmatch_keyword:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x5, x6, [sp, #16]
    stp x19, x20, [sp, #32]
    mov x19, x0                     // ident ptr
    mov x20, x1                     // ident len

    ADRP_ADDR x9, _kw_table
.Lkw_loop:
    ldr x2, [x9, #0]                // kw string ptr
    cbz x2, .Lkw_not_found
    ldr x3, [x9, #8]                // kw len
    mov x0, x19
    mov x1, x20
    stp x9, xzr, [sp, #-16]!
    bl  _rt_streq
    ldp x9, xzr, [sp], #16
    cbnz x0, .Lkw_found
    add x9, x9, #24
    b   .Lkw_loop
.Lkw_found:
    ldr x4, [x9, #16]               // kw tok_kind
    b   .Lkw_done
.Lkw_not_found:
    mov x4, #TOK_IDENT
.Lkw_done:
    ldp x19, x20, [sp, #32]
    ldp x5, x6, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Keyword Table & Strings
// ============================================================================
RODATA_SEC
_kw_def:      .asciz "def"
_kw_return:   .asciz "return"
_kw_if:       .asciz "if"
_kw_elif:     .asciz "elif"
_kw_else:     .asciz "else"
_kw_while:    .asciz "while"
_kw_for:      .asciz "for"
_kw_in:       .asciz "in"
_kw_break:    .asciz "break"
_kw_continue: .asciz "continue"
_kw_pass:     .asciz "pass"
_kw_and:      .asciz "and"
_kw_or:       .asciz "or"
_kw_not:      .asciz "not"
_kw_True:     .asciz "True"
_kw_False:    .asciz "False"
_kw_global:   .asciz "global"
_kw_import:   .asciz "import"
_kw_from:     .asciz "from"
_kw_class:    .asciz "class"
_kw_try:      .asciz "try"
_kw_except:   .asciz "except"
_kw_with:     .asciz "with"
_kw_lambda:   .asciz "lambda"
_kw_yield:    .asciz "yield"
_kw_raise:    .asciz "raise"
_kw_assert:   .asciz "assert"
_kw_del:      .asciz "del"
_kw_async:    .asciz "async"
_kw_await:    .asciz "await"
_str_err_indent: .asciz "pyfabric: indentation error"
_str_err_char:   .asciz "pyfabric: unexpected character"
_str_err_unsup:  .asciz "pyfabric: unsupported Python keyword (import/class/try/with/lambda/yield/raise/assert/del/async/await)"
_str_err_toks:   .asciz "pyfabric: token buffer capacity exceeded\n"

DATA_SEC
.align 3
_kw_table:
    .quad _kw_def,      3, TOK_KW_DEF
    .quad _kw_return,   6, TOK_KW_RETURN
    .quad _kw_if,       2, TOK_KW_IF
    .quad _kw_elif,     4, TOK_KW_ELIF
    .quad _kw_else,     4, TOK_KW_ELSE
    .quad _kw_while,    5, TOK_KW_WHILE
    .quad _kw_for,      3, TOK_KW_FOR
    .quad _kw_in,       2, TOK_KW_IN
    .quad _kw_break,    5, TOK_KW_BREAK
    .quad _kw_continue, 8, TOK_KW_CONTINUE
    .quad _kw_pass,     4, TOK_KW_PASS
    .quad _kw_and,      3, TOK_KW_AND
    .quad _kw_or,       2, TOK_KW_OR
    .quad _kw_not,      3, TOK_KW_NOT
    .quad _kw_True,     4, TOK_KW_TRUE
    .quad _kw_False,    5, TOK_KW_FALSE
    .quad _kw_global,   6, TOK_KW_GLOBAL
    .quad _kw_import,   6, TOK_KW_IMPORT
    .quad _kw_from,     4, TOK_KW_UNSUP
    .quad _kw_class,    5, TOK_KW_CLASS
    .quad _kw_try,      3, TOK_KW_UNSUP
    .quad _kw_except,   6, TOK_KW_UNSUP
    .quad _kw_with,     4, TOK_KW_UNSUP
    .quad _kw_lambda,   6, TOK_KW_UNSUP
    .quad _kw_yield,    5, TOK_KW_UNSUP
    .quad _kw_raise,    5, TOK_KW_UNSUP
    .quad _kw_assert,   6, TOK_KW_UNSUP
    .quad _kw_del,      3, TOK_KW_UNSUP
    .quad _kw_async,    5, TOK_KW_UNSUP
    .quad _kw_await,    5, TOK_KW_UNSUP
    .quad 0,            0, 0

BSS_SEC
.align 2
_lex_indent_stack: .space (64 * 4)
