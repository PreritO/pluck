"""The launch film's set: an apartment nobody has furnished yet. Everything in it is made here, in code. Metres, z up."""
import json, math, random, struct, tempfile
from pathlib import Path

import bpy
import numpy as np
from mathutils import Euler, Matrix, Vector

WEST, EAST, SOUTH, NORTH, TOP = -2.6, 3.6, -3.6, 2.4, 2.85
WINDOWS = [(-0.45, 1.25), (-2.45, 1.25)]          # middle along the west wall, width
SILL, HEAD = 0.52, 2.5


# MARK: Materials

def rgb(h):
    return tuple((c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4) for c in (int(h[i:i + 2], 16) / 255 for i in (1, 3, 5))) + (1.0,)


class Mat:
    """A material written as sums instead of wires."""
    def __init__(self, name, **set):
        self.m = bpy.data.materials.new(name)
        self.m.use_nodes = True
        self.t = self.m.node_tree
        self.p = next(n for n in self.t.nodes if n.type == "BSDF_PRINCIPLED")
        self.out = next(n for n in self.t.nodes if n.type == "OUTPUT_MATERIAL")
        self.set(**set)

    def put(self, socket, v):
        if isinstance(v, bpy.types.NodeSocket): self.t.links.new(v, socket)
        elif isinstance(v, str): socket.default_value = rgb(v)
        elif isinstance(v, (tuple, list)) and len(v) == 3 and socket.type == "RGBA": socket.default_value = (*v, 1)
        else: socket.default_value = v

    def set(self, **k):
        for n, v in k.items(): self.put(self.p.inputs[n.replace("_", " ").replace("  ", " ")], v)
        return self

    def add(self, kind, *ins, out=0, props={}, **named):
        n = self.t.nodes.new(kind)
        for k, v in props.items(): setattr(n, k, v)
        for i, v in enumerate(ins):
            if v is not None: self.put(n.inputs[i], v)
        for k, v in named.items(): self.put(n.inputs[k.replace("_", " ")], v)
        return n.outputs[out]

    def math(self, op, a, b=0.0, clamp=False): return self.add("ShaderNodeMath", a, b, props={"operation": op, "use_clamp": clamp})
    def uv(self): return self.add("ShaderNodeTexCoord", out=2)
    def here(self): return self.add("ShaderNodeTexCoord", out=3)
    def attr(self, name, out=2): return self.add("ShaderNodeAttribute", out=out, props={"attribute_name": name})
    def stretch(self, v, x, y, z=1.0): return self.add("ShaderNodeVectorMath", v, (x, y, z), props={"operation": "MULTIPLY"})
    def noise(self, at, scale, detail=5.0, rough=0.55, warp=0.0): return self.add("ShaderNodeTexNoise", Vector=at, Scale=scale, Detail=detail, Roughness=rough, Distortion=warp)

    def ramp(self, v, *stops):
        n = self.t.nodes.new("ShaderNodeValToRGB")
        while len(n.color_ramp.elements) < len(stops): n.color_ramp.elements.new(0.5)
        for e, (at, c) in zip(n.color_ramp.elements, stops): e.position, e.color = at, rgb(c) if isinstance(c, str) else (c, c, c, 1)
        self.put(n.inputs[0], v)
        return n.outputs[0]

    def mix(self, k, a, b, how="MIX"):
        n = self.t.nodes.new("ShaderNodeMix")
        n.data_type, n.blend_type = "RGBA", how
        for i, v in ((0, k), (6, a), (7, b)): self.put(n.inputs[i], v)
        return n.outputs[2]

    def bump(self, *layers):
        """Each layer is (height, how deep in metres)."""
        last = None
        for h, deep in layers:
            n = self.t.nodes.new("ShaderNodeBump")
            self.put(n.inputs["Height"], h)
            n.inputs["Distance"].default_value, n.inputs["Strength"].default_value = deep, 1.0
            if last: self.t.links.new(last, n.inputs["Normal"])
            last = n.outputs[0]
        self.t.links.new(last, self.p.inputs["Normal"])
        return self


def wood(name, light, mid, dark, rough=0.34, coat=0.25, fine=1.0, figure=0.75):
    """Reads metres along the grain from the UVs, and how light each piece is from `tone`."""
    m = Mat(name)
    tone, at = m.attr("tone"), m.uv()
    rings = m.noise(m.stretch(at, 7.5 * fine, 0.75 * fine), 1.0, 3, 0.5, 0.6)
    bands = m.math("PINGPONG", m.math("MULTIPLY", rings, 9.0), 0.5)
    fibre = m.noise(m.stretch(at, 260 * fine, 5), 1.0, 5, 0.65)
    pores = m.noise(m.stretch(at, 520 * fine, 14), 1.0, 2, 0.5)
    v = m.math("ADD", m.math("MULTIPLY", bands, figure), m.math("MULTIPLY", fibre, 1.37 - figure))
    c = m.ramp(v, (0.22, light), (0.5, mid), (0.82, dark))
    c = m.mix(m.ramp(pores, (0.34, 0.55), (0.43, 0.0)), c, dark, "MULTIPLY")
    c = m.mix(1.0, c, m.ramp(tone, (0.0, "#c4b8ab"), (0.5, "#e2dbd2"), (1.0, "#ffffff")), "MULTIPLY")
    smudge = m.noise(m.here(), 2.2, 6, 0.65)
    m.set(Base_Color=c, Roughness=m.math("ADD", m.math("MULTIPLY", fibre, 0.16), m.math("ADD", m.math("MULTIPLY", smudge, 0.22), rough - 0.18)), Coat_Weight=coat, Coat_Roughness=0.22)
    return m.bump((pores, 0.00006), (fibre, 0.00005)).m


def paint(name, color, rough=0.62, stipple=0.00012, waves=0.0012):
    m = Mat(name, Base_Color=color)
    at = m.here()
    m.set(Roughness=m.math("ADD", m.math("MULTIPLY", m.noise(at, 3, 5), 0.16), rough - 0.08))
    m.set(Base_Color=m.mix(m.ramp(m.noise(at, 1.1, 6, 0.6), (0.3, 0.0), (0.75, 0.13)), color, "#b4aea4"))
    return m.bump((m.noise(at, 1.6, 2), waves), (m.noise(at, 230, 3, 0.6), stipple)).m


