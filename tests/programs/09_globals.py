# Test 09: Module-level Global Flip-Flops (implicit read + `global` write + global BRAM)
COUNTER = 0
SCALE = 10
FACTOR = 2.5
TABLE = [0] * 8

def bump(delta):
    global COUNTER
    COUNTER += delta
    return COUNTER * SCALE

def fill_table():
    for i in range(len(TABLE)):
        TABLE[i] = i * i + SCALE

def scaled_sum() -> float:
    s = 0.0
    for i in range(len(TABLE)):
        s += float(TABLE[i]) * FACTOR
    return s

fill_table()
print("bump:", bump(3), bump(7), COUNTER)
print("table:", TABLE[0], TABLE[3], TABLE[7])
print("scaled:", scaled_sum())
