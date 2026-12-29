"""Films the launch video: shots.py <shot> <pieces folder> <shop folder> <out folder> [first] [last] [percent] [samples]
Things move by the app's own rules (Stage.swift, Solid.swift): they resist, swell out of the glass, come along at hand size, then
burst into their parts and snap together where they land. Only the hand holding the phone is made up."""
import json, math, random, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
import bpy
import numpy as np
from mathutils import Matrix, Quaternion, Vector
import room

FPS, WIDE, HIGH = 30, 1080, 1350
PAGE = (1440, 933)                                 # the shop page, in its own points
TILES = {"armchair": (98, 176, 620, 700, 700), "table-lamp": (846, 132, 546, 305, 305), "side-table": (846, 529.6, 546, 305, 305),
         "sideboard": (48, 132, 888, 330, 495)}         # left, top, width, height, how tall the whole photo would be
# Where everything ends up: spot, then how far it's turned after landing, in degrees.
HOME = {"armchair": ((0.34, 1.02, 0), 0), "side-table": ((1.05, 1.0, 0), 0), "table-lamp": ((1.05, 1.0, 0.5), 0), "sideboard": ((0.98, 2.13, 0), 0),
        "lamp": ((-0.42, 1.86, 0), 0), "guitar": ((-0.2, 1.98, 0), 0), "monstera": ((2.12, 1.8, 0), 0)}
FACES = {"armchair": 14, "side-table": -28, "table-lamp": 8, "sideboard": 0, "lamp": -8, "guitar": 14, "monstera": 20}


# The lamp's slow take-apart, which is the film's own and not the app's: how far each part floats up, then out (all in metres),
# and which side its label goes. The names are the ones Claude gave the parts when it built the lamp.
APART = {"foot pad": (0, 0), "body": (0.06, 0), "button ring": (0.06, 0.06), "button": (0.06, 0.11), "brass collar": (0.125, 0), "light cup": (0.165, 0), "diffuser": (0.225, 0),
         "arm ball": (0.25, 0.02), "shade arm": (0.275, 0.03), "arm mount": (0.30, 0.04), "shade lining": (0.41, 0), "shade": (0.57, 0)}
TAGS = [("shade", 1), ("shade lining", -1), ("shade arm", 1), ("diffuser", -1), ("light cup", 1), ("brass collar", -1), ("body", 1), ("button", -1)]


def smooth(x): x = min(max(x, 0), 1); return x * x * (3 - 2 * x)
def rz(a): return Matrix.Rotation(a, 3, "Z")
def rx(a): return Matrix.Rotation(a, 3, "X")


class Path3:
    """A smooth line through places at times, easing in and out of stops."""
    def __init__(self, *keys):
        self.t = np.array([k[0] for k in keys], float)
        self.v = np.array([np.atleast_1d(k[1]) for k in keys], float)
        d = np.diff(self.v, axis=0) / np.diff(self.t)[:, None]
        m = np.zeros_like(self.v)
        for i in range(1, len(keys) - 1):
            a, b = d[i - 1], d[i]
            m[i] = np.where(a * b > 0, 2 * a * b / np.where(a + b == 0, 1, a + b), 0)
        self.m = m
    def __call__(self, t):
        t = min(max(t, self.t[0]), self.t[-1])
        i = min(np.searchsorted(self.t, t, "right") - 1, len(self.t) - 2)
        h = self.t[i + 1] - self.t[i]; s = (t - self.t[i]) / h
        v = (2 * s**3 - 3 * s**2 + 1) * self.v[i] + (s**3 - 2 * s**2 + s) * h * self.m[i] + (-2 * s**3 + 3 * s**2) * self.v[i + 1] + (s**3 - s**2) * h * self.m[i + 1]
        return Vector(v) if len(v) > 1 else float(v[0])


def hand(t, seed, much=1.0):
    """The small sway of somebody holding a phone: metres, then radians."""
    r = random.Random(seed)
    out = []
    for sizes in ((0.0052, 0.0026, 0.0011, 0.0004), (0.0046, 0.0024, 0.0011, 0.0004)):
        for _ in range(3): out.append(much * sum(a * math.sin(2 * math.pi * f * r.uniform(0.85, 1.15) * t + r.uniform(0, 6.28)) for a, f in zip(sizes, (0.42, 0.97, 1.9, 3.7))))
    return Vector(out[:3]), out[3:]


