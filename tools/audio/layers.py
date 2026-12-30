"""Reusable sound layers for the walker library.

Each function builds one physically-motivated component (an engine firing
pulse, an actuator motor, hydraulic flow, a struck steel part, a creak ...)
from the primitives in dsp.py. generate.py combines them into the final
sounds. All randomness comes from the Generator passed in.
"""

from __future__ import annotations

import numpy as np

from dsp import (SR, additive, ar, as_array, band, bandpass, brown, colored, convolve, crackle, crossfade_loop, curve,
                 decay, env_points, eq, highpass, hp_gain, loop_freq, lowpass, lp_gain, metal_hit,
                 metal_modes, modal, noise_burst, norm, ns, peak_gain, phase, pink, place, reverb_ir,
                 saturate, sine, stick_slip, sweep_bp, sweep_lp, thump, tvec, undb, white, window_env)

# ---------------------------------------------------------------------------
# Small mechanical events
# ---------------------------------------------------------------------------


def clunk(n: int, rng: np.random.Generator, start: float, weight: float = 1.0, pitch: float = 1.0,
          metal: float = 0.6) -> np.ndarray:
    """Heavy mechanical end-stop: low knock, short steel ring and a contact click."""
    knock = thump(n, 150 * pitch, 72 * pitch, 0.014, 0.045 * weight, start)
    ring = metal_hit(n, rng, 360 * pitch, 16, 0.09 * weight, 0.5, start, click=0.4)
    tap = noise_burst(n, rng, start, 0.0004, 0.009, 250, 5000)
    return knock + metal * 0.55 * ring + 0.45 * tap


def tick(n: int, rng: np.random.Generator, start: float, freq: float = 3400.0, tau: float = 0.004,
         gain: float = 1.0) -> np.ndarray:
    """Small latch, relay or ratchet tick."""
    ring = metal_hit(n, rng, freq, 6, tau * 3, 0.85, start, click=0.0)
    snap = noise_burst(n, rng, start, 0.0002, tau * 0.6, 1800, 15000)
    return gain * (0.55 * ring + snap)


def hiss(n: int, rng: np.random.Generator, start: float, attack: float, tau: float, centre_from: float,
         centre_to: float, glide: float, q: float = 1.1, air: float = 0.35, hold: float = 0.0) -> np.ndarray:
    """Pneumatic / hydraulic release: band-passed noise whose centre glides
    down as pressure falls, plus a little broadband air."""
    src = white(n, rng)
    centre = curve([(start, centre_from), (start + max(glide, 1e-3), centre_to)], "exp")
    body = sweep_bp(src, centre, q, win=512, hop=128)
    body = norm(body) + air * norm(highpass(src, 5500))
    return norm(body) * ar(n, attack, tau, start, hold)


def creak(n: int, rng: np.random.Generator, start: float, dur: float, rate_from: float, rate_to: float,
          base: float = 260.0, damping: float = 0.05) -> np.ndarray:
    """Stick-slip friction creak of loaded steel joints."""
    rate = env_points(n, [(start, rate_from), (start + dur, rate_to)], "exp")
    imp = stick_slip(n, rng, rate) * window_env(n, start, start + dur, min(0.08, dur / 3), min(0.15, dur / 3))
    f, tau, a = metal_modes(rng, base, 14, damping, 0.55, spread=1.05)
    kernel = modal(ns(0.4), f, tau, a, rng)
    y = convolve(imp, kernel)[:n]
    return norm(band(y, 120, 6000))


def grind(n: int, rng: np.random.Generator, rate) -> np.ndarray:
    """Metal-on-metal grinding: dense stick-slip impacts through short noisy
    steel grains, over a band of scraping noise."""
    imp = stick_slip(n, rng, rate, 0.45)
    m = ns(0.03)
    kern = band(white(m, rng), 600, 5200) * np.exp(-tvec(m) / 0.004)
    f, tau, a = metal_modes(rng, 780, 8, 0.02, 0.6)
    kern = norm(kern) + 0.6 * norm(modal(m, f, tau, a, rng))
    hits = convolve(imp, kern)[:n]
    scrape = norm(band(white(n, rng), 900, 4200)) * np.clip(as_array(rate, n) / 70.0, 0, 1)
    return norm(norm(hits) + 0.35 * scrape)


def debris(n: int, rng: np.random.Generator, start: float, end: float, count: int, lo: float = 1200.0,
           hi: float = 6000.0, metallic: float = 0.3, falloff: float = 1.6) -> np.ndarray:
    """Small fragments landing: clicks and pings with decreasing density and level."""
    out = np.zeros(n)
    for i in range(count):
        u = rng.random() ** falloff
        t0 = start + (end - start) * u
        g = (1 - u) ** 1.2 * rng.uniform(0.3, 1.0)
        m = ns(0.08)
        if rng.random() < metallic:
            f, tau, a = metal_modes(rng, rng.uniform(lo, hi), 5, 0.012, 0.8)
            grain = modal(m, f, tau, a, rng)
        else:
            grain = band(white(m, rng), lo, hi) * np.exp(-tvec(m) / rng.uniform(0.0015, 0.005))
        place(out, norm(grain), ns(t0), g)
    return out


