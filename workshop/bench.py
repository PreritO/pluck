"""Runs one script of Claude's in Blender, pictures what it made beside the photo, and packs it up for the phone.

    bench.py <job folder>
    bench.py <job folder> zoom <left> <top> <right> <bottom>

The folder holds script.py, job.json, photo.png and perhaps cutout.png (just the object, on a clear background, same frame).
It gets back sheet.jpg and report.json, then craft.bin for the phone (see `Craft.swift`), or failed.txt.

The script is untrusted: whoever made the photo or the page could have talked Claude into anything. So this whole program only
ever runs inside `bench.sb`, which has no network, no other programs, and nowhere to write but the job folder.
"""

import json
import math
import os
import struct
import sys
import time
import traceback
import warnings

import bpy  # First: the next two are inside it.
import bmesh
import numpy as np
from mathutils import Matrix, Vector

warnings.filterwarnings("ignore", category=DeprecationWarning)
JOB = sys.argv[1]
START = time.time()
MOST_TRIANGLES = 220_000
CELL = 560


# ---------------------------------------------------------------- pictures


def load(path):
    """Rows from the top, 0 to 1, as they are in the file."""
    i = bpy.data.images.load(path)
    i.colorspace_settings.name = "Non-Color"
    a = np.empty(i.size[0] * i.size[1] * 4, np.float32)
    i.pixels.foreach_get(a)
    a = a.reshape(i.size[1], i.size[0], 4)[::-1].copy()
    bpy.data.images.remove(i)
    return a


def image(name, a, data=False):
    a = np.asarray(a, np.float32)
    if a.ndim == 2:
        a = np.repeat(a[..., None], 3, 2)
    if a.shape[2] == 3:
        a = np.concatenate([a, np.ones(a.shape[:2] + (1,), np.float32)], 2)
    i = bpy.data.images.new(name, a.shape[1], a.shape[0], alpha=True)
    i.colorspace_settings.name = "Non-Color" if data else "sRGB"
    i.pixels.foreach_set(a[::-1].ravel())
    i.update()
    i.pack()
    return i


def save(a, path, quality=88):
    i = image("out", a, data=True)
    i.filepath_raw, i.file_format = path, "JPEG"
    i.save(quality=quality)
    bpy.data.images.remove(i)


def sample(a, x, y):
    """The picture between its pixels."""
    h, w = a.shape[:2]
    x, y = np.clip(x, 0, w - 1.001), np.clip(y, 0, h - 1.001)
    i, j = x.astype(int), y.astype(int)
    u, v = (x - i)[..., None], (y - j)[..., None]
    return (a[j, i] * (1 - u) + a[j, i + 1] * u) * (1 - v) + (a[j + 1, i] * (1 - u) + a[j + 1, i + 1] * u) * v