class Film:
    def __init__(self, pieces, shop, shown, page, percent=100, samples=96):
        self.pieces = Path(pieces)
        real = Path(shop) / "listing.json"          # a real page the armchair comes off, if there is one: where it is on it
        self.listing = json.loads(real.read_text()) if real.exists() else None
        self.display = room.room(Path(shop) / page, 1.62)
        self.cam = room.set_up(WIDE, HIGH, samples, percent)
        self.things, self.lights = {}, {}
        bpy.context.view_layer.update()
        m = self.display.matrix_world
        self.at = lambda x, y: m @ Vector(((x / PAGE[0] - 0.5) * 0.3003, (0.5 - y / PAGE[1]) * 0.1945, 0.0004))
        self.out = m.to_3x3() @ Matrix(((1, 0, 0), (0, 0, 1), (0, -1, 0)))
        for n in shown: self.stand(self.thing(n))
        self.ring = self.dashes()

    def thing(self, name):
        t = room.made(self.pieces / f"{name}.bin", name)
        self.sewn(t)
        room.strong(t)
        if name == "armchair": room.strong(t, *(self.listing.get("color", (1, 1)) if self.listing else (1.0, 0.8)), -1)   # white cloth burns out in this sun
        if name == "armchair": self.loops(t)
        root, turn = (room.link(bpy.data.objects.new(f"{name} {k}", None)) for k in ("root", "turn"))
        turn.parent, t["hold"].parent = root, turn
        t["hold"].location = -t["middle"]
        root.rotation_mode = turn.rotation_mode = "QUATERNION"
        t.update(root=root, turn=turn, foot=max(math.hypot(t["size"].x, t["size"].y) / 2, 0.05))
        if name == "table-lamp": self.wire(t)
        self.things[name] = t
        return t

    def sewn(self, t):
        """Seams come and go with what they're sewn to."""
        box = lambda o: np.array([o.bound_box[0], o.bound_box[6]])
        whole, seams = [p for p in t["parts"] if "seam" not in p[0].name], [p for p in t["parts"] if "seam" in p[0].name]
        t["parts"] = whole[:]
        for o, _ in seams:
            mate = min(whole, key=lambda p: np.abs(box(p[0]) - box(o)).sum())
            t["parts"].insert(t["parts"].index(mate) + 1, (o, mate[1]))

    def loops(self, t):
        """Bouclé is made of little loops, too small for the workshop's pictures."""
        hard = [o for o, _ in t["parts"] if any(w in o.name.lower() for w in ("base", "plinth", "foot", "feet", "leg", "swivel", "ring", "wood"))]
        cloth = list(t["mats"])
        for m in cloth:
            if any(o.data.materials[0] == m for o in hard):
                plain = m.copy(); t["mats"].append(plain)
                for o in hard:
                    if o.data.materials[0] == m: o.data.materials[0] = plain
        for m in cloth:
            tree = m.node_tree
            p = next(n for n in tree.nodes if n.type == "BSDF_PRINCIPLED")
            at, curl, b = tree.nodes.new("ShaderNodeTexCoord"), tree.nodes.new("ShaderNodeTexVoronoi"), tree.nodes.new("ShaderNodeBump")
            bend = tree.nodes.new("ShaderNodeTexNoise")
            bend.inputs["Scale"].default_value, bend.inputs["Detail"].default_value = 210, 3
            curl.feature, curl.inputs["Scale"].default_value = "SMOOTH_F1", 175
            both = tree.nodes.new("ShaderNodeMath"); both.operation = "ADD"
            for n in (curl, bend): tree.links.new(at.outputs["Object"], n.inputs["Vector"])
            tree.links.new(curl.outputs["Distance"], both.inputs[0]); tree.links.new(bend.outputs[0], both.inputs[1])
            if p.inputs["Normal"].is_linked: tree.links.new(p.inputs["Normal"].links[0].from_socket, b.inputs["Normal"])
            b.inputs["Strength"].default_value, b.inputs["Distance"].default_value = 0.85, 0.0022
            tree.links.new(both.outputs[0], b.inputs["Height"]); tree.links.new(b.outputs[0], p.inputs["Normal"])

    def wire(self, t):
        """Lets the mushroom lamp come on: its glass shines, and some of that gets through the shade."""
        t["glows"] = []
        for o, _ in t["parts"]:
            how = {"diffuser": ("#ffd9a0", 14.0), "shade lining": ("#ffc27a", 5.0), "shade": (None, 1.1)}.get(o.name.split(".")[0])
            if o.name.startswith("diffuser"): o.visible_shadow = False
            if not how: continue
            m = o.data.materials[0].copy()
            o.data.materials[0] = m
            t["mats"].append(m)
            tree = m.node_tree
            end, p = (next(n for n in tree.nodes if n.type == k) for k in ("OUTPUT_MATERIAL", "BSDF_PRINCIPLED"))
            e, both = tree.nodes.new("ShaderNodeEmission"), tree.nodes.new("ShaderNodeAddShader")
            if how[0]: e.inputs[0].default_value = room.rgb(how[0])
            else: tree.links.new(p.inputs["Base Color"].links[0].from_socket, e.inputs[0])
            tree.links.new(p.outputs[0], both.inputs[0]); tree.links.new(e.outputs[0], both.inputs[1]); tree.links.new(both.outputs[0], end.inputs[0])
            t["glows"].append((e.inputs[1], how[1]))

    def stand(self, t):
        """Already in the room."""
        spot, _ = HOME[t["name"]]
        r = rz(math.radians(FACES[t["name"]]))
        t["root"].location, t["root"].rotation_quaternion, t["root"].scale = Vector(spot) + r @ t["middle"], (1, 0, 0, 0), (1, 1, 1)
        t["turn"].rotation_quaternion, t["turn"].scale = r.to_quaternion(), (1, 1, 1)

    def dashes(self):
        """The ring that shows where it will land."""
        glow = room.Mat("ring", Base_Color="#000000", Emission_Color=(1.0, 0.8, 0.55), Emission_Strength=9.0)
        pts, faces = [], []
        n = 30
        for i in range(n):
            a0, k = 2 * math.pi * i / n, len(pts)
            for j in range(7):
                a = a0 + 2 * math.pi / n * 0.6 * j / 6
                pts += [(r * math.cos(a), r * math.sin(a), 0) for r in (0.985, 1.015)]
            faces += [(k + 2 * j, k + 2 * j + 1, k + 2 * j + 3, k + 2 * j + 2) for j in range(6)]
        o = room.form("ring", pts, faces, glow.m)
        o.hide_render, o.visible_shadow, self.glow = True, False, glow.p.inputs["Emission Strength"]
        return o

    def sparks(self, at, when):
        m = room.Mat("spark", Base_Color="#000000", Emission_Color=(1, 0.95, 0.86), Emission_Strength=14.0).m
        r = random.Random(3)
        out = []
        for i in range(90):
            d = bpy.data.meshes.get("spark") or None
            if not d:
                d = bpy.data.meshes.new("spark"); s = 1.0
                d.from_pydata([(s, 0, 0), (-s, 0, 0), (0, s, 0), (0, -s, 0), (0, 0, s), (0, 0, -s)], [], [(0, 2, 4), (2, 1, 4), (1, 3, 4), (3, 0, 4), (2, 0, 5), (1, 2, 5), (3, 1, 5), (0, 3, 5)])
                d.materials.append(m)
            o = room.link(bpy.data.objects.new("spark", d))
            o.visible_shadow = o.visible_diffuse = o.visible_glossy = False
            way = Vector((r.gauss(0, 1), r.gauss(0, 1), r.gauss(0, 1))).normalized()
            out.append((o, way * r.uniform(0.25, 0.85), r.uniform(0.0006, 0.0015), r.uniform(0.3, 0.65)))
        def go(t):
            a = t - when
            for o, v, size, life in out:
                k = a / life
                o.hide_render = not 0 < k < 1
                o.location = at() + v * (1 - math.exp(-a * 4.5)) / 4.5 * 1.6 if a > 0 else at()
                o.scale = [size * max(1 - k, 0.01) ** 0.6] * 3
        return go

    def look(self, t, eye, at, shake=1.0, seed=1, vfov=58, roll=0.0, focus=None):
        d, r = hand(t, seed, shake)
        eye = Vector(eye) + d
        q = (Vector(at) - eye).to_track_quat("-Z", "Y") @ Quaternion((1, 0, 0), r[0]) @ Quaternion((0, 1, 0), r[1]) @ Quaternion((0, 0, 1), r[2] * 1.4 + roll)
        self.cam.rotation_mode, self.cam.location, self.cam.rotation_quaternion = "QUATERNION", eye, q
        self.cam.data.lens = 9.8 / 2 / math.tan(math.radians(vfov / 2))
        self.cam.data.dof.focus_distance = focus or (Vector(at) - eye).length
        self.view = (eye, q, math.tan(math.radians(vfov / 2)))
        return eye

    def ray(self, spot):
        """Through a place on the glass: 0 to 1 across and down."""
        eye, q, k = self.view
        return eye, (q @ Vector(((spot[0] * 2 - 1) * k * WIDE / HIGH, (1 - spot[1] * 2) * k, -1))).normalized()

    def seen(self, p):
        eye, q, k = self.view
        v = q.inverted() @ (Vector(p) - eye)
        return (v.x / -v.z / k / (WIDE / HIGH) + 1) / 2, (1 - v.y / -v.z / k) / 2


