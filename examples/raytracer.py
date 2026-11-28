# ============================================================================
# PyFabric Showcase 2: IEEE-754 f64 + Hardware FMA 3D Raytracer
# Features:
#   - Double-precision IEEE-754 float math with hardware FMADD/FMSUB/FSQRT/FRINTM
#   - import math (math.sqrt, math.floor) + zero-global multi-value returns
#   - 3 spheres + infinite checkered floor plane
#   - Hard raytraced shadows + Lambertian diffuse + Blinn-Phong specular
#   - 1-bounce reflections on the floor & spheres
#   - Renders 320x200 RGB image to `examples/render.ppm` via write_file()
#     AND prints a 72x26 shaded ASCII preview via put_char()!
#   (See also `examples/raytracer_oop.py` for the 100% CPython-compatible
#    OOP `class Vec3` + `class Sphere` version!)
# ============================================================================
import math

NUM_SPHERES = 3
SP_X   = [-1.2,  0.8, -0.2]
SP_Y   = [ 0.1, -0.3, -0.4]
SP_Z   = [ 4.0,  3.2,  2.5]
SP_R   = [ 1.1,  0.7,  0.4]
SP_CR  = [235.0,  70.0,  80.0]
SP_CG  = [ 65.0, 150.0, 225.0]
SP_CB  = [ 60.0, 245.0, 110.0]
SP_REF = [ 0.30,  0.40,  0.20]
FLOOR_Y = -1.0

_llen = math.sqrt(0.577350269 * 0.577350269 + 0.707106781 * 0.707106781 + 0.408248290 * 0.408248290)
LX = -0.577350269 / _llen
LY =  0.707106781 / _llen
LZ = -0.408248290 / _llen


def clamp255(v: float) -> int:
    if v < 0.0:
        return 0
    if v > 255.0:
        return 255
    return int(v)


def intersect_scene(ox: float, oy: float, oz: float, dx: float, dy: float, dz: float) -> tuple[int, int, float, float, float, float, float, float]:
    best_t = 1e9
    best_obj = -1

    for i in range(NUM_SPHERES):
        ocx = ox - SP_X[i]
        ocy = oy - SP_Y[i]
        ocz = oz - SP_Z[i]
        b = ocx * dx + ocy * dy + ocz * dz
        r = SP_R[i]
        c = ocx * ocx + ocy * ocy + ocz * ocz - r * r
        disc = b * b - c
        if disc > 0.0:
            t = -b - math.sqrt(disc)
            if t > 0.008 and t < best_t:
                best_t = t
                best_obj = i

    if dy < -0.004:
        t_fl = (FLOOR_Y - oy) / dy
        if t_fl > 0.008 and t_fl < best_t and t_fl < 30.0:
            best_t = t_fl
            best_obj = 99

    if best_obj == -1:
        return 0, -1, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0

    px = ox + dx * best_t
    py = oy + dy * best_t
    pz = oz + dz * best_t
    if best_obj == 99:
        return 1, 99, px, py, pz, 0.0, 1.0, 0.0

    inv_r = 1.0 / SP_R[best_obj]
    nx = (px - SP_X[best_obj]) * inv_r
    ny = (py - SP_Y[best_obj]) * inv_r
    nz = (pz - SP_Z[best_obj]) * inv_r
    return 1, best_obj, px, py, pz, nx, ny, nz


def in_shadow(px: float, py: float, pz: float) -> int:
    for i in range(NUM_SPHERES):
        ocx = px - SP_X[i]
        ocy = py - SP_Y[i]
        ocz = pz - SP_Z[i]
        b = ocx * LX + ocy * LY + ocz * LZ
        if b < 0.0:
            r = SP_R[i]
            c = ocx * ocx + ocy * ocy + ocz * ocz - r * r
            disc = b * b - c
            if disc > 0.0:
                if -b - math.sqrt(disc) > 0.008:
                    return 1
    return 0


