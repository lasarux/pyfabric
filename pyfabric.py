"""
PyFabric — 40-microsecond ARM64 Python Kernel Micro-JIT (via libpyfabric).

Usage:
    import numpy as np
    import pyfabric

    @pyfabric.jit
    def saxpy(a: float, x: pyfabric.fptr, y: pyfabric.fptr, n: int) -> float:
        s = 0.0
        for i in range(n):
            y[i] = a * x[i] + y[i]
            s += y[i]
        return s

    x = np.arange(100000, dtype=np.float64)
    y = np.ones(100000, dtype=np.float64)
    total = saxpy(2.5, x, y, len(x))
"""

import ctypes
import inspect
import os
import platform
import textwrap

# Type annotation markers for raw zero-copy C / NumPy pointers:
#   ptr  -> int64_t* (NumPy int64 array or ctypes c_int64 pointer)
#   fptr -> double*  (NumPy float64 array or ctypes c_double pointer)
ptr = ctypes.c_void_p
fptr = ctypes.c_void_p

_LIB = None


def _load_lib():
    global _LIB
    if _LIB is not None:
        return _LIB
    ext = "dylib" if platform.system() == "Darwin" else "so"
    here = os.path.dirname(os.path.abspath(__file__))
    candidates = [
        os.path.join(here, f"libpyfabric.{ext}"),
        os.path.join(os.getcwd(), f"libpyfabric.{ext}"),
        f"libpyfabric.{ext}",
    ]
    for path in candidates:
        if os.path.exists(path):
            lib = ctypes.CDLL(path)
            break
    else:
        raise OSError(
            f"Could not locate libpyfabric.{ext}. Run `make lib` in the PyFabric repo."
        )

    lib.pf_compile.argtypes = [ctypes.c_char_p]
    lib.pf_compile.restype = ctypes.c_int

    lib.pf_get_fn.argtypes = [ctypes.c_char_p]
    lib.pf_get_fn.restype = ctypes.c_void_p

    lib.pf_get_fn_sig.argtypes = [
        ctypes.c_char_p,
        ctypes.POINTER(ctypes.c_int),
        ctypes.POINTER(ctypes.c_uint32),
        ctypes.POINTER(ctypes.c_uint32),
        ctypes.POINTER(ctypes.c_uint32),
        ctypes.POINTER(ctypes.c_int),
    ]
    lib.pf_get_fn_sig.restype = ctypes.c_int

    lib.pf_compile_ns.argtypes = []
    lib.pf_compile_ns.restype = ctypes.c_int64

    lib.pf_code_bytes.argtypes = []
    lib.pf_code_bytes.restype = ctypes.c_int64

    lib.pf_last_error.argtypes = []
    lib.pf_last_error.restype = ctypes.c_char_p

    lib.pf_bram_reset.argtypes = []
    lib.pf_bram_reset.restype = None

    lib.pf_set_bounds_check.argtypes = [ctypes.c_int]
    lib.pf_set_bounds_check.restype = None

    _LIB = lib
    return lib


def _coerce_ptr(arg):
    """Accept NumPy arrays (zero-copy .ctypes.data), ctypes arrays/pointers, or int addresses."""
    if hasattr(arg, "ctypes") and hasattr(arg.ctypes, "data"):
        return arg.ctypes.data
    if isinstance(arg, int):
        return arg
    return ctypes.cast(arg, ctypes.c_void_p).value


def _wrap_fn(lib, name: str, compile_ns: int, code_bytes: int):
    bname = name.encode("utf-8")
    addr = lib.pf_get_fn(bname)
    if not addr:
        raise KeyError(f"PyFabric function '{name}' not found in compiled module")

    nparams = ctypes.c_int(0)
    flt_mask = ctypes.c_uint32(0)
    ptr_mask = ctypes.c_uint32(0)
    fptr_mask = ctypes.c_uint32(0)
    ret_flt = ctypes.c_int(0)
    lib.pf_get_fn_sig(
        bname,
        ctypes.byref(nparams),
        ctypes.byref(flt_mask),
        ctypes.byref(ptr_mask),
        ctypes.byref(fptr_mask),
        ctypes.byref(ret_flt),
    )

    n = nparams.value
    fm = flt_mask.value
    pm = ptr_mask.value
    restype = ctypes.c_double if ret_flt.value else ctypes.c_int64
    argtypes = []
    ptr_indices = []
    for i in range(n):
        if (fm >> i) & 1:
            argtypes.append(ctypes.c_double)
        elif (pm >> i) & 1:
            argtypes.append(ctypes.c_void_p)
            ptr_indices.append(i)
        else:
            argtypes.append(ctypes.c_int64)

    cfunc = ctypes.CFUNCTYPE(restype, *argtypes)(addr)

    if not ptr_indices:
        cfunc.compile_ns = compile_ns
        cfunc.code_bytes = code_bytes
        cfunc.addr = addr
        return cfunc

    def wrapper(*args):
        conv = list(args)
        for idx in ptr_indices:
            conv[idx] = _coerce_ptr(conv[idx])
        return cfunc(*conv)

    wrapper.__name__ = name
    wrapper.cfunc = cfunc
    wrapper.compile_ns = compile_ns
    wrapper.code_bytes = code_bytes
    wrapper.addr = addr
    return wrapper


def compile_module(src: str, bounds_check: bool = False):
    """Compile a multi-function Python source string and return a dict-like namespace."""
    lib = _load_lib()
    lib.pf_set_bounds_check(1 if bounds_check else 0)
    rc = lib.pf_compile(src.encode("utf-8"))
    if rc != 0:
        err = lib.pf_last_error().decode("utf-8", errors="replace")
        raise SyntaxError(err)
    c_ns = lib.pf_compile_ns()
    c_bytes = lib.pf_code_bytes()

    class _Module:
        compile_ns = c_ns
        code_bytes = c_bytes

        def __getattr__(self, fn_name):
            fn = _wrap_fn(lib, fn_name, c_ns, c_bytes)
            setattr(self, fn_name, fn)
            return fn

    return _Module()


def _strip_decorators(src: str) -> str:
    lines = textwrap.dedent(src).splitlines()
    out = []
    skipping = True
    for line in lines:
        s = line.lstrip()
        if skipping and (s.startswith("@") or not s):
            continue
        skipping = False
        # Normalize `pyfabric.ptr` / `pyfabric.fptr` annotations to `ptr` / `fptr`
        line = line.replace("pyfabric.fptr", "fptr").replace("pyfabric.ptr", "ptr")
        out.append(line)
    return "\n".join(out) + "\n"


def jit(fn=None, *, bounds_check: bool = False):
    """Decorator: compile a Python kernel directly to native ARM64 in ~40 us."""
    def decorator(func):
        src = _strip_decorators(inspect.getsource(func))
        mod = compile_module(src, bounds_check=bounds_check)
        return getattr(mod, func.__name__)

    if fn is not None:
        return decorator(fn)
    return decorator


def bram_reset():
    """Reset PyFabric's internal 256 MB BRAM bump arena."""
    _load_lib().pf_bram_reset()