def resized(a, w, h):
    while a.shape[0] >= 2 * h and a.shape[1] >= 2 * w:
        a = a[: a.shape[0] // 2 * 2, : a.shape[1] // 2 * 2]
        a = (a[::2, ::2] + a[1::2, ::2] + a[::2, 1::2] + a[1::2, 1::2]) / 4
    y, x = np.mgrid[0:h, 0:w]
    return sample(a, (x + 0.5) * a.shape[1] / w - 0.5, (y + 0.5) * a.shape[0] / h - 0.5)


def blurred(a, r):
    """A soft average over about r pixels."""
    r = max(int(r), 1)
    for axis in (0, 1):
        for _ in range(2):
            pad = [(0, 0)] * a.ndim
            pad[axis] = (r + 1, r)
            c = np.cumsum(np.pad(a, pad, mode="reflect" if a.shape[axis] > r + 1 else "edge"), axis, dtype=np.float64)
            hi, lo = [slice(None)] * a.ndim, [slice(None)] * a.ndim
            hi[axis], lo[axis] = slice(2 * r + 1, None), slice(None, -2 * r - 1)
            a = (c[tuple(hi)] - c[tuple(lo)]) / (2 * r + 1)
    return a.astype(np.float32)


class Talk(Exception):
    """The script only worked something out."""


class Job:
    about = json.load(open(JOB + "/job.json"))
    photo = load(JOB + "/photo.png")
    cutout = load(JOB + "/cutout.png") if os.path.exists(JOB + "/cutout.png") else None
    view = {"yaw": 30.0, "pitch": 12.0, "lens": 60.0}
    closer = []
    notes = []
    said = ""


def rectified(corners, side=1024):
    """A flat, four-cornered bit of the photo, seen straight on. Corners in thousandths, from its top left, clockwise."""
    h, w = Job.photo.shape[:2]
    p = np.array(corners, float).reshape(4, 2) / 1000 * [w, h]
    across = (np.linalg.norm(p[1] - p[0]) + np.linalg.norm(p[2] - p[3])) / 2
    down = (np.linalg.norm(p[3] - p[0]) + np.linalg.norm(p[2] - p[1])) / 2
    if min(across, down) < 4:
        raise ValueError("that part of the photo is too small to use")
    k = min(side / max(across, down), 3)
    n, m = max(int(across * k), 8), max(int(down * k), 8)
    a, b = [], []
    for (u, v), (x, y) in zip([(0, 0), (1, 0), (1, 1), (0, 1)], p):
        a += [[u, v, 1, 0, 0, 0, -u * x, -v * x], [0, 0, 0, u, v, 1, -u * y, -v * y]]
        b += [x, y]
    q = np.append(np.linalg.solve(np.array(a), np.array(b)), 1).reshape(3, 3)
    v, u = np.mgrid[0:m, 0:n]
    at = np.stack([(u + 0.5) / n, (v + 0.5) / m, np.ones_like(u, float)], -1) @ q.T
    return sample(Job.photo, at[..., 0] / at[..., 2] - 0.5, at[..., 1] / at[..., 2] - 0.5)[..., :3], across / down


def seamless(a, edge=0.25):
    """Evens out the light, then fades each edge into the opposite one so that it repeats without a seam."""
    soft = blurred(a, min(a.shape[:2]) / 5)
    a = np.clip(a / (soft + 0.02) * (soft.mean((0, 1)) + 0.02), 0, 1)
    for _ in range(2):
        n = max(int(len(a) * edge), 1)
        t = np.linspace(0, 1, n)[:, None, None]
        t = t * t * (3 - 2 * t)
        a = np.concatenate([a[-n:] * (1 - t) + a[:n] * t, a[n:-n]], 0).transpose(1, 0, 2)
    return a.astype(np.float32)


# ---------------------------------------------------------------- materials


def rgb(c):
    """'#8a5a33' or numbers 0 to 1, as they'd look on a screen, to the linear light Blender works in."""
    if isinstance(c, str):
        c = c.lstrip("#")
        c = [int(c[i : i + 2], 16) / 255 for i in (0, 2, 4)]
    c = [float(x) for x in c[:3]]
    return [x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in c] + [1.0]


class Nodes:
    """Short words for wiring up a material."""

    def __init__(self, name):
        self.m = bpy.data.materials.new(name)
        self.m.use_nodes = True
        self.tree = self.m.node_tree
        self.main = next(n for n in self.tree.nodes if n.type == "BSDF_PRINCIPLED")

    def add(self, kind, _in=None, **set):
        n = self.tree.nodes.new("ShaderNode" + kind)
        for k, v in set.items():
            setattr(n, k, v)
        for k, v in (_in or {}).items():
            self.put(n.inputs[k], v)
        return n

    def put(self, socket, v):
        if isinstance(v, bpy.types.NodeSocket):
            self.tree.links.new(v, socket)
        elif isinstance(v, bpy.types.Node):
            self.tree.links.new(v.outputs[0], socket)
        else:
            socket.default_value = v

    def set(self, name, v):
        self.put(self.main.inputs[name], v)

    def metres(self, sx=1.0, sy=1.0):
        uv = self.add("UVMap", uv_map="metres")
        return self.add("Mapping", {"Vector": uv, "Scale": (sx, sy, 1)}).outputs[0]

    def noise(self, at, scale, detail=4.0, rough=0.55, warp=0.0):
        return self.add("TexNoise", {"Vector": at, "Scale": scale, "Detail": detail, "Roughness": rough, "Distortion": warp}).outputs[0]

    def ramp(self, value, *stops):
        r = self.add("ValToRGB", {"Fac": value})
        e = r.color_ramp.elements
        while len(e) < len(stops):
            e.new(0.5)
        for i, (at, c) in enumerate(stops):
            e[i].position, e[i].color = at, c
        return r.outputs[0]

    def span(self, value, low, high):
        return self.add("MapRange", {"Value": value, "To Min": low, "To Max": high}).outputs[0]

    def bump(self, height, deep, strength=1.0):
        self.set("Normal", self.add("Bump", {"Height": height, "Distance": deep, "Strength": strength}))


def shade(c, k):
    return [min(x * k, 1) for x in c[:3]] + [1.0]


def material(name, color="#888888", kind="paint", roughness=None, metallic=None, dark=None, scale=1.0, opacity=1.0, glow=0.0):
    """A ready-made surface. `kind`: paint, wood, fabric, leather, metal, brushed, plastic, ceramic, stone, marble, glass, paper, rubber."""
    n, c = Nodes(name), rgb(color)
    usual = {"paint": 0.45, "wood": 0.42, "fabric": 0.95, "leather": 0.42, "metal": 0.25, "brushed": 0.35, "plastic": 0.35, "ceramic": 0.15,
             "stone": 0.8, "marble": 0.2, "glass": 0.05, "paper": 0.9, "rubber": 0.85}
    if kind not in usual:
        raise ValueError(f"kind has to be one of {', '.join(usual)}")
    r = usual[kind] if roughness is None else roughness
    n.set("Base Color", c)
    n.set("Roughness", r)
    n.set("Metallic", (1.0 if kind in ("metal", "brushed") else 0.0) if metallic is None else metallic)
    if kind == "wood":
        d = rgb(dark) if dark else shade(c, 0.45)
        at = n.metres(1.2 / scale, 26 / scale)
        broad = n.noise(at, 1.6, 6, 0.6, 0.6)
        fine = n.noise(n.metres(6 / scale, 420 / scale), 1.0, 3, 0.6)
        both = n.add("Mix", {"Factor": 0.35, "A": broad, "B": fine}, data_type="FLOAT").outputs[0]
        n.set("Base Color", n.ramp(both, (0.3, d), (0.5, shade(c, 0.86)), (0.7, shade(c, 1.12))))
        n.set("Roughness", n.span(fine, r + 0.1, r - 0.08))
        n.bump(fine, 0.0004)
    elif kind == "fabric":
        at = n.metres()
        a = n.add("TexWave", {"Vector": at, "Scale": 260 / scale, "Distortion": 1.2, "Detail Scale": 3.0}, bands_direction="X").outputs[1]
        b = n.add("TexWave", {"Vector": at, "Scale": 260 / scale, "Distortion": 1.2, "Detail Scale": 3.0}, bands_direction="Y").outputs[1]
        weave = n.add("Math", {0: a, 1: b}, operation="MAXIMUM").outputs[0]
        patchy = n.noise(at, 9 / scale, 5)
        n.set("Base Color", n.add("Mix", {6: n.ramp(weave, (0.1, shade(c, 0.7)), (0.9, shade(c, 1.08))), 7: n.ramp(patchy, (0.3, shade(c, 0.82)), (0.7, shade(c, 1.1))), 0: 0.4}, data_type="RGBA").outputs[2])
        n.bump(weave, 0.0006 * scale)
        n.set("Sheen Weight", 0.3)
    elif kind == "leather":
        at = n.metres()
        cells = n.add("TexVoronoi", {"Vector": at, "Scale": 330 / scale}, feature="DISTANCE_TO_EDGE").outputs[0]
        worn = n.noise(at, 7 / scale, 6)
        n.set("Base Color", n.ramp(worn, (0.3, shade(c, 0.72)), (0.55, c), (0.8, shade(c, 1.22))))
        n.set("Roughness", n.span(worn, r + 0.1, r - 0.1))
        n.bump(n.ramp(cells, (0.0, (0, 0, 0, 1)), (0.12, (1, 1, 1, 1))), 0.0004 * scale)
    elif kind in ("stone", "marble"):
        at = n.metres()
        veins = n.noise(at, (3 if kind == "marble" else 14) / scale, 10, 0.62, 1.6 if kind == "marble" else 0.2)
        d = rgb(dark) if dark else shade(c, 0.5)
        n.set("Base Color", n.ramp(veins, (0.47, c), (0.5, d), (0.53, c)) if kind == "marble" else n.ramp(veins, (0.3, d), (0.7, shade(c, 1.15))))
        if kind == "stone":
            n.bump(veins, 0.002 * scale)
    elif kind == "brushed":
        lines = n.noise(n.metres(3 / scale, 900 / scale), 1.0, 3)
        n.set("Roughness", n.span(lines, r - 0.12, r + 0.15))
        n.bump(lines, 0.0001)
    elif kind in ("paint", "plastic", "ceramic", "metal", "rubber", "paper"):
        # Nothing real is perfectly even.
        smears = n.noise(n.metres(), 6 / scale, 5)
        n.set("Roughness", n.span(smears, max(r - 0.06, 0.02), min(r + 0.08, 1)))
        n.set("Base Color", n.ramp(smears, (0.3, shade(c, 0.95)), (0.7, shade(c, 1.04))))
        if kind in ("paper", "rubber", "paint"):
            n.bump(n.noise(n.metres(), 900 / scale, 2), 0.00008)
    n.set("Alpha", min(opacity, 0.3) if kind == "glass" and opacity >= 1 else opacity)
    if glow:
        n.set("Emission Color", c)
        n.set("Emission Strength", glow)
    return n.m


def from_photo(name, corners, width, roughness=0.45, metallic=0.0, bump=0.3, turn=False):
    """The real surface, taken from a flat, evenly lit, unobstructed bit of the photo, and repeated.

    corners: 4 points in thousandths of the photo's width and height, from the top left of the surface, clockwise.
    width: how many metres of the real thing that bit spans, left to right. turn: swaps its directions, for grain that runs down the photo.
    """
    a, ratio = rectified(corners)
    if turn:
        # `width` was measured across the photo, which is now the other way.
        a, width, ratio = np.rot90(a), width / ratio, 1 / ratio
    soft = blurred(a, min(a.shape[:2]) / 12)
    if (np.abs(soft - np.median(soft, (0, 1))).max(2) > 0.16).mean() > 0.04:
        Job.notes.append(f"The bit of photo for {name} isn't all one surface: something else, a shadow or a shine is in it. It will repeat all over. Zoom in and pick a cleaner bit.")
    a = seamless(a)
    # The fading used up a quarter of it each way.
    width = width * 0.75
    n = Nodes(name)
    tex = n.add("TexImage", {"Vector": n.metres(1 / width, ratio / width)}, image=image(name, a), extension="REPEAT")
    light = a @ np.array([0.3, 0.59, 0.11], np.float32)
    height = n.add("TexImage", {"Vector": n.metres(1 / width, ratio / width)}, image=image(name + " height", light, data=True), extension="REPEAT")
    n.set("Base Color", tex.outputs[0])
    spread = max(float(light.std()), 0.01)
    n.set("Roughness", n.add("MapRange", {"Value": height.outputs[0], "From Min": light.mean() - 2 * spread, "From Max": light.mean() + 2 * spread,
                                          "To Min": min(roughness + 0.12, 1), "To Max": max(roughness - 0.1, 0.03)}).outputs[0])
    n.set("Metallic", metallic)
    if bump:
        n.bump(height.outputs[0], 0.002 * bump)
    return n.m


# ---------------------------------------------------------------- shapes

SIDES = {"front": (0, -1, 0), "back": (0, 1, 0), "left": (-1, 0, 0), "right": (1, 0, 0), "top": (0, 0, 1), "bottom": (0, 0, -1)}


def finish(o, at, material, turn, grain, smooth=35):
    o.location = at
    o.rotation_euler = [math.radians(a) for a in turn]
    if material:
        o.data.materials.append(material)
    if grain:
        o["grain"] = grain
    if smooth and o.type == "MESH":
        o.data.polygons.foreach_set("use_smooth", [True] * len(o.data.polygons))
        o["smooth"] = smooth
    return o


def mesh(name, points, faces, at=(0, 0, 0), material=None, turn=(0, 0, 0), grain=None, smooth=35):
    """Any mesh from points and faces."""
    m = bpy.data.meshes.new(name)
    m.from_pydata([tuple(p) for p in points], [], [tuple(f) for f in faces])
    m.validate()
    b = bmesh.new()
    b.from_mesh(m)
    bmesh.ops.recalc_face_normals(b, faces=b.faces)
    b.to_mesh(m)
    b.free()
    o = bpy.data.objects.new(name, m)
    bpy.context.scene.collection.objects.link(o)
    return finish(o, at, material, turn, grain, smooth)


def bevel(o, width, segments=3, angle=30):
    if width > 0:
        b = o.modifiers.new("round", "BEVEL")
        b.width, b.segments, b.limit_method, b.angle_limit, b.harden_normals = width, segments, "ANGLE", math.radians(angle), False
    return o


def box(name, size, at, material=None, round=0.002, turn=(0, 0, 0), grain=None):
    """`at` is its middle. Edges are rounded by `round` metres."""
    x, y, z = (s / 2 for s in size)
    p = [(a * x, b * y, c * z) for a in (-1, 1) for b in (-1, 1) for c in (-1, 1)]
    o = mesh(name, p, [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)], at, material, turn, grain or "xyz"[int(np.argmax(size))])
    return bevel(o, min(round, min(size) * 0.45))


