"""Small numpy-only DSP toolkit used by generate.py.

Everything here is deterministic: random processes take an explicit
numpy Generator, and no function reads global random state.

Conventions
-----------
* Signals are 1-D float64 numpy arrays at SR samples per second.
* Durations are in seconds, frequencies in Hz.
* "circular" processing treats a buffer as one period of a periodic signal
  (used to build seamless loops): FFT filters do not zero-pad, grains wrap
  around the end of the buffer.
"""

from __future__ import annotations

import math
from typing import Callable, Iterable, Sequence

import numpy as np

SR = 44100
NYQ = SR / 2


# ---------------------------------------------------------------------------
# Time helpers
# ---------------------------------------------------------------------------

def ns(seconds: float) -> int:
    """Number of samples for a duration."""
    return max(0, int(round(seconds * SR)))


def tvec(n: int) -> np.ndarray:
    """Time in seconds for n samples."""
    return np.arange(n, dtype=np.float64) / SR


def zeros(seconds: float) -> np.ndarray:
    return np.zeros(ns(seconds))


def loop_freq(freq: float, loop_seconds: float) -> float:
    """Quantise a frequency so it completes an integer number of cycles in a loop."""
    cycles = max(1, round(freq * loop_seconds))
    return cycles / loop_seconds


def as_array(value, n: int) -> np.ndarray:
    """Broadcast a scalar or array to length n."""
    if np.isscalar(value):
        return np.full(n, float(value))
    arr = np.asarray(value, dtype=np.float64)
    if arr.shape[0] != n:
        raise ValueError(f"expected {n} samples, got {arr.shape[0]}")
    return arr


# ---------------------------------------------------------------------------
# Envelopes
# ---------------------------------------------------------------------------

def env_points(n: int, points: Sequence[tuple[float, float]], curve: str = "lin") -> np.ndarray:
    """Piecewise envelope through (time, value) points.

    curve = "lin" interpolates linearly; "exp" interpolates in the log domain
    (values must be > 0), which sounds natural for amplitude and frequency.
    Times outside the points hold the first / last value.
    """
    times = np.array([p[0] for p in points], dtype=np.float64)
    values = np.array([p[1] for p in points], dtype=np.float64)
    t = tvec(n)
    if curve == "exp":
        return np.exp(np.interp(t, times, np.log(np.maximum(values, 1e-9))))
    return np.interp(t, times, values)


def decay(n: int, tau: float, start: float = 0.0) -> np.ndarray:
    """Exponential decay exp(-(t-start)/tau), zero before start."""
    t = tvec(n) - start
    out = np.exp(-np.maximum(t, 0.0) / max(tau, 1e-6))
    out[t < 0] = 0.0
    return out


def ar(n: int, attack: float, tau: float, start: float = 0.0, hold: float = 0.0) -> np.ndarray:
    """Attack (raised cosine) / optional hold / exponential release envelope."""
    t = tvec(n) - start
    out = np.zeros(n)
    a = max(attack, 1e-4)
    rising = (t >= 0) & (t < a)
    out[rising] = 0.5 - 0.5 * np.cos(np.pi * t[rising] / a)
    held = (t >= a) & (t < a + hold)
    out[held] = 1.0
    falling = t >= a + hold
    out[falling] = np.exp(-(t[falling] - a - hold) / max(tau, 1e-6))
    return out


def window_env(n: int, start: float, end: float, fade_in: float, fade_out: float) -> np.ndarray:
    """1 between start and end with raised-cosine fades, 0 elsewhere."""
    t = tvec(n)
    out = np.zeros(n)
    fi = max(fade_in, 1e-4)
    fo = max(fade_out, 1e-4)
    a = (t >= start) & (t < start + fi)
    out[a] = 0.5 - 0.5 * np.cos(np.pi * (t[a] - start) / fi)
    mid = (t >= start + fi) & (t < end - fo)
    out[mid] = 1.0
    b = (t >= end - fo) & (t < end)
    out[b] = 0.5 + 0.5 * np.cos(np.pi * (t[b] - (end - fo)) / fo)
    return out


def smoothstep(x: np.ndarray) -> np.ndarray:
    x = np.clip(x, 0.0, 1.0)
    return x * x * (3 - 2 * x)


# ---------------------------------------------------------------------------
# Oscillators
# ---------------------------------------------------------------------------