def cardboard():
    m = Mat("cardboard")
    at = m.uv()
    fibres = m.noise(m.stretch(at, 900, 90), 1.0, 4, 0.7)
    blotch = m.noise(at, 5, 6, 0.65)
    flutes = m.math("SINE", m.math("MULTIPLY", m.add("ShaderNodeSeparateXYZ", at, out=0), 2 * math.pi / 0.0066))
    c = m.ramp(m.math("ADD", m.math("MULTIPLY", fibres, 0.45), m.math("MULTIPLY", blotch, 0.55)), (0.25, "#8f683f"), (0.5, "#ab8153"), (0.78, "#bf9768"))
    c = m.mix(1.0, c, m.ramp(m.attr("tone"), (0.0, "#d5cdc4"), (1.0, "#ffffff")), "MULTIPLY")
    m.set(Base_Color=c, Roughness=0.86)
    return m.bump((blotch, 0.0014), (flutes, 0.00007), (fibres, 0.00005)).m


def linen():
    """Thin enough for the sun to come through."""
    m = Mat("linen")
    at = m.uv()
    warp, weft = (m.math("SINE", m.math("MULTIPLY", m.add("ShaderNodeSeparateXYZ", at, out=i), 2 * math.pi / 0.0011)) for i in (0, 1))
    slub = m.noise(m.stretch(at, 30, 900), 1.0, 3)
    c = m.mix(m.math("MULTIPLY", slub, 0.3), "#f3eee4", "#cfc4b0")
    soft = m.add("ShaderNodeBsdfDiffuse", c)
    through = m.add("ShaderNodeBsdfTranslucent", c)
    clear = m.add("ShaderNodeBsdfTransparent")
    a = m.add("ShaderNodeMixShader", 0.52, soft, through)
    holes = m.math("ADD", 0.1, m.math("MULTIPLY", m.math("MULTIPLY", warp, weft), 0.08))
    m.t.links.new(m.add("ShaderNodeMixShader", holes, a, clear), m.out.inputs[0])
    return m.m


def picture(name, path, strength, rough=0.09, punch=True):
    """A lit display behind glass."""
    m = Mat(name, Base_Color="#050506", Roughness=rough, Specular_IOR_Level=0.5)
    n = m.t.nodes.new("ShaderNodeTexImage")
    n.image = bpy.data.images.load(str(path))
    n.extension = "EXTEND"
    shift = m.t.nodes.new("ShaderNodeMapping")
    shift.name = "shift"
    m.t.links.new(m.uv(), shift.inputs[0])
    m.t.links.new(shift.outputs[0], n.inputs[0])
    # A screen keeps its contrast in a bright room; without this the tone curve bleaches it.
    c, deep = m.t.nodes.new("ShaderNodeHueSaturation"), m.t.nodes.new("ShaderNodeGamma")
    c.inputs["Saturation"].default_value, deep.inputs[1].default_value = (1.12, 1.22) if punch else (1, 1)
    m.t.links.new(n.outputs[0], deep.inputs[0]); m.t.links.new(deep.outputs[0], c.inputs["Color"])
    m.set(Emission_Color=c.outputs[0], Emission_Strength=strength)
    return m.m


# MARK: Shapes

def link(o, parent=None):
    bpy.context.scene.collection.objects.link(o)
    if parent: o.parent = parent
    return o


def form(name, points, faces, mat=None, at=(0, 0, 0), turn=(0, 0, 0), uvs=None, tone=None, smooth=None, parent=None):
    """`uvs` is a pair for each corner of each face. `tone` is a number for each face."""
    d = bpy.data.meshes.new(name)
    d.from_pydata(points, [], faces)
    if uvs is not None: d.uv_layers.new(name="UVMap").data.foreach_set("uv", np.asarray(uvs, np.float32).ravel())
    if tone is not None: d.attributes.new("tone", "FLOAT", "FACE").data.foreach_set("value", np.asarray(tone, np.float32))
    if smooth is not None: d.shade_smooth() if smooth >= 180 else d.set_sharp_from_angle(angle=math.radians(smooth))
    if mat: d.materials.append(mat)
    o = link(bpy.data.objects.new(name, d), parent)
    o.location, o.rotation_euler = at, turn
    return o


def box(name, size, at, mat=None, round=0.002, turn=(0, 0, 0), grain=None, tone=None, segments=2, parent=None):
    """UVs in metres, running along `grain`: 0, 1 or 2, or the longest side."""
    x, y, z = (s / 2 for s in size)
    pts = [(a * x, b * y, c * z) for a in (-1, 1) for b in (-1, 1) for c in (-1, 1)]
    faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    g = grain if grain is not None else max(range(3), key=lambda i: size[i])
    jump = random.random() * 40
    uvs = []
    for f in faces:
        axis = next(i for i in range(3) if len({round_(pts[k][i]) for k in f}) == 1)
        along = g if g != axis else next(i for i in range(3) if i != axis)
        across = next(i for i in range(3) if i not in (axis, along))
        uvs += [(pts[k][across] + jump, pts[k][along] + jump) for k in f]
    o = form(name, pts, faces, mat, at, turn, uvs, [random.random() if tone is None else tone] * 6, parent=parent)
    if round:
        b = o.modifiers.new("round", "BEVEL")
        b.width, b.segments, b.limit_method, b.harden_normals = min(round, min(size) * 0.49), segments, "ANGLE", True
        o.data.shade_smooth()
    return o


def round_(v): return round(v, 6)


def tube(name, points, radius, mat, parent=None, smooth=True, cyclic=False, res=6):
    c = bpy.data.curves.new(name, "CURVE")
    c.dimensions, c.bevel_depth, c.bevel_resolution, c.use_fill_caps, c.resolution_u = "3D", radius, res, True, 16
    s = c.splines.new("NURBS" if smooth else "POLY")
    s.points.add(len(points) - 1)
    for p, q in zip(s.points, points): p.co = (*q, 1)
    s.use_cyclic_u = cyclic
    if smooth: s.use_endpoint_u, s.order_u = not cyclic, min(4, len(points))
    c.materials.append(mat)
    return link(bpy.data.objects.new(name, c), parent)


def lathe(name, profile, mat, at=(0, 0, 0), steps=96, parent=None, sharp=40, turn=(0, 0, 0)):
    n = len(profile)
    pts = [(r * math.cos(a), r * math.sin(a), z) for a in (2 * math.pi * i / steps for i in range(steps)) for r, z in profile]
    faces, uvs = [], []
    long = np.cumsum([0] + [math.dist(a, b) for a, b in zip(profile, profile[1:])])
    for i in range(steps):
        j = (i + 1) % steps
        for k in range(n - 1):
            faces.append((i * n + k, j * n + k, j * n + k + 1, i * n + k + 1))
            uvs += [(i / steps, long[k]), ((i + 1) / steps, long[k]), ((i + 1) / steps, long[k + 1]), (i / steps, long[k + 1])]
    return form(name, pts, faces, mat, at, turn, uvs, [0.5] * len(faces), sharp, parent)


