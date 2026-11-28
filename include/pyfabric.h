/* ============================================================================
 * PyFabric — Embeddable 40 us ARM64 Python Kernel JIT (C / C++ / Rust Header)
 * Link with: -L. -lpyfabric  (macOS: libpyfabric.dylib, Linux: libpyfabric.so)
 * ============================================================================ */
#ifndef PYFABRIC_H
#define PYFABRIC_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Compile Python kernel source directly into live ARM64 MAP_JIT memory.
 * Previously compiled function pointers remain valid across calls.
 * Returns 0 on success, -1 on syntax/compile error (check pf_last_error()). */
int pf_compile(const char *src);

/* Look up a compiled `def <name>(...)` by name and return a C-ABI callable
 * function pointer (handles int64, double, int64_t* `: ptr`, double* `: fptr`).
 * Returns NULL if not found. */
void *pf_get_fn(const char *name);

/* Query the compiled parameter/return signature bitmasks of `<name>`.
 * Returns 0 on success, -1 if not found. Any output pointer may be NULL. */
int pf_get_fn_sig(const char *name,
                  int *nparams,
                  uint32_t *flt_mask,
                  uint32_t *ptr_mask,
                  uint32_t *fptr_mask,
                  int *ret_flt);

/* Nanoseconds spent compiling the last pf_compile() call. */
int64_t pf_compile_ns(void);

/* ARM64 machine-code bytes emitted by the last pf_compile() call. */
int64_t pf_code_bytes(void);

/* NUL-terminated error string from the last failed pf_compile() call. */
const char *pf_last_error(void);

/* Reset the 256 MB BRAM scratchpad bump allocator between host calls. */
void pf_bram_reset(void);

/* Enable (1) or disable (0) runtime BRAM bounds checks for future compiles. */
void pf_set_bounds_check(int enable);

#ifdef __cplusplus
}
#endif

#endif /* PYFABRIC_H */