def phase(freq, n: int, phase0: float = 0.0) -> np.ndarray:
    """Running phase in radians for a (possibly time-varying) frequency."""
    f = as_array(freq, n)
    # Integrate so that phase[0] == phase0.
    ph = np.cumsum(f) * (2 * np.pi / SR)
    return ph - ph[0] + phase0 if n else ph


def sine(freq, n: int, phase0: float = 0.0) -> np.ndarray:
    return np.sin(phase(freq, n, phase0))


def additive(freq, n: int, partials: Iterable[tuple[float, float]], phase0: float = 0.0,
             rolloff: float = 0.42) -> np.ndarray:
    """Sum of partials (ratio, amplitude) of a running phase, band-limited.

    Partials whose instantaneous frequency approaches `rolloff * SR` fade out
    smoothly so sweeps never alias.
    """
    f = as_array(freq, n)
    ph = phase(f, n, phase0)
    out = np.zeros(n)
    limit = rolloff * SR
    for ratio, amp in partials:
        if amp == 0:
            continue
        inst = f * ratio
        gain = np.clip((limit - inst) / (0.08 * SR), 0.0, 1.0)
        if not gain.any():
            continue
        out += amp * gain * np.sin(ratio * ph)
    return out


def saw(freq, n: int, harmonics: int = 60, phase0: float = 0.0, tilt: float = 1.0) -> np.ndarray:
    """Band-limited sawtooth (harmonic k at 1/k^tilt)."""
    return additive(freq, n, [(k, 1.0 / k ** tilt) for k in range(1, harmonics + 1)], phase0) * (2 / np.pi)


def square(freq, n: int, harmonics: int = 40, phase0: float = 0.0, tilt: float = 1.0) -> np.ndarray:
    """Band-limited square (odd harmonics)."""
    return additive(freq, n, [(k, 1.0 / k ** tilt) for k in range(1, 2 * harmonics, 2)], phase0) * (4 / np.pi)


def triangle(freq, n: int, harmonics: int = 20, phase0: float = 0.0) -> np.ndarray:
    parts = []
    for i, k in enumerate(range(1, 2 * harmonics, 2)):
        parts.append((k, ((-1) ** i) / (k * k)))
    return additive(freq, n, parts, phase0) * (8 / np.pi ** 2)


def fm(carrier, n: int, ratio: float, index, mod_phase0: float = 0.0) -> np.ndarray:
    """Two-operator FM: sin(carrier_phase + index * sin(ratio * carrier_phase))."""
    c = as_array(carrier, n)
    ph = phase(c, n)
    idx = as_array(index, n)
    return np.sin(ph + idx * np.sin(ratio * ph + mod_phase0))


def thump(n: int, f_start: float, f_end: float, pitch_tau: float, amp_tau: float,
          start: float = 0.0, attack: float = 0.002) -> np.ndarray:
    """Pitch-dropping sine: the body of kicks, booms and heavy impacts."""
    out = np.zeros(n)
    s = ns(start)
    if s >= n:
        return out
    m = n - s
    t = tvec(m)
    f = f_end + (f_start - f_end) * np.exp(-t / pitch_tau)
    body = np.sin(phase(f, m)) * ar(m, attack, amp_tau)
    out[s:] = body
    return out


# ---------------------------------------------------------------------------
# Noise
# ---------------------------------------------------------------------------

def white(n: int, rng: np.random.Generator) -> np.ndarray:
    return rng.standard_normal(n)


def colored(n: int, rng: np.random.Generator, exponent: float) -> np.ndarray:
    """Noise with power spectrum 1/f^exponent (1 = pink, 2 = brown).

    Built in the frequency domain of exactly n samples, so it is circular
    (loops seamlessly) and normalised to unit RMS.
    """
    if n == 0:
        return np.zeros(0)
    spec = np.fft.rfft(rng.standard_normal(n))
    f = np.fft.rfftfreq(n, 1 / SR)
    f[0] = 1.0
    spec = spec / f ** (exponent / 2)
    spec[0] = 0.0
    spec[f < 12] *= 0.0  # nothing below audibility; keeps DC and rumble out
    out = np.fft.irfft(spec, n)
    rms = np.sqrt(np.mean(out ** 2)) or 1.0
    return out / rms


def pink(n: int, rng: np.random.Generator) -> np.ndarray:
    return colored(n, rng, 1.0)