def lathe(name, profile, at=(0, 0, 0), material=None, turn=(0, 0, 0), sharp=40, steps=96):
    """[(radius, height)...] from the bottom up, spun round the upright axis. Go up the outside and back down the inside for hollow things."""
    ring = [(max(r, 0), z) for r, z in profile]
    points = [(r * math.cos(2 * math.pi * i / steps), r * math.sin(2 * math.pi * i / steps), z) for i in range(steps) for r, z in ring]
    n = len(ring)
    # Ending near where it began means a hollow thing, whose rim gets closed. Otherwise open ends get flat caps.
    size = max(math.dist(a, b) for a in ring for b in ring)
    hollow = n > 3 and ring[0][0] > 1e-5 and ring[-1][0] > 1e-5 and math.dist(ring[0], ring[-1]) < 0.2 * size
    faces = [(i * n + j, (i + 1) % steps * n + j, (i + 1) % steps * n + (j + 1) % n, i * n + (j + 1) % n) for i in range(steps) for j in range(n if hollow else n - 1)]
    o = mesh(name, points, faces, at, material, turn, "z", sharp)
    b = bmesh.new()
    b.from_mesh(o.data)
    bmesh.ops.remove_doubles(b, verts=b.verts, dist=1e-6)
    bmesh.ops.holes_fill(b, edges=[e for e in b.edges if e.is_boundary], sides=0)
    bmesh.ops.recalc_face_normals(b, faces=b.faces)
    b.to_mesh(o.data)
    b.free()
    o.data.polygons.foreach_set("use_smooth", [True] * len(o.data.polygons))
    o["around"] = True
    return o


def cylinder(name, radius, height, at, material=None, top=None, round=0.002, turn=(0, 0, 0)):
    """Upright. `at` is its middle, `top` the radius at the top if it tapers."""
    top = radius if top is None else top
    e, h = min(round, height * 0.45, max(min(radius, top) * 0.9, 1e-5)), height / 2
    arc = [(math.sin(a), 1 - math.cos(a)) for a in (0, math.pi / 6, math.pi / 3, math.pi / 2)]
    low = [(0, -h)] + [(radius - e + s * e, -h + c * e) for s, c in arc]
    high = [(top - e + s * e, h - c * e) for s, c in reversed(arc)] + [(0, h)]
    return lathe(name, low + high, at, material, turn)


def tube(name, points, radius, material=None, smooth=True, closed=False, sides=16):
    """A round bar through the points: legs, handles, wires, piping. `radius` can be one number, or one for each point."""
    c = bpy.data.curves.new(name, "CURVE")
    c.dimensions, c.bevel_depth, c.bevel_resolution, c.use_fill_caps = "3D", 1.0, max(sides // 4 - 1, 1), True
    s = c.splines.new("BEZIER" if smooth else "POLY")
    items = s.bezier_points if smooth else s.points
    items.add(len(points) - 1)
    size = radius if hasattr(radius, "__len__") else [radius] * len(points)
    for i, p in zip(items, points):
        i.co = p if smooth else (*p, 1)
        if smooth:
            i.handle_left_type = i.handle_right_type = "AUTO"
    items.foreach_set("radius", size)
    s.use_cyclic_u, s.resolution_u = closed, 12
    o = bpy.data.objects.new(name, c)
    bpy.context.scene.collection.objects.link(o)
    s.use_smooth = True
    if material:
        c.materials.append(material)
    return o


def slab(name, outline, thickness, at=(0, 0, 0), material=None, turn=(0, 0, 0), round=0.002, smooth=False, grain=None):
    """A flat outline [(x, y)...] made `thickness` thick, lying down. Stand it up with turn=(90, 0, 0): then y is up and it faces the front."""
    p = [Vector((*q, 0)) for q in outline]
    if smooth:
        n, fine = len(p), []
        for i in range(n):
            a, b, c, d = p[i - 1], p[i], p[(i + 1) % n], p[(i + 2) % n]
            for t in np.linspace(0, 1, 10, endpoint=False):
                fine.append(0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t**2 + (3 * b - a - 3 * c + d) * t**3))
        p = fine
    n, h = len(p), thickness / 2
    points = [(q.x, q.y, -h) for q in p] + [(q.x, q.y, h) for q in p]
    faces = [tuple(range(n))[::-1], tuple(range(n, 2 * n))] + [(i, (i + 1) % n, n + (i + 1) % n, n + i) for i in range(n)]
    ext = np.ptp(np.array([(q.x, q.y) for q in p]), 0)
    return bevel(mesh(name, points, faces, at, material, turn, grain or "xy"[int(np.argmax(ext))]), min(round, thickness * 0.45), 3, 50)