class Pull:
    """One thing, from the page to the floor. The same sums as Stage.step."""
    def __init__(self, film, name, press, let_go, build=1.5, start_held=False, apart=0):
        self.f, self.t, self.press, self.let_go, self.build, self.apart = film, film.thing(name), press, let_go, build, apart
        t = self.t
        if apart: t["parts"].sort(key=lambda p: APART[p[0].name.split(".")[0].rstrip(" 0123456789")][0])
        self.spot = Vector(HOME[name][0])
        self.state, self.lift, self.built, self.plucked, self.tension = "screen", 0.0, 0.0, None, 0.0
        # It leaves the page still shining like the page, and settles into the room's own light.
        self.lit = []
        for m in t["mats"]:
            p = next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
            if start_held or "glow" in m or not p.inputs["Base Color"].is_linked: continue
            # Lit from the front, over its left shoulder, as its photo was.
            tree = m.node_tree
            at, dot, k, mix = (tree.nodes.new("ShaderNode" + n) for n in ("TexCoord", "VectorMath", "MapRange", "Mix"))
            dot.operation, dot.inputs[1].default_value, mix.data_type, mix.blend_type = "DOT_PRODUCT", Vector((-0.42, -0.6, 0.68)), "RGBA", "MULTIPLY"
            k.inputs[1].default_value, k.inputs[2].default_value, k.inputs[3].default_value, k.inputs[4].default_value = -0.5, 0.95, 0.42, 1.0
            mix.inputs[0].default_value = 1
            tree.links.new(at.outputs["Normal"], dot.inputs[0]); tree.links.new(dot.outputs["Value"], k.inputs[0])
            tree.links.new(p.inputs["Base Color"].links[0].from_socket, mix.inputs[6]); tree.links.new(k.outputs[0], mix.inputs[7])
            tree.links.new(mix.outputs[2], p.inputs["Emission Color"])
            self.lit.append((m, p.inputs["Emission Strength"]))
        self.upright = lambda way: rz(math.atan2(way.x, -way.y) - t["yaw"])
        self.hand_scale = min(1, 0.19 / (2 * t["reach"]))
        if name in TILES:
            x, y, w, h, side = TILES[name]
            self.home = film.at(x + w / 2, y + h / 2)
            self.rest_scale = side / PAGE[1] * 0.1945 / (2.1 * t["reach"])
            self.tilt = film.out @ rx(t["pitch"]) @ rz(-t["yaw"])
            self.shape = np.array([v.co - t["middle"] for o, _ in t["parts"] for v in o.data.vertices.values()[::7]])
            if name == "armchair" and film.listing:
                # Lines the solid up with its own photo, edge to edge.
                across, down = film.out @ Vector((1, 0, 0)), film.out @ Vector((0, 0, -1))
                spots = self.shape @ np.array(self.tilt).T
                (l, r), (u, d) = ((float((spots @ np.array(k)).min()), float((spots @ np.array(k)).max())) for k in (across, down))
                x0, y0, x1, y1 = film.listing["thing"]
                self.rest_scale = ((x1 - x0) * 0.3003 / PAGE[0] / (r - l) + (y1 - y0) * 0.1945 / PAGE[1] / (d - u)) / 2
                self.home = film.at((x0 + x1) / 2, (y0 + y1) / 2) - (across * (l + r) + down * (u + d)) / 2 * self.rest_scale
        if start_held: self.state, self.lift, self.scale, self.hold, self.offset, self.center, self.turn = "held", 1.0, self.hand_scale, 0.42, Vector(), None, None
        else: self.rest()

    def rest(self): self.center, self.scale, self.turn = self.home.copy(), self.rest_scale, self.tilt.to_quaternion()

    def step(self, now, dt, thumb):
        ease = lambda s: 1 - math.exp(-dt / s)
        eye, way = self.f.ray(thumb)
        t = self.t
        if self.state == "screen" and now >= self.press:
            normal = -(self.f.out @ Vector((0, 1, 0)))
            self.normal = normal
            self.hold = (self.home - eye).dot(normal) / way.dot(normal)
            self.offset = self.home - (eye + way * self.hold)
            self.state = "gripped"
        if self.state == "gripped":
            target = eye + way * self.hold + self.offset
            self.tension = min(max((target - self.home).dot(self.normal) / 0.045, 0), 1)
            self.rest()
            self.center += (target - self.center) * self.tension * 0.45
            self.lift = self.tension * 0.35
            if self.tension >= 1: self.state, self.plucked = "held", now
        elif self.state == "held":
            if self.center is None: self.center, self.turn = eye + way * self.hold, self.upright(eye - (eye + way * self.hold)).to_quaternion()
            self.hold += (min(self.hold, 0.42) - self.hold) * ease(0.35)
            self.offset *= 1 - ease(0.12)
            self.center += (eye + way * self.hold + self.offset - self.center) * ease(0.03)
            self.lift += (1 - self.lift) * ease(0.16)
            self.scale += (self.hand_scale - self.scale) * ease(0.16)
            self.turn = self.turn.slerp(self.upright(eye - self.center).to_quaternion(), ease(0.14))
            if now >= self.let_go:
                self.state = "placed"
                self.facing = rz(math.radians(FACES[t["name"]])).to_quaternion()
        elif self.state == "placed":
            k = ease(0.13)
            if not self.apart or self.built < 0.28 or now > self.let_go + self.apart: self.built = min(1, self.built + dt / self.build)
            self.since = now - self.let_go
            self.lift += (1 - self.lift) * k
            self.scale += (1 - self.scale) * k
            self.turn = self.turn.slerp(self.facing, k)
            self.center += (self.spot + self.turn @ t["middle"] * self.scale - self.center) * k

    def draw(self):
        t, out = self.t, self.f.out.to_quaternion() if self.state != "placed" and "tilt" in self.__dict__ else self.turn
        show = self.state != "screen"
        for o, _ in t["parts"]: o.hide_render = not show
        deep, spot = max(0.02, smooth(self.lift / 0.6)), self.center
        if self.state in ("gripped", "held") and "normal" in self.__dict__:      # only if it came off the screen in this shot
            # Swells out of the glass, never back into it.
            back = -float((self.shape @ np.array(self.turn.inverted() @ self.normal)).min()) * self.scale * deep + 0.0005
            spot = spot + self.normal * max(0, back - (spot - self.home).dot(self.normal))
        t["root"].location, t["root"].rotation_quaternion, t["root"].scale = spot, out, (1, deep, 1)
        t["turn"].rotation_quaternion, t["turn"].scale = out.inverted() @ self.turn, [self.scale] * 3
        b = self.built if self.state == "placed" else 1
        burst, n = smooth(b / 0.22), len(t["parts"])
        for i, (o, away) in enumerate(t["parts"]):
            if "lining" in o.name or "seam" in o.name: i -= 1               # goes home inside its shade, or on its cushion, not after it
            home = smooth((b - 0.3 - 0.5 * i / n) / 0.2)
            if self.apart and self.state == "placed":
                up, wide = APART[o.name.split(".")[0].rstrip(" 0123456789")]
                burst = smooth((self.since - 0.08) / 1.0)
                away = Vector((away.x, away.y, 0)).normalized() * wide + Vector((0, 0, up + 0.004 * math.sin(1.7 * self.since + i)))
            o.location = (0, 0, 0) if b >= 1 else away * burst * (1 - home)

    def tags(self):
        """Where each label points: the edge of its part, as the camera sees it."""
        if not self.apart or self.state != "placed": return []
        out, across = [], self.f.view[1] @ Vector((1, 0, 0))
        for i, (name, side) in enumerate(TAGS):
            shown = smooth((self.since - 1.0 - 0.11 * i) / 0.22) * (1 - smooth((self.since - self.apart + 0.22) / 0.2))
            o = max((o for o, _ in self.t["parts"] if o.name.split(".")[0].rstrip(" 0123456789") == name), key=lambda o: side * across.dot(self.turn @ o.location))
            if name == "shade arm": o = max((o for o, _ in self.t["parts"] if o.name.startswith(name)), key=lambda o: side * across.dot(self.turn @ (sum((Vector(c) for c in o.bound_box), Vector()) / 8)))
            box = [Vector(c) for c in o.bound_box]
            mid, half = sum(box, Vector()) / 8, (box[6].x - box[0].x) / 2
            if name == "body": mid.z = box[0].z + 0.045           # its widest part
            p = self.spot + self.turn @ (mid + o.location) + across * side * half * (0.93 if half > 0.02 else 0.4)
            if shown > 0: out.append([name, side, *self.f.seen(p), shown])
        return out

    def key(self, f):
        t = self.t
        for m, p in self.lit:
            p.default_value = 0.14 + 1.5 * (1 - smooth((self.lift - 0.3) / 0.7)) if self.state != "placed" else 0.14 * max(0, 1 - self.built * 6)
            # Up there the parts are out of the sun, so they get a little of their own light until they're home.
            if self.apart and self.state == "placed": p.default_value += 0.5 * smooth(self.since / 0.9) * (1 - smooth((self.built - 0.6) / 0.4))
            p.keyframe_insert("default_value", frame=f)
        for o in (t["root"], t["turn"]):
            for p in ("location", "rotation_quaternion", "scale"): o.keyframe_insert(p, frame=f)
        for o, _ in t["parts"]: o.keyframe_insert("location", frame=f); o.keyframe_insert("hide_render", frame=f)


