# ============================================================================
# PyFabric Showcase 2: Fixed-Point Q12 3D Raytracer
# Features:
#   - Pure Q12 fixed-point (SCALE = 4096) 3D vector math + integer isqrt
#   - 3 spheres + infinite checkered floor plane stored in Global BRAM banks
#   - Hard raytraced shadows + Lambertian diffuse + Blinn-Phong specular
#   - 1-bounce reflections on the floor & spheres
#   - Renders 320x200 RGB image to `examples/render.ppm` via write_file()
#     AND prints a 72x28 shaded ASCII preview via put_char()!
# ============================================================================

SCALE = 4096       # 1.0 in Q12 fixed-point (2^12 -> // SCALE compiles to ASR #12!)
HALF = 2048        # 0.5
INF_T = 1000000000

# Scene: 3 Spheres (center X, Y, Z, radius, RGB color, reflectivity in Q12)
NUM_SPHERES = 3
SP_X   = [-4915,   3276,   -819]    # -1.2,  0.8, -0.2
SP_Y   = [  409,  -1228,  -1638]    #  0.1, -0.3, -0.4
SP_Z   = [16384,  13107,  10240]    #  4.0,  3.2,  2.5
SP_R   = [ 4505,   2867,   1638]    #  1.1,  0.7,  0.4
SP_CR  = [  235,     70,     80]    # Red,  Blue,  Green
SP_CG  = [   65,    150,    225]
SP_CB  = [   60,    245,    110]
SP_REF = [ 1228,   1638,    819]    # 0.30, 0.40, 0.20 reflectivity

FLOOR_Y = -4096    # y = -1.0

# Normalized light direction (approx (-0.577, 0.707, -0.408) in Q12)
LIGHT_X = -2364
LIGHT_Y = 2896
LIGHT_Z = -1672

# Hit-record return registers (Global Flip-Flops to return multiple values cleanly!)
HIT_T   = 0
HIT_OBJ = -1       # -1=sky, 0..2=sphere, 99=floor
HIT_PX  = 0
HIT_PY  = 0
HIT_PZ  = 0
HIT_NX  = 0
HIT_NY  = 0
HIT_NZ  = 0

# Shade output RGB (0..255)
OUT_R = 0
OUT_G = 0
OUT_B = 0