def trace_ray(ox: float, oy: float, oz: float, dx: float, dy: float, dz: float, depth: int) -> tuple[int, int, int]:
    hit, obj, px, py, pz, nx, ny, nz = intersect_scene(ox, oy, oz, dx, dy, dz)
    if hit == 0:
        t = dy + 0.5
        if t < 0.0:
            t = 0.0
        if t > 1.0:
            t = 1.0
        return int(200.0 - 140.0 * t), int(220.0 - 95.0 * t), int(245.0 - 25.0 * t)

    if obj == 99:
        tx = math.floor(px)
        tz = math.floor(pz)
        if ((tx + tz) & 1) == 0:
            br = 225.0
            bg = 220.0
            bb = 210.0
        else:
            br = 45.0
            bg = 50.0
            bb = 60.0
        refl = 0.30
    else:
        br = SP_CR[obj]
        bg = SP_CG[obj]
        bb = SP_CB[obj]
        refl = SP_REF[obj]

    pox = px + nx * 0.03125
    poy = py + ny * 0.03125
    poz = pz + nz * 0.03125
    diff = 0.0
    spec = 0.0
    if in_shadow(pox, poy, poz) == 0:
        ndotl = nx * LX + ny * LY + nz * LZ
        if ndotl > 0.0:
            diff = ndotl * 0.83
            hx = LX - dx
            hy = LY - dy
            hz = LZ - dz
            hinv = 1.0 / math.sqrt(hx * hx + hy * hy + hz * hz)
            ndoth = (nx * hx + ny * hy + nz * hz) * hinv
            if ndoth > 0.0:
                p2 = ndoth * ndoth
                p4 = p2 * p2
                p8 = p4 * p4
                spec = (p8 * p8) * 210.0

    lit = 0.16 + diff
    lr = clamp255(br * lit + spec)
    lg = clamp255(bg * lit + spec)
    lb = clamp255(bb * lit + spec)

    if depth > 0 and refl > 0.0:
        dn2 = 2.0 * (dx * nx + dy * ny + dz * nz)
        rx = dx - dn2 * nx
        ry = dy - dn2 * ny
        rz = dz - dn2 * nz
        rr, rg, rb = trace_ray(pox, poy, poz, rx, ry, rz, depth - 1)
        inv = 1.0 - refl
        fr = clamp255(float(lr) * inv + float(rr) * refl)
        fg = clamp255(float(lg) * inv + float(rg) * refl)
        fb = clamp255(float(lb) * inv + float(rb) * refl)
        return fr, fg, fb
    return lr, lg, lb


# ============================================================================
# 1. Render 320x200 RGB image into BRAM and write `examples/render.ppm` (P6)
# ============================================================================
W = 320
H = 200
HDR = [80, 54, 10, 51, 50, 48, 32, 50, 48, 48, 10, 50, 53, 53, 10]
HDR_LEN = len(HDR)
PPM_BUF = [0] * (HDR_LEN + W * H * 3)
for i in range(HDR_LEN):
    PPM_BUF[i] = HDR[i]

checksum = 0
idx = HDR_LEN
for py in range(H):
    vy = float(H - 2 * py) / float(H)
    for px in range(W):
        vx = (float(2 * px - W) / float(W)) * 1.6
        vz = 1.5
        inv = 1.0 / math.sqrt(vx * vx + vy * vy + vz * vz)
        r, g, b = trace_ray(0.0, 0.2, -0.5, vx * inv, vy * inv, vz * inv, 1)
        PPM_BUF[idx] = r
        PPM_BUF[idx + 1] = g
        PPM_BUF[idx + 2] = b
        idx += 3
        checksum = (checksum + r * 3 + g * 5 + b * 7) & 0x7FFFFFFF

written = write_file("examples/render.ppm", PPM_BUF)

# ============================================================================
# 2. Print a 72x26 shaded ASCII preview right in the terminal!
# ============================================================================
RAMP = [32, 46, 58, 45, 61, 43, 42, 35, 37, 64]  # " .:-=+*#%@"
AW = 72
AH = 26
print("=== PyFabric f64+FMA 3D Raytracer (320x200 PPM + ASCII Preview) ===")
for ay in range(AH):
    py = (ay * H) // AH
    for ax in range(AW):
        px = (ax * W) // AW
        p = HDR_LEN + (py * W + px) * 3
        lum = (PPM_BUF[p] * 3 + PPM_BUF[p + 1] * 6 + PPM_BUF[p + 2]) // 10
        ri = (lum * 9) // 255
        put_char(RAMP[ri])
    put_char(10)

print("PPM written:", written, "bytes -> examples/render.ppm | checksum:", checksum)