def plate(name, w, h, deep, corner, mat, at=(0, 0, 0), turn=(0, 0, 0), round=0.0006, parent=None, steps=12):
    """A slab with rounded corners, w by h, its face looking up +z at `at`. UVs run 0 to 1 over the face."""
    edge = []
    for cx, cy, a in ((1, 1, 0), (-1, 1, 90), (-1, -1, 180), (1, -1, 270)):
        for i in range(steps + 1):
            t = math.radians(a + 90 * i / steps)
            edge.append((cx * (w / 2 - corner) + corner * math.cos(t), cy * (h / 2 - corner) + corner * math.sin(t)))
    n = len(edge)
    pts = [(x, y, 0) for x, y in edge] + [(x, y, -deep) for x, y in edge]
    faces = [tuple(range(n)), tuple(range(2 * n - 1, n - 1, -1))] + [(i, i + n, (i + 1) % n + n, (i + 1) % n) for i in range(n)]
    uvs = [(pts[k][0] / w + 0.5, pts[k][1] / h + 0.5) for f in faces for k in f]
    o = form(name, pts, faces, mat, at, turn, uvs, [0.5] * len(faces), parent=parent)
    if round:
        b = o.modifiers.new("round", "BEVEL")
        b.width, b.segments, b.limit_method, b.angle_limit, b.harden_normals = min(round, deep * 0.49), 3, "ANGLE", math.radians(50), True
        o.data.shade_smooth()
    return o


def words(name, text, size, at, turn, mat, font=None, parent=None, spread=1.0):
    c = bpy.data.curves.new(name, "FONT")
    c.body, c.size, c.align_x, c.align_y, c.extrude, c.space_character = text, size, "CENTER", "CENTER", 0.00002, spread
    if font: c.font = bpy.data.fonts.load(font, check_existing=True)
    c.materials.append(mat)
    o = link(bpy.data.objects.new(name, c), parent)
    o.location, o.rotation_euler = at, turn
    return o


# MARK: The apartment

def floor(oak, gap):
    """Real blocks in a herringbone, each lying a hair off level, which is what makes a wooden floor glint."""
    wide, long, seam, lip = 0.088, 0.528, 0.00045, 0.0010
    pts, faces, uvs, tone = [], [], [], []
    turn = Matrix.Rotation(math.radians(45), 2)
    rnd = random.Random(4)
    def block(x, y, w, h):
        c = turn @ Vector((x + w / 2, y + h / 2))
        if not (WEST - 0.6 < c.x < EAST + 0.6 and SOUTH - 0.6 < c.y < NORTH + 0.6): return
        flat, k = w > h, len(pts)
        tilt, rise, jump, t = (rnd.gauss(0, 0.0011), rnd.gauss(0, 0.0004)), rnd.gauss(0, 0.00007), rnd.random() * 60, rnd.random()
        for inset, drop in ((lip, 0), (seam, 0.0004)):
            for a, b in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
                dx, dy = a * (w / 2 - inset), b * (h / 2 - inset)
                p = turn @ Vector((x + w / 2 + dx, y + h / 2 + dy))
                pts.append((p.x, p.y, rise - drop + dx * tilt[flat] + dy * tilt[not flat]))
        for f in ((0, 1, 2, 3), (4, 5, 1, 0), (5, 6, 2, 1), (6, 7, 3, 2), (7, 4, 0, 3)):
            faces.append(tuple(k + i for i in f))
            for i in f:
                a, b = ((-1, -1), (1, -1), (1, 1), (-1, 1))[i % 4]
                u, v = a * w / 2, b * h / 2
                uvs.append((v + jump, u + jump) if flat else (u + jump, v + jump))
            tone.append(t)
    for i in range(-90, 90):
        for j in range(-14, 14):
            ox, oy = i * wide + j * long, i * wide - j * long
            block(ox, oy, long, wide)
            block(ox + long, oy + wide - long, wide, long)
    form("floor", pts, faces, oak, uvs=uvs, tone=tone)
    box("under the floor", (EAST - WEST + 1, SOUTH * -1 + NORTH + 1, 0.05), ((EAST + WEST) / 2, (SOUTH + NORTH) / 2, -0.0285), gap, round=0)


def wall_with_holes(name, holes, mat, plaster_in):
    """The west wall, with its windows cut as real openings 0.26 deep."""
    edges = sorted({SOUTH, NORTH} | {e for m, w in holes for e in (m - w / 2, m + w / 2)})
    for a, b in zip(edges, edges[1:]):
        hole = any(abs((a + b) / 2 - m) < w / 2 for m, w in holes)
        for lo, hi in ([(0, SILL), (HEAD, TOP)] if hole else [(0, TOP)]):
            box(name, (0.26, b - a, hi - lo), (WEST - 0.13, (a + b) / 2, (lo + hi) / 2), mat, round=0)


def skirting(white, a, b, turn):
    """Along a line on the floor from a to b."""
    a, b = Vector(a), Vector(b)
    long, mid = (b - a).length, (a + b) / 2
    o = box("skirting", (long, 0.016, 0.105), (0, 0, 0), white, round=0.001)
    top = box("skirting bead", (long, 0.01, 0.022), (0, -0.001, 0.0625), white, round=0.0045, segments=4)
    shoe = box("skirting shoe", (long, 0.012, 0.012), (0, 0.011 * -1, -0.0465), white, round=0.005, segments=4)
    for p in (o, top, shoe):
        off = Vector(p.location)
        p.location = Vector((mid.x, mid.y, 0.0525)) + Matrix.Rotation(turn, 3, "Z") @ off
        p.rotation_euler = (0, 0, turn)


def panel(white, x, w, low, high):
    """Picture-frame moulding on the north wall."""
    y = NORTH - 0.006
    for wide, deep, inset in ((0.03, 0.012, 0), (0.012, 0.02, 0.009)):
        for size, at in (((w, deep, wide), (x, y, low + inset)), ((w, deep, wide), (x, y, high - inset)),
                         ((wide, deep, high - low), (x - w / 2 + inset, y, (low + high) / 2)), ((wide, deep, high - low), (x + w / 2 - inset, y, (low + high) / 2))):
            box("moulding", tuple(s - 2 * inset if s > 0.2 else s for s in size), at, white, round=0.004, segments=3)


