# Test 07: Fixed-Point Integer Mandelbrot Checksum (stresses loops + DSP + MUX + calls)
def mandel_iter(cx, cy, max_iter):
    zx = 0
    zy = 0
    for i in range(max_iter):
        zx2 = (zx * zx) // 1024
        zy2 = (zy * zy) // 1024
        if zx2 + zy2 > 4096:
            return i
        zy = (2 * zx * zy) // 1024 + cy
        zx = zx2 - zy2 + cx
    return max_iter

checksum = 0
for py in range(-20, 21):
    cy = py * 64
    for px in range(-30, 15):
        cx = px * 64
        it = mandel_iter(cx, cy, 40)
        checksum = checksum + it * 3 + 1

print("mandel_checksum:", checksum)