# MARK: The shots

PHONE = Vector((0.42, -1.9, 0.838))                # where the lens ends up, looking straight north
PHONE_VIEW = 75                                    # how much its whole screen shows, top to bottom
BEAT = 0.7                                         # every cut falls on it, and so does the tune
CROP = 2 * math.degrees(math.atan(0.0673 * 1.25 / 0.1452 * math.tan(math.radians(PHONE_VIEW / 2))))
START, LET = "Hold your thumb on anything on the screen", "Point at the floor and let go"
LET_TABLE, DRAG = "Point at the floor or a table and let go", "Drag it to move, or drag its ring to turn it"


def shot(film, name):
    """Returns how long it runs, the camera at a time, the thumb at a time, what's pulled, and when a lamp comes on."""
    D, up = film.at(720, 440), Vector((0, 0, 1))
    n = -(film.out @ Vector((0, 1, 0)))
    if name == "armchair":
        eye = Path3((0, D + n * 0.415 + up * 0.012), (1.12, D + n * 0.385 + up * 0.01), (1.55, D + n * 0.50 + up * 0.04), (2.12, (-0.84, -0.78, 1.24)), (2.85, (-0.42, -1.30, 1.36)), (3.65, (0.08, -1.5, 1.36)), (6, (0.24, -1.22, 1.24)))
        at = Path3((0, D), (1.2, D), (1.7, D + Vector((0.02, 0, 0.0))), (2.4, (-0.62, 0.55, 0.62)), (3.3, (0.31, 1.0, 0.36)), (6, (0.36, 1.02, 0.42)))
        return 8 * BEAT, eye, at, 58, [Pull(film, name, 1.02, 5 * BEAT)], None, (1.55, 2.2)
    if name == "side-table":
        eye, at = Path3((0, (0.36, -0.98, 1.3)), (1.7, (0.55, -0.72, 1.2))), Path3((0, (0.98, 1.02, 0.3)), (1.7, (0.95, 1.02, 0.36)))
        return 2 * BEAT, eye, at, 58, [Pull(film, name, 0, 0.1, 1.15, True)], None, None
    if name == "table-lamp":
        L = film.at(1119, 300)
        round_it = lambda a, r, z: (1.05 + r * math.sin(math.radians(a)), 1.0 - r * math.cos(math.radians(a)), z)
        eye = Path3((0, L + n * 0.35), (0.5, L + n * 0.33), (0.85, L + n * 0.46 + up * 0.05), (1.4, (-0.35, -0.62, 1.26)), *((t, round_it(a, r, z)) for t, a, r, z in
                    ((2.1, -28, 1.42, 1.22), (3.0, -25, 1.28, 1.16), (4.2, -17, 1.20, 1.13), (5.4, -7, 1.18, 1.11), (6.6, 1, 1.18, 1.09), (7.6, 5, 1.10, 1.02), (8.4, 6, 1.05, 0.98))))
        at = Path3((0, L), (0.55, L), (0.92, L + Vector((0.05, 0.1, -0.03))), (1.5, (0.35, 0.9, 0.55)), (2.1, (1.0, 1.0, 0.62)), (3.3, (1.05, 1.0, 0.95)), (6.95, (1.05, 1.0, 0.95)), (7.85, (1.04, 1.0, 0.68)), (8.4, (1.04, 1.0, 0.67)))
        return 12 * BEAT, eye, at, 58, [Pull(film, name, 0.38, 3.5 * BEAT, 1.4, apart=4.05)], 11 * BEAT, (0.78, 1.35)
    if name == "page":
        S = film.at(492, 297)
        eye = Path3((0, S + n * 0.37), (0.3, S + n * 0.35), (0.66, S + n * 0.46 + up * 0.03), (1.05, (-0.78, -0.62, 1.2)), (1.6, (-0.3, -1.0, 1.36)))
        at = Path3((0, S), (0.4, S), (0.75, S + Vector((0.04, 0.05, -0.01))), (1.1, (-0.4, 0.8, 0.62)), (1.6, (0.7, 1.6, 0.5)))
        return 2 * BEAT, eye, at, 58, [Pull(film, "sideboard", 0.32, 99)], -1, (0.6, 1.0)
    if name == "sideboard":
        eye, at = Path3((0, (0.1, -1.05, 1.36)), (1.5, (0.3, -0.85, 1.3))), Path3((0, (0.95, 1.9, 0.45)), (1.5, (0.9, 1.9, 0.5)))
        return 2 * BEAT, eye, at, 58, [Pull(film, name, 0, 0.1, 1.15, True)], None, None
    if name == "lamp":
        eye, at = Path3((0, (0.75, -1.45, 1.2)), (1.5, (0.62, -1.25, 1.2))), Path3((0, (0.02, 1.7, 0.95)), (1.5, (0.1, 1.7, 1.02)))
        return 2 * BEAT, eye, at, 60, [Pull(film, name, 0, 0.1, 1.15, True)], None, None
    if name == "guitar":
        eye, at = Path3((0, (-0.62, -0.62, 1.02)), (1.4, (-0.5, -0.4, 0.92))), Path3((0, (-0.12, 1.95, 0.42)), (1.4, (-0.1, 1.95, 0.47)))
        return 2 * BEAT, eye, at, 58, [Pull(film, name, 0, 0.1, 1.1, True)], None, None
    if name == "monstera":
        eye, at = Path3((0, (1.35, -0.75, 1.3)), (1.4, (1.42, -0.5, 1.2))), Path3((0, (1.95, 1.8, 0.5)), (1.4, (1.9, 1.8, 0.56)))
        return 2 * BEAT, eye, at, 58, [Pull(film, name, 0, 0.1, 1.1, True)], None, None
    if name == "room":
        eye = Path3((0, (2.45, -0.75, 1.32)), (1.25, (1.5, -1.62, 1.12)), (2.5, PHONE), (3.0, PHONE))
        at = Path3((0, (0.35, 1.5, 0.62)), (1.25, (0.42, 1.6, 0.72)), (2.5, PHONE + Vector((0, 4, 0))), (3.0, PHONE + Vector((0, 4, 0))))
        return 4 * BEAT, eye, at, Path3((0, 60), (1.25, 56), (2.5, CROP), (3.0, CROP)), [], -1, None
    if name == "end":
        near = 0.0673 * 1.25 / 2 / math.tan(math.radians(29))
        eye = Path3((0, PHONE - Vector((0, near, 0))), (0.25, PHONE - Vector((0, near, 0))), (1.0, PHONE + Vector((0.008, -0.165, 0.008))), (1.9, PHONE + Vector((-0.014, -0.226, 0.016))), (3.5, PHONE + Vector((-0.024, -0.244, 0.02))))
        at = Path3((0, PHONE), (0.25, PHONE), (1.0, PHONE), (1.9, PHONE + Vector((0, 0, 0.004))), (3.5, PHONE + Vector((0, 0, 0.005))))
        return 4 * BEAT, eye, at, 58, [], None, None
    # Around the phone: everything's on its screen, and nothing's behind it.
    near = lambda a, r, z: PHONE + Vector((r * math.sin(math.radians(a)), -r * math.cos(math.radians(a)), z))
    if name == "end-left":
        return 2 * BEAT, Path3((0, near(-27, 0.33, 0.04)), (1.4, near(-45, 0.335, 0.055))), Path3((0, PHONE + Vector((0.03, 0.05, -0.01))), (1.4, PHONE + Vector((0.055, 0.08, -0.01)))), 58, [], None, None
    if name == "end-right":
        return 2 * BEAT, Path3((0, near(27, 0.33, 0.05)), (1.4, near(47, 0.335, 0.065))), Path3((0, PHONE + Vector((-0.03, 0.05, -0.01))), (1.4, PHONE + Vector((-0.055, 0.08, -0.01)))), 58, [], None, None
    if name == "end-wide":
        return 3 * BEAT, Path3((0, (1.05, -3.12, 1.4)), (2.1, (1.15, -3.36, 1.5))), Path3((0, (0.24, 0.2, 0.74)), (2.1, (0.2, 0.2, 0.76))), 60, [], None, None
    raise SystemExit(f"no shot called {name}")


