#!/usr/bin/env python3
"""Makes the phone app's sounds from scratch. Needs numpy. Run from the repo: python3 art/sounds.py"""
import wave
import numpy as np

RATE = 44100
rng = np.random.default_rng(7)

def t(seconds): return np.arange(int(RATE * seconds)) / RATE
def sweep(f): return np.sin(2 * np.pi * np.cumsum(f) / RATE)
def low(x, k):
    """Softens noise: averages over k samples."""
    return np.convolve(x, np.ones(k) / k, "same")

def grip():
    x = t(0.09)
    return sweep(520 - 1800 * x) * np.exp(-x * 60) * 0.6

def pluck():
    x = t(0.55)
    pop = sweep(180 + 900 * np.minimum(x / 0.05, 1) ** 2) * np.exp(-x * 16)
    ring = sum(np.sin(2 * np.pi * f * x) * np.exp(-x * d) * a for f, d, a in [(1080, 9, .22), (1620, 12, .14), (2430, 16, .08)])
    return pop * 0.8 + ring

def snap():
    x = t(0.05)
    return (np.sin(2 * np.pi * 1900 * x) * 0.5 + low(rng.normal(size=x.size), 4) * 0.6) * np.exp(-x * 130)

def land():
    x = t(0.5)
    return sweep(55 + 90 * np.exp(-x * 30)) * np.exp(-x * 11) + low(rng.normal(size=x.size), 24) * np.exp(-x * 40) * 1.2

def home():
    x = t(0.6)
    air = low(rng.normal(size=x.size), 10) * np.sin(np.pi * np.minimum(x / 0.42, 1)) ** 2 * 1.4
    drop = np.where(x > 0.36, np.sin(2 * np.pi * (900 - 700 * (x - 0.36)) * x) * np.exp(-(x - 0.36).clip(0) * 22), 0)
    return air * 0.5 + drop * 0.45

def save(path, s, peak=0.7):
    s = s / np.abs(s).max() * peak
    n = min(200, s.size // 4)
    s[-n:] *= np.linspace(1, 0, n)
    with wave.open(path, "wb") as f:
        f.setnchannels(1); f.setsampwidth(2); f.setframerate(RATE)
        f.writeframes((s * 32767).astype("<i2").tobytes())

if __name__ == "__main__":
    for name, peak in [("grip", .35), ("pluck", .75), ("snap", .22), ("land", .8), ("home", .55)]:
        save(f"App/Sounds/{name}.wav", globals()[name](), peak)