def cushion(name, size, at, material=None, puff=0.35, round=0.03, turn=(0, 0, 0), creases=0.3):
    """A soft, stuffed box with a little slack in its cover."""
    o = box(name, size, (0, 0, 0), None, min(round, min(size) * 0.45))
    apply(o)
    b = bmesh.new()
    b.from_mesh(o.data)
    longest = max(size)
    for axis in range(3):
        n = max(int(size[axis] / longest * 28), 6)
        for i in range(1, n):
            v = Vector([0, 0, 0])
            v[axis] = 1
            bmesh.ops.bisect_plane(b, geom=b.verts[:] + b.edges[:] + b.faces[:], plane_co=v * (i / n - 0.5) * size[axis] * 0.98, plane_no=v)
    b.to_mesh(o.data)
    b.free()
    v = np.empty(len(o.data.vertices) * 3)
    o.data.vertices.foreach_get("co", v)
    v = v.reshape(-1, 3)
    half = np.array(size) / 2
    q = np.clip(v / half, -1, 1)
    swell = np.stack([(1 - q[:, (i + 1) % 3] ** 2) * (1 - q[:, (i + 2) % 3] ** 2) for i in range(3)], 1)
    rng = np.random.default_rng(abs(hash(name)) % 2**32)
    slack = sum(np.sin(v @ rng.normal(0, 1, 3) * f / longest + rng.random() * 6) / f for f in (14, 23, 37)) * creases * min(size) * 0.25
    v = v * (1 + swell * puff * 0.28) + np.sign(q) * swell * slack[:, None] * 0.35
    o.data.vertices.foreach_set("co", v.ravel())
    o.data.update()
    o.data.polygons.foreach_set("use_smooth", [True] * len(o.data.polygons))
    s = o.modifiers.new("soft", "SUBSURF")
    s.levels = s.render_levels = 1
    return finish(o, at, material, turn, None, 60)


def apply(o):
    """Makes its modifiers permanent."""
    g = bpy.context.evaluated_depsgraph_get()
    m = bpy.data.meshes.new_from_object(o.evaluated_get(g), depsgraph=g)
    o.modifiers.clear()
    if o.type == "MESH":
        o.data = m
    return o


def cut(o, *tools):
    """Takes the tools' shapes out of it, and the tools away."""
    for t in tools:
        b = o.modifiers.new("cut", "BOOLEAN")
        b.operation, b.solver, b.object = "DIFFERENCE", "EXACT", t
        # The new insides are made of the same stuff.
        t.data.materials.clear()
        if o.data.materials:
            t.data.materials.append(o.data.materials[0])
        # Cuts come before the edges are rounded, so the new edges are too.
        rounds = [i for i, m in enumerate(o.modifiers) if m.type == "BEVEL"]
        if rounds:
            o.modifiers.move(len(o.modifiers) - 1, rounds[0])
    bpy.context.view_layer.update()
    apply(o)
    for t in tools:
        bpy.data.objects.remove(t)
    return o


def copy(o, name=None, at=None, turn=None, mirror=None):
    """Another of the same. `mirror` "x" or "y" puts it on the other side of the middle, flipped."""
    n = o.copy()
    n.data = o.data.copy()
    n.name = name or o.name
    bpy.context.scene.collection.objects.link(n)
    if at is not None:
        n.location = at
    if turn is not None:
        n.rotation_euler = [math.radians(a) for a in turn]
    if mirror:
        bpy.context.view_layer.update()
        i = "xyz".index(mirror)
        n.matrix_world = Matrix.Scale(-1, 4, [float(j == i) for j in range(3)]) @ n.matrix_world
    return n


def picture_on(o, side, corners, roughness=0.4, metallic=0.0, bump=0.15):
    """Puts a four-cornered bit of the photo on one flat side of a part, filling it: a print, a label, a screen, a carved panel.
    `side`: front, back, left, right, top or bottom, before the part is turned."""
    if o.type != "MESH":
        raise ValueError("picture_on needs a mesh, like a box or a slab")
    apply(o)
    a, _ = rectified(corners, 1536)
    n = Nodes(o.name + " picture")
    uv = n.add("UVMap", uv_map="face")
    n.set("Base Color", n.add("TexImage", {"Vector": uv}, image=image(o.name + " picture", a), extension="EXTEND").outputs[0])
    light = a @ np.array([0.3, 0.59, 0.11], np.float32)
    n.set("Roughness", roughness)
    n.set("Metallic", metallic)
    if bump:
        n.bump(n.add("TexImage", {"Vector": uv}, image=image(o.name + " height", light, data=True), extension="EXTEND").outputs[0], 0.002 * bump)
    if not o.data.materials:
        o.data.materials.append(material(o.name + " sides"))
    o.data.materials.append(n.m)
    way = Vector(SIDES[side])
    u = Vector({"front": (1, 0, 0), "back": (-1, 0, 0), "left": (0, -1, 0), "right": (0, 1, 0), "top": (1, 0, 0), "bottom": (1, 0, 0)}[side])
    v = way.cross(u)
    m = o.data
    faces = [f for f in m.polygons if f.normal.dot(way) > 0.95]
    if not faces:
        raise ValueError(f"{o.name} has no flat {side}")
    ps = [m.vertices[i].co for f in faces for i in f.vertices]
    lu, hu, lv, hv = min(p.dot(u) for p in ps), max(p.dot(u) for p in ps), min(p.dot(v) for p in ps), max(p.dot(v) for p in ps)
    layer = m.uv_layers.get("face") or m.uv_layers.new(name="face")
    for f in faces:
        f.material_index = len(m.materials) - 1
        for l in f.loop_indices:
            p = m.vertices[m.loops[l].vertex_index].co
            layer.data[l].uv = ((p.dot(u) - lu) / (hu - lu), (p.dot(v) - lv) / (hv - lv))
    return o


def camera(yaw, pitch, lens=60):
    """Where the photo was taken from. yaw: degrees round to the viewer's right of straight on. pitch: degrees above level."""
    Job.view = {"yaw": float(yaw), "pitch": float(pitch), "lens": float(min(max(lens, 18), 300))}