BEFORE = {"armchair": [], "side-table": ["armchair"], "table-lamp": ["armchair", "side-table"], "sideboard": ["armchair", "side-table", "table-lamp"]}
BEFORE["page"] = BEFORE["sideboard"]
BEFORE["lamp"] = BEFORE["sideboard"] + ["sideboard"]
BEFORE["guitar"] = BEFORE["lamp"] + ["lamp"]
BEFORE["monstera"] = BEFORE["guitar"] + ["guitar"]
BEFORE["room"] = BEFORE["monstera"] + ["monstera"]
for n in ("end", "end-left", "end-right", "end-wide"): BEFORE[n] = []          # the real room, which never changed


def page(name, taken):
    """The picture on the laptop, with a hole where each thing was."""
    if name == "armchair": return "amazon-armchair.png" if taken else "amazon.png"
    if name in ("side-table", "table-lamp"): return "page-side-table-table-lamp.png" if "table-lamp" in taken else "page-side-table.png"
    return "more-sideboard.png" if "sideboard" in taken or name.startswith("end") else "more.png"


def phone_screen(film, out):
    """What the phone on the stand is showing: the same view the shot before ends on, but all of it. Kept as raw light, so it matches."""
    s, f = bpy.context.scene, 0.0673 / 0.1452
    s.render.resolution_x, s.render.resolution_y = round(2100 * f), 2100
    s.render.resolution_percentage, s.cycles.samples = 100, 96
    film.look(0, PHONE, PHONE + Vector((0, 4, 0)), 0, 1, PHONE_VIEW)
    s.render.image_settings.file_format, s.render.filepath = "OPEN_EXR", str(out)
    bpy.ops.render.render(write_still=True)


