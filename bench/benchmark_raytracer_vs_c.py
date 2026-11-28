#!/usr/bin/env python3
"""
Apples-to-Apples 3D Raytracer Benchmark (320x200, 3 spheres, checkered floor,
hard shadows, Blinn-Phong specular, 1-bounce reflections — pure compute, no file I/O).

Compares ALL 3 algorithmic styles across PyFabric, Apple Clang -O3, and CPython 3.15:
  1. Idiomatic OOP Python (class Vec3 + Sphere + f64 + math.sqrt + multi-value returns)
  2. Flat f64 + FMA (scalar double registers, zero object allocations)
  3. Fixed-Point Q12 (integer-only math + integer isqrt)

Methodology: 2 warmup + 9 interleaved runs, reporting median in-process execution time.
"""
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PF = os.path.join(ROOT, "pyfabric")
WARMUP = 2
RUNS = 9


def find_clang():
    xc_c = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang"
    xc_cxx = xc_c + "++"
    sdk = "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    cc = xc_c if os.path.exists(xc_c) else (shutil.which("clang") or "cc")
    cxx = xc_cxx if os.path.exists(xc_cxx) else (shutil.which("clang++") or "c++")
    sdk_flags = ["-isysroot", sdk] if os.path.exists(sdk) else []
    return cc, cxx, sdk_flags


FLAT_F64_PY = r'''
import math

SP_X   = [-1.2,  0.8, -0.2]
SP_Y   = [ 0.1, -0.3, -0.4]
SP_Z   = [ 4.0,  3.2,  2.5]
SP_R   = [ 1.1,  0.7,  0.4]
SP_CR  = [235.0,  70.0,  80.0]
SP_CG  = [ 65.0, 150.0, 225.0]
SP_CB  = [ 60.0, 245.0, 110.0]
SP_REF = [ 0.30,  0.40,  0.20]
NUM_SPHERES = 3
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
        return clamp255(float(lr) * inv + float(rr) * refl), clamp255(float(lg) * inv + float(rg) * refl), clamp255(float(lb) * inv + float(rb) * refl)
    return lr, lg, lb

W = 320
H = 200
checksum = 0
for py in range(H):
    vy = float(H - 2 * py) / float(H)
    for px in range(W):
        vx = (float(2 * px - W) / float(W)) * 1.6
        vz = 1.5
        inv = 1.0 / math.sqrt(vx * vx + vy * vy + vz * vz)
        r, g, b = trace_ray(0.0, 0.2, -0.5, vx * inv, vy * inv, vz * inv, 1)
        checksum = (checksum + r * 3 + g * 5 + b * 7) & 0x7FFFFFFF
print("Flat f64 checksum:", checksum)
'''