def bubbles(n: int, rng: np.random.Generator, times, f_lo: float, f_hi: float) -> np.ndarray:
    """Water bubbles: short sines whose pitch rises as they decay (Minnaert-like)."""
    out = np.zeros(n)
    for t0 in times:
        f0 = np.exp(rng.uniform(np.log(f_lo), np.log(f_hi)))
        tau = rng.uniform(3.0, 9.0) / f0 + 0.004
        m = ns(tau * 7)
        t = tvec(m)
        f = f0 * (1 + rng.uniform(0.15, 0.6) * t / (tau * 7))
        grain = np.sin(phase(f, m)) * np.exp(-t / tau) * np.minimum(1, t / 0.0008)
        place(out, grain, ns(t0), rng.uniform(0.2, 1.0))
    return out


# ---------------------------------------------------------------------------
# Motors and hydraulics
# ---------------------------------------------------------------------------


def servo(n: int, rng: np.random.Generator, freq, gear_ratio: int = 8, circular: bool = False,
          brush: float = 0.12) -> np.ndarray:
    """Electric actuator motor: harmonic whine, gear-mesh tone with sidebands
    and commutator brush noise, inside a resonant housing."""
    f = as_array(freq, n)
    ph = phase(f, n)
    parts = [(1, 1.0), (2, 0.55), (3, 0.32), (4, 0.42), (5, 0.14), (6, 0.2), (8, 0.09), (10, 0.05)]
    tone = additive(f, n, parts)
    gear = additive(f * gear_ratio, n, [(1, 1.0), (2, 0.28)]) * (0.62 + 0.38 * np.sin(ph))
    hiss_src = band(white(n, rng), 2400, 7500, circular=circular)
    hiss_src = norm(hiss_src) * (0.45 + 0.55 * np.abs(np.sin(0.5 * ph)))
    out = 0.6 * norm(tone) + 0.26 * norm(gear) + brush * hiss_src
    return norm(eq(out, [peak_gain(950, 2.0, 6), peak_gain(2500, 3.0, 4), lp_gain(9000, 2)], circular))


def hydraulic_flow(n: int, rng: np.random.Generator, centre, q: float = 1.6, ripple_hz: float = 38.0,
                   circular: bool = False) -> np.ndarray:
    """Fluid forced through an actuator valve: resonant flow noise with pump
    ripple, a little high hiss and low gurgle. centre is a function of time."""
    src = white(n, rng)
    flow = norm(sweep_bp(src, centre, q, win=1024, hop=256, circular=circular))
    hiss_part = norm(band(white(n, rng), 3500, 12000, circular=circular))
    gurgle = norm(lowpass(white(n, rng), 450, 2, circular=circular))
    t = tvec(n)
    ripple = 0.78 + 0.22 * np.sin(2 * np.pi * ripple_hz * t)
    return norm((flow + 0.22 * hiss_part + 0.35 * gurgle) * ripple)


# ---------------------------------------------------------------------------
# Engine
# ---------------------------------------------------------------------------

ACCENT = (1.0, 0.74, 0.9, 0.68)  # four-pulse firing pattern gives the engine its lope


def engine_pulse(rng: np.random.Generator, load: float, cough: float = 0.0) -> np.ndarray:
    """One combustion / power-cell discharge pulse: a short low knock with a
    filtered exhaust puff. `cough` adds the ragged excess of a cold start."""
    m = ns(0.16)
    t = tvec(m)
    f1 = 46.0 + 12.0 * load
    tau = 0.032 - 0.008 * load
    body = (np.sin(2 * np.pi * f1 * t) + 0.55 * np.sin(2 * np.pi * 2.03 * f1 * t + 0.6)
            + (0.18 + 0.35 * load) * np.sin(2 * np.pi * 3.1 * f1 * t + 1.3)) * ar(m, 0.0025, tau)
    puff = band(white(m, rng), 50, 450 + 1700 * load + 1500 * cough)
    puff = norm(puff) * ar(m, 0.0012, 0.011 + 0.004 * load + 0.03 * cough)
    return body + (0.35 + 0.4 * load + 0.8 * cough) * puff