def phone_there(film, screen):
    """The phone that was filming all along, on its little stand, on a box."""
    hold, shown = room.phone(PHONE + Vector((0, 0.0087 / 2 + 0.00041, 0)), (0, 0, 0), screen, 1.0)
    rests = PHONE.z - 0.1498 / 2 - 0.0095 - 0.085
    room.stand((PHONE.x, PHONE.y + 0.005, rests), 0.085)
    room.spare_box((PHONE.x + 0.04, PHONE.y + 0.1, 0), (0.56, 0.42, rests - 0.0062), ("LAMPS?", 0.085, 0, 0.6, 0.03))
    return shown


def lit(film, when, frames):
    """The mushroom lamp coming on: its glass, and the light it throws."""
    t = film.things.get("table-lamp")
    if not t: return
    d = bpy.data.lights.new("bulb", "POINT")
    d.shadow_soft_size, d.color = 0.035, room.rgb("#ffb566")[:3]
    o = room.link(bpy.data.objects.new("bulb", d), t["hold"])
    o.location = (0, 0, t["size"].z * 0.66)
    for f in range(frames + 1):
        k = 1.0
        if when is not None: k = smooth((f / FPS - when) / 0.12) if when >= 0 else 1.0
        d.energy = 9 * k
        d.keyframe_insert("energy", frame=f)
        for strength, full in t["glows"]:
            strength.default_value = full * k
            strength.keyframe_insert("default_value", frame=f)


