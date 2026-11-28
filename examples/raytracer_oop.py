# ============================================================================
# PyFabric Idiomatic OOP IEEE-754 f64 3D Raytracer
# Runs 100% UNMODIFIED in BOTH CPython 3.15 and PyFabric!
# Uses: import math, class Vec3 (operator overloading), class Sphere,
#       IEEE-754 double precision + hardware FMA, math.sqrt, math.floor,
#       and zero-global multi-value register returns (`return r, g, b`).
# ============================================================================
import math


class Vec3:
    def __init__(self, x: float, y: float, z: float):
        self.x = x
        self.y = y
        self.z = z

    def __add__(self, o: 'Vec3') -> 'Vec3':
        return Vec3(self.x + o.x, self.y + o.y, self.z + o.z)

    def __sub__(self, o: 'Vec3') -> 'Vec3':
        return Vec3(self.x - o.x, self.y - o.y, self.z - o.z)

    def __mul__(self, s: float) -> 'Vec3':
        return Vec3(self.x * s, self.y * s, self.z * s)

    def dot(self, o: 'Vec3') -> float:
        return self.x * o.x + self.y * o.y + self.z * o.z

    def norm(self) -> 'Vec3':
        inv = 1.0 / math.sqrt(self.x * self.x + self.y * self.y + self.z * self.z)
        return Vec3(self.x * inv, self.y * inv, self.z * inv)


class Sphere:
    def __init__(self, c: Vec3, r: float, col: Vec3, refl: float):
        self.c = c
        self.r = r
        self.col = col
        self.refl = refl


SPHERES = [
    Sphere(Vec3(-1.2,  0.1, 4.0), 1.1, Vec3(235.0,  65.0,  60.0), 0.30),
    Sphere(Vec3( 0.8, -0.3, 3.2), 0.7, Vec3( 70.0, 150.0, 245.0), 0.40),
    Sphere(Vec3(-0.2, -0.4, 2.5), 0.4, Vec3( 80.0, 225.0, 110.0), 0.20),
]
NUM_SPHERES = len(SPHERES)
FLOOR_Y = -1.0
LIGHT = Vec3(-0.577350269, 0.707106781, -0.408248290).norm()
ZERO_VEC = Vec3(0.0, 0.0, 0.0)
UP_VEC = Vec3(0.0, 1.0, 0.0)
FLOOR_LIGHT = Vec3(225.0, 220.0, 210.0)
FLOOR_DARK = Vec3(45.0, 50.0, 60.0)


def clamp255(v: float) -> int:
    if v < 0.0:
        return 0
    if v > 255.0:
        return 255
    return int(v)


def intersect_scene(o: Vec3, d: Vec3) -> tuple[int, float, int, Vec3, Vec3]:
    best_t = 1e9
    best_obj = -1

    for i in range(NUM_SPHERES):
        sp = SPHERES[i]
        oc = o - sp.c
        b = oc.dot(d)
        c = oc.dot(oc) - sp.r * sp.r
        disc = b * b - c
        if disc > 0.0:
            t = -b - math.sqrt(disc)
            if t > 0.008 and t < best_t:
                best_t = t
                best_obj = i

    if d.y < -0.004:
        t_fl = (FLOOR_Y - o.y) / d.y
        if t_fl > 0.008 and t_fl < best_t and t_fl < 30.0:
            best_t = t_fl
            best_obj = 99

    if best_obj == -1:
        return 0, best_t, -1, ZERO_VEC, ZERO_VEC

    p = o + d * best_t
    if best_obj == 99:
        return 1, best_t, 99, p, UP_VEC

    sp = SPHERES[best_obj]
    n = (p - sp.c) * (1.0 / sp.r)
    return 1, best_t, best_obj, p, n


def in_shadow(p: Vec3) -> int:
    for i in range(NUM_SPHERES):
        sp = SPHERES[i]
        oc = p - sp.c
        b = oc.dot(LIGHT)
        if b < 0.0:
            c = oc.dot(oc) - sp.r * sp.r
            disc = b * b - c
            if disc > 0.0:
                if -b - math.sqrt(disc) > 0.008:
                    return 1
    return 0


def sky_color(dy: float) -> tuple[int, int, int]:
    t = dy + 0.5
    if t < 0.0:
        t = 0.0
    if t > 1.0:
        t = 1.0
    return int(200.0 - 140.0 * t), int(220.0 - 95.0 * t), int(245.0 - 25.0 * t)


def trace_ray(o: Vec3, d: Vec3, depth: int) -> tuple[int, int, int]:
    hit, t, obj, p, n = intersect_scene(o, d)
    if hit == 0:
        sr, sg, sb = sky_color(d.y)
        return sr, sg, sb

    if obj == 99:
        tx = math.floor(p.x)
        tz = math.floor(p.z)
        if ((tx + tz) & 1) == 0:
            col = FLOOR_LIGHT
        else:
            col = FLOOR_DARK
        refl = 0.30
    else:
        sp = SPHERES[obj]
        col = sp.col
        refl = sp.refl

    p_off = p + n * 0.03125
    ambient = 0.16
    diff = 0.0
    spec = 0.0
    if in_shadow(p_off) == 0:
        ndotl = n.dot(LIGHT)
        if ndotl > 0.0:
            diff = ndotl * 0.83
            h = (LIGHT - d).norm()
            ndoth = n.dot(h)
            if ndoth > 0.0:
                p2 = ndoth * ndoth
                p4 = p2 * p2
                p8 = p4 * p4
                spec = (p8 * p8) * 210.0

    lit = ambient + diff
    lr = clamp255(col.x * lit + spec)
    lg = clamp255(col.y * lit + spec)
    lb = clamp255(col.z * lit + spec)

    if depth > 0 and refl > 0.0:
        dn = d.dot(n)
        rdir = d - n * (2.0 * dn)
        rr, rg, rb = trace_ray(p_off, rdir, depth - 1)
        inv = 1.0 - refl
        fr = clamp255(float(lr) * inv + float(rr) * refl)
        fg = clamp255(float(lg) * inv + float(rg) * refl)
        fb = clamp255(float(lb) * inv + float(rb) * refl)
        return fr, fg, fb
    return lr, lg, lb


W = 320
H = 200
CAM = Vec3(0.0, 0.2, -0.5)
checksum = 0
for py in range(H):
    vy = float(H - 2 * py) / float(H)
    for px in range(W):
        vx = (float(2 * px - W) / float(W)) * 1.6
        d = Vec3(vx, vy, 1.5).norm()
        r, g, b = trace_ray(CAM, d, 1)
        checksum = (checksum + r * 3 + g * 5 + b * 7) & 0x7FFFFFFF

print("OOP f64 320x200 raytracer checksum:", checksum)