Q12_PY = r'''
SCALE = 4096
HALF = 2048
INF_T = 1000000000
NUM_SPHERES = 3
SP_X   = [-4915,   3276,   -819]
SP_Y   = [  409,  -1228,  -1638]
SP_Z   = [16384,  13107,  10240]
SP_R   = [ 4505,   2867,   1638]
SP_CR  = [  235,     70,     80]
SP_CG  = [   65,    150,    225]
SP_CB  = [   60,    245,    110]
SP_REF = [ 1228,   1638,    819]
FLOOR_Y = -4096
LIGHT_X = -2364
LIGHT_Y = 2896
LIGHT_Z = -1672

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
        return 0
    if v > 255:
        return 255
    return v

def intersect_scene(ox, oy, oz, dx, dy, dz):
    best_t = INF_T
    best_obj = -1
    for i in range(NUM_SPHERES):
        ocx = ox - SP_X[i]
        ocy = oy - SP_Y[i]
        ocz = oz - SP_Z[i]
        b = (ocx * dx + ocy * dy + ocz * dz) // SCALE
        r = SP_R[i]
        c = (ocx * ocx + ocy * ocy + ocz * ocz) // SCALE - (r * r) // SCALE
        disc = (b * b) // SCALE - c
        if disc > 0:
            t = -b - isqrt(disc * SCALE)
            if t > 32 and t < best_t:
                best_t = t
                best_obj = i
    if dy < -16:
        t_fl = ((FLOOR_Y - oy) * SCALE) // dy
        if t_fl > 32 and t_fl < best_t and t_fl < 120000:
            best_t = t_fl
            best_obj = 99
    if best_obj == -1:
        return 0, -1, 0, 0, 0, 0, 0, 0
    px = ox + (dx * best_t) // SCALE
    py = oy + (dy * best_t) // SCALE
    pz = oz + (dz * best_t) // SCALE
    if best_obj == 99:
        return 1, 99, px, py, pz, 0, SCALE, 0
    r = SP_R[best_obj]
    return 1, best_obj, px, py, pz, ((px - SP_X[best_obj]) * SCALE) // r, ((py - SP_Y[best_obj]) * SCALE) // r, ((pz - SP_Z[best_obj]) * SCALE) // r

def in_shadow(px, py, pz):
    for i in range(NUM_SPHERES):
        ocx = px - SP_X[i]
        ocy = py - SP_Y[i]
        ocz = pz - SP_Z[i]
        b = (ocx * LIGHT_X + ocy * LIGHT_Y + ocz * LIGHT_Z) // SCALE
        if b < 0:
            r = SP_R[i]
            c = (ocx * ocx + ocy * ocy + ocz * ocz) // SCALE - (r * r) // SCALE
            disc = (b * b) // SCALE - c
            if disc > 0:
                if -b - isqrt(disc * SCALE) > 32:
                    return 1
    return 0

def trace_ray(ox, oy, oz, dx, dy, dz, depth):
    hit, obj, px, py, pz, nx, ny, nz = intersect_scene(ox, oy, oz, dx, dy, dz)
    if hit == 0:
        t = dy + HALF
        if t < 0:
            t = 0
        if t > SCALE:
            t = SCALE
        return 200 - (140 * t) // SCALE, 220 - (95 * t) // SCALE, 245 - (25 * t) // SCALE
    if obj == 99:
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
        refl = 1228
    else:
        br = SP_CR[obj]
        bg = SP_CG[obj]
        bb = SP_CB[obj]
        refl = SP_REF[obj]
    diff = 0
    spec = 0
    if in_shadow(px + (nx >> 5), py + (ny >> 5), pz + (nz >> 5)) == 0:
        ndotl = (nx * LIGHT_X + ny * LIGHT_Y + nz * LIGHT_Z) // SCALE
        if ndotl > 0:
            diff = (ndotl * 3400) // SCALE
            hx = LIGHT_X - dx
            hy = LIGHT_Y - dy
            hz = LIGHT_Z - dz
            hlen = isqrt(hx * hx + hy * hy + hz * hz)
            if hlen > 0:
                ndoth = (nx * hx + ny * hy + nz * hz) // hlen
                if ndoth > 0:
                    p2 = (ndoth * ndoth) // SCALE
                    p4 = (p2 * p2) // SCALE
                    p8 = (p4 * p4) // SCALE
                    p16 = (p8 * p8) // SCALE
                    spec = (p16 * 210) // SCALE
    lit = 650 + diff
    lr = clamp255((br * lit) // SCALE + spec)
    lg = clamp255((bg * lit) // SCALE + spec)
    lb = clamp255((bb * lit) // SCALE + spec)
    if depth > 0 and refl > 0:
        dn = (dx * nx + dy * ny + dz * nz) // SCALE
        rx = dx - 2 * ((dn * nx) // SCALE)
        ry = dy - 2 * ((dn * ny) // SCALE)
        rz = dz - 2 * ((dn * nz) // SCALE)
        rr, rg, rb = trace_ray(px + (nx >> 5), py + (ny >> 5), pz + (nz >> 5), rx, ry, rz, depth - 1)
        inv = SCALE - refl
        return clamp255((lr * inv + rr * refl) // SCALE), clamp255((lg * inv + rg * refl) // SCALE), clamp255((lb * inv + rb * refl) // SCALE)
    return lr, lg, lb

W = 320
H = 200
checksum = 0
for py in range(H):
    vy = ((H - 2 * py) * SCALE) // H
    for px in range(W):
        vx = ((2 * px - W) * 6554) // W
        vz = 6144
        dlen = isqrt(vx * vx + vy * vy + vz * vz)
        r, g, b = trace_ray(0, 819, -2048, (vx * SCALE) // dlen, (vy * SCALE) // dlen, (vz * SCALE) // dlen, 1)
        checksum = (checksum + r * 3 + g * 5 + b * 7) & 0x7FFFFFFF
print("Q12 checksum:", checksum)
'''

