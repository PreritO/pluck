#!/usr/bin/env python3
"""Makes the demo film's soundtrack from scratch, timed to the film. Needs numpy.
Usage: score.py <events.txt> <out.wav>"""
import sys, wave
import numpy as np
import sounds as fx

R, LENGTH, BEAT = fx.RATE, 23.5, 0.6
events = {l.split()[0]: float(l.split()[1]) for l in open(sys.argv[1]) if l.strip()}
grip, pluck, place, built = (events[k] for k in ("grip", "pluck", "place", "built"))
rng = np.random.default_rng(3)
left, right = np.zeros(int(R * (LENGTH + 3))), np.zeros(int(R * (LENGTH + 3)))

def add(sound, at, gain=1.0, pan=0.0):
    i = int(at * R)
    if i < 0: return
    left[i:i + sound.size] += sound * gain * (1 - max(pan, 0))
    right[i:i + sound.size] += sound * gain * (1 + min(pan, 0))

def hz(note): return 440 * 2 ** ((note - 69) / 12)
def mallet(note, long=1.1):
    x, f = fx.t(long), hz(note)
    return (np.sin(2 * np.pi * f * x) * np.exp(-x * 5) + 0.35 * np.sin(2 * np.pi * f * 3.98 * x) * np.exp(-x * 18)) * np.minimum(x / 0.004, 1)
def pad(notes, long):
    x = fx.t(long)
    s = sum(np.sin(2 * np.pi * hz(n) * (1 + d) * x + k) for n in notes for k, d in enumerate((-0.0016, 0, 0.0017)))
    return s / len(notes) * np.minimum(x / 0.5, 1) * np.minimum((long - x) / 0.7, 1)
def bass(note):
    x, f = fx.t(0.5), hz(note)
    return np.tanh(1.8 * np.sin(2 * np.pi * f * x)) * np.exp(-x * 5) * np.minimum(x / 0.005, 1)
def kick():
    x = fx.t(0.3)
    return fx.sweep(48 + 120 * np.exp(-x * 40)) * np.exp(-x * 13)
def hat():
    x = fx.t(0.05)
    n = rng.normal(size=x.size)
    return (n - fx.low(n, 5)) * np.exp(-x * 90)
def clap():
    x = fx.t(0.16)
    n = rng.normal(size=x.size)
    return (fx.low(n, 3) - fx.low(n, 14)) * np.exp(-x * 28)

# The beat is hung on the moment the chair finishes landing.
start = built - BEAT * int(built / BEAT)
chords = [(53, 57, 60, 64), (57, 60, 64, 67), (50, 57, 60, 65), (48, 55, 59, 64)]
bar = BEAT * 4
first = built - bar * int(np.ceil(built / bar))
for b in range(12):
    at, c = first + b * bar, chords[b % 4]
    if at > LENGTH: break
    s = pad([n + 12 for n in c[1:]], bar + 0.7)
    if at < 0: s, at = s[int(-at * R):], 0
    add(s, at, 0.085)
    for k in range(8):
        when = first + b * bar + k * BEAT / 2
        if when < 0.3 or when > 21.3 or pluck - 0.7 < when < pluck + 0.2: continue
        add(mallet(c[[0, 2, 1, 3, 2, 3, 1, 2][k]] + 12 + (12 if k in (3, 5) else 0)), when, 0.13 if when < built else 0.17, 0.35 * (-1) ** k)
    for k in range(4):
        when = first + b * bar + k * BEAT
        if when < built - 0.01 or when > 21.3: continue
        add(kick(), when, 0.42)
        add(hat(), when + BEAT / 2, 0.10, 0.3)
        if k % 2: add(clap(), when, 0.28)
        add(bass(c[0] - 24 + (12 if k == 3 else 0)), when, 0.22)

def hit(sound, at, gain, pan=0.0): add(sound / np.abs(sound).max(), at, gain, pan)
hit(fx.grip(), grip, 0.3)
rise = fx.t(max(pluck - grip, 0.1))
add(fx.sweep(140 + 260 * (rise / rise[-1]) ** 2) * (rise / rise[-1]) ** 2, grip, 0.10)
hit(fx.pluck(), pluck, 0.75)
def build(at, long, pan=0.0, gain=1.0):
    for k in range(9): hit(fx.snap(), at + long * (0.33 + 0.06 * k), 0.13 * gain, pan)
    hit(fx.land(), at + long, 0.6 * gain, pan)
build(place, built - place)
for at, pan in ((11.2, -0.5), (11.8, 0.2), (12.4, 0.5)): hit(fx.pluck(), at, 0.35, pan); build(at, 1.2, pan, 0.75)
for k in range(12): hit(fx.snap(), 13.75 + 0.06 * k, 0.07); hit(fx.snap(), 15.1 + 0.06 * k, 0.09)
for k, at in enumerate((18.38, 18.68, 18.98, 19.28)): hit(fx.home(), at + 0.2, 0.38, 0.4 - 0.2 * k)
hit(fx.pluck(), 21.35, 0.7)
hit(fx.land(), 21.4, 0.5)
for n in (53, 60, 64, 69, 72): add(mallet(n + 12, 2.4), 21.4, 0.16)

mix = np.stack([left, right])[:, :int(R * LENGTH)]
# A little room around it.
for delay, g in ((0.031, .16), (0.047, .13), (0.083, .09), (0.127, .06)):
    d = int(delay * R); mix[:, d:] += mix[::-1, :-d] * g
mix = np.tanh(mix * 1.25)
mix *= 0.89 / np.abs(mix).max()
n = int(R * 0.9); mix[:, -n:] *= np.linspace(1, 0, n) ** 1.5
with wave.open(sys.argv[2], "wb") as f:
    f.setnchannels(2); f.setsampwidth(2); f.setframerate(R)
    f.writeframes((mix.T * 32767).astype("<i2").tobytes())
