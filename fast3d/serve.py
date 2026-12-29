"""Turns cut-out pictures into 3D shapes in about a second, with TripoSR (MIT, https://github.com/VAST-AI-Research/TripoSR).

Stays open and does one line of input at a time: <cut-out picture>TAB<file to write>. Answers each with a line of JSON.
The file holds the number of points and triangles and the size of its skin, then the points, where each sits on the skin,
the triangles, and the skin: a JPEG with the picture in one corner, for the side the camera saw, and in the others what the
hidden sides are made of. One unit is the side of the picture. The shape stands on y = 0 and faces the way the picture was taken (+z).
"""
import io
import json
import os
import sys
import time
import types

HERE = sys.argv[1]
answers = os.fdopen(os.dup(1), "w")
os.dup2(2, 1)  # Libraries like to print. Only answers go out.
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ["HF_HOME"] = os.path.join(HERE, "hf")

import numpy as np
import torch
from PIL import Image
from scipy import ndimage
from scipy.cluster.vq import kmeans2
from skimage.color import rgb2lab
from skimage.measure import marching_cubes


def cubes(volume, level):
    v, f, _, _ = marching_cubes(volume.cpu().numpy(), level)
    return torch.from_numpy(v[:, ::-1].copy()).float(), torch.from_numpy(f.copy()).long()


# TripoSR asks for two packages that need compiling or downloads of their own. We need one function from one of them.
sys.modules["torchmcubes"] = types.SimpleNamespace(marching_cubes=cubes)
sys.modules["rembg"] = types.SimpleNamespace(remove=None, new_session=None)
sys.path.insert(0, os.path.join(HERE, "TripoSR"))
from tsr.system import TSR

SIDE = 512
TILE = 768  # The skin is three of these across and two down.
DIM = 0.7
DEVICE = "mps" if torch.backends.mps.is_available() else "cpu"