def window(white, steel, middle, wide):
    """Two tall sashes with glazing bars, whose shadow falls across the room."""
    high = HEAD - SILL
    def bar(size, at): box("window", size, (WEST - 0.17 + at[0], middle + at[1], SILL + at[2]), white, round=0.004, segments=3)
    for s in (-1, 1):
        bar((0.07, 0.05, high), (0, s * (wide / 2 - 0.025), high / 2))
        for y in (0.026, wide / 2 - 0.075): bar((0.045, 0.052, high - 0.1), (0.02, s * y, high / 2))
        for z in (0.09, high - 0.07): bar((0.045, wide / 2 - 0.08, 0.07 if z < 1 else 0.055), (0.02, s * wide / 4, z))
        for z in (0.36, 0.68): bar((0.03, wide / 2 - 0.1, 0.022), (0.02, s * wide / 4, high * z))
    for z in (0.025, high - 0.02): bar((0.07, wide, 0.05), (0, 0, z))
    box("sill", (0.34, wide + 0.14, 0.032), (WEST - 0.06, middle, SILL - 0.012), white, round=0.008, segments=4)
    lathe("window handle", [(0, 0.012), (0.012, 0.012), (0.013, 0.008), (0.013, 0)], steel, (WEST - 0.125, middle + 0.026, SILL + 0.95), turn=(0, math.pi / 2, 0))
    box("window lever", (0.012, 0.014, 0.11), (WEST - 0.1, middle + 0.026, SILL + 0.9), steel, round=0.005, segments=4)


def curtain(cloth, start, end, seed, x=WEST + 0.12):
    """Hangs in folds that open out toward the floor, from a rod just under the ceiling."""
    rnd = random.Random(seed)
    rows, cols = 60, 420
    folds = [(rnd.uniform(6.5, 9.5), rnd.uniform(0, 7), 0.034), (rnd.uniform(14, 19), rnd.uniform(0, 7), 0.012), (rnd.uniform(2, 3), rnd.uniform(0, 7), 0.018)]
    pts, faces, uvs = [], [], []
    full = abs(end - start) * 2.1
    for r in range(rows + 1):
        t = r / rows
        z = 2.7 - t * 2.685
        spread = 0.86 + 0.14 * t ** 0.7
        for c in range(cols + 1):
            s = c / cols
            y = (start + end) / 2 + (s - 0.5) * (end - start) * spread
            d = sum(a * math.sin(f * s * 2 * math.pi * abs(end - start) / 0.6 + p + 0.5 * t * math.sin(p + 3 * s)) for f, p, a in folds) * (0.72 + 0.4 * t)
            sway = 0.006 * math.sin(3 * t + seed)
            pts.append((x + d + sway, y + 0.012 * math.cos(folds[0][0] * s * 9 + folds[0][1]) * (0.5 + t), z + (0.004 * math.sin(s * 40 + seed) if r == rows else 0)))
    for r in range(rows):
        for c in range(cols):
            i = r * (cols + 1) + c
            faces.append((i, i + 1, i + cols + 2, i + cols + 1))
            uvs += [((c + a) / cols * full, (r + b) / rows * 2.685) for a, b in ((0, 0), (1, 0), (1, 1), (0, 1))]
    form("curtain", pts, faces, cloth, uvs=uvs, smooth=180)


def radiator(white, middle, sections=13):
    x, step = WEST + 0.1, 0.062
    for i in range(sections):
        y = middle + (i - (sections - 1) / 2) * step
        for dx in (-0.036, 0.036):
            tube("radiator", [(x + dx, y, 0.1), (x + dx, y, 0.43)], 0.0145, white, smooth=False, res=5)
        for z in (0.1, 0.43):
            o = box("radiator head", (0.108, 0.05, 0.062), (x, y, z), white, round=0.024, segments=5)
    for z in (0.1, 0.43): tube("radiator pipe", [(x, middle - sections * step / 2, z), (x, middle + sections * step / 2, z)], 0.017, white, smooth=False)
    for s in (-1, 1): box("radiator foot", (0.07, 0.03, 0.085), (x, middle + s * step * (sections / 2 - 1), 0.043), white, round=0.008)
    end = middle + sections * step / 2
    tube("radiator feed", [(x, end, 0.1), (x, end + 0.05, 0.1), (x, end + 0.07, 0.1), (x, end + 0.07, 0.07), (x, end + 0.07, 0.0)], 0.008, white)


def moving_box(card, tape, ink, size, at, turn=0.0, label=None, side="south", font=None, open_=False, skew=0.0):
    """A closed moving box: flaps that nearly meet, tape down the middle and over the edges, and somebody's handwriting."""
    w, d, h = size
    hold = link(bpy.data.objects.new("moving box", None))
    hold.location, hold.rotation_euler = at, (0, 0, turn)
    t = 0.0045
    shade = random.random()
    walls = [((w, t, h), (0, -d / 2 + t / 2, h / 2)), ((w, t, h), (0, d / 2 - t / 2, h / 2)), ((t, d - 2 * t, h), (-w / 2 + t / 2, 0, h / 2)), ((t, d - 2 * t, h), (w / 2 - t / 2, 0, h / 2))]
    for s, p in walls: box("box side", s, p, card, round=0.0016, grain=2, tone=shade, parent=hold)
    if open_:
        for s, p, r in (((w, d * 0.48, t), (0, -d / 2 - d * 0.2, h - 0.085), (math.radians(28), 0, 0)), ((w, d * 0.48, t), (0, d / 2 + d * 0.15, h + 0.13), (math.radians(48), 0, 0)),
                        ((w * 0.45, d, t), (-w / 2 - w * 0.17, 0, h - 0.09), (0, math.radians(-33), 0)), ((w * 0.45, d, t), (w / 2 + w * 0.18, 0, h - 0.06), (0, math.radians(24), 0))):
            box("box flap", s, p, card, round=0.0016, turn=r, tone=shade, grain=1, parent=hold)
    else:
        for s in (-1, 1): box("box flap", (w - 0.001, d / 2 - 0.0012, t), (0, s * (d / 4 + 0.0003), h + t / 2), card, round=0.0016, turn=(s * -0.006, skew * 0.002, 0), tone=shade, grain=1, parent=hold)
        box("tape", (w + 0.0012, 0.05, 0.0003), (0, 0.001, h + t + 0.0009), tape, round=0, parent=hold)
        for s in (-1, 1): box("tape end", (0.0003, 0.05, 0.075), (s * (w / 2 + 0.0008), 0.001, h - 0.032), tape, round=0, parent=hold)
    for s in (-1, 1): # hand holes
        o = plate("hand hole", 0.09, 0.03, 0.0004, 0.0149, ink, (s * (w / 2 + 0.0002), 0, h * 0.74), (math.pi / 2, 0, s * math.pi / 2), round=0, parent=hold)
    if label:
        text, high, dx, dz, lean = label
        spin, spot = {"south": (0, (dx, -d / 2 - 0.0004, h * dz)), "east": (math.pi / 2, (w / 2 + 0.0004, dx, h * dz))}[side]
        words("handwriting", text, high, spot, (math.pi / 2, lean, spin), ink, font, hold)
    return hold


