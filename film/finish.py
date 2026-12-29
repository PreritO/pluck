"""Turns the filmed frames into the finished picture: finish.py <frames folder> <ui folder> <out.mp4> [sound.wav]
Draws the app over them the way the phone does, then adds what a phone's camera adds: a little glow, darker corners, grain."""
import json, subprocess, sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ORDER = ["armchair", "side-table", "table-lamp", "page", "sideboard", "lamp", "guitar", "monstera", "room", "end"]
WIDE, HIGH, FPS = 1080, 1350, 30
HINTS = ["Hold your thumb on anything on the screen", "Point at the floor and let go"]


def smooth(x): x = min(max(x, 0), 1); return x * x * (3 - 2 * x)


def round_mask(size, box, r):
    m = Image.new("L", (size[0] * 2, size[1] * 2))
    ImageDraw.Draw(m).rounded_rectangle([v * 2 for v in box], r * 2, fill=255)
    return m.resize(size, Image.LANCZOS)


class App:
    """The hint at the top, and a dot where the thumb is."""
    def __init__(self, ui):
        self.words, self.pills = {}, {}
        for i, h in enumerate(HINTS):
            w = Image.open(Path(ui) / f"hint{i}.png").convert("RGBA").resize((WIDE, HIGH), Image.LANCZOS)
            box = w.getchannel("A").getbbox()
            pill = (box[0] - 46, 64, box[2] + 46, 64 + 104)
            self.words[h], self.pills[h] = w, round_mask((WIDE, HIGH), pill, 52)
        self.shown, self.fade = HINTS[0], 1.0

    def draw(self, im, note):
        want = note.get("hint")
        if want != self.shown:
            self.fade -= 0.25
            if self.fade <= 0: self.shown, self.fade = want, 0.0
        else: self.fade = min(1, self.fade + 0.17)
        if self.shown and self.fade > 0:
            a = self.fade
            soft = im.resize((WIDE // 8, HIGH // 8), Image.BILINEAR).filter(ImageFilter.GaussianBlur(5)).resize((WIDE, HIGH), Image.BICUBIC)
            soft = Image.blend(soft, Image.new("RGB", im.size, (34, 32, 31)), 0.62)
            im.paste(soft, (0, 0), self.pills[self.shown].point(lambda v: int(v * a)))
            w = self.words[self.shown]
            im.paste((255, 255, 255), (0, 0), w.getchannel("A").point(lambda v: int(v * a)))
        for key, size, alpha in (("thumb", lambda q: 1.0, lambda q: 1.0), ("coming", lambda q: 1.6 - 0.6 * smooth(q), smooth), ("going", lambda q: 1 + 0.5 * smooth(q), lambda q: 1 - smooth(q))):
            at = note.get(key)
            if not at: continue
            q = at[2] if len(at) > 2 else 0
            r, a = 56 * size(q), alpha(q)
            big = Image.new("L", (400, 400))
            d = ImageDraw.Draw(big)
            d.ellipse([200 - r * 2, 200 - r * 2, 200 + r * 2, 200 + r * 2], fill=int(120 * a), outline=int(235 * a), width=9)
            dot = big.resize((200, 200), Image.LANCZOS)
            shade = dot.filter(ImageFilter.GaussianBlur(9)).point(lambda v: int(v * 0.35))
            spot = (round(at[0] * WIDE) - 100, round(at[1] * HIGH) - 100)
            im.paste((0, 0, 0), (spot[0], spot[1] + 5), shade)
            im.paste((255, 255, 255), spot, dot)
        return im


yy, xx = np.mgrid[0:HIGH, 0:WIDE].astype(np.float32)
CORNERS = 1 - 0.17 * np.clip((((xx / WIDE - 0.5) / 0.5) ** 2 + ((yy / HIGH - 0.5) / 0.5) ** 2) / 2, 0, 1)[..., None] ** 1.6


def camera(im, rng):
    """Before the app draws on it: what the lens and the chip do."""
    small = im.resize((WIDE // 6, HIGH // 6), Image.BOX)
    s = np.asarray(small, np.float32) / 255
    bright = np.clip(s - 0.8, 0, 1) * 1.6
    glow = np.asarray(Image.fromarray((np.clip(bright, 0, 1) * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(7)).resize((WIDE, HIGH), Image.BICUBIC), np.float32) / 255
    # A phone sharpens what it sees, a bit too keenly.
    a = np.asarray(im.filter(ImageFilter.UnsharpMask(1.6, 55, 2)), np.float32) / 255
    a = 1 - (1 - a) * (1 - glow * 0.2)
    a *= CORNERS
    light = a.mean(2, keepdims=True)
    fine = rng.normal(0, 1, (HIGH, WIDE, 1)).astype(np.float32)
    tint = np.asarray(Image.fromarray(rng.integers(0, 255, (HIGH // 2, WIDE // 2, 3), np.uint8)).resize((WIDE, HIGH), Image.BICUBIC), np.float32) / 255 - 0.5
    a += (fine * 0.007 + tint * 0.010) * (0.45 + 0.75 * (1 - light))
    return Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8))


def frames(folder, ui, every=1):
    app, rng = App(ui), np.random.default_rng(5)
    title = Image.open(Path(ui) / "end.png").convert("RGBA").resize((WIDE, HIGH), Image.LANCZOS)
    last = None
    for name in ORDER:
        d = Path(folder) / name
        notes = json.loads((d / "notes.json").read_text())
        n = len(notes) - 1
        for f in range(0, n, every):
            im = Image.open(d / f"{f:04d}.png").convert("RGB")
            if im.size != (WIDE, HIGH): im = im.resize((WIDE, HIGH), Image.LANCZOS)
            t = f / FPS
            if name == "end" and last and f < 5: im = Image.blend(last, im, (f + 1) / 6)
            if name == "room": last = im.copy()
            im = camera(im, rng)
            if name == "end":
                k = smooth((t - 1.75) / 0.5)
                if k > 0:
                    a = title.getchannel("A")
                    im.paste((30, 20, 12), (0, 4), a.filter(ImageFilter.GaussianBlur(16)).point(lambda v: int(v * 0.32 * k)))
                    im.paste((255, 255, 255), (0, round(14 * (1 - k))), a.point(lambda v: int(v * k)))
            else:
                # The hints explain the first pull. After that they're hidden, as the app's own switch for filming does.
                if name != "armchair" or notes[f].get("state") == "placed": notes[f]["hint"] = None
                app.draw(im, notes[f])
            yield name, f, im


if __name__ == "__main__":
    folder, ui, out = sys.argv[1:4]
    sound = sys.argv[4] if len(sys.argv) > 4 and sys.argv[4] != "-" else None
    cmd = ["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{WIDE}x{HIGH}", "-r", str(FPS), "-i", "-"]
    if sound: cmd += ["-i", sound, "-c:a", "aac", "-b:a", "256k", "-shortest"]
    cmd += ["-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-c:v", "libx264", "-preset", "slow", "-crf", "18", "-profile:v", "high", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-movflags", "+faststart", out]
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    n = 0
    for _, _, im in frames(folder, ui): p.stdin.write(im.tobytes()); n += 1
    p.stdin.close()
    if p.wait(): raise SystemExit("ffmpeg failed")
    print(f"{n} frames, {n / FPS:.1f} s")