def fit_camera(points):
    """Works out where the photo was taken from. points: at least 6 of ((x, y, z), (across, down)): a place on the object in metres, and
    where that is in the photo, in thousandths. Spread them over all three directions. Says how far off each one is."""
    if len(points) < 6:
        raise ValueError("fit_camera needs at least 6 points")
    h, w = Job.photo.shape[:2]
    X = np.array([p[0] for p in points], float)
    P = np.array([p[1] for p in points], float) / 1000 * [w, h]
    middle, reach = X.mean(0), np.linalg.norm(np.ptp(X, 0))
    wide = np.linalg.norm(np.ptp(P, 0))

    def place(t):
        out, right, up = around(t[0], t[1])
        q, far = X - middle, reach * math.exp(t[2])
        k = wide / reach * math.exp(t[3]) * far / np.maximum(far - q @ out, far * 0.02)
        return np.stack([q @ right * k + t[4], -(q @ up) * k + t[5]], 1)

    def miss(t):
        # A camera very close or very far away needs good evidence.
        return np.append(((place(t) - P) / wide).ravel(), [0.004 * (t[2] - 1.4)])

    best = None
    for yaw in (-60, -30, 0, 30, 60):
        for pitch in (5, 25, 50):
            t, damp = np.array([yaw, pitch, 1.4, 0, *P.mean(0)], float), 1e-2
            e = miss(t)
            for _ in range(60):
                step = np.array([1e-3, 1e-3, 1e-4, 1e-4, 1e-2, 1e-2])
                J = np.stack([(miss(t + np.eye(6)[i] * step[i]) - e) / step[i] for i in range(6)], 1)
                A = J.T @ J
                new = t - np.linalg.solve(A + damp * np.diag(np.diag(A) + 1e-9), J.T @ e)
                f = miss(new)
                if (f @ f) < (e @ e) and abs(new[1]) < 89 and -0.5 < new[2] < 4:
                    t, e, damp = new, f, max(damp / 5, 1e-9)
                else:
                    damp *= 4
                if damp > 1e8:
                    break
            if best is None or e @ e < best[0]:
                best = e @ e, t
    t = best[1]
    off = (P - place(t)) / [w, h] * 1000
    Job.view = {"yaw": float((t[0] + 180) % 360 - 180), "pitch": float(t[1]), "lens": 60.0, "from": (middle.tolist(), reach * math.exp(t[2]))}
    say(f"fit_camera: yaw {Job.view['yaw']:.1f}, pitch {t[1]:.1f}, {reach * math.exp(t[2]):.2f} m away. Points are off by {np.linalg.norm(off, axis=1).mean():.0f} thousandths on average.")
    for i in np.argsort(-np.linalg.norm(off, axis=1))[:4]:
        if np.linalg.norm(off[i]) > 8:
            say(f"  point {i} {tuple(points[i][0])}: the photo has it {abs(off[i][0]):.0f} further {'right' if off[i][0] > 0 else 'left'} and {abs(off[i][1]):.0f} further {'down' if off[i][1] > 0 else 'up'}")
    return Job.view["yaw"], Job.view["pitch"]


def around(yaw, pitch):
    """Which way is out towards the camera, right and up."""
    y, p = math.radians(yaw), math.radians(pitch)
    out = np.array([math.sin(y) * math.cos(p), -math.cos(y) * math.cos(p), math.sin(p)])
    right = np.array([math.cos(y), math.sin(y), 0])
    return out, right, np.cross(out, right)


def say(*words, sep=" ", end="\n", **_):
    """What `print` does in a script: Claude gets to read it."""
    Job.said = (Job.said + sep.join(map(str, words)) + end)[:4000]


def look(yaw, pitch, at=None, wide=None):
    """Asks for one more picture, of `wide` metres around the point `at`."""
    Job.closer.append((float(yaw), float(pitch), at, wide))


# ---------------------------------------------------------------- after the script


def gather():
    """Everything it made, as plain meshes in place, a part each."""
    bpy.context.view_layer.update()
    g = bpy.context.evaluated_depsgraph_get()
    parts = []
    for o in list(bpy.context.scene.objects):
        if o.type not in ("MESH", "CURVE", "SURFACE", "META", "FONT") or o.hide_render or o.hide_get():
            continue
        m = bpy.data.meshes.new_from_object(o.evaluated_get(g), preserve_all_data_layers=True, depsgraph=g)
        if not len(m.polygons):
            continue
        local = metres(m, o)
        m.transform(o.matrix_world)
        if o.matrix_world.determinant() < 0:
            m.flip_normals()
        n = bpy.data.objects.new(o.name, m)
        layer = m.uv_layers.get("metres") or m.uv_layers.new(name="metres")
        layer.data.foreach_set("uv", local.astype(np.float32).ravel())
        if not m.materials or not any(m.materials):
            m.materials.clear()
            m.materials.append(bpy.data.materials.get("plain") or material("plain", "#9a9a9a"))
        if o.get("smooth"):
            m.set_sharp_from_angle(angle=math.radians(o["smooth"]))
        parts.append(n)
    for o in list(bpy.data.objects):
        if o not in parts:
            bpy.data.objects.remove(o)
    for n in parts:
        n.name = n.name.rsplit(".", 1)[0] if n.name[-4:-3] == "." else n.name
        bpy.context.scene.collection.objects.link(n)
    if not parts:
        raise ValueError("The script made nothing solid.")
    return parts


def metres(m, o):
    """Where each corner of each face is on its surface, in metres, with x along the grain."""
    scale = np.array(o.matrix_world.to_scale())
    v = np.empty(len(m.vertices) * 3)
    m.vertices.foreach_get("co", v)
    v = v.reshape(-1, 3) * np.abs(scale)
    at = np.empty(len(m.loops), int)
    m.loops.foreach_get("vertex_index", at)
    count = np.empty(len(m.polygons), int)
    m.polygons.foreach_get("loop_total", count)
    way = np.empty(len(m.polygons) * 3)
    m.polygons.foreach_get("normal", way)
    way = way.reshape(-1, 3)
    size = np.ptp(v, 0)
    grain = o.get("grain")
    g = "xyz".index(grain) if grain in ("x", "y", "z") else int(np.argmax(size))
    p, faces = v[at], np.repeat(np.arange(len(count)), count)
    # A different bit of the board for every part.
    shift = np.random.default_rng(abs(hash(o.name)) % 2**32).random(2) * 3
    others = [i for i in range(3) if i != g]
    if o.get("around"):
        side = np.abs(way[:, g])[faces] < 0.8
        r = np.hypot(p[:, others[0]], p[:, others[1]])
        a = np.arctan2(p[:, others[1]], p[:, others[0]])
        # Faces that straddle the join count on past half a turn.
        first = np.concatenate([[0], np.cumsum(count)[:-1]])
        middle = a[first][faces]
        a = np.where(a - middle > math.pi, a - 2 * math.pi, np.where(a - middle < -math.pi, a + 2 * math.pi, a))
        round_ = np.stack([p[:, g], a * max(np.quantile(r, 0.9), 1e-4)], 1)
        flat = np.stack([p[:, others[0]], p[:, others[1]]], 1)
        return np.where(side[:, None], round_, flat) + shift
    most = np.abs(way).argmax(1)[faces]
    u = np.where(most == g, p[:, others[0]], p[:, g])
    w = np.where(most == g, p[:, others[1]], np.where(most == others[0], p[:, others[1]], p[:, others[0]]))
    return np.stack([u, w], 1) + shift


def coords(m):
    v = np.empty(len(m.vertices) * 3, np.float32)
    m.vertices.foreach_get("co", v)
    return v.reshape(-1, 3)


