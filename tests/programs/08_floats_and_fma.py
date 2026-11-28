# Test 08: IEEE-754 f64 floats, FP FMA (FMADD/FMSUB), float BRAM arrays, type annotations
def dot3(ax: float, ay: float, az: float, bx: float, by: float, bz: float) -> float:
    return ax * bx + ay * by + az * bz

def lerp(a: float, b: float, t: float) -> float:
    return a + (b - a) * t

# Float literals, mixed int/float promotion, true division '/'
x = 3.5
y = 2.0
print("basic:", x + y, x - y, x * y, 7 / 2, -x)
print("funcs:", dot3(1.5, 2.0, -3.0, 4.0, -0.5, 2.0), lerp(10.0, 20.0, 0.25))
print("conv:", int(3.9), int(-3.9), float(7), abs(-2.5), min(1.5, 2.5), max(1.5, 2.5))
print("cmp:", 1.5 < 2.0, 2.0 <= 2.0, 2.5 > 3.0, 1.5 == 1.5, 1.5 != 2.0)

# Branchless MUX on floats
v = -4.25
if v < 0.0:
    clamped = 0.0
else:
    clamped = v
print("mux:", clamped, 1.25 if 3 < 5 else 9.75)

# Float BRAM array
vec = [0.0] * 5
for i in range(5):
    vec[i] = float(i) * 1.5 + 0.5
acc = 0.0
for i in range(5):
    acc += vec[i]
print("farr:", vec[0], vec[4], acc)