def laptop(at, turn, screen_picture, brightness, open_=108):
    """No particular make."""
    metal = Mat("aluminium", Base_Color="#8f9196", Metallic=1.0, Roughness=0.36)
    metal.bump((metal.noise(metal.here(), 2600, 2), 0.000006))
    black, key, legend = Mat("bezel", Base_Color="#060607", Roughness=0.12).m, Mat("keys", Base_Color="#0c0c0d", Roughness=0.5).m, Mat("legends", Base_Color="#b9b9bb", Roughness=0.6).m
    hold = link(bpy.data.objects.new("laptop", None))
    hold.location, hold.rotation_euler = at, (0, 0, turn)
    w, d, t = 0.312, 0.222, 0.0112
    plate("laptop base", w, d, t, 0.012, metal.m, (0, 0, t + 0.0012), parent=hold, round=0.0022)
    plate("keyboard well", 0.272, 0.108, 0.0006, 0.004, key, (0, 0.036, t + 0.00135), round=0, parent=hold)
    rows = ["⎋1234567890-=", "⇥QWERTYUIOP[]", "⇪ASDFGHJKL;'", "⇧ZXCVBNM,./"]
    gap, unit = 0.0021, 0.01905
    for r, row in enumerate(rows):
        lead = (1.0, 1.5, 1.75, 2.25)[r]
        x = -0.136
        last = 0.136
        for i, ch in enumerate(row):
            wide = lead * unit if i == 0 else unit
            if i == len(row) - 1 and False: wide = last - x
            c = x + wide / 2
            plate("key", wide - gap, 0.0168, 0.001, 0.0022, key, (c, 0.079 - r * unit, t + 0.0023), round=0.0004, parent=hold, steps=4)
            if i: words("legend", ch, 0.0066, (c, 0.079 - r * unit, t + 0.0024), (0, 0, 0), legend, "/System/Library/Fonts/Helvetica.ttc", hold)
            x += wide
        if last - x > 0.004: plate("key", last - x - gap / 2, 0.0168, 0.001, 0.0022, key, ((last + x) / 2, 0.079 - r * unit, t + 0.0023), round=0.0004, parent=hold, steps=4)
    for i in range(14): plate("key", 0.0174, 0.008, 0.001, 0.0018, key, (-0.1264 + i * 0.01944, 0.0935, t + 0.0023), round=0.0004, parent=hold, steps=4)
    x = -0.136
    for wide in (1, 1, 1, 1.25, 5, 1.25, 1, 1, 1, 1.05):
        u = wide * unit * 14.28 / 14.55
        plate("key", u - gap, 0.0168, 0.001, 0.0022, key, (x + u / 2, 0.079 - 4 * unit, t + 0.0023), round=0.0004, parent=hold, steps=4)
        x += u
    plate("trackpad", 0.13, 0.08, 0.0003, 0.006, metal.m, (0, -0.066, t + 0.00142), round=0.0001, parent=hold)
    plate("trackpad gap", 0.1308, 0.0808, 0.0003, 0.0064, black, (0, -0.066, t + 0.00126), round=0, parent=hold)
    lid = link(bpy.data.objects.new("lid", None), hold)
    lid.location, lid.rotation_euler = (0, d / 2 - 0.004, t + 0.002), (math.radians(open_ - 180) + math.pi, 0, 0)
    lid.rotation_euler = (math.radians(180 - open_) * -1 + math.pi / 2 - math.pi / 2, 0, 0)
    lid.rotation_euler = (math.radians(open_), 0, 0)
    # In the lid's own space the display looks up +z, with its top at +y... the hinge turns that to face you.
    face = link(bpy.data.objects.new("face", None), lid)
    face.rotation_euler = (math.radians(-90) + math.radians(90), 0, 0)
    face.location = (0, 0.106, 0)
    plate("lid shell", w, 0.212, 0.0042, 0.012, metal.m, (0, 0, -0.0004), parent=face, round=0.0018)
    plate("lid glass", w - 0.003, 0.209, 0.0005, 0.0108, black, (0, 0, 0.0001), parent=face, round=0.0002)
    shown = plate("display", 0.3003, 0.1945, 0.0001, 0.0045, picture("page", screen_picture, brightness), (0, 0.0025, 0.00022), parent=face, round=0)
    tube("hinge", [(-0.12, 0.0, -0.002), (0.12, 0.0, -0.002)], 0.0042, black, parent=lid, smooth=False)
    return hold, shown


def phone(at, turn, screen_picture, brightness):
    """No particular make either. Its screen looks along -y before turning, middle at `at`."""
    w, h, t = 0.0719, 0.1498, 0.0087
    metal = Mat("titanium", Base_Color="#6f6b66", Metallic=1.0, Roughness=0.3).m
    glass = Mat("front glass", Base_Color="#020202", Roughness=0.05).m
    hold = link(bpy.data.objects.new("phone", None))
    hold.location, hold.rotation_euler = at, turn
    up = link(bpy.data.objects.new("phone face", None), hold)
    up.rotation_euler = (math.pi / 2, 0, 0)
    plate("phone frame", w, h, t, 0.0125, metal, (0, 0, t / 2), parent=up, round=0.0021, steps=20)
    plate("phone glass", w - 0.0016, h - 0.0016, 0.0006, 0.0117, glass, (0, 0, t / 2 + 0.0003), parent=up, round=0.0003, steps=20)
    shown = plate("phone display", w - 0.0046, h - 0.0046, 0.0001, 0.0102, picture("phone picture", screen_picture, brightness, 0.05, punch=False), (0, 0, t / 2 + 0.00036), parent=up, round=0, steps=20)
    plate("island", 0.0205, 0.0059, 0.0001, 0.00294, glass, (0, h / 2 - 0.0094, t / 2 + 0.00042), parent=up, round=0)
    for z, long in ((0.021, 0.0115), (0.004, 0.0115), (0.038, 0.007)): box("phone button", (0.0006, 0.0028, long), (-w / 2 - 0.0002, 0, z), metal, round=0.0003, parent=hold)
    box("phone button", (0.0006, 0.0028, 0.018), (w / 2 + 0.0002, 0, 0.012), metal, round=0.0003, parent=hold)
    plate("camera bump", 0.066, 0.034, 0.003, 0.012, metal, (0, 0.052, -t / 2 + 0.0002), parent=up, round=0.001)
    return hold, shown


