"""Make WoWCoD's hit-marker sounds (made for Pulen's Kit 0.7.0, new sets in 0.7.1).

Synthesises short, original sounds with numpy (no samples from any game),
writes them as 16-bit WAV in a temp folder and converts them with ffmpeg to
OGG Vorbis, 44.1 kHz mono, in Media/. Three sets, picked in
game with the "Hit sound" setting:

  Crisp (default)  hit.ogg, tick.ogg, kill.ogg
      a sharp, dry shooter-style tick: a hard click exciting a few short
      metal/plastic modes and a small low "thock", soft-clipped for punch;
      the kill adds a deep thump, a crack and a short metallic ring.
  Heavy            hit_heavy.ogg, tick_heavy.ogg, kill_heavy.ogg
      lower and punchier, a bass thump under every hit; the kill is a big
      thump with a crunchy crack.
  Classic          hit_classic.ogg, tick_classic.ogg, kill_classic.ogg
      the 0.7.0 sounds (metal tick, two-tone ding).
  streak.ogg       radio squelch, then a two-beep military stinger over a
                   low boom (multi-kills, killstreak rewards; all sets).

Run from anywhere:  python3 tools/make_hit_sounds.py
Needs numpy and ffmpeg (libvorbis; falls back to ffmpeg's own vorbis encoder,
then to MP3). The output is deterministic (fixed noise seeds).

WoW only finds new files in an addon folder after a full restart of the game,
so the first install of these needs one.
"""

import os
import shutil
import subprocess
import sys
import tempfile
import wave

import numpy as np

RATE = 44100
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Media")
TAIL = 0.02  # s of silence after each sound, so the encoder never clips the end


def t_axis(seconds):
    return np.arange(int(RATE * seconds)) / RATE


def env(t, attack, tau):
    """Short linear attack, then exponential decay with time constant tau."""
    a = np.clip(t / attack, 0, 1) if attack > 0 else np.ones_like(t)
    return a * np.exp(-np.maximum(t - attack, 0) / tau)


def fade_out(x, seconds=0.004):
    n = min(len(x), int(RATE * seconds))
    if n > 0:
        x[-n:] *= np.linspace(1, 0, n)
    return x


def highpass_noise(n, rng):
    """White noise with a crude first-difference high-pass: a bright click."""
    w = rng.standard_normal(n + 1)
    return np.diff(w) / 2


def metal_tick(length, partials, tau, click_level, click_ms, rng, attack=0.0004):
    t = t_axis(length)
    x = np.zeros_like(t)
    for freq, amp, decay_scale in partials:
        x += amp * np.sin(2 * np.pi * freq * t + rng.uniform(0, 2 * np.pi)) * env(t, attack, tau * decay_scale)
    nclick = int(RATE * click_ms / 1000)
    if click_level > 0 and nclick > 0:
        click = highpass_noise(nclick, rng) * np.exp(-np.arange(nclick) / (nclick / 3))
        x[:nclick] += click_level * click
    return fade_out(x)


def bell(freq, length, tau, rng, partials=((1.0, 1.0), (2.0, 0.35), (3.01, 0.12), (4.2, 0.05))):
    """A soft bell-like note: a few near-harmonic partials, the high ones dying faster."""
    t = t_axis(length)
    x = np.zeros_like(t)
    for ratio, amp in partials:
        x += amp * np.sin(2 * np.pi * freq * ratio * t + rng.uniform(0, 2 * np.pi)) * env(t, 0.002, tau / ratio ** 0.5)
    return fade_out(x)


def place(buf, x, at):
    i = int(RATE * at)
    end = min(len(buf), i + len(x))
    buf[i:end] += x[: end - i]


def normalise(x, peak):
    m = np.max(np.abs(x))
    return x * (peak / m) if m > 0 else x


def make_hit(rng):
    # Inharmonic partials between 2 and 6 kHz read as "metal"; very fast decay.
    partials = [(2310, 1.0, 1.0), (3170, 0.8, 0.8), (3980, 0.6, 0.7), (5230, 0.35, 0.5), (6120, 0.2, 0.4)]
    x = metal_tick(0.06, partials, tau=0.011, click_level=0.9, click_ms=2.0, rng=rng)
    return normalise(x, 0.89)


def make_tick(rng):
    partials = [(1870, 1.0, 1.0), (2650, 0.55, 0.8), (3420, 0.25, 0.6)]
    x = metal_tick(0.05, partials, tau=0.009, click_level=0.25, click_ms=1.5, rng=rng, attack=0.0015)
    return normalise(x, 0.40)


def make_kill(rng):
    buf = np.zeros(int(RATE * 0.25))
    place(buf, bell(1318.5, 0.11, 0.045, rng), 0.0)    # E6
    place(buf, bell(1975.5, 0.17, 0.07, rng), 0.08)    # B6, a fifth up
    place(buf, metal_tick(0.03, [(3600, 1.0, 1.0)], 0.006, 0.4, 1.0, rng) * 0.35, 0.0)
    return normalise(fade_out(buf, 0.02), 0.85)