def check(parts):
    """What's wrong with it that pictures wouldn't make plain."""
    boxes = {}
    for o in parts:
        v = coords(o.data)
        if not np.isfinite(v).all():
            raise ValueError(f"{o.name} has points that aren't numbers.")
        boxes[o] = (v.min(0), v.max(0))
    low, high = np.min([b[0] for b in boxes.values()], 0), np.max([b[1] for b in boxes.values()], 0)
    if (high - low).max() > 15 or (high - low).max() < 0.005:
        raise ValueError(f"It's {(high - low).max():.3f} m long. Work in metres, at real size.")
    # The size the page gives is the size it is, whatever the script made of it.
    size, known = high - low, Job.about.get("size") or {}
    k = known["height"] / size[2] if known.get("height") else known["longest"] / size.max() if known.get("longest") else 1.0
    if abs(k - 1) > 0.01:
        Job.notes.append(f"It came out {'too small' if k > 1 else 'too big'} for the size on the page, so the whole thing was scaled by {k:.2f}. Fix the numbers in the script.")
        for o in parts:
            o.data.transform(Matrix.Scale(k, 4))
            boxes[o] = (boxes[o][0] * k, boxes[o][1] * k)
        low, high = low * k, high * k
    shift = -np.array([(low[0] + high[0]) / 2, (low[1] + high[1]) / 2, low[2]])
    for o in parts:
        o.data.transform(Matrix.Translation(Vector(shift.tolist())))
    if np.abs(shift).max() > 0.005:
        Job.notes.append(f"Moved everything by {np.round(shift, 3).tolist()} so that it stands on the floor, in the middle.")
    # Parts that touch, directly or through others.
    left, groups = list(parts), []
    while left:
        group = [left.pop()]
        for a in group:
            near = [b for b in left if (boxes[a][0] - 0.003 <= boxes[b][1]).all() and (boxes[b][0] - 0.003 <= boxes[a][1]).all()]
            for b in near:
                left.remove(b)
                group.append(b)
        groups.append(group)
    groups.sort(key=len)
    for group in groups[:-1]:
        Job.notes.append(f"Floating, touches nothing else: {', '.join(o.name for o in group[:5])}.")
    count = lambda: sum(len(p.vertices) - 2 for o in parts for p in o.data.polygons)
    n = count()
    if n > MOST_TRIANGLES:
        k = MOST_TRIANGLES / n
        for o in parts:
            if len(o.data.polygons) > 400:
                d = o.modifiers.new("fewer", "DECIMATE")
                d.ratio = k
                apply(o)
        Job.notes.append(f"{n} triangles is more than a phone likes, so it was thinned to {count()}. Use fewer segments.")
    for m in {m for o in parts for m in o.data.materials if m}:
        if not principled(m):
            Job.notes.append(f"Material {m.name} has no Principled BSDF, so only its viewport colour will show.")
    return high - low


def light():
    s = bpy.context.scene
    w = bpy.data.worlds.new("room")
    s.world = w
    w.use_nodes = True
    w.node_tree.nodes["Background"].inputs[0].default_value = (1, 1, 1, 1)
    w.node_tree.nodes["Background"].inputs[1].default_value = 0.62
    sun = bpy.data.objects.new("sun", bpy.data.lights.new("sun", "SUN"))
    sun.data.energy, sun.data.angle = 1.15, 0.35
    sun.rotation_euler = (0.75, 0.15, -0.6)
    s.collection.objects.link(sun)
    s.render.engine = "CYCLES"
    s.cycles.device = "CPU"
    s.cycles.samples, s.cycles.use_denoising, s.cycles.max_bounces = 20, True, 5
    s.view_settings.view_transform = "Standard"
    s.render.film_transparent = True
    s.render.image_settings.file_format, s.render.image_settings.color_mode = "PNG", "RGBA"
    s.camera = bpy.data.objects.new("eye", bpy.data.cameras.new("eye"))
    s.collection.objects.link(s.camera)