def stand(at, high):
    """A little desk tripod gripping the phone's sides, low enough to leave its camera clear."""
    dull = Mat("stand", Base_Color="#141414", Roughness=0.42).m
    rubber = Mat("stand rubber", Base_Color="#0a0a0a", Roughness=0.8).m
    x, y, z = at
    top = z + high
    for a in (100, 220, 340):
        c, s = math.cos(math.radians(a)), math.sin(math.radians(a))
        tube("stand leg", [(x + 0.01 * c, y + 0.01 * s, top - 0.02), (x + 0.075 * c, y + 0.075 * s, z + 0.005)], 0.0045, dull, smooth=False)
        lathe("stand foot", [(0, 0), (0.0065, 0), (0.007, 0.004), (0.006, 0.011), (0, 0.012)], rubber, (x + 0.076 * c, y + 0.076 * s, z), steps=32)
    lathe("stand head", [(0, -0.03), (0.013, -0.03), (0.0145, -0.026), (0.0145, -0.012), (0.011, -0.006), (0.0105, 0.004), (0, 0.006)], dull, (x, y, top), steps=48)
    box("clamp foot", (0.05, 0.022, 0.007), (x, y - 0.002, top + 0.006), dull, round=0.0025)
    box("clamp lip", (0.05, 0.004, 0.013), (x, y - 0.0105, top + 0.012), dull, round=0.0015)
    box("clamp back", (0.03, 0.005, 0.045), (x, y + 0.0095, top + 0.027), dull, round=0.002)
    return top + 0.0095


def mug(at, turn=0.0):
    clay = Mat("mug", Roughness=0.32, Coat_Weight=0.3, Coat_Roughness=0.15)
    speck = clay.ramp(clay.noise(clay.here(), 520, 2, 0.6), (0.29, 1.0), (0.33, 0.0))
    clay.set(Base_Color=clay.mix(speck, "#dcd3c2", "#5d4a36"))
    clay.bump((clay.noise(clay.here(), 60, 3), 0.0002))
    hold = link(bpy.data.objects.new("mug", None))
    hold.location, hold.rotation_euler = at, (0, 0, turn)
    lathe("mug", [(0, 0.001), (0.029, 0.0), (0.0335, 0.003), (0.0385, 0.02), (0.0402, 0.05), (0.0405, 0.088), (0.0398, 0.0905), (0.0385, 0.0903), (0.0372, 0.088), (0.0368, 0.05), (0.035, 0.02), (0.03, 0.008), (0, 0.006)], clay.m, parent=hold, sharp=60)
    lathe("coffee", [(0, 0.071), (0.0368, 0.071)], Mat("coffee", Base_Color="#1a0c05", Roughness=0.06).m, parent=hold)
    tube("mug handle", [(0.038, 0, 0.074), (0.06, 0, 0.078), (0.07, 0, 0.054), (0.06, 0, 0.026), (0.037, 0, 0.022)], 0.0052, clay.m, hold)
    return hold


def room(screen_picture, brightness=5.0):
    random.seed(7)
    s = bpy.context.scene
    for o in list(bpy.data.objects): bpy.data.objects.remove(o)
    oak = wood("oak floor", "#c6aa86", "#b39570", "#93765a", rough=0.36, coat=0.35, fine=2.3, figure=0.42)
    wall, white = paint("wall", "#e6e5e2"), paint("woodwork", "#eeece7", rough=0.36, stipple=0.00003, waves=0.0004)
    ceiling = paint("ceiling", "#ecebe8", rough=0.8)
    steel = Mat("steel", Base_Color="#b9b7b2", Metallic=1.0, Roughness=0.28).m
    floor(oak, Mat("floor gap", Base_Color="#120b06", Roughness=0.9).m)
    wide, deep = EAST - WEST, NORTH - SOUTH
    box("north wall", (wide + 0.6, 0.2, TOP), ((EAST + WEST) / 2, NORTH + 0.1, TOP / 2), wall, round=0)
    box("south wall", (wide + 0.6, 0.2, TOP), ((EAST + WEST) / 2, SOUTH - 0.1, TOP / 2), wall, round=0)
    box("east wall", (0.2, deep, TOP), (EAST + 0.1, (NORTH + SOUTH) / 2, TOP / 2), wall, round=0)
    box("ceiling", (wide + 0.9, deep + 0.6, 0.2), ((EAST + WEST) / 2, (NORTH + SOUTH) / 2, TOP + 0.1), ceiling, round=0)
    wall_with_holes("west wall", WINDOWS, wall, white)
    skirting(white, (WEST, NORTH - 0.008), (EAST, NORTH - 0.008), 0)
    skirting(white, (EAST - 0.008, NORTH), (EAST - 0.008, SOUTH), -math.pi / 2)
    skirting(white, (WEST + 0.008, SOUTH), (WEST + 0.008, NORTH), math.pi / 2)
    for x, w in ((-1.62, 1.35), (0.25, 1.75), (2.27, 1.7)): panel(white, x, w, 0.28, 2.42)
    for i, (z, d) in enumerate(((TOP - 0.015, 0.07), (TOP - 0.045, 0.045), (TOP - 0.072, 0.02))):
        box("cornice", (wide, d, 0.03), ((EAST + WEST) / 2, NORTH - d / 2, z), white, round=0.006, segments=3)
        box("cornice", (d, deep, 0.03), (EAST - d / 2, (NORTH + SOUTH) / 2, z), white, round=0.006, segments=3)
        box("cornice", (d, deep, 0.03), (WEST + d / 2, (NORTH + SOUTH) / 2, z), white, round=0.006, segments=3)
    cloth = linen()
    for i, (m, w) in enumerate(WINDOWS):
        window(white, steel, m, w)
        radiator(white, m)
        curtain(cloth, m - w / 2 - 0.3, m - w / 2 + 0.06, 3 + i * 2)
        curtain(cloth, m + w / 2 - 0.06, m + w / 2 + 0.34, 4 + i * 2)
    tube("curtain rod", [(WEST + 0.12, SOUTH + 0.2, 2.715), (WEST + 0.12, NORTH - 0.5, 2.715)], 0.011, Mat("rod", Base_Color="#1c1a18", Metallic=0.6, Roughness=0.4).m, smooth=False)
    # A socket, and the laptop's lead trailing to it.
    socket = box("socket", (0.074, 0.008, 0.115), (-0.86, NORTH - 0.004, 0.31), white, round=0.003)
    for z in (0.285, 0.335):
        for dx in (-0.0065, 0.0065): box("slot", (0.0022, 0.002, 0.008), (-0.86 + dx, NORTH - 0.0082, z), Mat("slot", Base_Color="#111111", Roughness=0.6).m, round=0)

    card, ink = cardboard(), Mat("marker", Base_Color="#17161a", Roughness=0.7).m
    tape = Mat("tape", Base_Color="#a87a43", Roughness=0.18, Coat_Weight=0.4)
    tape.bump((tape.noise(tape.stretch(tape.here(), 60, 14, 60), 1.0, 3), 0.0006))
    hand = "/System/Library/Fonts/MarkerFelt.ttc"
    moving_box(card, tape.m, ink, (0.61, 0.46, 0.4), (-0.95, 0.12, 0), 0.05, ("BOOKS", 0.105, -0.05, 0.42, -0.05), font=hand)
    moving_box(card, tape.m, ink, (0.54, 0.42, 0.33), (-0.93, 0.13, 0.4062), -0.06, ("KITCHEN", 0.085, 0.02, 0.45, 0.04), font=hand)
    moving_box(card, tape.m, ink, (0.5, 0.4, 0.42), (-1.92, 1.72, 0), 0.32, ("BATHROOM", 0.062, 0, 0.5, 0.03), font=hand)
    moving_box(card, tape.m, ink, (0.43, 0.34, 0.3), (-1.9, 1.75, 0.4262), 0.12, ("MISC", 0.09, 0.01, 0.45, -0.06), font=hand)
    top = 0.4062 + 0.33 + 0.0062
    lap, shown = laptop((-0.96, 0.1, top), 0.0, screen_picture, brightness)
    lead = Mat("lead", Base_Color="#d9d7d2", Roughness=0.45).m
    tube("lead", [(-0.804, 0.17, top + 0.006), (-0.76, 0.172, top + 0.006), (-0.69, 0.19, top + 0.004), (-0.645, 0.2, top - 0.03), (-0.632, 0.24, 0.42), (-0.625, 0.3, 0.1), (-0.6, 0.42, 0.003), (-0.42, 0.75, 0.003), (-0.52, 1.2, 0.003),
                  (-0.9, 1.5, 0.003), (-0.98, 1.95, 0.003), (-0.88, 2.25, 0.003), (-0.86, 2.36, 0.03), (-0.86, 2.37, 0.2), (-0.86, NORTH - 0.04, 0.285)], 0.0019, lead)
    box("plug", (0.028, 0.036, 0.028), (-0.86, NORTH - 0.026, 0.285), lead, round=0.005, segments=4)
    mug((-0.725, 0.02, top), 2.5).scale = (0.9, 0.9, 0.9)
    roll = lathe("tape roll", [(0.038, 0), (0.054, 0), (0.0545, 0.0004), (0.0545, 0.0476), (0.054, 0.048), (0.038, 0.048), (0.038, 0)], tape.m, (-1.87, 1.62, 0.7324), turn=(0, 0, 0))
    light(s)
    return shown


