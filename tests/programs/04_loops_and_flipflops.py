# Test 04: Loops, Flip-Flops, range(1/2/3 args, neg step), break, continue
s1 = 0
for i in range(10):
    s1 += i

s2 = 0
for i in range(5, 15):
    if i == 10:
        continue
    if i == 13:
        break
    s2 += i

s3 = 0
for i in range(20, 0, -3):
    s3 = s3 * 10 + i

# Dynamic step range
step = -2
s4 = 0
for i in range(10, 0, step):
    s4 += i

# Variable swap inside loop (tests Flip-Flop clobber guard in PnR!)
a = 0
b = 1
for i in range(15):
    old_a = a
    a = b
    b = old_a + b

print("loops:", s1, s2, s3, s4, a, b)