def brown(n: int, rng: np.random.Generator) -> np.ndarray:
    return colored(n, rng, 2.0)


# ---------------------------------------------------------------------------
# Static (FFT) filters
# ---------------------------------------------------------------------------

GainFn = Callable[[np.ndarray], np.ndarray]


def fft_filter(x: np.ndarray, gain: GainFn, circular: bool = False) -> np.ndarray:
    """Zero-phase filter with an arbitrary magnitude response gain(freqs).

    circular=True filters the buffer as one period of a periodic signal
    (keeps loops seamless); otherwise the buffer is zero-padded.
    """
    n = len(x)
    if n == 0:
        return x.copy()
    size = n if circular else 1 << int(math.ceil(math.log2(n + 8192)))
    spec = np.fft.rfft(x, size)
    f = np.fft.rfftfreq(size, 1 / SR)
    spec *= gain(f)
    return np.fft.irfft(spec, size)[:n]


def lp_gain(fc: float, order: int = 2) -> GainFn:
    return lambda f: 1.0 / np.sqrt(1.0 + (f / fc) ** (2 * order))


def hp_gain(fc: float, order: int = 2) -> GainFn:
    def g(f):
        r = np.where(f > 0, fc / np.maximum(f, 1e-9), 1e9)
        return 1.0 / np.sqrt(1.0 + r ** (2 * order))
    return g


def bp_gain(fc: float, q: float) -> GainFn:
    """Resonant two-pole band-pass magnitude (peak gain 1)."""
    def g(f):
        ff = np.maximum(f, 1e-6)
        return 1.0 / np.sqrt(1.0 + q * q * (ff / fc - fc / ff) ** 2)
    return g


def peak_gain(fc: float, q: float, gain_db: float) -> GainFn:
    """Peaking EQ: adds a resonance of gain_db at fc."""
    bp = bp_gain(fc, q)
    lin = 10 ** (gain_db / 20) - 1
    return lambda f: 1.0 + lin * bp(f)


def lowpass(x, fc, order=2, circular=False):
    return fft_filter(x, lp_gain(fc, order), circular)


def highpass(x, fc, order=2, circular=False):
    return fft_filter(x, hp_gain(fc, order), circular)


def bandpass(x, fc, q, circular=False):
    return fft_filter(x, bp_gain(fc, q), circular)


def band(x, lo, hi, order=2, circular=False):
    """Band between lo and hi (high-pass at lo, low-pass at hi)."""
    lp = lp_gain(hi, order)
    hp = hp_gain(lo, order)
    return fft_filter(x, lambda f: lp(f) * hp(f), circular)


def eq(x, gains: Sequence[GainFn], circular=False):
    """Apply several gain curves at once."""
    def g(f):
        out = np.ones_like(f)
        for fn in gains:
            out = out * fn(f)
        return out
    return fft_filter(x, g, circular)


# ---------------------------------------------------------------------------
# Time-varying (STFT) filter
# ---------------------------------------------------------------------------

def stft_filter(x: np.ndarray, gain: Callable[[np.ndarray, np.ndarray], np.ndarray],
                win: int = 1024, hop: int = 256, circular: bool = False) -> np.ndarray:
    """Filter whose magnitude response varies over time.

    gain(freqs[None, :], times[:, None]) -> array (frames, bins). Weighted
    overlap-add with Hann analysis and synthesis windows. circular=True wraps
    the buffer so loops stay seamless (the gain must then be periodic in time).
    """
    n = len(x)
    if n == 0:
        return x.copy()
    window = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(win) / win)
    if circular:
        reps = int(math.ceil(win / n)) + 1
        tiled = np.tile(x, 2 * reps + 1)
        pad = reps * n
        xp = tiled
    else:
        pad = win
        xp = np.concatenate([np.zeros(win), x, np.zeros(win + hop)])
    count = 1 + (len(xp) - win) // hop
    idx = np.arange(win)[None, :] + hop * np.arange(count)[:, None]
    frames = xp[idx] * window
    spec = np.fft.rfft(frames, axis=1)
    freqs = np.fft.rfftfreq(win, 1 / SR)
    times = (np.arange(count) * hop + win / 2 - pad) / SR
    if circular:
        times = np.mod(times, n / SR)
    g = gain(freqs[None, :], times[:, None])
    out_frames = np.fft.irfft(spec * g, win, axis=1) * window
    out = np.zeros(len(xp))
    norm = np.zeros(len(xp))
    w2 = window ** 2
    for i in range(count):
        s = i * hop
        out[s:s + win] += out_frames[i]
        norm[s:s + win] += w2
    out = out / np.maximum(norm, 1e-6)
    return out[pad:pad + n]