def shoot(parts, yaw, pitch, lens=60.0, at=None, wide=None, side=CELL, eye_at=None):
    """A picture, and which of it is the object."""
    s = bpy.context.scene
    out, right, up = around(yaw, min(max(pitch, -89), 89))
    v = np.concatenate([coords(o.data)[:: max(len(o.data.vertices) // 400, 1)] for o in parts])
    middle = (v.min(0) + v.max(0)) / 2 if at is None else np.array(at, float)
    half = 18.0 / lens
    q = v - middle
    shift = [0, 0]
    if eye_at is not None:
        # The spot is known, so the lens is whatever fits it in.
        middle, far = np.array(eye_at[0], float), eye_at[1]
        q = v - middle
        d = np.maximum(far - q @ out, far * 0.02)
        a, b = (q @ right) / d, (q @ up) / d
        half = max(np.ptp(a), np.ptp(b)) / 2 / 0.92
        lens = 18.0 / half
        shift = [(a.min() + a.max()) / 4 / half, (b.min() + b.max()) / 4 / half]
    elif at is None:
        far = max((np.abs(q @ right) / half / 0.92 + q @ out).max(), (np.abs(q @ up) / half / 0.92 + q @ out).max())
        # Then slide sideways so that it's in the middle of the picture too.
        for _ in range(3):
            d = far - q @ out
            a, b = (q @ right) / d, (q @ up) / d
            middle = middle + right * (a.min() + a.max()) / 2 * far + up * (b.min() + b.max()) / 2 * far
            q = v - middle
            far = max((np.abs(q @ right) / half / 0.92 + q @ out).max(), (np.abs(q @ up) / half / 0.92 + q @ out).max())
    else:
        far = max(wide or 0.3, 0.02) / 2 / half
    eye = s.camera
    eye.data.lens, eye.data.sensor_width, eye.data.shift_x, eye.data.shift_y = lens, 36, *shift
    eye.data.clip_start, eye.data.clip_end = far / 200, far * 20
    eye.matrix_world = Matrix((*[(right[i], up[i], out[i], middle[i] + out[i] * far) for i in range(3)], (0, 0, 0, 1)))
    s.render.resolution_x = s.render.resolution_y = side
    s.render.filepath = JOB + "/view.png"
    bpy.ops.render.render(write_still=True)
    a = load(JOB + "/view.png")
    os.remove(JOB + "/view.png")
    return a


def bounds(mask):
    r, c = np.where(mask.any(1))[0], np.where(mask.any(0))[0]
    return (c[0], r[0], c[-1] + 1, r[-1] + 1) if len(r) else None


def framed(a, box, side=CELL, fill=0.92):
    """The boxed part of a picture, as large as fits in a square, and the outline's own mask when it has one."""
    x0, y0, x1, y1 = box
    k = max(x1 - x0, y1 - y0) / fill / side
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    y, x = np.mgrid[0:side, 0:side]
    X, Y = cx + (x + 0.5 - side / 2) * k - 0.5, cy + (y + 0.5 - side / 2) * k - 0.5
    inside = (X >= 0) & (Y >= 0) & (X <= a.shape[1] - 1) & (Y <= a.shape[0] - 1)
    return np.where(inside[..., None], sample(blurred(a, k / 2) if k > 2 else a, X, Y), [1, 1, 1, 0]).astype(np.float32)


def moved(a, dx, dy, k):
    n = len(a)
    y, x = np.mgrid[0:n, 0:n]
    X, Y = (x - n / 2 - dx) / k + n / 2, (y - n / 2 - dy) / k + n / 2
    inside = (X >= 0) & (Y >= 0) & (X <= n - 1) & (Y <= n - 1)
    return np.where(inside[..., None], sample(a, X, Y), 0).astype(np.float32)


def agree(a, b):
    """How far to slide and scale outline b so that it covers a best."""
    f = CELL // 80
    a, b = a[f // 2 :: f, f // 2 :: f], b[f // 2 :: f, f // 2 :: f].astype(np.float32)[..., None]
    score = lambda t: 0 if not 0.75 < t[2] < 1.33 else (lambda c: (a & c).sum() / max((a | c).sum(), 1))(moved(b, *t)[..., 0] > 0.5)
    best, step = (0.0, 0.0, 1.0), (8.0, 8.0, 0.12)
    top = score(best)
    while step[0] > 0.2:
        tries = [tuple(b + s * d for b, s, d in zip(best, step, way)) for way in np.ndindex(3, 3, 3) for way in [tuple(w - 1 for w in way)]]
        found = max((score(t), t) for t in tries)
        if found[0] > top + 1e-4:
            top, best = found
        else:
            step = tuple(s / 2 for s in step)
    return best[0] * f, best[1] * f, best[2]


def on_white(a):
    return a[..., :3] * a[..., 3:] + 1 - a[..., 3:]


def pictures(parts):
    v = Job.view
    ours = shoot(parts, v["yaw"], v["pitch"], v["lens"], eye_at=v.get("from"))
    ours = framed(ours, bounds(ours[..., 3] > 0.5) or (0, 0, CELL, CELL))
    match = None
    if Job.cutout is not None and (box := bounds(Job.cutout[..., 3] > 0.5)):
        k = [Job.photo.shape[1] / Job.cutout.shape[1], Job.photo.shape[0] / Job.cutout.shape[0]] * 2
        theirs = framed(Job.photo, [b * s for b, s in zip(box, k)])
        a, b = framed(Job.cutout, box)[..., 3] > 0.5, ours[..., 3] > 0.5
        # The cut-out can have something else in it, which moves its middle. So slide ours to where the two agree best.
        dx, dy, k = agree(a, b)
        ours = moved(ours, dx, dy, k)
        b = ours[..., 3] > 0.5
        match = (a & b).sum() / max((a | b).sum(), 1)
        third = np.ones((CELL, CELL, 3), np.float32)
        third[a & b] = [0.82, 0.82, 0.82]
        third[a & ~b] = [0.9, 0.25, 0.2]
        third[b & ~a] = [0.2, 0.4, 0.95]
    else:
        theirs = framed(Job.photo, (0, 0, Job.photo.shape[1], Job.photo.shape[0]), fill=1)
        third = on_white(shoot(parts, v["yaw"], 60))
    rest = [shoot(parts, v["yaw"] + 180 - 25, 18), shoot(parts, v["yaw"] + (75 if v["yaw"] < 0 else -75), 12)]
    rest += [shoot(parts, y, p, at=a, wide=w) for y, p, a, w in Job.closer[:1]] or [shoot(parts, v["yaw"] + 20, 40)]
    cells = [on_white(theirs), on_white(ours), third] + [on_white(r) for r in rest]
    while len(cells) % 3:
        cells.append(np.ones((CELL, CELL, 3), np.float32))
    sheet = np.concatenate([np.concatenate(cells[i : i + 3], 1) for i in range(0, len(cells), 3)], 0)
    for i in range(CELL, sheet.shape[1], CELL):
        sheet[:, i - 1 : i + 1] = 0.75
    for i in range(CELL, sheet.shape[0], CELL):
        sheet[i - 1 : i + 1] = 0.75
    save(sheet, JOB + "/sheet.part.jpg", 86)
    os.rename(JOB + "/sheet.part.jpg", JOB + "/sheet.jpg")
    return match


# ---------------------------------------------------------------- for the phone


def principled(m):
    if not m or not m.node_tree:
        return None
    return next((n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED"), None)


def number(m, name, usual=0.0):
    p = principled(m)
    s = p.inputs.get(name) if p else None
    return usual if s is None else 0.5 if s.is_linked else float(s.default_value)


def pack(parts, size):
    """Bakes every surface into one set of pictures and writes it all down."""
    s = bpy.context.scene
    big = 4096 if max(size) > 0.35 else 2048
    # See-through and glowing surfaces are drawn differently, so they're parts of their own.
    ways, names = [], []
    for o in parts:
        for m in o.data.materials:
            clear = min(1 - number(m, "Alpha", 1), 0.95) if m else 0
            clear = max(clear, 0.75 * number(m, "Transmission Weight"))
            glow = min(number(m, "Emission Strength"), 4.0) if m else 0
            ways.append((o.name, round(1 - clear, 2), round(glow, 2)))
    for w in ways:
        if w not in names:
            names.append(w)
    which = []
    n = 0
    for o in parts:
        slot = np.zeros(len(o.data.polygons), int)
        o.data.polygons.foreach_get("material_index", slot)
        which.append(np.array([names.index(w) for w in ways[n : n + len(o.data.materials)]])[np.clip(slot, 0, len(o.data.materials) - 1)])
        n += len(o.data.materials)
        o.data.uv_layers.new(name="skin")
        o.data.uv_layers["skin"].active = True
    for o in parts:
        a = o.data.attributes.new("part", "INT", "FACE")
        a.data.foreach_set("value", which[parts.index(o)].astype(np.int32))
    bpy.ops.object.select_all(action="DESELECT")
    for o in parts:
        o.select_set(True)
    bpy.context.view_layer.objects.active = parts[0]
    if len(parts) > 1:
        bpy.ops.object.join()
    whole = bpy.context.view_layer.objects.active
    m = whole.data
    m.uv_layers["skin"].active = True
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.mesh.quads_convert_to_tris()
    bpy.ops.uv.smart_project(angle_limit=math.radians(60), island_margin=0.0, area_weight=0.0, correct_aspect=True, scale_to_bounds=False)
    bpy.ops.uv.average_islands_scale()
    bpy.ops.uv.pack_islands(rotate=True, margin_method="FRACTION", margin=3 / 2048, shape_method="AABB")
    bpy.ops.object.mode_set(mode="OBJECT")

    s.cycles.use_denoising = False
    files = {}

    def bake(name, kind, side, socket=None, fallback=None, samples=4, data=True):
        i = bpy.data.images.new(name, side, side, alpha=False, float_buffer=False)
        i.colorspace_settings.name = "Non-Color" if data else "sRGB"
        undo = []
        for mat in {x for x in m.materials if x}:
            mat.use_nodes = True
            t = mat.node_tree
            p, end = principled(mat), next((x for x in t.nodes if x.type == "OUTPUT_MATERIAL" and x.is_active_output), None) or t.nodes.new("ShaderNodeOutputMaterial")
            node = t.nodes.new("ShaderNodeTexImage")
            node.image = i
            for x in t.nodes:
                x.select = False
            node.select = True
            t.nodes.active = node
            undo.append((t, node, None, None, None))
            if kind == "EMIT":
                e = t.nodes.new("ShaderNodeEmission")
                name_ = "Emission Color" if socket == "Base Color" and number(mat, "Emission Strength") > 0 else socket
                src = p.inputs[name_] if p else None
                if src is None:
                    e.inputs[0].default_value = tuple(mat.diffuse_color) if socket == "Base Color" else (fallback,) * 3 + (1,)
                elif src.is_linked:
                    t.links.new(src.links[0].from_socket, e.inputs[0])
                else:
                    x = src.default_value
                    e.inputs[0].default_value = tuple(x) if hasattr(x, "__len__") else (x, x, x, 1)
                old = end.inputs[0].links[0].from_socket if end.inputs[0].is_linked else None
                t.links.new(e.outputs[0], end.inputs[0])
                undo[-1] = (t, node, e, end, old)
        s.cycles.samples = samples
        bpy.ops.object.bake(type=kind, margin=max(side // 256, 4), use_clear=True, **({"normal_space": "TANGENT"} if kind == "NORMAL" else {}))
        for t, node, e, end, old in undo:
            t.nodes.remove(node)
            if e:
                t.nodes.remove(e)
                if old:
                    t.links.new(old, end.inputs[0])
        path = f"{JOB}/{name}.jpg"
        i.filepath_raw, i.file_format = path, "JPEG"
        i.save(quality=88 if name == "color" else 84)
        files[name] = open(path, "rb").read()
        os.remove(path)
        bpy.data.images.remove(i)

    bake("color", "EMIT", big, "Base Color", samples=4, data=False)
    bake("rough", "EMIT", big // 2, "Roughness", 0.6)
    if any(number(x, "Metallic") > 0 for x in m.materials if x):
        bake("metal", "EMIT", big // 4, "Metallic", 0.0)
    bake("normal", "NORMAL", big // 2, samples=4)
    s.world.light_settings.distance = max(size) * 0.25
    bake("occlusion", "AO", 1024, samples=48)

    at, face = np.empty(len(m.loops), int), np.empty(len(m.polygons), int)
    m.loops.foreach_get("vertex_index", at)
    m.attributes["part"].data.foreach_get("value", face)
    v = coords(m)[at]
    way = np.empty(len(m.loops) * 3, np.float32)
    m.corner_normals.foreach_get("vector", way)
    way = way.reshape(-1, 3)
    uv = np.empty(len(m.loops) * 2, np.float32)
    m.uv_layers["skin"].data.foreach_get("uv", uv)
    uv = uv.reshape(-1, 2)
    # Blender's z is up and its front is -y. The phone's y is up and its front is +z.
    turn = lambda a: np.stack([a[:, 0], a[:, 2], -a[:, 1]], 1)
    rows = np.concatenate([turn(v), turn(way), uv], 1).astype(np.float32)
    body, listed = [], []
    for k, (name, opacity, glow) in enumerate(names):
        mine = np.repeat(face == k, 3)
        if not mine.any():
            continue
        r = rows[mine]
        _, first, back = np.unique(np.round(r * [1e5, 1e5, 1e5, 200, 200, 200, 2e4, 2e4]).astype(np.int64), axis=0, return_index=True, return_inverse=True)
        r = r[first]
        body += [r[:, :3].tobytes(), r[:, 3:6].tobytes(), r[:, 6:].tobytes(), back.ravel().astype("<u4").tobytes()]
        listed.append({"name": name[:60], "points": len(r), "triangles": int(mine.sum() // 3), "opacity": opacity, "glow": glow, "height": float(r[:, 1].min())})
    order = sorted(range(len(listed)), key=lambda i: listed[i]["height"])
    body = [b for i in order for b in body[i * 4 : i * 4 + 4]]
    listed = [listed[i] for i in order]
    head = json.dumps({"name": Job.about.get("name", ""), "camera": {"yaw": Job.view["yaw"], "pitch": Job.view["pitch"]}, "parts": listed,
                       "images": [{"kind": k, "bytes": len(f)} for k, f in files.items()]}).encode()
    with open(JOB + "/craft.part", "wb") as f:
        f.write(b"PLK1" + struct.pack("<I", len(head)) + head)
        for b in body:
            f.write(b)
        for b in files.values():
            f.write(b)
    os.rename(JOB + "/craft.part", JOB + "/craft.bin")


def zoom(left, top, right, bottom):
    """Part of the photo, enlarged, with a grid to read places off."""
    h, w = Job.photo.shape[:2]
    left, top, right, bottom = [min(max(x, 0), 1000) for x in (left, top, right, bottom)]
    x0, y0, x1, y1 = left / 1000 * w, top / 1000 * h, right / 1000 * w, bottom / 1000 * h
    k = 1100 / max(x1 - x0, y1 - y0)
    n, m = int((x1 - x0) * k), int((y1 - y0) * k)
    y, x = np.mgrid[0:m, 0:n]
    a = on_white(sample(Job.photo, x0 + (x + 0.5) / k - 0.5, y0 + (y + 0.5) / k - 0.5))
    for i in range(1, 10):
        for part in (a[int(m * i / 10)], a[:, int(n * i / 10)]):
            part[:] = part * 0.6 + np.array([0, 0.4, 0.4]) * (part.mean(-1, keepdims=True) < 0.6) + 0.0
    save(a, JOB + "/zoom.jpg", 86)


def words(e, path):
    """What went wrong, and on which line of the script."""
    lines = [f"line {f.lineno}: {f.line or ''}" for f in traceback.extract_tb(e.__traceback__) if f.filename == path]
    if isinstance(e, SyntaxError):
        lines.append(f"line {e.lineno}: {(e.text or '').strip()}")
    return f"{type(e).__name__}: {e}" + ("\n" + "\n".join(lines[-3:]) if lines else "")


def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    path = JOB + "/script.py"
    helpers = [material, from_photo, mesh, box, cylinder, lathe, tube, slab, cushion, cut, copy, bevel, apply, picture_on, camera, fit_camera, look, rgb, Nodes]
    space = {f.__name__: f for f in helpers} | {"__name__": "script", "print": say, "bpy": bpy, "bmesh": bmesh, "math": math, "np": np, "Vector": Vector, "Matrix": Matrix}
    report = {"ok": False}
    try:
        source = open(path).read()
        exec(compile(source, path, "exec"), space)
        Job.about["name"] = str(space.get("NAME", ""))[:60]
        made = time.time() - START
        if Job.said and not bpy.data.objects:
            raise Talk
        parts = gather()
        size = check(parts)
        light()
        match = pictures(parts)
        report = {"ok": True, "name": Job.about["name"], "size": [round(float(x), 3) for x in size], "parts": len(parts),
                  "triangles": sum(len(p.vertices) - 2 for o in parts for p in o.data.polygons), "match": match and round(float(match), 3), "notes": Job.notes,
                  "seconds": [round(made, 1), round(time.time() - START, 1)]}
    except Talk:
        report["only"] = True
    except BaseException as e:
        report["error"] = words(e, path)
    report["said"] = Job.said
    with open(JOB + "/report.part", "w") as f:
        json.dump(report, f)
    os.rename(JOB + "/report.part", JOB + "/report.json")
    if not report["ok"]:
        return
    try:
        pack(parts, size)
        print("packed in %.1f s" % (time.time() - START), flush=True)
    except BaseException as e:
        traceback.print_exc()
        with open(JOB + "/failed.txt", "w") as f:
            f.write(words(e, path))


if len(sys.argv) > 2:
    zoom(*map(float, sys.argv[3:7]))
else:
    main()