def make_streak(rng):
    buf = np.zeros(int(RATE * 0.40))
    notes = [(1046.5, 0.0, 0.12, 0.05), (1318.5, 0.09, 0.12, 0.05), (1568.0, 0.18, 0.22, 0.09)]  # C6 E6 G6
    for freq, at, length, tau in notes:
        place(buf, bell(freq, length, tau, rng), at)
    # a quiet octave on the last note for sparkle
    place(buf, bell(3136.0, 0.2, 0.06, rng) * 0.25, 0.18)
    return normalise(fade_out(buf, 0.03), 0.85)


# --- 0.7.1 sets ------------------------------------------------------------


def lowpass(x, cutoff):
    """One-pole low-pass."""
    a = np.exp(-2 * np.pi * cutoff / RATE)
    y = np.empty_like(x)
    acc = 0.0
    for i, v in enumerate(x):
        acc = (1 - a) * v + a * acc
        y[i] = acc
    return y


def highpass(x, cutoff):
    return x - lowpass(x, cutoff)


def bandpass(x, lo, hi):
    return lowpass(highpass(x, lo), hi)


def saturate(x, drive):
    """Soft clip: louder and crunchier without hard clipping."""
    return np.tanh(drive * x) / np.tanh(drive)


def modes(t, freqs, rng):
    """Damped sinusoids (freq, amp, tau): a struck metal / plastic body."""
    x = np.zeros_like(t)
    for f, amp, tau in freqs:
        x += amp * np.sin(2 * np.pi * f * t + rng.uniform(0, 2 * np.pi)) * np.exp(-t / tau)
    return x


def thump(t, f0, f1, sweep, tau, attack=0.0008):
    """A low sine that drops from f0 to f1 (a kick-drum like thump)."""
    f = f1 + (f0 - f1) * np.exp(-t / sweep)
    phase = 2 * np.pi * np.cumsum(f) / RATE
    return np.sin(phase) * env(t, attack, tau)


def click(n, rng, width):
    """A very short, bright noise click."""
    c = highpass_noise(n, rng)
    return c * np.exp(-np.arange(n) / max(1.0, width * RATE))


def crisp_hit(rng, length=0.055, pitch=1.0, level=0.95):
    t = t_axis(length)
    x = 0.95 * modes(t, [(1720 * pitch, 1.0, 0.012), (2610 * pitch, 0.85, 0.009), (3480 * pitch, 0.6, 0.007),
                         (4790 * pitch, 0.4, 0.005), (6350 * pitch, 0.25, 0.004)], rng)
    x += 0.55 * modes(t, [(430 * pitch, 1.0, 0.010)], rng)          # small hollow "thock"
    n = int(RATE * 0.003)
    x[:n] += 1.6 * click(n, rng, 0.0006)                              # the hard edge
    x = saturate(normalise(x, 1.0), 2.6)
    return normalise(fade_out(x), level)


def crisp_tick(rng):
    return crisp_hit(rng, length=0.045, pitch=0.9, level=0.55)


def crisp_kill(rng):
    length = 0.26
    t = t_axis(length)
    buf = np.zeros_like(t)
    buf += 1.3 * thump(t, 140, 55, 0.018, 0.08)                       # deep thump
    n = int(RATE * 0.012)
    crack = bandpass(rng.standard_normal(n), 1200, 4500) * np.exp(-np.arange(n) / (0.003 * RATE))
    buf[:n] += 1.2 * crack / (np.max(np.abs(crack)) or 1)
    ring = modes(t, [(1310, 1.0, 0.07), (2130, 0.7, 0.05), (2990, 0.5, 0.035), (4410, 0.3, 0.02)], rng)
    buf += 0.55 * ring
    place(buf, crisp_hit(rng, length=0.05, pitch=1.12, level=0.7), 0.045)  # second tap: "confirmed"
    buf = saturate(normalise(buf, 1.0), 2.2)
    return normalise(fade_out(buf, 0.03), 0.97)


def heavy_hit(rng, length=0.075, level=0.97, pitch=1.0):
    t = t_axis(length)
    x = 1.0 * thump(t, 260 * pitch, 150 * pitch, 0.010, 0.022)
    x += 0.8 * modes(t, [(1240 * pitch, 1.0, 0.016), (1930 * pitch, 0.8, 0.012), (2870 * pitch, 0.6, 0.009),
                         (4150 * pitch, 0.35, 0.006)], rng)
    n = int(RATE * 0.004)
    snap = bandpass(rng.standard_normal(n), 2500, 9000) * np.exp(-np.arange(n) / (0.0008 * RATE))
    x[:n] += 1.4 * snap / (np.max(np.abs(snap)) or 1)
    x = saturate(normalise(x, 1.0), 3.2)
    return normalise(fade_out(x), level)


def heavy_tick(rng):
    return heavy_hit(rng, length=0.06, level=0.55, pitch=0.92)


