# Test 01: 64-bit arithmetic, bitwise ops, hex/bin literals, exact negative // and %
a = 0x100 + 0b1010_0101
b = 1_000_000 - a
print("arith:", a, b, a * 3 - 7)

# Bitwise & shifts
x = 0xDEAD
y = 0xBEEF
print("bits:", x & y, x | y, x ^ y, ~0, (1 << 10) >> 3)

# Exact Python floor division & modulo across all sign combinations
print("divmod pos/pos:", 7 // 3, 7 % 3, 6 // 3, 6 % 3)
print("divmod neg/pos:", -7 // 3, -7 % 3, -6 // 3, -6 % 3)
print("divmod pos/neg:", 7 // -3, 7 % -3, 6 // -3, 6 % -3)
print("divmod neg/neg:", -7 // -3, -7 % -3, -6 // -3, -6 % -3)

# Power-of-2 strength-reduced floor div & mod on negative numbers
n = -13
print("pow2 neg:", n // 2, n % 2, n // 4, n % 4, n // 8, n % 8)
m = -16
print("pow2 exact:", m // 4, m % 4, m * 8)

# Constant folding check
c = (10 + 20) * 3 - (100 // 4) + (1 << 5)
print("const:", c)