def framed(path):
    """The object on grey, filling 85% of a square, the way TripoSR was taught. Also its outline and where it came from."""
    whole = Image.open(path).convert("RGBA")
    box = whole.getchannel("A").point(lambda a: 255 if a > 40 else 0).getbbox()
    thing = whole.crop(box)
    side = int(max(thing.size) / 0.85)
    square = Image.new("RGBA", (side, side))
    square.paste(thing, ((side - thing.width) // 2, (side - thing.height) // 2))
    a = np.asarray(square.resize((SIDE, SIDE), Image.LANCZOS)).astype(np.float32) / 255
    # Shown darker than it is: it takes bright, shiny surfaces for holes.
    grey = a[..., :3] * DIM * a[..., 3:] + 0.5 * (1 - a[..., 3:])
    return Image.fromarray((grey * 255).astype(np.uint8)), a[..., 3] > 0.4, box, whole.size


def tidy(v, f):
    """Drops crumbs floating beside the object and takes the stair steps out of its surface."""
    parent = np.arange(len(v))
    while True:
        low = np.minimum.reduce([parent[f[:, 0]], parent[f[:, 1]], parent[f[:, 2]]])
        new = parent.copy()
        for k in range(3):
            np.minimum.at(new, f[:, k], low)
        new = new[new]
        if (new == parent).all():
            break
        parent = new
    count = np.bincount(parent[f[:, 0]], minlength=len(v))
    f = f[count[parent[f[:, 0]]] > 0.004 * len(f)]
    used, f = np.unique(f, return_inverse=True)
    v, f = v[used], f.reshape(-1, 3)
    # Triangles face outwards, or you'd be looking at the inside of it.
    if (v[f[:, 0]] * np.cross(v[f[:, 1]], v[f[:, 2]])).sum() < 0:
        f = f[:, ::-1]
    edges = np.concatenate([f[:, [0, 1]], f[:, [1, 2]], f[:, [2, 0]]])
    degree = np.bincount(edges.ravel(), minlength=len(v))[:, None]
    for step in (0.5, -0.53) * 4:  # In, then nearly as far out, so thin parts don't shrink away.
        around = np.zeros_like(v)
        np.add.at(around, edges[:, 0], v[edges[:, 1]])
        np.add.at(around, edges[:, 1], v[edges[:, 0]])
        v = v + step * (around / degree - v)
    return v, f


def lean(p, n):
    """How far to tip it back so that it stands up straight, in radians. Pictures are mostly taken from a little above."""
    pick = np.random.default_rng(0).choice(len(p), 30_000)
    p, n = p[pick], n[pick]
    best = (-9.0, 0.0)
    for degrees in range(-55, 11):
        t = np.radians(degrees)
        y, z = p[:, 1] * np.cos(t) - p[:, 2] * np.sin(t), p[:, 1] * np.sin(t) + p[:, 2] * np.cos(t)
        up = np.abs(n[:, 1] * np.cos(t) - n[:, 2] * np.sin(t))
        low, high = np.quantile(y, [0.001, 0.999])
        down = y < low + 0.03 * (high - low)
        # Most made things have level tops and upright sides. The rest at least stand on a wide base.
        level = (up > 0.98).mean() + 0.6 * (up < 0.17).mean()
        base = np.ptp(z[down]) + 0.3 * np.ptp(p[down, 0]) if down.sum() > 3 else 0
        best = max(best, (2.5 * level + base - 0.002 * abs(degrees + 12), t))
    return best[1]


def plane(p, n, facing, whole):
    """The big flat top (or underside) of a thing, if it has one: how high it is at 0, and how that changes with x and z."""
    pick = n[:, 1] * facing > 0.8
    q = p[pick]
    if len(q) < 0.04 * len(p):
        return None
    dice, best, near = np.random.default_rng(0), None, 0.015 * np.ptp(whole[:, 1])
    some = q[dice.choice(len(q), min(len(q), 4000), replace=False)]
    for _ in range(120):
        three = some[dice.choice(len(some), 3, replace=False)]
        a = np.c_[np.ones(3), three[:, [0, 2]]]
        if abs(np.linalg.det(a)) < 1e-4:
            continue
        g = np.linalg.solve(a, three[:, 1])
        hits = np.abs(some[:, 1] - np.c_[np.ones(len(some)), some[:, [0, 2]]] @ g) < near
        if best is None or hits.sum() > best[1].sum():
            best = g, hits
    if best is None:
        return None
    flat = some[best[1]]
    g = np.linalg.lstsq(np.c_[np.ones(len(flat)), flat[:, [0, 2]]], flat[:, 1], rcond=None)[0]
    beyond = (facing * (whole[:, 1] - np.c_[np.ones(len(whole)), whole[:, [0, 2]]] @ g) > 0.04 * np.ptp(whole[:, 1])).mean()
    # Most of the thing's floor space, with little beyond it, or it's a seat or a shelf.
    cells = lambda q: len(np.unique(np.floor((q[:, [0, 2]] - whole[:, [0, 2]].min(0)) / np.ptp(whole[:, [0, 2]], 0).max() * 14), axis=0))
    wide = cells(flat) / cells(whole)
    return g if wide > 0.45 and beyond < (0.2 if facing > 0 else 0.35) and np.abs(g[1:]).max() < 0.7 else None


def level(v, f):
    """TripoSR makes flat things seen from above into wedges. Stretches each upright line so that tops are level."""
    p, n = spread(v, f, 40_000)
    top, under = plane(p, n, 1, p), plane(p, n, -1, p)
    if top is None:
        return v
    high = lambda g, q: np.c_[np.ones(len(q)), q[:, [0, 2]]] @ g
    # The end nearest the camera is the one it got right.
    front = p[p[:, 2] > np.quantile(p[:, 2], 0.8)]
    floor = v[:, 1].min()
    t, t2 = high(top, v) - floor, np.median(high(top, front)) - floor
    if under is None:
        b, b2 = np.zeros(len(v)), 0.0
    else:
        b, b2 = high(under, v) - floor, np.median(high(under, front)) - floor
        if b2 < 0.14 * t2:
            b2 = 0.0  # That's its foot.
    y = v[:, 1] - floor
    if t2 - b2 < 0.05 or (t - b).min() < 0.02:
        return v
    body = b2 + (y - b) / (t - b) * (t2 - b2)
    legs = y * b2 / np.maximum(b, 1e-3) if b2 else np.zeros(len(v))
    v = v.copy()
    # What stands on it keeps its shape.
    v[:, 1] = np.where(y > t, t2 + (y - t), np.where(y < b, legs, body))
    return v


def spread(v, f, n=150_000):
    """Points spread evenly over the surface, and which way it faces at each."""
    dice = np.random.default_rng(0)
    a, b, c = v[f[:, 0]], v[f[:, 1]], v[f[:, 2]]
    out = np.cross(b - a, c - a)
    area = np.linalg.norm(out, axis=1)
    i, r, s = dice.choice(len(f), n, p=area / area.sum()), np.sqrt(dice.random(n))[:, None], dice.random(n)[:, None]
    return (1 - r) * a[i] + r * (1 - s) * b[i] + r * s * c[i], out[i] / area[i, None]


def seen(p):
    """Where points fall for the camera TripoSR imagines."""
    away = 1.9 - p[:, 2]
    return np.stack([p[:, 0] / away, -p[:, 1] / away], 1)


def hidden(v, f, s, p):
    """Which triangles the camera couldn't see: facing away, edge on, or behind something."""
    a, b, c = v[f[:, 0]], v[f[:, 1]], v[f[:, 2]]
    out, middle = np.cross(b - a, c - a), (a + b + c) / 3
    to = np.array([0, 0, 1.9]) - middle
    facing = (out * to).sum(1) / (np.linalg.norm(out, axis=1) * np.linalg.norm(to, axis=1) + 1e-12)
    n, low, span = 160, s.min(0), np.ptp(s, 0).max()
    cell = lambda q: tuple(((q - low) / span * (n - 1)).astype(int).clip(0, n - 1).T[::-1])
    near = np.full((n, n), 9.0)
    np.minimum.at(near, cell(s), 1.9 - p[:, 2])
    near = ndimage.minimum_filter(near, 3)
    return (facing < 0.12) | (1.9 - middle[:, 2] > near[cell(seen(middle))] + 0.07)


def materials(path, colours, sight):
    """What it's made of, from the picture: pieces of it that are all one thing, spread out to fill a tile each.
    Also the one that suits each colour TripoSR imagined. `sight` is how sure it is that the camera saw that point."""
    whole = np.asarray(Image.open(path).convert("RGBA")).astype(np.float32) / 255
    solid = ndimage.binary_erosion(whole[..., 3] > 0.95, iterations=3)
    if solid.sum() < 400:
        solid = whole[..., 3] > 0.5
    rgb = whole[..., :3]
    lab = rgb2lab(rgb).astype(np.float32)
    dice = np.random.default_rng(0)
    some = lab[solid][dice.choice(solid.sum(), 6000)]
    # Lightness counts for less: it's mostly light and shade on the same thing.
    weigh = np.array([0.4, 1, 1])
    kinds, which = kmeans2(some * weigh, 7, seed=0, minit="++", missing="warn")
    share = np.bincount(which, minlength=7) / len(which)
    # Two shades of one thing are one kind, called by the commoner of them.
    for k in share.argsort():
        apart = np.linalg.norm(kinds - kinds[k], axis=1)
        # The same strong hue, lighter or darker, is the same paint.
        rich = np.hypot(kinds[:, 1], kinds[:, 2])
        same = (kinds[:, 1:] @ kinds[k, 1:]) / (rich * rich[k] + 1e-6) > 0.97
        apart = np.where(same & (np.minimum(rich, rich[k]) > 25), apart * 0.4, apart) + 99 * (share <= share[k])
        if share[k] and apart.min() < 11:
            share[apart.argmin()] += share[k]
            share[k] = 0
    kinds, share = kinds[share > 0], share[share > 0]
    of = np.where(solid, ((lab[..., None, :] * weigh - kinds) ** 2).sum(-1).argmin(-1), -1)

    # TripoSR paints the far side as if it were in the dark, so bring it up to what the near side looks like.
    mine = rgb2lab(colours[None].clip(0, 1))[0]
    shift = np.median(some, 0) - np.median(mine[sight], 0) if sight.any() else 0
    mine = mine + shift
    if (~sight).any() and sight.any():
        mine[~sight] *= np.clip(np.quantile(mine[sight, 0], 0.7) / max(np.quantile(mine[~sight, 0], 0.7), 1), 1, 2.5)
    # The odd small bit of something is unlikely to cover a side nobody has seen.
    wants = ((mine[:, None] * weigh - kinds) ** 2).sum(-1) ** 0.5 + 9 * (share < 0.06) + 4 * (1 - share)
    # Black is mostly the inside of something, so it has to be a much better match than the rest.
    wants += 10 * (kinds[:, 0] / weigh[0] < 15)

    totals = lambda a: np.pad(a.astype(np.float64).cumsum(0).cumsum(1), ((1, 0), (1, 0)))
    inside = lambda t, n: (t[n:, n:] - t[:-n, n:] - t[n:, :-n] + t[:-n, :-n]) / n**2
    light = [(totals(lab[..., i]), totals(lab[..., i] ** 2)) for i in range(3)]
    tiles = []
    for k in range(len(kinds)):
        # A kind of colour takes in its close neighbours, or wood would never make a whole piece.
        mask = np.isin(of, np.where(np.linalg.norm(kinds - kinds[k], axis=1) < 11)[0])
        full = totals(mask)
        for size, clean in ((220, 0.99), (160, 0.99), (112, 0.99), (80, 0.99), (112, 0.95), (56, 0.98), (80, 0.94), (40, 0.95), (24, 0.95)):
            if min(mask.shape) <= size:
                continue
            fill = inside(full, size)
            if fill.max() > clean:
                # The plainest one, without badges and buttons that would then be all over it.
                mixed = sum(inside(b, size) - inside(a, size) ** 2 for a, b in light)
                y, x = np.unravel_index(np.where(fill > clean, mixed, np.inf).argmin(), fill.shape)
                piece = rgb[y : y + size, x : x + size]
                break
        else:
            piece = np.broadcast_to(np.median(rgb[of == k], 0) if (of == k).any() else rgb[solid].mean(0), (24, 24, 3))
            wants[:, k] += 6
        # Light falls off across the picture. Without that, copies of the piece don't show their edges.
        soft = ndimage.gaussian_filter(piece, (len(piece) / 4, len(piece) / 4, 0), mode="nearest")
        tiles.append((piece / (soft + 0.02) * (soft.mean((0, 1)) + 0.02)).clip(0, 1))
    return tiles, wants, whole


def skin(path, v, f, uv, back, colours):
    """Gives every triangle its place on the skin. Points on the line between seen and hidden are doubled."""
    sight = np.zeros(len(v), bool)
    sight[f[~back].ravel()] = True
    tiles, wants, whole = materials(path, colours, sight)
    edges = np.concatenate([f[:, [0, 1]], f[:, [1, 2]], f[:, [2, 0]]])
    degree = np.bincount(edges.ravel(), minlength=len(v))[:, None]
    for _ in range(12):  # Whole areas of one thing, not a patchwork.
        around = np.zeros_like(wants)
        np.add.at(around, edges[:, 0], wants[edges[:, 1]])
        np.add.at(around, edges[:, 1], wants[edges[:, 0]])
        wants = 0.4 * wants + 0.6 * around / np.maximum(degree, 1)
    cost = wants[f].mean(1)
    # Five tiles are left beside the picture.
    first = cost[back].argmin(1) if back.any() else np.zeros(1, int)
    keep = np.bincount(first, minlength=cost.shape[1]).argsort()[::-1][:5]
    kind = cost[:, keep].argmin(1)

    sheet = np.zeros((2 * TILE, 3 * TILE, 3), np.float32)
    # The picture's colours carry on past its edge, so none of the page shows.
    solid = whole[..., 3] > 0.97
    if not solid.any():
        solid = whole[..., 3] > 0.4
    at = ndimage.distance_transform_edt(~solid, return_distances=False, return_indices=True)
    front = Image.fromarray((whole[..., :3][at[0], at[1]] * 255).astype(np.uint8)).resize((TILE, TILE), Image.LANCZOS)
    sheet[:TILE, :TILE] = np.asarray(front) / 255
    # A tile covers this much of the object, at the size things have in the picture.
    reach = max(np.ptp(v, 0).max() * 1.02, 0.1)
    for n, k in enumerate(keep):
        y, x = divmod(n + 1, 3)
        t = tiles[k]
        size = max(int(len(t) / whole.shape[1] / reach * TILE), 6)
        t = np.asarray(Image.fromarray((t * 255).astype(np.uint8)).resize((size, size), Image.LANCZOS)) / 255
        t = np.concatenate([t, t[:, ::-1]], 1)
        t = np.concatenate([t, t[::-1]], 0)  # Mirrored, so every edge meets itself.
        m = TILE // len(t) + 1
        sheet[y * TILE : (y + 1) * TILE, x * TILE : (x + 1) * TILE] = np.tile(t, (m, m, 1))[:TILE, :TILE]

    # Hidden triangles are wrapped from the side they face most.
    a, b, c = v[f[:, 0]], v[f[:, 1]], v[f[:, 2]]
    way = np.abs(np.cross(b - a, c - a)).argmax(1)
    low = v.min(0)
    corners = (v[f] - low) / reach * 0.98 + 0.01
    flat = np.stack([np.where(way[:, None] == 0, corners[..., 2], corners[..., 0]), np.where(way[:, None] == 1, corners[..., 2], corners[..., 1])], -1)
    place = kind + 1
    flat = (flat + np.stack([place % 3, 1 - place // 3], 1)[:, None]) / [3, 2]
    seen_uv = uv.clip(0.001, 0.999) / [3, 2] + [0, 0.5]
    code = np.where(back, 1 + way * 5 + kind, 0)
    # One copy of a point for each piece of skin it touches.
    keys, inverse = np.unique(np.stack([f.ravel(), np.repeat(code, 3)], 1), axis=0, return_inverse=True)
    inverse = inverse.ravel()
    uvs = np.zeros((len(keys), 2))
    uvs[inverse] = np.where(np.repeat(back, 3)[:, None], flat.reshape(-1, 2), seen_uv[f.ravel()])
    file = io.BytesIO()
    Image.fromarray((sheet * 255).clip(0, 255).astype(np.uint8)).save(file, "JPEG", quality=88)
    return keys[:, 0], inverse.reshape(-1, 3), uvs, file.getvalue()


def make(model, picture, out):
    start = time.time()
    image, outline, box, size = framed(picture)
    with torch.no_grad():
        code = model([image], device=DEVICE)
        # A lower bar than usual, which keeps shiny and see-through parts.
        mesh = model.extract_mesh(code, False, resolution=144, threshold=12.0)[0]
        v, f = tidy(np.asarray(mesh.vertices, dtype=np.float64)[:, [1, 2, 0]], np.asarray(mesh.faces))
        at = torch.tensor(v[:, [2, 0, 1]], dtype=torch.float32, device=DEVICE)
        colours = model.renderer.query_triplane(model.decoder, at, code[0])["color"].cpu().numpy() / DIM
    p, n = spread(v, f)

    # The imagined camera is a little off, so line the shape up with the picture by their edges.
    s = seen(p)
    low, high = np.quantile(s, 0.0005, 0), np.quantile(s, 0.9995, 0)
    rows, cols = np.where(outline.any(1))[0], np.where(outline.any(0))[0]
    a, b = np.array([cols[0], rows[0]]) / SIDE, np.array([cols[-1] + 1, rows[-1] + 1]) / SIDE
    fit = lambda q: a + (q - low) / (high - low) * (b - a)
    m = 128
    cells = (fit(s) * m).astype(int).clip(0, m - 1)
    mine = np.zeros((m, m), bool)
    mine[cells[:, 1], cells[:, 0]] = True
    theirs = outline[SIDE // m // 2 :: SIDE // m, SIDE // m // 2 :: SIDE // m]
    match = (mine & theirs).sum() / (mine | theirs).sum()

    uv = fit(seen(v))
    side = max(box[2] - box[0], box[3] - box[1]) / 0.85
    middle = np.array([box[0] + box[2], box[1] + box[3]]) / 2
    uv = ((uv - 0.5) * side + middle) / np.array(size)
    uv[:, 1] = 1 - uv[:, 1]

    # As big as it looks in the picture.
    wide, tall = np.ptp(p[:, 0]), np.ptp(p[:, 1])
    big = np.sqrt((box[2] - box[0]) / size[0] * (box[3] - box[1]) / size[1] / (wide * tall))
    back = hidden(v, f, s, p)
    t = lean(p, n)
    turn = np.array([[1, 0, 0], [0, np.cos(t), -np.sin(t)], [0, np.sin(t), np.cos(t)]])
    v = v @ turn.T
    v = level(v, f)
    low, high = v.min(0), v.max(0)
    v = (v - np.array([(low[0] + high[0]) / 2, low[1], (low[2] + high[2]) / 2])) * big
    points, f, uv, jpeg = skin(picture, v, f, uv, back, colours)
    v = v[points]
    with open(out, "wb") as file:
        file.write(np.array([len(v), len(f), len(jpeg)], "<u4").tobytes())
        file.write(v.astype("<f4").tobytes() + uv.clip(0, 1).astype("<f4").tobytes() + f.astype("<u4").tobytes() + jpeg)
    return {"ok": True, "match": round(float(match), 3), "lean": round(float(np.degrees(t))), "hidden": round(float(back.mean()), 2), "seconds": round(time.time() - start, 2)}


model = TSR.from_pretrained(os.path.join(HERE, "weights"), config_name="config.yaml", weight_name="model.ckpt")
model.renderer.set_chunk_size(262_144)
model.to(DEVICE).eval()
with torch.no_grad():  # The first one is slow, so get it over with.
    model([Image.new("RGB", (SIDE, SIDE), (127, 127, 127))], device=DEVICE)
print(json.dumps({"ok": True, "ready": True}), file=answers, flush=True)
for line in sys.stdin:
    try:
        answer = make(model, *line.rstrip("\n").split("\t"))
    except Exception as problem:
        answer = {"ok": False, "why": str(problem)[:200]}
    print(json.dumps(answer), file=answers, flush=True)