C_F64_SRC = r'''
#include <stdio.h>
#include <stdint.h>
#include <math.h>
#include <time.h>

static const double SP_X[3]   = {-1.2,  0.8, -0.2};
static const double SP_Y[3]   = { 0.1, -0.3, -0.4};
static const double SP_Z[3]   = { 4.0,  3.2,  2.5};
static const double SP_R[3]   = { 1.1,  0.7,  0.4};
static const double SP_CR[3]  = {235.0,  70.0,  80.0};
static const double SP_CG[3]  = { 65.0, 150.0, 225.0};
static const double SP_CB[3]  = { 60.0, 245.0, 110.0};
static const double SP_REF[3] = { 0.30,  0.40,  0.20};
static double LX, LY, LZ;

static inline int clamp255(double v) {
    if (v < 0.0) return 0;
    if (v > 255.0) return 255;
    return (int)v;
}

static int in_shadow(double px, double py, double pz) {
    for (int i = 0; i < 3; i++) {
        double ocx = px - SP_X[i], ocy = py - SP_Y[i], ocz = pz - SP_Z[i];
        double b = ocx * LX + ocy * LY + ocz * LZ;
        if (b < 0.0) {
            double r = SP_R[i];
            double c = ocx * ocx + ocy * ocy + ocz * ocz - r * r;
            double disc = b * b - c;
            if (disc > 0.0 && -b - sqrt(disc) > 0.008) return 1;
        }
    }
    return 0;
}

static void trace_ray(double ox, double oy, double oz, double dx, double dy, double dz, int depth, int *or_, int *og, int *ob) {
    double best_t = 1e9;
    int best_obj = -1;
    for (int i = 0; i < 3; i++) {
        double ocx = ox - SP_X[i], ocy = oy - SP_Y[i], ocz = oz - SP_Z[i];
        double b = ocx * dx + ocy * dy + ocz * dz;
        double r = SP_R[i];
        double c = ocx * ocx + ocy * ocy + ocz * ocz - r * r;
        double disc = b * b - c;
        if (disc > 0.0) {
            double t = -b - sqrt(disc);
            if (t > 0.008 && t < best_t) { best_t = t; best_obj = i; }
        }
    }
    if (dy < -0.004) {
        double t_fl = (-1.0 - oy) / dy;
        if (t_fl > 0.008 && t_fl < best_t && t_fl < 30.0) { best_t = t_fl; best_obj = 99; }
    }
    if (best_obj == -1) {
        double t = dy + 0.5;
        if (t < 0.0) t = 0.0;
        if (t > 1.0) t = 1.0;
        *or_ = (int)(200.0 - 140.0 * t);
        *og  = (int)(220.0 -  95.0 * t);
        *ob  = (int)(245.0 -  25.0 * t);
        return;
    }
    double px = ox + dx * best_t, py = oy + dy * best_t, pz = oz + dz * best_t;
    double nx, ny, nz, br, bg, bb, refl;
    if (best_obj == 99) {
        nx = 0.0; ny = 1.0; nz = 0.0;
        int64_t tx = (int64_t)floor(px), tz = (int64_t)floor(pz);
        if (((tx + tz) & 1) == 0) { br = 225.0; bg = 220.0; bb = 210.0; }
        else { br = 45.0; bg = 50.0; bb = 60.0; }
        refl = 0.30;
    } else {
        double inv_r = 1.0 / SP_R[best_obj];
        nx = (px - SP_X[best_obj]) * inv_r;
        ny = (py - SP_Y[best_obj]) * inv_r;
        nz = (pz - SP_Z[best_obj]) * inv_r;
        br = SP_CR[best_obj]; bg = SP_CG[best_obj]; bb = SP_CB[best_obj];
        refl = SP_REF[best_obj];
    }
    double pox = px + nx * 0.03125, poy = py + ny * 0.03125, poz = pz + nz * 0.03125;
    double diff = 0.0, spec = 0.0;
    if (!in_shadow(pox, poy, poz)) {
        double ndotl = nx * LX + ny * LY + nz * LZ;
        if (ndotl > 0.0) {
            diff = ndotl * 0.83;
            double hx = LX - dx, hy = LY - dy, hz = LZ - dz;
            double hinv = 1.0 / sqrt(hx * hx + hy * hy + hz * hz);
            double ndoth = (nx * hx + ny * hy + nz * hz) * hinv;
            if (ndoth > 0.0) {
                double p2 = ndoth * ndoth, p4 = p2 * p2, p8 = p4 * p4;
                spec = (p8 * p8) * 210.0;
            }
        }
    }
    double lit = 0.16 + diff;
    int lr = clamp255(br * lit + spec), lg = clamp255(bg * lit + spec), lb = clamp255(bb * lit + spec);
    if (depth > 0 && refl > 0.0) {
        double dn2 = 2.0 * (dx * nx + dy * ny + dz * nz);
        int rr, rg, rb;
        trace_ray(pox, poy, poz, dx - dn2 * nx, dy - dn2 * ny, dz - dn2 * nz, depth - 1, &rr, &rg, &rb);
        double inv = 1.0 - refl;
        *or_ = clamp255(lr * inv + rr * refl);
        *og  = clamp255(lg * inv + rg * refl);
        *ob  = clamp255(lb * inv + rb * refl);
        return;
    }
    *or_ = lr; *og = lg; *ob = lb;
}

int main(void) {
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    double llen = sqrt(0.577350269*0.577350269 + 0.707106781*0.707106781 + 0.408248290*0.408248290);
    LX = -0.577350269 / llen; LY = 0.707106781 / llen; LZ = -0.408248290 / llen;
    int64_t checksum = 0;
    for (int py = 0; py < 200; py++) {
        double vy = (double)(200 - 2 * py) / 200.0;
        for (int px = 0; px < 320; px++) {
            double vx = ((double)(2 * px - 320) / 320.0) * 1.6;
            double vz = 1.5;
            double inv = 1.0 / sqrt(vx * vx + vy * vy + vz * vz);
            int r, g, b;
            trace_ray(0.0, 0.2, -0.5, vx * inv, vy * inv, vz * inv, 1, &r, &g, &b);
            checksum = (checksum + r * 3 + g * 5 + b * 7) & 0x7FFFFFFF;
        }
    }
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double ms = (t1.tv_sec - t0.tv_sec) * 1e3 + (t1.tv_nsec - t0.tv_nsec) * 1e-6;
    printf("C f64 checksum: %lld | %.3f ms\n", (long long)checksum, ms);
    return 0;
}
'''