def spare_box(at, size, label):
    """One more moving box, on its own."""
    tape = Mat("tape", Base_Color="#a87a43", Roughness=0.18, Coat_Weight=0.4)
    tape.bump((tape.noise(tape.stretch(tape.here(), 60, 14, 60), 1.0, 3), 0.0006))
    return moving_box(cardboard(), tape.m, Mat("marker", Base_Color="#17161a", Roughness=0.7).m, size, at, 0.12, label, font="/System/Library/Fonts/MarkerFelt.ttc")


def light(s):
    """Late afternoon: a low warm sun through the window bars, and a cooler sky filling in."""
    w = s.world or bpy.data.worlds.new("sky")
    s.world = w
    w.use_nodes = True
    w.node_tree.nodes.clear()
    n = w.node_tree.nodes
    out, back = n.new("ShaderNodeOutputWorld"), n.new("ShaderNodeBackground")
    at, split, ramp = n.new("ShaderNodeTexCoord"), n.new("ShaderNodeSeparateXYZ"), n.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].position, ramp.color_ramp.elements[0].color = 0.0, rgb("#6b5a4c")
    ramp.color_ramp.elements[1].position, ramp.color_ramp.elements[1].color = 0.6, rgb("#9cc0ee")
    e = ramp.color_ramp.elements.new(0.03); e.color = rgb("#ffe0bd")
    e = ramp.color_ramp.elements.new(0.16); e.color = rgb("#dfe6f2")
    L = w.node_tree.links.new
    L(at.outputs["Generated"], split.inputs[0]); L(split.outputs[2], ramp.inputs[0]); L(ramp.outputs[0], back.inputs[0]); L(back.outputs[0], out.inputs[0])
    back.inputs[1].default_value = 17
    sun = link(bpy.data.objects.new("sun", bpy.data.lights.new("sun", "SUN")))
    go = Vector((math.cos(math.radians(43)), math.sin(math.radians(43)), -math.tan(math.radians(15.5))))
    sun.rotation_euler = go.to_track_quat("-Z", "Y").to_euler()
    sun.data.energy, sun.data.angle, sun.data.color = 25, math.radians(1.1), rgb("#ffd9b0")[:3]
    for m, wide in WINDOWS:
        d = bpy.data.lights.new("portal", "AREA")
        d.shape, d.size, d.size_y = "RECTANGLE", HEAD - SILL, wide
        d.cycles.is_portal = True
        o = link(bpy.data.objects.new("portal", d))
        o.location, o.rotation_euler = (WEST - 0.26, m, (SILL + HEAD) / 2), (0, -math.pi / 2, 0)


# MARK: What gets pulled out