def engine_layers(rng: np.random.Generator, n: int, times, amps, whine_freq, load: float,
                  circular: bool, coughs=None) -> dict[str, np.ndarray]:
    """Unmixed engine layers (each peak-normalised) for pulses at `times`.

    pulses  : the firing knocks
    rumble  : low structural rumble, lightly modulated by the pulses
    intake  : turbo / intake air, strongly modulated by the pulses
    whine   : generator turbine whine following whine_freq
    clatter : valve-train / actuator ticks between pulses
    """
    variants = [engine_pulse(rng, load) for _ in range(8)]
    pulses = np.zeros(n)
    trig = np.zeros(n)
    for i, (t0, a) in enumerate(zip(times, amps)):
        cough = coughs[i] if coughs is not None else 0.0
        grain = engine_pulse(rng, load, cough) if cough > 0 else variants[int(rng.integers(0, 8))]
        s = ns(t0)
        place(pulses, grain, s, a, circular)
        if circular:
            trig[s % n] += a
        elif s < n:
            trig[s] += a
    kern = np.exp(-tvec(ns(0.08)) / 0.02)
    penv = convolve(trig, kern, circular)[:n]
    penv = penv / (np.max(penv) or 1.0)

    rumble = norm(lowpass(brown(n, rng), 160, 2, circular)) * (0.7 + 0.3 * penv)
    intake = norm(band(pink(n, rng), 650, 3000 + 2600 * load, circular=circular)) * (0.3 + 0.7 * penv)

    wf = as_array(whine_freq, n)
    whine = additive(wf, n, [(1, 1.0), (2, 0.3 + 0.3 * load), (3, 0.1 + 0.2 * load), (5, 0.05 + 0.08 * load)])

    tick_variants = [metal_hit(ns(0.04), rng, rng.uniform(2600, 4300), 6, 0.006, 0.9, click=0.5) for _ in range(6)]
    clatter = np.zeros(n)
    tlist = list(times)
    for i, t0 in enumerate(tlist):
        nxt = tlist[i + 1] if i + 1 < len(tlist) else t0 + (t0 - tlist[i - 1] if i > 0 else 0.05)
        mid = t0 + 0.5 * (nxt - t0) if nxt > t0 else t0 + 0.02
        place(clatter, tick_variants[int(rng.integers(0, 6))], ns(mid), rng.uniform(0.3, 1.0), circular)

    return {
        "pulses": norm(pulses),
        "rumble": norm(rumble),
        "intake": norm(intake),
        "whine": norm(whine),
        "clatter": norm(clatter),
    }


def loop_drift(rng: np.random.Generator, seconds: float, smooth_hz: float = 1.5, xfade: float = 0.5) -> np.ndarray:
    """Slow random fluctuation (-1..1) for a loop of `seconds`.

    The drift is an ordinary, non-periodic random process generated a little
    longer than the loop and made seamless with an equal-power seam crossfade
    (dsp.crossfade_loop), so the loop does not sound mechanically identical
    on every pass of its periodic layers.
    """
    n = ns(seconds)
    x = ns(xfade)
    raw = lowpass(white(n + x + ns(1.0), rng), smooth_hz, 2)[ns(0.5):]
    raw = raw / (np.max(np.abs(raw)) or 1.0)
    return crossfade_loop(raw, n, x)


def engine_mix(layers: dict[str, np.ndarray], load: float, circular: bool,
               envs: dict[str, np.ndarray] | None = None) -> np.ndarray:
    """Mixes engine layers through the housing resonances and a soft clipper."""
    gains = {
        "pulses": 0.0,
        "rumble": -9.0,
        "intake": -17.0 + 5.0 * load,
        "whine": -19.0 + 4.0 * load,
        "clatter": -25.0 + 3.0 * load,
    }
    n = len(layers["pulses"])
    out = np.zeros(n)
    for key, sig in layers.items():
        g = undb(gains[key])
        if envs and key in envs:
            out += sig * envs[key] * g
        else:
            out += sig * g
    out = eq(out, [peak_gain(118, 1.4, 5), peak_gain(340, 2.0, 3), lp_gain(6500, 1)], circular)
    return saturate(out / 1.6, 1.3 + 1.5 * load)


def pulse_times_from_rate(rate: np.ndarray, start: float, stop: float, rng: np.random.Generator,
                          jitter: float = 0.0012) -> list[float]:
    """Times at which an engine running at `rate` (pulses/s, per sample) fires
    between start and stop seconds."""
    n = len(rate)
    s, e = ns(start), min(n, ns(stop))
    cum = np.cumsum(rate[s:e]) / SR
    idx = np.nonzero(np.diff(np.floor(cum)))[0]
    return [(s + i) / SR + rng.normal(0, jitter) for i in idx]