# Exact 64-bit integer square root (binary/Newton hybrid)
def isqrt(n):
    if n <= 0:
        return 0
    x = n
    y = (x + 1) // 2
    while y < x:
        x = y
        y = (x + n // x) // 2
    return x

def clamp255(v):
    if v < 0:
        r = 0
    else:
        r = v
    if r > 255:
        r = 255
    else:
        r = r
    return r

def fmul(a, b):
    return (a * b) // SCALE

def dot3(ax, ay, az, bx, by, bz):
    return (ax * bx + ay * by + az * bz) // SCALE

# Ray-scene intersection (populates HIT_T, HIT_OBJ, HIT_P*, HIT_N*)
def intersect_scene(ox, oy, oz, dx, dy, dz):
    global HIT_T, HIT_OBJ, HIT_PX, HIT_PY, HIT_PZ, HIT_NX, HIT_NY, HIT_NZ
    best_t = INF_T
    best_obj = -1

    # Test all 3 spheres (dir is unit length -> a = 1.0 = SCALE)
    for i in range(NUM_SPHERES):
        ocx = ox - SP_X[i]
        ocy = oy - SP_Y[i]
        ocz = oz - SP_Z[i]
        b = dot3(ocx, ocy, ocz, dx, dy, dz)
        r = SP_R[i]
        c = dot3(ocx, ocy, ocz, ocx, ocy, ocz) - fmul(r, r)
        disc = fmul(b, b) - c
        if disc > 0:
            sq = isqrt(disc * SCALE)
            t = -b - sq
            if t > 32 and t < best_t:
                best_t = t
                best_obj = i

    # Test infinite floor plane y = FLOOR_Y
    if dy < -16:
        t_fl = ((FLOOR_Y - oy) * SCALE) // dy
        if t_fl > 32 and t_fl < best_t and t_fl < 120000:
            best_t = t_fl
            best_obj = 99

    HIT_T = best_t
    HIT_OBJ = best_obj
    if best_obj == -1:
        return 0

    px = ox + fmul(dx, best_t)
    py = oy + fmul(dy, best_t)
    pz = oz + fmul(dz, best_t)
    HIT_PX = px
    HIT_PY = py
    HIT_PZ = pz

    if best_obj == 99:
        HIT_NX = 0
        HIT_NY = SCALE
        HIT_NZ = 0
    else:
        r = SP_R[best_obj]
        HIT_NX = ((px - SP_X[best_obj]) * SCALE) // r
        HIT_NY = ((py - SP_Y[best_obj]) * SCALE) // r
        HIT_NZ = ((pz - SP_Z[best_obj]) * SCALE) // r
    return 1

# Shadow occlusion test (fast early exit!)
def in_shadow(px, py, pz):
    for i in range(NUM_SPHERES):
        ocx = px - SP_X[i]
        ocy = py - SP_Y[i]
        ocz = pz - SP_Z[i]
        b = dot3(ocx, ocy, ocz, LIGHT_X, LIGHT_Y, LIGHT_Z)
        if b < 0:
            r = SP_R[i]
            c = dot3(ocx, ocy, ocz, ocx, ocy, ocz) - fmul(r, r)
            disc = fmul(b, b) - c
            if disc > 0:
                sq = isqrt(disc * SCALE)
                if -b - sq > 32:
                    return 1
    return 0

# Compute sky gradient RGB into OUT_R/G/B
def sky_color(dy):
    global OUT_R, OUT_G, OUT_B
    t = dy + HALF
    if t < 0:
        t = 0
    else:
        t = t
    if t > SCALE:
        t = SCALE
    else:
        t = t
    # Horizon warm white-blue -> zenith deep sky blue
    OUT_R = 200 - (140 * t) // SCALE
    OUT_G = 220 - (95 * t) // SCALE
    OUT_B = 245 - (25 * t) // SCALE

# Shade a single ray (depth = 0 or 1 for reflections)
def trace_ray(ox, oy, oz, dx, dy, dz, depth):
    global OUT_R, OUT_G, OUT_B
    hit = intersect_scene(ox, oy, oz, dx, dy, dz)
    if hit == 0:
        sky_color(dy)
        return 0

    obj = HIT_OBJ
    px = HIT_PX
    py = HIT_PY
    pz = HIT_PZ
    nx = HIT_NX
    ny = HIT_NY
    nz = HIT_NZ

    # Base surface albedo & reflectivity
    if obj == 99:
        # Checkered floor pattern (tile size = 1.0 = SCALE)
        tx = px >> 12
        tz = pz >> 12
        if ((tx + tz) & 1) == 0:
            br = 225
            bg = 220
            bb = 210
        else:
            br = 45
            bg = 50
            bb = 60
        refl = 1228  # 0.30 floor reflection
    else:
        br = SP_CR[obj]
        bg = SP_CG[obj]
        bb = SP_CB[obj]
        refl = SP_REF[obj]

    # Ambient + Diffuse + Specular + Shadow
    ambient = 650  # ~0.16
    shadow = in_shadow(px + (nx >> 5), py + (ny >> 5), pz + (nz >> 5))
    diff = 0
    spec = 0
    if shadow == 0:
        ndotl = dot3(nx, ny, nz, LIGHT_X, LIGHT_Y, LIGHT_Z)
        if ndotl > 0:
            diff = (ndotl * 3400) // SCALE
            # Blinn-Phong half vector approx: H = normalize(L - D)
            hx = LIGHT_X - dx
            hy = LIGHT_Y - dy
            hz = LIGHT_Z - dz
            hlen = isqrt(hx * hx + hy * hy + hz * hz)
            if hlen > 0:
                ndoth = (nx * hx + ny * hy + nz * hz) // hlen
                if ndoth > 0:
                    # Raise ndoth^16 via 4 squarings in Q12!
                    p2 = fmul(ndoth, ndoth)
                    p4 = fmul(p2, p2)
                    p8 = fmul(p4, p4)
                    p16 = fmul(p8, p8)
                    spec = (p16 * 210) // SCALE

    lit = ambient + diff
    loc_r = clamp255((br * lit) // SCALE + spec)
    loc_g = clamp255((bg * lit) // SCALE + spec)
    loc_b = clamp255((bb * lit) // SCALE + spec)

    # 1-bounce reflection!
    if depth > 0 and refl > 0:
        dn = dot3(dx, dy, dz, nx, ny, nz)
        rx = dx - 2 * fmul(dn, nx)
        ry = dy - 2 * fmul(dn, ny)
        rz = dz - 2 * fmul(dn, nz)
        trace_ray(px + (nx >> 5), py + (ny >> 5), pz + (nz >> 5), rx, ry, rz, depth - 1)
        inv = SCALE - refl
        OUT_R = clamp255((loc_r * inv + OUT_R * refl) // SCALE)
        OUT_G = clamp255((loc_g * inv + OUT_G * refl) // SCALE)
        OUT_B = clamp255((loc_b * inv + OUT_B * refl) // SCALE)
    else:
        OUT_R = loc_r
        OUT_G = loc_g
        OUT_B = loc_b
    return 1

# ============================================================================
# 1. Render 320x200 RGB image into BRAM and write `examples/render.ppm` (P6)
# ============================================================================
W = 320
H = 200
# Header: "P6\n320 200\n255\n" (15 bytes)
HDR = [80, 54, 10, 51, 50, 48, 32, 50, 48, 48, 10, 50, 53, 53, 10]
HDR_LEN = len(HDR)
PPM_BUF = [0] * (HDR_LEN + W * H * 3)
for i in range(HDR_LEN):
    PPM_BUF[i] = HDR[i]

checksum = 0
idx = HDR_LEN
for py in range(H):
    # Camera NDC y in [-1, 1] (aspect-corrected)
    vy = ((H - 2 * py) * SCALE) // H
    for px in range(W):
        vx = ((2 * px - W) * 6554) // W   # 1.6 aspect ratio in Q12
        vz = 6144                         # focal length = 1.5
        dlen = isqrt(vx * vx + vy * vy + vz * vz)
        dx = (vx * SCALE) // dlen
        dy = (vy * SCALE) // dlen
        dz = (vz * SCALE) // dlen

        trace_ray(0, 819, -2048, dx, dy, dz, 1)
        PPM_BUF[idx] = OUT_R
        PPM_BUF[idx + 1] = OUT_G
        PPM_BUF[idx + 2] = OUT_B
        idx += 3
        checksum = (checksum + OUT_R * 3 + OUT_G * 5 + OUT_B * 7) & 0x7FFFFFFF

written = write_file("examples/render.ppm", PPM_BUF)

# ============================================================================
# 2. Print a 72x26 shaded ASCII preview right in the terminal!
# ============================================================================
RAMP = [32, 46, 58, 45, 61, 43, 42, 35, 37, 64]  # " .:-=+*#%@"
AW = 72
AH = 26
print("=== PyFabric Fixed-Point 3D Raytracer (320x200 PPM + ASCII Preview) ===")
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