def sweep_bp(x: np.ndarray, centre: Callable[[np.ndarray], np.ndarray], q: float,
             win: int = 1024, hop: int = 256, circular: bool = False) -> np.ndarray:
    """Band-pass whose centre frequency follows centre(t)."""
    def g(f, t):
        fc = np.maximum(centre(t), 20.0)
        ff = np.maximum(f, 1e-6)
        return 1.0 / np.sqrt(1.0 + q * q * (ff / fc - fc / ff) ** 2)
    return stft_filter(x, g, win, hop, circular)


def sweep_lp(x: np.ndarray, cutoff: Callable[[np.ndarray], np.ndarray], order: int = 2,
             win: int = 1024, hop: int = 256, circular: bool = False) -> np.ndarray:
    """Low-pass whose cutoff follows cutoff(t)."""
    def g(f, t):
        fc = np.maximum(cutoff(t), 20.0)
        return 1.0 / np.sqrt(1.0 + (f / fc) ** (2 * order))
    return stft_filter(x, g, win, hop, circular)


def curve(points: Sequence[tuple[float, float]], kind: str = "exp") -> Callable[[np.ndarray], np.ndarray]:
    """Turns (time, value) points into a function of time for sweep filters."""
    times = np.array([p[0] for p in points])
    values = np.array([p[1] for p in points])
    if kind == "exp":
        logs = np.log(values)
        return lambda t: np.exp(np.interp(t, times, logs))
    return lambda t: np.interp(t, times, values)


# ---------------------------------------------------------------------------
# Convolution and reverb
# ---------------------------------------------------------------------------

def convolve(x: np.ndarray, h: np.ndarray, circular: bool = False) -> np.ndarray:
    """FFT convolution. Returns len(x) samples (tail truncated) when circular,
    otherwise len(x) + len(h) - 1 samples."""
    if circular:
        n = len(x)
        hh = np.zeros(n)
        # Fold a long impulse response onto the loop period.
        for start in range(0, len(h), n):
            seg = h[start:start + n]
            hh[:len(seg)] += seg
        return np.fft.irfft(np.fft.rfft(x) * np.fft.rfft(hh), n)
    size = 1 << int(math.ceil(math.log2(len(x) + len(h))))
    y = np.fft.irfft(np.fft.rfft(x, size) * np.fft.rfft(h, size), size)
    return y[:len(x) + len(h) - 1]


def reverb_ir(rng: np.random.Generator, t60: float, bright: float = 6000.0, dark: float = 900.0,
              early: Sequence[tuple[float, float]] = (), predelay: float = 0.012,
              length: float | None = None) -> np.ndarray:
    """Synthetic impulse response: early reflection taps plus a diffuse tail
    whose high frequencies decay faster (cutoff glides from bright to dark)."""
    dur = length if length is not None else t60 * 1.1
    n = ns(dur)
    t = tvec(n)
    tail = rng.standard_normal(n) * 10 ** (-3 * t / t60)
    tail *= smoothstep(t / max(predelay * 3, 1e-3))
    tail[: ns(predelay)] = 0.0
    tail = sweep_lp(tail, lambda tt: bright * (dark / bright) ** np.clip(tt / t60, 0, 1), order=1)
    ir = tail / (np.sqrt(np.sum(tail ** 2)) or 1.0)
    for delay, gain in early:
        i = ns(delay)
        if i < n:
            tap = np.zeros(n)
            tap[i] = gain
            ir += lowpass(tap, bright * 0.7, 1)
    return ir


def reverb(x: np.ndarray, ir: np.ndarray, wet: float, dry: float = 1.0, circular: bool = False) -> np.ndarray:
    """Mixes x with its convolution by ir. Non-circular output keeps len(x);
    make sure x has room for the tail."""
    w = convolve(x, ir, circular)[: len(x)]
    return dry * x + wet * w


# ---------------------------------------------------------------------------
# Synthesis building blocks
# ---------------------------------------------------------------------------

