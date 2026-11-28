#!/usr/bin/env python3
"""Differential correctness test suite: compares ./pyfabric against CPython python3."""
import glob
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PYFABRIC = os.path.join(ROOT, "pyfabric")
PROG_DIR = os.path.join(ROOT, "tests", "programs")


def main() -> int:
    programs = sorted(glob.glob(os.path.join(PROG_DIR, "*.py")))
    if not programs:
        print("No test programs found!")
        return 1

    passed = 0
    failed = 0

    for prog in programs:
        name = os.path.basename(prog)
        ref = subprocess.run([sys.executable, prog], capture_output=True, text=True)
        got = subprocess.run([PYFABRIC, prog], capture_output=True, text=True)

        if ref.returncode != 0:
            print(f"[ERROR] Reference CPython failed on {name}: {ref.stderr}")
            failed += 1
            continue

        if got.returncode != 0:
            print(f"[FAIL] {name}: pyfabric exited with {got.returncode}")
            if got.stderr:
                print(f"  stderr: {got.stderr.strip()}")
            failed += 1
            continue

        if ref.stdout == got.stdout:
            print(f"[PASS] {name}")
            passed += 1
        else:
            print(f"[FAIL] {name}: stdout mismatch!")
            print("  --- expected (CPython) ---")
            print(ref.stdout)
            print("  --- actual (PyFabric) ---")
            print(got.stdout)
            failed += 1

    # Also test inline -e mode
    expr = "print(abs(-42), min(7, 3), max(7, 3), 10 * 5 + 2)"
    ref = subprocess.run([sys.executable, "-c", expr], capture_output=True, text=True)
    got = subprocess.run([PYFABRIC, "-e", expr], capture_output=True, text=True)
    if got.returncode == 0 and got.stdout == ref.stdout:
        print("[PASS] inline -e mode")
        passed += 1
    else:
        print(f"[FAIL] inline -e mode: rc={got.returncode} got={got.stdout!r} exp={ref.stdout!r}")
        failed += 1

    # Test hardware sqrt() + File/Stdin/Byte/CLI I/O pins
    import tempfile
    with tempfile.TemporaryDirectory() as td:
        io_file = os.path.join(td, "sample.bin")
        io_prog = os.path.join(td, "io_test.py")
        with open(io_prog, "w") as f:
            f.write(
                f"""
s = sqrt(2.0) * sqrt(2.0)
print("sqrt:", int(sqrt(81.0)), int(s * 1000.0 + 0.5))
buf = [72, 105, 33, 10]
n = write_file("{io_file}", buf)
rb = read_file("{io_file}")
print("file:", n, len(rb), rb[0], rb[1], rb[2])
put_char(65)
put_char(10)
write_bytes(rb)
print("cli:", arg_count(), arg_int(0), arg_int(1))
inp = read_stdin()
print("stdin:", len(inp), inp[0], inp[1])
""".lstrip()
            )
        got = subprocess.run(
            [PYFABRIC, io_prog, "42", "-17"],
            input="XY",
            capture_output=True,
            text=True,
        )
        exp = "sqrt: 9 2000\nfile: 4 4 72 105 33\nA\nHi!\ncli: 2 42 -17\nstdin: 2 88 89\n"
        if got.returncode == 0 and got.stdout == exp:
            print("[PASS] sqrt + file/stdin/byte/CLI I/O pins")
            passed += 1
        else:
            print(f"[FAIL] sqrt + I/O pins: rc={got.returncode}\n  got={got.stdout!r}\n  exp={exp!r}\n  err={got.stderr!r}")
            failed += 1

    print(f"\nSummary: {passed} passed, {failed} failed")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
