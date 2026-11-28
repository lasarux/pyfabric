# Test 03: DSP Slice Fusion (MADD, MSUB, Shifted-ADD)
def poly_mac(a, b, c, d):
    # Fuses into DSP_MADD & DSP_MSUB & DSP_ADD_SHL!
    t1 = a * b + c
    t2 = d - a * c
    t3 = t1 + (b << 3)
    t4 = t3 + t2 * 5
    return t4

acc = 0
for i in range(1, 101):
    acc = acc + i * 7 + (i << 2)
    acc = acc - i * 3

print("poly:", poly_mac(3, 5, 7, 100), poly_mac(-4, 9, 2, 50))
print("mac_acc:", acc)