def modal(n: int, freqs: Sequence[float], taus: Sequence[float], amps: Sequence[float],
          rng: np.random.Generator, start: float = 0.0, attack: float = 0.0005) -> np.ndarray:
    """Bank of exponentially decaying sinusoids (struck metal, plates, beams)."""
    out = np.zeros(n)
    s = ns(start)
    if s >= n:
        return out
    m = n - s
    t = tvec(m)
    env_a = smoothstep(t / max(attack, 1e-5))
    acc = np.zeros(m)
    for f, tau, a in zip(freqs, taus, amps):
        if f >= 0.45 * SR or a == 0:
            continue
        # Only compute where the mode is still audible (-80 dB).
        length = min(m, ns(tau * 9.2) + 1)
        tt = t[:length]
        acc[:length] += a * np.exp(-tt / tau) * np.sin(2 * np.pi * f * tt + rng.uniform(0, 2 * np.pi))
    out[s:] = acc * env_a
    return out


def metal_modes(rng: np.random.Generator, base: float, count: int, decay: float,
                brightness: float = 0.7, spread: float = 0.9, damping: float = 0.55):
    """Inharmonic mode set for a struck steel part.

    Mode k sits near base * k^spread (stiff-plate-like stretching) with a
    little random detune; higher modes decay faster and are quieter unless
    brightness is high.
    """
    freqs, taus, amps = [], [], []
    for k in range(1, count + 1):
        f = base * (k ** spread) * (1 + rng.uniform(-0.035, 0.035)) * (1 + 0.6 * (k > 1) * rng.uniform(0, 0.25))
        freqs.append(f)
        taus.append(decay * (base / f) ** damping * rng.uniform(0.75, 1.2))
        amps.append(rng.uniform(0.45, 1.0) * (1.0 / k) ** (1.25 - brightness))
    return freqs, taus, amps


def metal_hit(n: int, rng: np.random.Generator, base: float, count: int = 24, decay: float = 0.3,
              brightness: float = 0.7, start: float = 0.0, click: float = 0.35, spread: float = 0.9) -> np.ndarray:
    """Struck metal: modal ring plus a short broadband contact click."""
    f, tau, a = metal_modes(rng, base, count, decay, brightness, spread)
    ring = modal(n, f, tau, a, rng, start)
    ring /= np.max(np.abs(ring)) or 1.0
    if click > 0:
        ring += click * noise_burst(n, rng, start, 0.0004, 0.004, 1500, 12000)
    return ring


def noise_burst(n: int, rng: np.random.Generator, start: float, attack: float, tau: float,
                lo: float = 20.0, hi: float = 18000.0, exponent: float = 0.0) -> np.ndarray:
    """Filtered noise with an attack/decay envelope, starting at `start`."""
    out = np.zeros(n)
    s = ns(start)
    if s >= n:
        return out
    m = min(n - s, ns(attack + tau * 9.0) + 64)
    src = white(m, rng) if exponent == 0 else colored(m, rng, exponent)
    src = band(src, lo, hi)
    src = src / (np.max(np.abs(src)) or 1.0)
    out[s:s + m] = src * ar(m, attack, tau)
    return out


def place(out: np.ndarray, grain: np.ndarray, start_sample: int, gain: float = 1.0, circular: bool = False):
    """Adds `grain` into `out` at a sample offset (wraps when circular)."""
    n = len(out)
    g = len(grain)
    if circular:
        idx = (start_sample + np.arange(g)) % n
        np.add.at(out, idx, grain * gain)
        return
    if start_sample >= n or start_sample + g <= 0:
        return
    a = max(0, start_sample)
    b = min(n, start_sample + g)
    out[a:b] += grain[a - start_sample:b - start_sample] * gain


def impulses(n: int, rng: np.random.Generator, rate, amp_sigma: float = 0.8) -> np.ndarray:
    """Poisson impulse train with (time-varying) rate in events/second and
    log-normal amplitudes (a few loud pops among many quiet ticks)."""
    r = as_array(rate, n)
    hits = rng.random(n) < (r / SR)
    out = np.zeros(n)
    count = int(hits.sum())
    if count:
        out[hits] = rng.lognormal(0.0, amp_sigma, count) * rng.choice([-1.0, 1.0], count)
    return out


