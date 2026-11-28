# Test 02: Branchless FPGA MUX predication, ternaries, abs/min/max, boolean logic
def clamp(v, lo, hi):
    if v < lo:
        r = lo
    else:
        r = v
    if r > hi:
        r = hi
    else:
        r = r
    return r

print("clamp:", clamp(-5, 0, 10), clamp(4, 0, 10), clamp(42, 0, 10))
print("builtins:", abs(-99), abs(0), abs(77), min(12, -3), max(12, -3))

# Multi-variable pure if/else MUX synthesis (Collatz step)
x = 27
evens = 0
odds = 0
steps = 0
while x != 1:
    if x % 2 == 0:
        x = x // 2
        evens += 1
    else:
        x = 3 * x + 1
        odds += 1
    steps += 1
print("collatz 27:", steps, evens, odds)

# Ternary expressions & chained comparisons
for i in range(-3, 5):
    tag = 100 if 0 <= i < 3 else -100
    print(i, tag, i > 0 and i < 3, i < 0 or i >= 4, not (i == 0))