C_Q12_SRC = r'''
#include <stdio.h>
#include <stdint.h>
#include <time.h>

#define SCALE 4096LL
static const int64_t SP_X[3] = {-4915, 3276, -819}, SP_Y[3] = {409, -1228, -1638}, SP_Z[3] = {16384, 13107, 10240};
static const int64_t SP_R[3] = {4505, 2867, 1638}, SP_CR[3] = {235, 70, 80}, SP_CG[3] = {65, 150, 225}, SP_CB[3] = {60, 245, 110}, SP_REF[3] = {1228, 1638, 819};

static inline int64_t isqrt64(int64_t n) {
    if (n <= 0) return 0;
    int64_t x = n, y = (x + 1) >> 1;
    while (y < x) { x = y; y = (x + n / x) >> 1; }
    return x;
}
static inline int64_t clamp255(int64_t v) { return v < 0 ? 0 : (v > 255 ? 255 : v); }
static int in_shadow(int64_t px, int64_t py, int64_t pz) {
    for (int i = 0; i < 3; i++) {
        int64_t ocx = px - SP_X[i], ocy = py - SP_Y[i], ocz = pz - SP_Z[i];
        int64_t b = (ocx * -2364 + ocy * 2896 + ocz * -1672) >> 12;
        if (b < 0) {
            int64_t r = SP_R[i], c = ((ocx*ocx + ocy*ocy + ocz*ocz) >> 12) - ((r*r) >> 12);
            int64_t disc = ((b*b) >> 12) - c;
            if (disc > 0 && -b - isqrt64(disc * SCALE) > 32) return 1;
        }
    }
    return 0;
}
static void trace_ray(int64_t ox, int64_t oy, int64_t oz, int64_t dx, int64_t dy, int64_t dz, int depth, int64_t *or_, int64_t *og, int64_t *ob) {
    int64_t best_t = 1000000000LL; int best_obj = -1;
    for (int i = 0; i < 3; i++) {
        int64_t ocx = ox - SP_X[i], ocy = oy - SP_Y[i], ocz = oz - SP_Z[i];
        int64_t b = (ocx*dx + ocy*dy + ocz*dz) >> 12;
        int64_t r = SP_R[i], c = ((ocx*ocx + ocy*ocy + ocz*ocz) >> 12) - ((r*r) >> 12);
        int64_t disc = ((b*b) >> 12) - c;
        if (disc > 0) {
            int64_t t = -b - isqrt64(disc * SCALE);
            if (t > 32 && t < best_t) { best_t = t; best_obj = i; }
        }
    }
    if (dy < -16) {
        int64_t t_fl = ((-4096 - oy) * SCALE) / dy;
        if (t_fl > 32 && t_fl < best_t && t_fl < 120000) { best_t = t_fl; best_obj = 99; }
    }
    if (best_obj == -1) {
        int64_t t = dy + 2048; if (t < 0) t = 0; if (t > SCALE) t = SCALE;
        *or_ = 200 - (140 * t) / SCALE; *og = 220 - (95 * t) / SCALE; *ob = 245 - (25 * t) / SCALE; return;
    }
    int64_t px = ox + ((dx * best_t) >> 12), py = oy + ((dy * best_t) >> 12), pz = oz + ((dz * best_t) >> 12);
    int64_t nx, ny, nz, br, bg, bb, refl;
    if (best_obj == 99) {
        nx = 0; ny = SCALE; nz = 0;
        if ((((px >> 12) + (pz >> 12)) & 1) == 0) { br = 225; bg = 220; bb = 210; }
        else { br = 45; bg = 50; bb = 60; }
        refl = 1228;
    } else {
        int64_t r = SP_R[best_obj];
        nx = ((px - SP_X[best_obj]) * SCALE) / r; ny = ((py - SP_Y[best_obj]) * SCALE) / r; nz = ((pz - SP_Z[best_obj]) * SCALE) / r;
        br = SP_CR[best_obj]; bg = SP_CG[best_obj]; bb = SP_CB[best_obj]; refl = SP_REF[best_obj];
    }
    int64_t diff = 0, spec = 0;
    if (!in_shadow(px + (nx >> 5), py + (ny >> 5), pz + (nz >> 5))) {
        int64_t ndotl = (nx * -2364 + ny * 2896 + nz * -1672) >> 12;
        if (ndotl > 0) {
            diff = (ndotl * 3400) >> 12;
            int64_t hx = -2364 - dx, hy = 2896 - dy, hz = -1672 - dz;
            int64_t hlen = isqrt64(hx*hx + hy*hy + hz*hz);
            if (hlen > 0) {
                int64_t ndoth = (nx*hx + ny*hy + nz*hz) / hlen;
                if (ndoth > 0) {
                    int64_t p2 = (ndoth*ndoth)>>12, p4 = (p2*p2)>>12, p8 = (p4*p4)>>12, p16 = (p8*p8)>>12;
                    spec = (p16 * 210) >> 12;
                }
            }
        }
    }
    int64_t lit = 650 + diff;
    int64_t lr = clamp255(((br * lit) >> 12) + spec), lg = clamp255(((bg * lit) >> 12) + spec), lb = clamp255(((bb * lit) >> 12) + spec);
    if (depth > 0 && refl > 0) {
        int64_t dn = (dx*nx + dy*ny + dz*nz) >> 12;
        int64_t rr, rg, rb;
        trace_ray(px + (nx >> 5), py + (ny >> 5), pz + (nz >> 5), dx - 2*((dn*nx)>>12), dy - 2*((dn*ny)>>12), dz - 2*((dn*nz)>>12), depth - 1, &rr, &rg, &rb);
        int64_t inv = SCALE - refl;
        *or_ = clamp255((lr*inv + rr*refl) >> 12); *og = clamp255((lg*inv + rg*refl) >> 12); *ob = clamp255((lb*inv + rb*refl) >> 12);
        return;
    }
    *or_ = lr; *og = lg; *ob = lb;
}
int main(void) {
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    int64_t checksum = 0;
    for (int py = 0; py < 200; py++) {
        int64_t vy = ((200 - 2 * py) * SCALE) / 200;
        for (int px = 0; px < 320; px++) {
            int64_t vx = ((2 * px - 320) * 6554) / 320, vz = 6144;
            int64_t dlen = isqrt64(vx*vx + vy*vy + vz*vz);
            int64_t r, g, b;
            trace_ray(0, 819, -2048, (vx*SCALE)/dlen, (vy*SCALE)/dlen, (vz*SCALE)/dlen, 1, &r, &g, &b);
            checksum = (checksum + r * 3 + g * 5 + b * 7) & 0x7FFFFFFF;
        }
    }
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double ms = (t1.tv_sec - t0.tv_sec) * 1e3 + (t1.tv_nsec - t0.tv_nsec) * 1e-6;
    printf("C Q12 checksum: %lld | %.3f ms\n", (long long)checksum, ms);
    return 0;
}
'''