def swap(film, after, when, frames):
    """The page with a hole where the thing was."""
    m = film.display.data.materials[0]
    tree = m.node_tree
    deep = next(n for n in tree.nodes if n.type == "GAMMA").inputs[0]
    a = deep.links[0].from_socket
    b, mix = tree.nodes.new("ShaderNodeTexImage"), tree.nodes.new("ShaderNodeMix")
    b.image, b.extension, mix.data_type = bpy.data.images.load(str(after)), "EXTEND", "RGBA"
    tree.links.new(tree.nodes["shift"].outputs[0], b.inputs[0])
    for i, s in ((6, a), (7, b.outputs[0])): tree.links.new(s, mix.inputs[i])
    tree.links.new(mix.outputs[2], deep)
    for f in range(frames + 1):
        mix.inputs[0].default_value = smooth((f / FPS - when) / 0.16)
        mix.inputs[0].keyframe_insert("default_value", frame=f)


def straight():
    """Every frame is written down, so nothing should ease between them."""
    for a in bpy.data.actions:
        for layer in a.layers:
            for strip in layer.strips:
                for bag in strip.channelbags:
                    for c in bag.fcurves:
                        for k in c.keyframe_points: k.interpolation = "LINEAR"


def play(film, name, shop):
    """Runs the whole shot and writes every frame down. Returns what the overlay needs to know."""
    long, eye, at, fov, pulls, lamp_on, travel = shot(film, name)
    frames, steps = round(long * FPS), 8
    pull = pulls[0] if pulls else None
    seed, notes = sum(map(ord, name)), []
    lit(film, None if lamp_on is None and "table-lamp" in BEFORE[name] else (lamp_on if lamp_on is not None else 99), frames)
    spark = None
    if pull and pull.state == "screen":
        swap(film, Path(shop) / page(name, BEFORE[name] + [pull.t["name"]]), pull.press + 0.02, frames)
    ring_now = 0.0
    cam, focus = film.cam, None
    for f in range(frames + 1):
        for s in range(steps):
            t = (f + (s + 1) / steps - 1) / FPS
            v = fov(t) if callable(fov) else fov
            film.look(t, eye(t), at(t), {"room": 1 - 0.999 * smooth((t - 1.5) / 0.95), "end": 0.001 + 0.42 * smooth((t - 0.2) / 1.2)}.get(name, 1.0), seed, v)
            if not pull: continue
            mid = Vector((0.5, 0.6))
            if travel:
                on = film.seen(pull.home)
                thumb = Vector(on).lerp(mid, smooth((t - travel[0]) / (travel[1] - travel[0])))
            else: thumb = mid
            if pull.state in ("held", "gripped", "screen") or f == 0: pull.step(t, 1 / FPS / steps, thumb)
            else: pull.step(t, 1 / FPS / steps, thumb)
        held = pull and pull.state == "held"
        # A phone keeps its focus on what's in front of it, and takes a moment to change its mind.
        want = (pull.center - film.view[0]).length if held and pull.lift > 0.5 else (Vector(at(t)) - film.view[0]).length
        if name.startswith("end"): want = (PHONE - film.view[0]).length
        focus = want if focus is None or name.startswith("end") else focus + (want - focus) * 0.22
        cam.data.dof.focus_distance = focus
        for p in ("location", "rotation_quaternion"): cam.keyframe_insert(p, frame=f)
        cam.data.keyframe_insert("lens", frame=f); cam.data.dof.keyframe_insert("focus_distance", frame=f)
        note = {"thumb": None, "hint": None}
        if pull:
            pull.draw(); pull.key(f)
            foot, done = pull.t["foot"], pull.state == "placed" and pull.built >= 1
            ring_now += ((1.0 if held and pull.lift > 0.6 else 0.45 if done else 0.0) - ring_now) * 0.34
            film.ring.location = pull.spot + Vector((0, 0, 0.004))
            if name == "table-lamp": foot = 0.165        # any wider and the ring hangs in the air past the edge of the table
            r = foot * (1 + 0.02 * (1 + math.sin(t * 2.6))) if not done else max(foot * 1.12, foot + 0.05, 0.14) if name != "table-lamp" else foot * 1.06
            film.ring.scale = (r, r, 1)
            film.ring.hide_render = ring_now < 0.02
            film.glow.default_value = 9 * ring_now
            film.ring.keyframe_insert("location", frame=f); film.ring.keyframe_insert("scale", frame=f); film.ring.keyframe_insert("hide_render", frame=f); film.glow.keyframe_insert("default_value", frame=f)
            if pull.state in ("gripped", "held"): note["thumb"] = [thumb[0], thumb[1]]
            elif pull.state == "screen" and t > pull.press - 0.2: note["coming"] = [thumb[0], thumb[1], (t - pull.press + 0.2) / 0.2]
            elif pull.state == "placed" and t < pull.let_go + 0.16: note["going"] = [thumb[0], thumb[1], (t - pull.let_go) / 0.16]
            small = pull.t["size"].length < 0.7
            note["hint"] = {"screen": START, "gripped": START, "held": LET_TABLE if small else LET, "placed": DRAG if done else None}[pull.state]
            note["state"], note["built"], note["tags"] = pull.state, pull.built, pull.tags()
        notes.append(note)
    if pull and pull.plucked:
        # Now that the moment is known, the sparks can fly from where it came loose.
        centre = {f: None for f in range(frames + 1)}
        go = film.sparks(lambda: pull_at, pull.plucked)
        bpy.context.scene.frame_set(round(pull.plucked * FPS))
        bpy.context.view_layer.update()
        pull_at = pull.t["root"].matrix_world.translation.copy()
        for f in range(frames + 1):
            go(f / FPS)
            for o in bpy.data.objects:
                if o.name.startswith("spark"):
                    for p in ("location", "scale", "hide_render"): o.keyframe_insert(p, frame=f)
    straight()
    return frames, notes


