"""Turns cut-out pictures into 3D shapes in about a second, with TripoSR (MIT, https://github.com/VAST-AI-Research/TripoSR).

Stays open and does one line of input at a time: <cut-out picture>TAB<file to write>. Answers each with a line of JSON.
The file holds the number of points and triangles, then the points, where each sits in the picture, and the triangles.
One unit is the side of the picture. The shape stands on y = 0 and faces the way the picture was taken (+z).
"""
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


def lean(p):
    """How far to tip it back so that it stands on its feet, in radians. Pictures are mostly taken from a little above."""
    best = (-1.0, 0.0)
    for degrees in range(-32, 9):
        t = np.radians(degrees)
        y, z = p[:, 1] * np.cos(t) - p[:, 2] * np.sin(t), p[:, 1] * np.sin(t) + p[:, 2] * np.cos(t)
        low, high = np.quantile(y, [0.001, 0.999])
        down = y < low + 0.03 * (high - low)
        base = np.ptp(z[down]) + 0.3 * np.ptp(p[down, 0]) - 0.002 * abs(degrees + 10)
        best = max(best, (base, t))
    return best[1]


def spread(v, f, n=150_000):
    """Points spread evenly over the surface."""
    dice = np.random.default_rng(0)
    a, b, c = v[f[:, 0]], v[f[:, 1]], v[f[:, 2]]
    area = np.linalg.norm(np.cross(b - a, c - a), axis=1)
    i, r, s = dice.choice(len(f), n, p=area / area.sum()), np.sqrt(dice.random(n))[:, None], dice.random(n)[:, None]
    return (1 - r) * a[i] + r * (1 - s) * b[i] + r * s * c[i]


def seen(p):
    """Where points fall for the camera TripoSR imagines."""
    away = 1.9 - p[:, 2]
    return np.stack([p[:, 0] / away, -p[:, 1] / away], 1)


def make(model, picture, out):
    start = time.time()
    image, outline, box, size = framed(picture)
    with torch.no_grad():
        code = model([image], device=DEVICE)
        # A lower bar than usual, which keeps shiny and see-through parts.
        mesh = model.extract_mesh(code, False, resolution=144, threshold=12.0)[0]
    v, f = tidy(np.asarray(mesh.vertices, dtype=np.float64)[:, [1, 2, 0]], np.asarray(mesh.faces))
    p = spread(v, f)

    # The imagined camera is a little off, so line the shape up with the picture by their edges.
    s = seen(p)
    low, high = np.quantile(s, 0.0005, 0), np.quantile(s, 0.9995, 0)
    rows, cols = np.where(outline.any(1))[0], np.where(outline.any(0))[0]
    a, b = np.array([cols[0], rows[0]]) / SIDE, np.array([cols[-1] + 1, rows[-1] + 1]) / SIDE
    fit = lambda q: a + (q - low) / (high - low) * (b - a)
    n = 128
    cells = (fit(s) * n).astype(int).clip(0, n - 1)
    mine = np.zeros((n, n), bool)
    mine[cells[:, 1], cells[:, 0]] = True
    theirs = outline[SIDE // n // 2 :: SIDE // n, SIDE // n // 2 :: SIDE // n]
    match = (mine & theirs).sum() / (mine | theirs).sum()

    uv = fit(seen(v))
    side = max(box[2] - box[0], box[3] - box[1]) / 0.85
    middle = np.array([box[0] + box[2], box[1] + box[3]]) / 2
    uv = ((uv - 0.5) * side + middle) / np.array(size)
    uv[:, 1] = 1 - uv[:, 1]

    # As big as it looks in the picture.
    wide, tall = np.ptp(p[:, 0]), np.ptp(p[:, 1])
    big = np.sqrt((box[2] - box[0]) / size[0] * (box[3] - box[1]) / size[1] / (wide * tall))
    t = lean(p)
    turn = np.array([[1, 0, 0], [0, np.cos(t), -np.sin(t)], [0, np.sin(t), np.cos(t)]])
    v = v @ turn.T
    low, high = v.min(0), v.max(0)
    v = (v - np.array([(low[0] + high[0]) / 2, low[1], (low[2] + high[2]) / 2])) * big
    with open(out, "wb") as file:
        file.write(np.array([len(v), len(f)], "<u4").tobytes())
        file.write(v.astype("<f4").tobytes() + uv.clip(0, 1).astype("<f4").tobytes() + f.astype("<u4").tobytes())
    return {"ok": True, "match": round(float(match), 3), "lean": round(float(np.degrees(t))), "seconds": round(time.time() - start, 2)}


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
