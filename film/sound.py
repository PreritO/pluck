"""Makes the film's sound from what happens in it: sound.py <frames folder> <out.wav>
Every pull plucks a string, every landing adds to the tune, and it all sits in the sound of an empty room. All of it is worked out here."""
import json, sys, wave
from pathlib import Path
import numpy as np
from finish import FPS, ORDER

R, BEAT = 48000, 0.7
rng = np.random.default_rng(11)


def band(x, lo, hi):
    f = np.fft.rfft(x); q = np.fft.rfftfreq(len(x), 1 / R)
    return np.fft.irfft(f * (1 / (1 + (lo / np.maximum(q, 1e-3)) ** 4)) * (1 / (1 + (q / hi) ** 4)), len(x))


def string(midi, long=2.6, bright=0.5, soft=0.0, rings=0.42):
    """A plucked string: a burst of noise going round and round, losing its edge."""
    f = 440 * 2 ** ((midi - 69) / 12)
    n, over = int(long * R), R / f - 0.5
    size = int(over)
    kick = rng.uniform(-1, 1, size)
    # Where along the string it's plucked, and how hard the finger is.
    kick -= np.roll(kick, size // 5) * 0.8
    for _ in range(1 + int((1 - bright) * 7)): kick = (kick + np.roll(kick, 1)) / 2
    loss = 0.5 ** (1 / (f * rings * (1.4 - (midi - 50) * 0.012)))
    line, turns = kick / np.abs(kick).max(), n // size + 2
    q = np.fft.rfftfreq(size) * 2 * np.pi
    turn = loss * np.cos(q / 2) ** 0.55                 # each trip dulls it a little
    spec, waves = np.fft.rfft(line), []
    for _ in range(turns): waves.append(np.fft.irfft(spec, size)); spec = spec * turn
    long_ = np.concatenate(waves)
    at = np.arange(n) * (size / (R / f))
    out = np.interp(at, np.arange(len(long_)), long_)
    a = np.arange(n) / R
    body = band(out, 70, 5200) + 0.35 * band(out, 170, 260)
    return body * np.minimum(1, a / (0.0015 + soft)) * np.minimum(1, (long - a) / 0.08)


def knock(freq, long, dull=900, tone=0.7):
    t = np.arange(int(long * R)) / R
    return tone * np.sin(2 * np.pi * freq * t * (1 + 0.35 * np.exp(-t * 60))) * np.exp(-t / (long * 0.18)) + (1 - tone) * band(rng.normal(0, 1, len(t)), 120, dull) * np.exp(-t / (long * 0.07))


def air(long, lo, hi, peak=0.5):
    t = np.linspace(0, 1, int(long * R))
    k = np.where(t < peak, t / peak, (1 - t) / (1 - peak)) ** 2
    return band(rng.normal(0, 1, len(t)), lo, hi) * k


class Tape:
    def __init__(self, long): self.dry, self.wet = np.zeros((int(long * R) + R * 4, 2)), np.zeros((int(long * R) + R * 4, 2))
    def add(self, x, at, loud, side=0.0, room=0.25):
        i = int(at * R)
        if i < 0: x, i = x[-i:], 0
        x = x[: len(self.dry) - i]
        pan = np.array([np.cos((side + 1) * np.pi / 4), np.sin((side + 1) * np.pi / 4)]) * 1.414
        s = x[:, None] * loud * pan
        self.dry[i : i + len(x)] += s * (1 - room * 0.5); self.wet[i : i + len(x)] += s * room
    def done(self, long):
        n = int(1.5 * R); t = np.arange(n) / R
        out = self.dry.copy()
        for c in range(2):
            tail = band(rng.normal(0, 1, n), 180, 5200) * np.exp(-t / 0.27) * np.minimum(1, t / 0.012)
            tail /= np.sqrt((tail ** 2).sum())
            m = len(self.wet) + n
            out[:, c] += np.fft.irfft(np.fft.rfft(self.wet[:, c], m) * np.fft.rfft(tail, m), m)[: len(out)] * 1.5
        return out[: int(long * R)]


def happenings(folder):
    """What happens when, read from the film itself."""
    at, out, cuts = 0.0, [], {}
    for name in ORDER:
        notes = json.loads((Path(folder) / name / "notes.json").read_text())
        cuts[name] = at
        before = notes[0].get("state")
        if before == "held": out.append((at, "pluck", name))
        for f, n in enumerate(notes[:-1]):
            now, t = n.get("state"), at + f / FPS
            if now != before:
                out.append((t, {"gripped": "press", "held": "pluck", "placed": "drop"}[now], name))
                before = now
            if now == "placed" and n["built"] >= 0.95 and (name, "home") not in [(o[2], o[1]) for o in out]: out.append((t, "home", name))
        at += (len(notes) - 1) / FPS
    return out, cuts, at


def score(folder):
    events, cuts, long = happenings(folder)
    tape = Tape(long)
    quiet = band(rng.normal(0, 1, int(long * R)), 40, 420)
    tape.add(quiet, 0, 0.012, 0, 0.0)
    out = [e for e in events if e[1] == "pluck"]
    tune = dict(zip((e[2] for e in out), (69, 71, 74, 76, 78, 81, 83, 86)))
    for t, what, name in events:
        if what == "press":
            tape.add(knock(150, 0.12, 2200, 0.55), t, 0.22, -0.1)
            x = air(0.42, 300, 1500, 0.92) * (1 + 0.5 * np.sin(np.linspace(0, 1, int(0.42 * R)) ** 2 * 260))
            tape.add(x, t + 0.05, 0.10, -0.1)
        if what == "pluck":
            hero = name in ("armchair", "table-lamp", "page")
            tape.add(string(tune[name], 2.8, 0.78, rings=0.62), t, 0.62 if hero else 0.42, -0.15, 0.42)
            tape.add(string(tune[name] - 12, 2.8, 0.5), t, 0.34 if hero else 0.2, 0.1, 0.35)
            if hero:
                for i in range(22): tape.add(np.sin(2 * np.pi * rng.uniform(3800, 8200) * np.arange(2400) / R) * np.exp(-np.arange(2400) / 420), t + 0.02 + rng.exponential(0.16), 0.016, rng.uniform(-0.8, 0.8), 0.5)
                tape.add(air(0.95, 160, 1100, 0.35), t + 0.05, 0.13, 0.25, 0.2)
        if what == "drop": tape.add(air(0.3, 250, 1800, 0.3), t, 0.10, 0, 0.3)
        if what == "home":
            heavy = {"armchair": 58, "sideboard": 66, "side-table": 96, "lamp": 88, "guitar": 120, "monstera": 84, "table-lamp": 135}[name]
            n = {"armchair": 4, "sideboard": 9, "side-table": 4, "lamp": 6, "guitar": 6, "monstera": 7, "table-lamp": 6}[name]
            for i in range(n): tape.add(knock(rng.uniform(280, 620), 0.05, 3200, 0.45), t - 0.62 + 0.6 * i / n + rng.uniform(0, 0.02), 0.075, rng.uniform(-0.4, 0.4), 0.4)
            tape.add(knock(heavy, 0.3, 700, 0.8), t, 0.40, 0, 0.3)
    # The tune: it begins when the chair lands, and there's more of it each time something new does.
    chords = [(50, 57, 62, 66, 69), (47, 54, 59, 62, 66), (43, 55, 59, 62, 67), (45, 57, 61, 64, 69), (47, 54, 59, 62, 66), (43, 55, 59, 62, 69), (40, 52, 59, 64, 67), (45, 57, 61, 64, 69),
              (38, 50, 57, 62, 66)]
    steps = (1, 3, 2, 4, 1, 3, 2, 3)
    begin, close = 5 * BEAT, cuts["end"] + BEAT
    k, t = 0, begin
    while t < close - 0.05:
        c = chords[min(int((t - begin) / (4 * BEAT) + 1e-6), 7)]
        grown = min(1.0, 0.55 + 0.45 * (t - begin) / (cuts["room"] - begin))
        if k % 8 == 0: tape.add(string(c[0], 3.2, 0.25, 0.002), t, 0.40 * grown, 0, 0.25)
        tape.add(string(c[steps[k % 8]], 1.8, 0.42, rings=0.3), t + rng.uniform(-0.004, 0.004), (0.17 if k % 2 else 0.22) * grown, -0.45 if k % 2 else 0.4, 0.4)
        if t > cuts["sideboard"] and k % 2 == 1: tape.add(string(c[4] + 12, 1.2, 0.3), t + BEAT / 4, 0.075, 0.6, 0.5)
        k += 1; t = begin + k * BEAT / 2
    # The lamp floats apart: a breath, a run of high notes, and a tick for each label.
    apart = next(e[0] for e in events if e[1:] == ("drop", "table-lamp"))
    tape.add(air(1.1, 140, 1500, 0.4), apart + 0.05, 0.11, 0.1, 0.4)
    for i, m in enumerate((74, 78, 81, 83, 86, 90)): tape.add(string(m, 2.4, 0.34, rings=0.7), apart + 0.12 + 0.13 * i, 0.12, -0.5 + 0.2 * i, 0.6)
    for i in range(8): tape.add(knock(1500 + 130 * i, 0.03, 6500, 0.3), apart + 1.05 + 0.11 * i, 0.045, 0.45 if i % 2 == 0 else -0.45, 0.35)
    # The lamp's switch.
    on = cuts["table-lamp"] + 11 * BEAT
    for d, a, f in ((0, 0.30, 2100), (0.028, 0.18, 1400)): tape.add(knock(f, 0.03, 6000, 0.3), on + d, a, 0.2, 0.2)
    # The phone, and the empty room behind it: everything stops but one chord.
    for i, m in enumerate(chords[8] + (69, 74)): tape.add(string(m, 4.2, 0.45, rings=0.95), close + i * 0.035, 0.34 if i == 0 else 0.23, (i - 3) / 5, 0.5)
    tape.add(string(81, 3.0, 0.55), cuts["end"] + 2 * BEAT, 0.26, 0.2, 0.6)
    # Around the phone, only echoes of the chair's note and the lamp's, then the chord comes home.
    for name, was, side in (("end-left", "armchair", -0.3), ("end-right", "table-lamp", 0.3)):
        for i in range(3): tape.add(string(tune[was], 2.4, 0.4, 0.004, rings=0.7), cuts[name] + i * BEAT / 4, 0.26 * 0.45 ** i, side * (-1) ** i, 0.85)
    for i, m in enumerate((38, 50, 57, 62, 66, 69, 74)): tape.add(string(m, 4.2, 0.36, rings=0.95), cuts["end-wide"] + i * 0.05, 0.32 if i == 0 else 0.19, (i - 3) / 5, 0.6)
    x = tape.done(long)
    t = np.arange(len(x)) / R
    x *= (np.minimum(1, t / 0.03) * np.minimum(1, np.maximum(0, long - t) / 0.5))[:, None]
    x = np.tanh(x * 1.15)
    return x / np.abs(x).max() * 0.84, events, cuts, long


if __name__ == "__main__":
    x, events, cuts, long = score(sys.argv[1])
    with wave.open(sys.argv[2], "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(R)
        w.writeframes((x * 32767).astype("<i2").tobytes())
    print(f"{long:.2f} s"); [print(f"{t:6.2f}  {what:6} {name}") for t, what, name in events]