if __name__ == "__main__":
    import time
    name, pieces, shop, out = sys.argv[1:5]
    first, last, percent, samples, every = (int(a) for a in (sys.argv[5:] + ["0", "-1", "100", "96", "1"][len(sys.argv) - 5:]))
    began = time.time()
    ready = [n for n in BEFORE[name] if (Path(pieces) / f"{n}.bin").exists()]
    film = Film(pieces, shop, ready, page(name, BEFORE[name]), percent, samples)
    out, screen = Path(out) / name, Path(out) / "phone-screen.exr"
    if name == "room" and not screen.exists():
        lit(film, None, 0)
        phone_screen(film, screen)
        film = Film(pieces, shop, ready, page(name, BEFORE[name]), percent, samples)
    if name.startswith("end"): phone_there(film, screen)
    frames, notes = play(film, name, shop)
    out.mkdir(parents=True, exist_ok=True)
    (out / "notes.json").write_text(json.dumps(notes))
    s = bpy.context.scene
    s.render.use_motion_blur, s.render.motion_blur_shutter = True, 0.38
    print(f"{name}: {frames} frames, ready after {time.time() - began:.0f} s", flush=True)
    for f in range(first, (frames if last < 0 else min(last, frames - 1) + 1), every):
        path = out / f"{f:04d}.png"
        if path.exists(): continue
        began = time.time()
        s.frame_set(f)
        s.render.filepath = str(path)
        bpy.ops.render.render(write_still=True)
        print(f"{name} {f} in {time.time() - began:.1f} s", flush=True)