def heavy_kill(rng):
    length = 0.32
    t = t_axis(length)
    buf = 1.2 * thump(t, 120, 42, 0.03, 0.11)
    n = int(RATE * 0.03)
    crunch = bandpass(rng.standard_normal(n), 900, 4500) * np.exp(-np.arange(n) / (0.007 * RATE))
    buf[:n] += 1.8 * crunch / (np.max(np.abs(crunch)) or 1)
    buf += 0.45 * modes(t, [(880, 1.0, 0.09), (1460, 0.6, 0.06), (2350, 0.4, 0.04)], rng)
    place(buf, heavy_hit(rng, length=0.07, level=0.8, pitch=1.1), 0.05)
    buf = saturate(normalise(buf, 1.0), 3.0)
    return normalise(fade_out(buf, 0.04), 0.97)


def square(freq, length, rng, harmonics=7):
    """A soft band-limited square wave (odd harmonics), like a radio beep."""
    t = t_axis(length)
    x = np.zeros_like(t)
    for k in range(1, harmonics * 2, 2):
        x += np.sin(2 * np.pi * freq * k * t) / k
    return x * env(t, 0.004, length / 2.2)


def make_streak_v2(rng):
    buf = np.zeros(int(RATE * 0.55))
    n = int(RATE * 0.05)
    sq = bandpass(rng.standard_normal(n), 700, 3200)
    sq *= np.exp(-np.arange(n) / (0.015 * RATE))
    sq[rng.random(n) < 0.02] *= 3                                     # crackle
    place(buf, 0.6 * sq / (np.max(np.abs(sq)) or 1), 0.0)              # radio squelch
    place(buf, 0.55 * square(1174.7, 0.08, rng), 0.06)                # D6
    place(buf, 0.6 * square(1568.0, 0.20, rng), 0.17)                 # G6, held
    place(buf, 0.25 * square(3136.0, 0.16, rng, harmonics=3), 0.17)   # sparkle an octave up
    t = t_axis(0.3)
    place(buf, 0.9 * thump(t, 90, 45, 0.04, 0.12), 0.17)              # low boom under it
    buf = saturate(normalise(buf, 1.0), 1.8)
    return normalise(fade_out(buf, 0.05), 0.9)


def write_wav(path, x):
    x = np.concatenate([x, np.zeros(int(RATE * TAIL))])
    data = (np.clip(x, -1, 1) * 32767).astype("<i2").tobytes()
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(data)


def encode(wav, out_base):
    """WAV -> OGG Vorbis (libvorbis, then ffmpeg's vorbis), else MP3. Returns the file written."""
    tries = [
        (".ogg", ["-c:a", "libvorbis", "-q:a", "5"]),
        (".ogg", ["-c:a", "vorbis", "-strict", "-2", "-q:a", "5"]),
        (".mp3", ["-c:a", "libmp3lame", "-q:a", "2"]),
    ]
    for ext, args in tries:
        out = out_base + ext
        cmd = ["ffmpeg", "-y", "-loglevel", "error", "-i", wav, "-ar", str(RATE), "-ac", "1",
               "-map_metadata", "-1"] + args + [out]
        if subprocess.run(cmd).returncode == 0 and os.path.getsize(out) > 0:
            return out
    raise RuntimeError("ffmpeg could not encode " + wav)


VOLUME_STEPS = range(10, 100, 10)


def volume_gain(pct):
    """Slider percent -> amplitude: a loudness taper, so 50% sounds about half as loud."""
    return (pct / 100.0) ** 2


def main():
    if not shutil.which("ffmpeg"):
        sys.exit("ffmpeg not found")
    os.makedirs(OUT, exist_ok=True)
    old = np.random.default_rng(70)  # the 0.7.0 set, same seed and order as then
    classic = {"hit_classic": make_hit(old), "tick_classic": make_tick(old), "kill_classic": make_kill(old)}
    rng = np.random.default_rng(71)
    sounds = {"hit": crisp_hit(rng), "tick": crisp_tick(rng), "kill": crisp_kill(rng),
              "hit_heavy": heavy_hit(rng), "tick_heavy": heavy_tick(rng), "kill_heavy": heavy_kill(rng),
              "streak": make_streak_v2(rng)}
    sounds.update(classic)
    with tempfile.TemporaryDirectory() as tmp:
        for name, x in sounds.items():
            wav = os.path.join(tmp, name + ".wav")
            write_wav(wav, x)
            out = encode(wav, os.path.join(OUT, name))
            print("%-13s %4d ms  %6d bytes  %s" % (name, round(len(x) / RATE * 1000), os.path.getsize(out),
                                                 os.path.relpath(out, ROOT)))
            # Quieter copies for the volume sliders (the game can't set a
            # sound's volume): Media/v10 ... Media/v90, loudness taper (pct/100)^2.
            for pct in VOLUME_STEPS:
                d = os.path.join(OUT, "v%d" % pct)
                os.makedirs(d, exist_ok=True)
                wav = os.path.join(tmp, "%s_%d.wav" % (name, pct))
                write_wav(wav, x * volume_gain(pct))
                encode(wav, os.path.join(d, name))
        print("plus %d quieter copies in Media/v10 ... Media/v90" % (len(sounds) * len(VOLUME_STEPS)))


if __name__ == "__main__":
    main()