def crackle(n: int, rng: np.random.Generator, rate, lo: float = 2000.0, hi: float = 12000.0,
            grain_tau: float = 0.0012, circular: bool = False) -> np.ndarray:
    """Granular crackle: sparse impulses through a short decaying noise grain."""
    imp = impulses(n, rng, rate)
    k = ns(grain_tau * 7) + 8
    kernel = white(k, rng) * np.exp(-tvec(k) / grain_tau)
    y = convolve(imp, kernel, circular)[:n]
    y = band(y, lo, hi, circular=circular)
    return y / (np.max(np.abs(y)) or 1.0)


def grains(n: int, rng: np.random.Generator, times: Iterable[float], make: Callable[[int], np.ndarray],
           gains: Iterable[float] | None = None, circular: bool = False) -> np.ndarray:
    """Overlap-adds grains returned by make(i) at the given times."""
    out = np.zeros(n)
    times = list(times)
    gains = list(gains) if gains is not None else [1.0] * len(times)
    for i, (t0, g) in enumerate(zip(times, gains)):
        place(out, make(i), ns(t0), g, circular)
    return out


def poisson_times(rng: np.random.Generator, start: float, end: float, rate_fn: Callable[[float], float],
                  max_rate: float) -> list[float]:
    """Event times of an inhomogeneous Poisson process (thinning)."""
    out = []
    t = start
    while True:
        t += rng.exponential(1.0 / max_rate)
        if t >= end:
            return out
        if rng.random() < rate_fn(t) / max_rate:
            out.append(t)


def stick_slip(n: int, rng: np.random.Generator, rate, jitter: float = 0.25) -> np.ndarray:
    """Impulse train for creaks: one impulse per period of a varying rate,
    with timing and amplitude jitter (stick-slip friction)."""
    r = as_array(rate, n)
    out = np.zeros(n)
    if n == 0:
        return out
    cum = np.cumsum(r) / SR
    k = 1
    while k <= cum[-1]:
        idx = int(np.searchsorted(cum, k + rng.uniform(-jitter, jitter) * 0.5))
        if 0 <= idx < n:
            out[idx] += rng.uniform(0.4, 1.0)
        k += 1
    return out


# ---------------------------------------------------------------------------
# Dynamics / mastering
# ---------------------------------------------------------------------------

def saturate(x: np.ndarray, drive: float) -> np.ndarray:
    """tanh soft clipper, output gain-compensated for small signals."""
    if drive <= 0:
        return x
    return np.tanh(x * drive) / np.tanh(drive)


def norm(x: np.ndarray, peak: float = 1.0) -> np.ndarray:
    m = np.max(np.abs(x)) if len(x) else 0.0
    return x * (peak / m) if m > 0 else x


def fade(x: np.ndarray, fade_in: float = 0.0, fade_out: float = 0.0) -> np.ndarray:
    y = x.copy()
    n = len(y)
    a = min(n, ns(fade_in))
    if a > 0:
        y[:a] *= 0.5 - 0.5 * np.cos(np.pi * np.arange(a) / a)
    b = min(n, ns(fade_out))
    if b > 0:
        y[n - b:] *= 0.5 + 0.5 * np.cos(np.pi * np.arange(b) / b)
    return y


def db(x: float) -> float:
    return 20 * math.log10(max(x, 1e-12))


def undb(d: float) -> float:
    return 10 ** (d / 20)


def mix(n: int, *layers: tuple[np.ndarray, float]) -> np.ndarray:
    """Sums (signal, gain_db) layers into n samples (signals are cut / padded)."""
    out = np.zeros(n)
    for sig, gain in layers:
        m = min(n, len(sig))
        out[:m] += sig[:m] * undb(gain)
    return out


def crossfade_loop(x: np.ndarray, loop_samples: int, xfade_samples: int) -> np.ndarray:
    """Turns a buffer longer than one loop into a seamless loop.

    The material that would follow the loop end (x[L:L+X]) is faded out over
    the loop start while the start fades in (equal power), so sample L-1
    flows into sample 0 exactly as it flowed into sample L.
    """
    if len(x) < loop_samples + xfade_samples:
        raise ValueError("buffer too short for the crossfade")
    out = x[:loop_samples].copy()
    k = np.arange(xfade_samples) / xfade_samples
    w_in = np.sin(0.5 * np.pi * k)
    w_out = np.cos(0.5 * np.pi * k)
    out[:xfade_samples] = x[:xfade_samples] * w_in + x[loop_samples:loop_samples + xfade_samples] * w_out
    return out