def run_pf(path):
    out = subprocess.check_output([PF, "--stats", path], text=True)
    m_c = re.search(r"Compile time\s*:\s*(\d+)\s*us", out)
    m_r = re.search(r"Execute time\s*:\s*(\d+)\s*us", out)
    return int(m_c.group(1)) / 1000.0, int(m_r.group(1)) / 1000.0


def run_c_exe(exe):
    out = subprocess.check_output([exe], text=True)
    m = re.search(r"\|\s*([0-9.]+)\s*ms", out)
    return float(m.group(1))


def run_py(path):
    t0 = time.perf_counter()
    subprocess.run([sys.executable, path], stdout=subprocess.DEVNULL, check=True)
    return (time.perf_counter() - t0) * 1000.0


def main():
    cc, _, sdk_flags = find_clang()
    with tempfile.TemporaryDirectory() as tmp:
        oop_py = os.path.join(ROOT, "examples/raytracer_oop.py")
        flat_py = os.path.join(tmp, "rt_flat_f64.py")
        q12_py = os.path.join(tmp, "rt_q12.py")
        c_f64 = os.path.join(tmp, "rt_f64.c")
        c_q12 = os.path.join(tmp, "rt_q12.c")
        e_f64 = os.path.join(tmp, "rt_f64")
        e_q12 = os.path.join(tmp, "rt_q12")
        for p, s in [(flat_py, FLAT_F64_PY), (q12_py, Q12_PY), (c_f64, C_F64_SRC), (c_q12, C_Q12_SRC)]:
            with open(p, "w") as f:
                f.write(s)

        t0 = time.perf_counter()
        subprocess.run([cc, "-O3", *sdk_flags, c_f64, "-lm", "-o", e_f64], check=True)
        c_f64_comp = (time.perf_counter() - t0) * 1000.0
        t0 = time.perf_counter()
        subprocess.run([cc, "-O3", *sdk_flags, c_q12, "-o", e_q12], check=True)
        c_q12_comp = (time.perf_counter() - t0) * 1000.0

        # Interleaved warmup + measured runs across all native engines
        pf_oop, pf_f64, pf_q12, cf64, cq12 = [], [], [], [], []
        pf_oop_c, pf_f64_c, pf_q12_c = [], [], []
        for it in range(WARMUP + RUNS):
            c1, r1 = run_pf(oop_py)
            c2, r2 = run_pf(flat_py)
            c3, r3 = run_pf(q12_py)
            rc1 = run_c_exe(e_f64)
            rc2 = run_c_exe(e_q12)
            if it >= WARMUP:
                pf_oop.append(r1); pf_oop_c.append(c1)
                pf_f64.append(r2); pf_f64_c.append(c2)
                pf_q12.append(r3); pf_q12_c.append(c3)
                cf64.append(rc1); cq12.append(rc2)

        # CPython 3.15 (3 runs, median)
        py_oop = statistics.median([run_py(oop_py) for _ in range(3)])
        py_f64 = statistics.median([run_py(flat_py) for _ in range(3)])
        py_q12 = statistics.median([run_py(q12_py) for _ in range(3)])

        m_oop, m_f64, m_q12 = statistics.median(pf_oop), statistics.median(pf_f64), statistics.median(pf_q12)
        mc_f64, mc_q12 = statistics.median(cf64), statistics.median(cq12)

        print("\n=== 320x200 3D Raytracer Matrix (Interleaved Median of 9 Runs) ===")
        print(f"{'Implementation':<28} | {'PyFabric':>10} | {'C -O3':>9} | {'CPython':>10} | {'PF vs C -O3':>11} | {'PF vs CPython':>13}")
        print("-" * 96)
        print(f"{'1. Idiomatic OOP Vec3 (f64)':<28} | {m_oop:7.2f} ms | {'(n/a)':>9} | {py_oop:7.1f} ms | {'(vs C f64 '+f'{m_oop/mc_f64:.2f}x)':>11} | {py_oop/m_oop:10.1f}x faster")
        print(f"{'2. Flat f64 + FMA':<28} | {m_f64:7.2f} ms | {mc_f64:6.2f} ms | {py_f64:7.1f} ms | {m_f64/mc_f64:10.2f}x | {py_f64/m_f64:10.1f}x faster")
        print(f"{'3. Fixed-Point Q12 (int)':<28} | {m_q12:7.2f} ms | {mc_q12:6.2f} ms | {py_q12:7.1f} ms | {m_q12/mc_q12:10.2f}x | {py_q12/m_q12:10.1f}x faster")
        print("-" * 96)
        print(f"Compile time: PyFabric OOP={statistics.median(pf_oop_c)*1000:.0f} us, Flat f64={statistics.median(pf_f64_c)*1000:.0f} us, Q12={statistics.median(pf_q12_c)*1000:.0f} us | C -O3 f64={c_f64_comp:.1f} ms, Q12={c_q12_comp:.1f} ms")


if __name__ == "__main__":
    main()