def engine_loop(rng: np.random.Generator, seconds: float, pulse_rate: float, whine: float,
                load: float) -> np.ndarray:
    """A seamless engine loop. Every periodic component completes an integer
    number of cycles in the loop and all filtering is circular."""
    n = ns(seconds)
    rate = loop_freq(pulse_rate, seconds)
    count = int(round(rate * seconds))
    period = seconds / count
    times = [(k * period + rng.normal(0, 0.0012)) % seconds for k in range(count)]
    amps = [ACCENT[k % 4] * (1 + rng.normal(0, 0.05)) for k in range(count)]
    wf = loop_freq(whine, seconds)
    lfo = loop_freq(0.5, seconds)
    t = tvec(n)
    whine_f = wf * (1 + 0.0035 * np.sin(2 * np.pi * lfo * t))
    layers = engine_layers(rng, n, times, amps, whine_f, load, circular=True)
    drift = loop_drift(rng, seconds)
    envs = {"intake": 1.0 + 0.18 * drift, "whine": 1.0 - 0.12 * drift, "rumble": 1.0 + 0.08 * drift}
    return engine_mix(layers, load, circular=True, envs=envs)


# ---------------------------------------------------------------------------
# Energy / electrical
# ---------------------------------------------------------------------------


def arc_buzz(n: int, rng: np.random.Generator, start: float, dur: float, mains: float = 100.0) -> np.ndarray:
    """Electrical arc: noise chopped at a mains-like rate with crackle."""
    t = tvec(n)
    chop = np.abs(np.sin(np.pi * mains * t)) ** 6
    src = norm(band(white(n, rng), 800, 9000)) * (0.35 + 0.65 * chop)
    cr = crackle(n, rng, 3000.0, 2500, 12000)
    return (0.7 * src + 0.5 * cr) * window_env(n, start, start + dur, 0.004, min(0.1, dur / 2))


def outdoor_ir(rng: np.random.Generator, t60: float = 0.9, bright: float = 4500.0) -> np.ndarray:
    """Open-air response: a few ground / structure reflections and a soft tail."""
    return reverb_ir(rng, t60, bright, 700, early=[(0.043, 0.55), (0.071, 0.4), (0.118, 0.3), (0.183, 0.2)],
                     predelay=0.025)


def small_room_ir(rng: np.random.Generator) -> np.ndarray:
    """Cockpit: tiny, bright, quickly damped."""
    return reverb_ir(rng, 0.16, 9000, 2500, early=[(0.004, 0.5), (0.0065, 0.35), (0.009, 0.25)], predelay=0.002)


def explosion(n: int, rng: np.random.Generator, size: float) -> np.ndarray:
    """Detonation: crack, pitch-dropping boom, roaring body with closing
    low-pass, secondary pops, burning crackle and falling debris."""
    t = tvec(n)
    crack = noise_burst(n, rng, 0.0, 0.0002, 0.004 + 0.002 * size, 600, 16000)
    boom = thump(n, 70 - 18 * size, 26 + 6 * (1 - size), 0.08 + 0.08 * size, 0.35 + 0.6 * size)
    boom2 = thump(n, 120, 48, 0.04, 0.18 + 0.25 * size)
    body_src = 0.6 * brown(n, rng) + 0.4 * pink(n, rng)
    cut = curve([(0.0, 7000.0), (0.08, 3500.0), (0.6 + size, 500.0), (2.5 + 2 * size, 180.0)], "exp")
    body = norm(sweep_lp(body_src, cut, order=2))
    body_env = ar(n, 0.004, 0.25 + 0.35 * size) * 0.75 + ar(n, 0.02, 0.9 + 1.2 * size) * 0.25
    body = body * body_env
    pops = np.zeros(n)
    for k in range(int(2 + 3 * size)):
        t0 = rng.uniform(0.25, 0.6 + 1.2 * size)
        g = rng.uniform(0.25, 0.6)
        pops += g * (thump(n, 110, 50, 0.03, 0.12, t0) + 0.6 * noise_burst(n, rng, t0, 0.001, 0.05, 80, 3000, 1.0))
    burn = crackle(n, rng, env_points(n, [(0.05, 900), (1.0 + size, 300), (2.5 + 2 * size, 20)], "exp"), 900, 7000,
                   0.002) * ar(n, 0.02, 0.8 + 1.5 * size, 0.05)
    deb = debris(n, rng, 0.35, 1.5 + 2.2 * size, int(18 + 30 * size), 600, 5500, metallic=0.55)
    out = (0.9 * crack + 1.0 * boom + 0.55 * boom2 + 0.85 * body + 0.5 * pops + 0.22 * burn + 0.35 * deb)
    out = saturate(out / 1.5, 2.2 + 1.2 * size)
    ir = reverb_ir(rng, 1.6 + 1.4 * size, 2500, 400, early=[(0.06, 0.5), (0.13, 0.35), (0.24, 0.25)], predelay=0.03)
    wet = convolve(out, ir)[:n]
    return out + undb(-9) * norm(wet) * np.max(np.abs(out))