def made(path, name):
    """Loads a piece exactly as Pluck's workshop packed it. Returns its handle, its parts, and how far each flies when it bursts."""
    data = Path(path).read_bytes()
    assert data[:4] == b"PLK1"
    long = struct.unpack_from("<I", data, 4)[0]
    head, at = json.loads(data[8:8 + long]), 8 + long
    raw = []
    for p in head["parts"]:
        n, t = p["points"], p["triangles"]
        f = np.frombuffer(data, "<f4", n * 8, at); at += n * 32
        i = np.frombuffer(data, "<u4", t * 3, at).reshape(-1, 3); at += t * 12
        turn = lambda v: np.stack([v[:, 0], -v[:, 2], v[:, 1]], 1)
        raw.append((p, turn(f[:n * 3].reshape(-1, 3)), turn(f[n * 3:n * 6].reshape(-1, 3)), f[n * 6:].reshape(-1, 2), i))
    images = {}
    for i in head["images"]:
        with tempfile.TemporaryDirectory(prefix="film-") as d:
            f = Path(d) / f"{name}-{i['kind']}.jpg"
            f.write_bytes(data[at:at + i["bytes"]]); at += i["bytes"]
            images[i["kind"]] = bpy.data.images.load(str(f))
            images[i["kind"]].pack()
        if i["kind"] != "color": images[i["kind"]].colorspace_settings.name = "Non-Color"
    low, high = np.min([r[1].min(0) for r in raw], 0), np.max([r[1].max(0) for r in raw], 0)
    middle, reach = (low + high) / 2, float(np.linalg.norm(high - low)) / 2
    hold = link(bpy.data.objects.new(name, None))
    mats, parts = {}, []
    for p, pts, normals, uv, tri in raw:
        look = (p["opacity"], p["glow"])
        if look not in mats:
            m = Mat(f"{name} {look}")
            def tex(k):
                n = m.t.nodes.new("ShaderNodeTexImage"); n.image = images[k]; return n.outputs[0]
            m.set(Base_Color=tex("color"))
            if "rough" in images: m.set(Roughness=tex("rough"))
            if "metal" in images: m.set(Metallic=tex("metal"))
            if "normal" in images: m.set(Normal=m.add("ShaderNodeNormalMap", 1.0, tex("normal")))
            if look[0] < 0.99: m.set(Alpha=max(look[0], 0.08))
            if look[1] > 0: m.set(Emission_Color=tex("color"), Emission_Strength=0.0); m.m["glow"] = look[1]
            mats[look] = m.m
        d = bpy.data.meshes.new(p["name"])
        d.vertices.add(len(pts)); d.vertices.foreach_set("co", (pts).astype(np.float32).ravel())
        d.loops.add(tri.size); d.loops.foreach_set("vertex_index", tri.astype(np.int32).ravel())
        d.polygons.add(len(tri)); d.polygons.foreach_set("loop_start", np.arange(0, tri.size, 3, np.int32))
        d.uv_layers.new(name="UVMap").data.foreach_set("uv", uv[tri.ravel()].astype(np.float32).ravel())
        # Without this, faces with no area can crash the line that sets the normals.
        d.validate()
        d.shade_smooth()
        d.normals_split_custom_set_from_vertices(normals.astype(np.float64).tolist())
        d.materials.append(mats[look])
        o = link(bpy.data.objects.new(p["name"], d), hold)
        c = (pts.min(0) + pts.max(0)) / 2 - middle
        away = c * 0.75 if np.linalg.norm(c) > 0.01 else np.array([0, 0, reach * 0.3])
        parts.append((o, Vector(away)))
    return {"hold": hold, "parts": parts, "middle": Vector(middle), "reach": reach, "size": Vector(high - low), "mats": list(mats.values()), "name": name,
            "yaw": math.radians(head["camera"]["yaw"]), "pitch": math.radians(head["camera"]["pitch"])}


def strong(t, saturation=1.3, value=0.62, over=0.55):
    """Holds on to bold colours, which the film's tone curve would turn pastel. Quiet ones are left alone."""
    for m in t["mats"]:
        tree = m.node_tree
        p = next(n for n in tree.nodes if n.type == "BSDF_PRINCIPLED")
        for name in ("Base Color", "Emission Color"):
            if not p.inputs[name].is_linked: continue
            c = p.inputs[name].links[0].from_socket
            split, k, hsv, mix = tree.nodes.new("ShaderNodeSeparateColor"), tree.nodes.new("ShaderNodeMapRange"), tree.nodes.new("ShaderNodeHueSaturation"), tree.nodes.new("ShaderNodeMix")
            split.mode, mix.data_type, k.interpolation_type = "HSV", "RGBA", "SMOOTHSTEP"
            hsv.inputs["Saturation"].default_value, hsv.inputs["Value"].default_value = saturation, value
            k.inputs[1].default_value, k.inputs[2].default_value = over + 0.12, over + 0.35
            tree.links.new(c, split.inputs[0]); tree.links.new(split.outputs[1], k.inputs[0]); tree.links.new(c, hsv.inputs["Color"])
            tree.links.new(k.outputs[0], mix.inputs[0]); tree.links.new(c, mix.inputs[6]); tree.links.new(hsv.outputs[0], mix.inputs[7])
            tree.links.new(mix.outputs[2], p.inputs[name])


# MARK: The camera

def set_up(wide, high, samples, scale=100, film="Filmic"):
    s = bpy.context.scene
    r = s.render
    r.engine, r.resolution_x, r.resolution_y, r.resolution_percentage, r.fps = "CYCLES", wide, high, scale, 30
    p = bpy.context.preferences.addons["cycles"].preferences
    p.compute_device_type = "METAL"; p.get_devices()
    for d in p.devices: d.use = d.type == "METAL"
    c = s.cycles
    c.device, c.samples, c.use_adaptive_sampling, c.adaptive_threshold = "GPU", samples, True, 0.02
    c.use_denoising, c.denoiser, c.denoising_use_gpu = True, "OPENIMAGEDENOISE", True
    c.max_bounces, c.diffuse_bounces, c.glossy_bounces, c.transmission_bounces, c.transparent_max_bounces = 10, 6, 4, 6, 12
    c.sample_clamp_indirect, c.caustics_reflective, c.caustics_refractive, c.blur_glossy = 6.0, False, False, 1.0
    c.use_light_tree = True
    r.use_persistent_data = True
    v = s.view_settings
    # The phone's own white balance, which takes most of the orange out of a low sun.
    # Filmic keeps an orange lamp orange in full sun, where AgX turns it pink.
    v.view_transform, v.look, v.exposure = (film, "Medium High Contrast", 0.22) if film == "Filmic" else (film, "AgX - Medium High Contrast", 0.35)
    v.use_white_balance, v.white_balance_temperature, v.white_balance_tint = True, 5000, 3
    r.image_settings.file_format = "PNG"
    cam = link(bpy.data.objects.new("camera", bpy.data.cameras.new("camera")))
    s.camera = cam
    d = cam.data
    # A phone's main camera: a small sensor, so nearly everything is sharp.
    d.sensor_fit, d.sensor_height, d.lens = "VERTICAL", 9.8, 9.8 / 2 / math.tan(math.radians(29))
    d.dof.use_dof, d.dof.aperture_fstop, d.clip_start = True, 4.2, 0.01
    return cam


def aim(cam, eye, at, roll=0.0, focus=None):
    cam.location = eye
    q = (Vector(at) - Vector(eye)).to_track_quat("-Z", "Y")
    cam.rotation_mode = "QUATERNION"
    cam.rotation_quaternion = q @ Euler((0, 0, roll)).to_quaternion()
    cam.data.dof.focus_distance = focus or (Vector(at) - Vector(eye)).length
