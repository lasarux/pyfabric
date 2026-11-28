# Differential correctness test: import math, class Vec3/Sphere, dunders, multi-return & tuple unpack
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

    def __neg__(self) -> 'Vec3':
        return Vec3(-self.x, -self.y, -self.z)

    def dot(self, o: 'Vec3') -> float:
        return self.x * o.x + self.y * o.y + self.z * o.z

    def norm(self) -> 'Vec3':
        inv = 1.0 / math.sqrt(self.dot(self))
        return Vec3(self.x * inv, self.y * inv, self.z * inv)


class Sphere:
    def __init__(self, c: Vec3, r: float):
        self.c = c
        self.r = r


def stats(v: Vec3) -> tuple[float, int, Vec3]:
    return v.dot(v), math.floor(-v.y - 0.3), v * 2.0


SPHERES = [Sphere(Vec3(1.0, 2.0, 3.0), 0.5), Sphere(Vec3(-4.0, 5.0, 0.0), 1.5)]
a = Vec3(3.0, 4.0, 0.0)
b = Vec3(1.0, 2.0, 3.0)
c = a + b * 2.0 - Vec3(0.5, 0.5, 0.5)
d = -a
a, b = b, a
d2, fl, dbl = stats(a)
sp = SPHERES[1]
print(int(c.x * 10.0), int(c.y * 10.0), int(c.z * 10.0))
print(int(d.x), int(d2), fl, int(dbl.z))
print(int(math.fabs(-7.5) * 10.0), math.floor(3.9), math.floor(-3.1))
print(int(sp.c.x), int(sp.r * 10.0), int(b.norm().x * 100.0))
