# Test 05: IP Cores (def), recursion, forward/mutual calls, tail-call feedback
def fib(n):
    if n <= 1:
        return n
    return fib(n - 1) + fib(n - 2)

# Recursive ternary (tests short-circuit ternary safety!)
def fact(n):
    return 1 if n <= 1 else n * fact(n - 1)

# Tail-recursive sum (synthesizes into zero-stack OP_CORE_TAIL feedback loop!)
def tail_sum(n, acc):
    if n <= 0:
        return acc
    return tail_sum(n - 1, acc + n)

# Forward call & mutual recursion
def is_even(n):
    if n == 0:
        return 1
    return is_odd(n - 1)

def is_odd(n):
    if n == 0:
        return 0
    return is_even(n - 1)

# 8-argument IP Core
def sum8(a, b, c, d, e, f, g, h):
    return a + b + c + d + e + f + g + h

print("fib(20):", fib(20))
print("fact(12):", fact(12))
print("tail_sum:", tail_sum(500, 0))
print("mutual:", is_even(10), is_odd(10), is_even(11), is_odd(11))
print("sum8:", sum8(1, 2, 3, 4, 5, 6, 7, 8))
