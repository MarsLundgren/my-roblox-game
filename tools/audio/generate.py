#!/usr/bin/env python3
"""Synthesises the walker simulator's complete, original sound library.

Every sound is built from scratch with numpy (oscillators, filtered noise,
envelopes, FM, modal synthesis, granular crackle and synthetic reverb), so
the library contains no recorded or third-party material. The output is
deterministic: each sound has a fixed seed derived from its name, and the
Ogg encoder runs in bit-exact mode, so re-running the script reproduces
byte-identical files (upload.py relies on this to upload only changes).

Usage:
    python3 tools/audio/generate.py                # build every sound
    python3 tools/audio/generate.py ShieldUp Ui*   # build a subset (fnmatch patterns)
    python3 tools/audio/generate.py --list         # list names and descriptions

Requirements: Python 3.9+, numpy, and ffmpeg with libvorbis on PATH.
Output: assets/audio/<Name>.ogg (44.1 kHz mono Ogg Vorbis) and
assets/audio/manifest.json (durations, loop flags, levels, hashes).

Timing-sensitive sounds read src/shared/Config.luau (engine startup and
shutdown stages, deploy / stow time, jump preparation) so the audio stays
synchronised with the simulation when those values change.
"""

from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import re
import shutil
import subprocess
import sys
import zlib
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

import layers as L  # noqa: E402
from dsp import (SR, additive, ar, band, bandpass, brown, convolve, crackle, crossfade_loop, curve, db,  # noqa: E402
                 decay, env_points, eq, fade, fm, highpass, hp_gain, impulses, loop_freq, lowpass, lp_gain,
                 metal_hit, metal_modes, modal, noise_burst, norm, ns, peak_gain, phase, pink, place,
                 poisson_times, reverb_ir, saturate, saw, sine, smoothstep, square, sweep_bp, sweep_lp, thump,
                 triangle, tvec, undb, white, window_env)

ROOT = Path(__file__).resolve().parents[2]
OUT_DIR = ROOT / "assets" / "audio"
CONFIG_PATH = ROOT / "src" / "shared" / "Config.luau"
MANIFEST_PATH = OUT_DIR / "manifest.json"

MASTER_PEAK_DB = -1.6  # pre-encode peak target
MAX_DECODED_PEAK_DB = -1.0  # hard ceiling after Vorbis decoding (checked and corrected)
SEED_SALT = 0x57A1C3


# ---------------------------------------------------------------------------
# Config.luau timings
# ---------------------------------------------------------------------------

@dataclass
class Timings:
    startup: dict[str, float]
    shutdown: dict[str, float]
    deploy_time: float
    stow_time: float
    jump_prep: float
    landing_time: float


def read_timings() -> Timings:
    text = CONFIG_PATH.read_text(encoding="utf-8")

    def stages(key: str) -> dict[str, float]:
        m = re.search(key + r"\s*=\s*\{(.*?)\n\t\},", text, re.S)
        if not m:
            raise SystemExit(f"generate.py: could not find {key} in {CONFIG_PATH}")
        items = re.findall(r'Key\s*=\s*"(\w+)"\s*,\s*At\s*=\s*([0-9.]+)', m.group(1))
        if not items:
            raise SystemExit(f"generate.py: {key} has no stages")
        return {k: float(v) for k, v in items}

    def number(block: str, key: str) -> float:
        m = re.search(r"Config\." + block + r"\s*=\s*\{(.*?)\n\}", text, re.S)
        if not m:
            raise SystemExit(f"generate.py: Config.{block} not found")
        v = re.search(r"\b" + key + r"\s*=\s*([0-9.]+)", m.group(1))
        if not v:
            raise SystemExit(f"generate.py: Config.{block}.{key} not found")
        return float(v.group(1))

    return Timings(
        startup=stages("StartupStages"),
        shutdown=stages("ShutdownStages"),
        deploy_time=number("Deployment", "DeployTime"),
        stow_time=number("Deployment", "StowTime"),
        jump_prep=number("Jump", "PrepTime"),
        landing_time=number("Jump", "LandingTime"),
    )


TIMINGS: Timings  # set in main()

# Engine crossfade constants shared with src/shared/Audio/AudioMix.luau:
# the startup file fades its engine layers out over the last XFADE seconds
# before the walker becomes OPERATIONAL while the idle loop fades in; the
# shutdown file fades its engine layers in over SHUTDOWN_XFADE seconds while
# the loops fade out.
STARTUP_XFADE = 0.9
SHUTDOWN_XFADE = 0.35
STAGE_TAIL = 0.2  # EngineModel: a sequence finishes 0.2 s after its last stage

# Engine loop parameters. The run loop's firing rate is chosen so that the
# idle loop pitched up and the run loop pitched down meet in the middle of
# the load crossfade (see AudioMix.EngineMix).
IDLE_RATE, IDLE_WHINE, IDLE_LOAD = 22.0, 740.0, 0.15
RUN_RATE, RUN_WHINE, RUN_LOAD = 27.5, 1010.0, 0.85


# ---------------------------------------------------------------------------
# Registry
# ---------------------------------------------------------------------------

@dataclass
class Spec:
    name: str
    group: str
    description: str
    loop: float  # loop length in seconds, 0 for one-shots
    build: Callable[[np.random.Generator], np.ndarray]


SOUNDS: dict[str, Spec] = {}


def sound(name: str, group: str, description: str, loop: float = 0.0):
    def deco(fn):
        if name in SOUNDS:
            raise ValueError(f"duplicate sound {name}")
        SOUNDS[name] = Spec(name, group, description, loop, fn)
        return fn
    return deco


def outdoor(x: np.ndarray, rng: np.random.Generator, wet_db: float = -14.0, t60: float = 0.9) -> np.ndarray:
    """Adds a short open-air reflection tail (x must leave room for it)."""
    ir = L.outdoor_ir(rng, t60)
    wet = convolve(x, ir)[: len(x)]
    return x + undb(wet_db) * norm(wet) * np.max(np.abs(x))


def cockpit(x: np.ndarray, rng: np.random.Generator, wet_db: float = -16.0) -> np.ndarray:
    ir = L.small_room_ir(rng)
    wet = convolve(x, ir)[: len(x)]
    return x + undb(wet_db) * norm(wet) * np.max(np.abs(x))


def tone(n: int, start: float, dur: float, freq, partials=((1, 1.0),), attack: float = 0.003,
         release: float = 0.012) -> np.ndarray:
    """A gated tone (beeps, alarms, UI)."""
    out = np.zeros(n)
    s = ns(start)
    m = min(n - s, ns(dur))
    if m <= 0:
        return out
    f = freq if np.isscalar(freq) else np.asarray(freq)[s:s + m]
    out[s:s + m] = additive(f, m, partials) * window_env(m, 0, m / SR, attack, release)
    return out


# ===========================================================================
# ENGINE
# ===========================================================================

@sound("EngineIdleLoop", "Engine",
       "Idling power plant: a loping four-pulse firing knock over a turbine-generator whine, "
       "structural rumble, intake air and valve-train ticks. Seamless 4 s loop.", loop=4.0)
def engine_idle(rng):
    return L.engine_loop(rng, 4.0, IDLE_RATE, IDLE_WHINE, IDLE_LOAD)


@sound("EngineRunLoop", "Engine",
       "The same power plant under load: faster, brighter firing, louder intake roar and a higher, "
       "harder turbine whine. Crossfaded with the idle loop by engine load. Seamless 4 s loop.", loop=4.0)
def engine_run(rng):
    return L.engine_loop(rng, 4.0, RUN_RATE, RUN_WHINE, RUN_LOAD)


@sound("EngineStartup", "Engine",
       "Full startup sequence timed to Config.Engine.StartupStages: master relay, capacitor charge, "
       "electrical bus contactor and transformer hum, starter motor and turbine spin-up, first "
       "ragged ignitions settling into idle, actuator pressurisation and clunks, pilot lock latch. "
       "The engine layers hand over to the idle loop at the end.")
def engine_startup(rng):
    st = TIMINGS.startup
    done = max(st.values()) + STAGE_TAIL  # PowerState becomes OPERATIONAL here
    total = done + 0.55
    n = ns(total)
    t = tvec(n)
    xf_start = done - STARTUP_XFADE
    # Hand-over envelope: cos fade over the crossfade window (loop gets the sin).
    handover = np.clip((t - xf_start) / STARTUP_XFADE, 0, 1)
    engine_out = np.cos(0.5 * np.pi * handover)

    # --- Activate: master relay and a switch click
    a = st.get("Activate", 0.0)
    out = 0.9 * L.clunk(n, rng, a + 0.01, weight=0.8, pitch=1.15) + 0.4 * L.tick(n, rng, a, 4200)

    # --- Screens: capacitor charge whine (displays are voiced by DisplayBoot in the cockpit)
    s_scr = st.get("Screens", 0.5)
    whine_cap = env_points(n, [(a + 0.05, 1500), (s_scr + 0.05, 5200)], "exp")
    cap = sine(whine_cap, n) * window_env(n, a + 0.05, s_scr + 0.08, 0.15, 0.03) * 0.12
    out += cap + 0.35 * L.tick(n, rng, s_scr + 0.06, 5200, 0.003)

    # --- Electrical: contactor clack, arc snap and the bus transformer hum
    s_el = st.get("Electrical", 1.3)
    out += 0.8 * L.clunk(n, rng, s_el, weight=0.6, pitch=1.45) + 0.25 * L.arc_buzz(n, rng, s_el, 0.05)
    hum = additive(120.0, n, [(1, 1.0), (2, 0.55), (3, 0.38), (4, 0.22), (5, 0.16), (7, 0.08), (9, 0.05)])
    hum = saturate(hum, 1.6) * window_env(n, s_el, done - 0.2, 0.3, 1.2) * 0.075

    # --- PowerUp: starter motor grind and turbine spin-up
    s_pw = st.get("PowerUp", 2.1)
    s_au = st.get("Audio", 2.9)
    starter_f = env_points(n, [(s_pw, 22.0), (s_au + 0.2, 92.0)], "exp")
    starter = L.servo(n, rng, starter_f, gear_ratio=9, brush=0.3) * window_env(n, s_pw, s_au + 0.4, 0.08, 0.12)
    out += 0.28 * starter + 0.7 * L.clunk(n, rng, s_au + 0.4, weight=0.6, pitch=1.2)  # starter disengages
    whine_f = np.where(t < s_pw, 60.0, IDLE_WHINE - (IDLE_WHINE - 60.0) * np.exp(-(t - s_pw) / 0.95))
    whine_env = smoothstep((t - s_pw) / 1.4) * (0.6 + 0.4 * smoothstep((t - s_au) / 1.5))

    # --- Audio: ignition. Ragged coughs accelerate into the idle firing rhythm.
    s_mech = st.get("Mechanical", 4.0)
    rate = env_points(n, [(s_au, 3.0), (s_au + 0.5, 5.5), (s_mech, 13.0), (s_mech + 0.9, IDLE_RATE)], "exp")
    times = L.pulse_times_from_rate(rate, s_au + 0.02, total, rng, jitter=0.004)
    amps, coughs, kept = [], [], []
    for i, t0 in enumerate(times):
        if i < 7 and rng.random() < 0.25:
            continue  # misfire
        warm = min(1.0, (t0 - s_au) / (s_mech + 0.9 - s_au))
        kept.append(t0)
        amps.append(ACC(i) * (1.25 - 0.25 * warm) * (1 + rng.normal(0, 0.08 * (1 - warm) + 0.04)))
        coughs.append(max(0.0, 0.9 * (1 - warm) - 0.1))
    layers = L.engine_layers(rng, n, kept, amps, whine_f, IDLE_LOAD, circular=False, coughs=coughs)
    build = smoothstep((t - s_au) / 1.6)
    envs = {
        "pulses": engine_out,
        "rumble": build * engine_out,
        "intake": build * engine_out,
        "whine": whine_env * engine_out,
        "clatter": smoothstep((t - s_mech) / 1.0) * engine_out,
    }
    engine = L.engine_mix(layers, IDLE_LOAD, circular=False, envs=envs)

    # --- Mechanical: hydraulic pressurisation, actuator servos and clunks
    press = L.hydraulic_flow(n, rng, curve([(s_mech, 900), (s_mech + 0.8, 2600)]), q=1.4)
    press *= window_env(n, s_mech, s_mech + 0.95, 0.25, 0.25) * 0.32
    serv = L.servo(n, rng, env_points(n, [(s_mech, 150), (s_mech + 0.9, 265)], "exp")) * window_env(
        n, s_mech + 0.02, s_mech + 0.95, 0.1, 0.2) * 0.22
    mech = (L.clunk(n, rng, s_mech + 0.12, weight=1.1, pitch=0.85) * 0.75
            + L.clunk(n, rng, s_mech + 0.47, weight=1.0, pitch=0.8) * 0.7)

    # --- Operational and pilot lock
    s_op = st.get("Operational", 5.4)
    s_lock = st.get("PilotLock", 5.8)
    fin = (0.45 * L.clunk(n, rng, s_op, weight=0.5, pitch=1.3) + 0.5 * L.tick(n, rng, s_lock, 3000, 0.006)
           + 0.4 * L.clunk(n, rng, s_lock + 0.03, weight=0.4, pitch=1.6)
           + 0.12 * L.hiss(n, rng, s_lock + 0.05, 0.01, 0.09, 4200, 2600, 0.2))

    out = out + hum + press + serv + mech + fin + 0.95 * engine
    return outdoor(out, rng, -16)


def ACC(i: int) -> float:
    return L.ACCENT[i % 4]


@sound("EngineShutdown", "Engine",
       "Shutdown sequence timed to Config.Engine.ShutdownStages: input cut-off relay, engine "
       "winding down with slowing, faltering pulses and a falling turbine, actuators settling "
       "with a pressure release, displays and bus powering down, standby relay, pilot lock release "
       "and the first cooling ticks.")
def engine_shutdown(rng):
    st = TIMINGS.shutdown
    done = max(st.values()) + STAGE_TAIL
    total = done + 0.5
    n = ns(total)
    t = tvec(n)
    s_wd = st.get("WindDown", 0.4)
    s_set = st.get("Settle", 1.8)
    s_doff = st.get("DisplaysOff", 3.0)
    s_sb = st.get("Standby", 3.6)
    s_rel = st.get("PilotRelease", 3.9)

    engine_in = np.sin(0.5 * np.pi * np.clip(t / SHUTDOWN_XFADE, 0, 1))
    stop = s_set + 0.6
    rate = np.where(t < s_wd, IDLE_RATE, 2.5 + (IDLE_RATE - 2.5) * np.exp(-(t - s_wd) / 0.55))
    times = [x for x in L.pulse_times_from_rate(rate, 0.0, stop, rng, 0.002)]
    amps, coughs = [], []
    for i, t0 in enumerate(times):
        fall = np.clip((t0 - s_wd) / (stop - s_wd), 0, 1)
        amps.append(ACC(i) * (1 - 0.75 * fall) * (1 + rng.normal(0, 0.04 + 0.12 * fall)))
        coughs.append(0.35 * fall if rng.random() < 0.3 * fall else 0.0)
    whine_f = np.where(t < s_wd, IDLE_WHINE, 85 + (IDLE_WHINE - 85) * np.exp(-(t - s_wd) / 0.9))
    layers = L.engine_layers(rng, n, times, amps, whine_f, IDLE_LOAD, circular=False, coughs=coughs)
    level = np.clip(1 - (t - s_wd) / (stop + 0.3 - s_wd), 0, 1) ** 1.3
    envs = {
        "pulses": engine_in,
        "rumble": engine_in * level,
        "intake": engine_in * level,
        "whine": engine_in * np.clip(1 - (t - s_wd) / (s_doff + 0.4 - s_wd), 0, 1) ** 1.6,
        "clatter": engine_in * level,
    }
    engine = L.engine_mix(layers, IDLE_LOAD, circular=False, envs=envs)

    out = 0.55 * L.tick(n, rng, 0.0, 3800) + 0.5 * L.clunk(n, rng, 0.01, 0.5, 1.5)
    # Actuators settle: pressure release and the legs taking the weight.
    out += 0.4 * L.hiss(n, rng, s_set, 0.02, 0.32, 3200, 1100, 0.7)
    out += 0.85 * L.clunk(n, rng, s_set + 0.15, weight=1.3, pitch=0.78)
    out += 0.7 * L.clunk(n, rng, s_set + 0.5, weight=1.2, pitch=0.72)
    out += 0.25 * L.creak(n, rng, s_set + 0.05, 0.6, 14, 5, 240)
    # Bus hum, falling in pitch when the displays power down.
    hum_f = np.where(t < s_doff, 120.0, 120.0 * np.exp(-(t - s_doff) / 0.6))
    hum = additive(hum_f, n, [(1, 1.0), (2, 0.55), (3, 0.38), (4, 0.22), (5, 0.16), (7, 0.08)])
    hum = saturate(hum, 1.6) * np.clip(engine_in * 1.2, 0, 1) * np.clip(1 - (t - s_doff) / 0.6, 0, 1) * 0.07
    blip = sine(env_points(n, [(s_doff, 950), (s_doff + 0.22, 160)], "exp"), n) * ar(n, 0.003, 0.07, s_doff) * 0.12
    out += hum + blip
    out += 0.6 * L.clunk(n, rng, s_sb, weight=0.5, pitch=1.4)
    out += 0.5 * L.tick(n, rng, s_rel, 2600, 0.006) + 0.12 * L.hiss(n, rng, s_rel + 0.02, 0.01, 0.1, 3800, 2000, 0.15)
    out += 0.05 * L.debris(n, rng, s_rel + 0.15, total - 0.05, 4, 2500, 6000, metallic=1.0, falloff=1.0)
    out += 0.95 * engine
    return outdoor(out, rng, -16)


@sound("EngineFailure", "Engine",
       "Catastrophic engine failure: a hard internal bang, misfiring and backfiring pulses grinding "
       "to a stall, a collapsing turbine whine and metal-on-metal scraping.")
def engine_failure(rng):
    total = 3.4
    n = ns(total)
    t = tvec(n)
    bang = L.explosion(n, rng, 0.0) * ar(n, 0.0005, 0.25) * 0.8
    rate = 3 + (IDLE_RATE - 3) * np.exp(-t / 0.5)
    times = [x for x in L.pulse_times_from_rate(rate, 0.05, 1.9, rng, 0.006) if rng.random() > 0.3]
    amps = [ACC(i) * rng.uniform(0.4, 1.4) for i in range(len(times))]
    coughs = [rng.uniform(0.3, 1.0) if rng.random() < 0.4 else 0.0 for _ in times]
    whine_f = 70 + (IDLE_WHINE - 70) * np.exp(-t / 0.45) * (1 + 0.04 * np.sin(2 * np.pi * 7 * t))
    layers = L.engine_layers(rng, n, times, amps, whine_f, 0.6, circular=False, coughs=coughs)
    fadeout = np.clip(1 - t / 2.2, 0, 1) ** 1.5
    engine = L.engine_mix(layers, 0.6, circular=False, envs={k: fadeout for k in layers})
    grind = L.grind(n, rng, env_points(n, [(0.1, 70), (1.6, 18), (2.4, 6)], "exp"))
    grind *= window_env(n, 0.08, 2.5, 0.05, 0.6)
    out = bang + 0.9 * engine + 0.35 * grind + 0.5 * L.clunk(n, rng, 2.35, 1.4, 0.7)
    out += 0.3 * L.hiss(n, rng, 2.4, 0.02, 0.35, 2600, 900, 0.6)
    return outdoor(out, rng, -13, 1.1)


@sound("EmergencyShutdown", "Engine",
       "Emergency auto-shutdown at critical temperature: breaker slam with an arc snap, engine cut "
       "dead, turbine whine plunging, coolant purge and a final lockout relay.")
def emergency_shutdown(rng):
    total = 3.2
    n = ns(total)
    t = tvec(n)
    out = 1.0 * L.clunk(n, rng, 0.0, weight=1.4, pitch=1.1) + 0.6 * L.arc_buzz(n, rng, 0.0, 0.28)
    times = [0.05, 0.13, 0.26]
    layers = L.engine_layers(rng, n, times, [1.0, 0.7, 0.45], IDLE_WHINE * np.exp(-t / 0.55) + 30, IDLE_LOAD,
                             circular=False, coughs=[0.6, 0.4, 0.8])
    envs = {"pulses": np.ones(n), "rumble": decay(n, 0.25), "intake": decay(n, 0.15),
            "whine": decay(n, 0.9), "clatter": decay(n, 0.2)}
    out += 0.85 * L.engine_mix(layers, IDLE_LOAD, circular=False, envs=envs)
    out += 0.45 * L.hiss(n, rng, 0.3, 0.05, 0.8, 5200, 1600, 1.6, q=0.8, air=0.5)
    out += 0.7 * L.clunk(n, rng, 2.5, weight=0.7, pitch=1.35) + 0.4 * L.tick(n, rng, 2.52, 3500)
    return outdoor(out, rng, -15)


@sound("EngineCooling", "Engine",
       "Hot engine cooling after shutdown: housing and exhaust metal ticking as it contracts, a "
       "fading vent sigh and a cooling fan spinning down.")
def engine_cooling(rng):
    total = 5.5
    n = ns(total)
    t = tvec(n)
    times = poisson_times(rng, 0.05, total - 0.2, lambda x: 7.0 * np.exp(-x / 1.8) + 0.6, 8.0)
    pings = np.zeros(n)
    for t0 in times:
        if rng.random() < 0.2:
            f, tau, a = metal_modes(rng, rng.uniform(700, 1300), 8, 0.03, 0.6)
        else:
            f, tau, a = metal_modes(rng, rng.uniform(2200, 5200), 5, 0.012, 0.85)
        g = modal(ns(0.15), f, tau, a, rng)
        place(pings, norm(g), ns(t0), rng.uniform(0.25, 1.0) * np.exp(-t0 / 4.0))
    vent = L.hiss(n, rng, 0.0, 0.08, 1.6, 2600, 1200, 2.5, q=0.9, air=0.25)
    fan = L.servo(n, rng, 40 + 140 * np.exp(-t / 1.1), gear_ratio=7, brush=0.05) * np.exp(-t / 1.4)
    out = 0.5 * pings + 0.3 * vent + 0.16 * fan
    return fade(out, 0.03, 0.4)


# ===========================================================================
# MOVEMENT
# ===========================================================================

@sound("ServoWhir", "Movement",
       "Leg actuator motors: harmonic motor whine with gear mesh, brush noise and a little hydraulic "
       "flow. Seamless 2 s loop; pitch and level follow leg speed.", loop=2.0)
def servo_whir(rng):
    seconds = 2.0
    n = ns(seconds)
    t = tvec(n)
    f0 = loop_freq(205.0, seconds)
    wob = loop_freq(1.5, seconds)
    f = f0 * (1 + 0.008 * np.sin(2 * np.pi * wob * t))
    motor = L.servo(n, rng, f, gear_ratio=8, circular=True)
    second = L.servo(n, rng, loop_freq(f0 * 1.52, seconds), gear_ratio=6, circular=True)
    flow = L.hydraulic_flow(n, rng, lambda tt: 1300 + 0 * tt, q=2.0, ripple_hz=loop_freq(36, seconds), circular=True)
    flutter = 0.85 + 0.15 * np.sin(2 * np.pi * loop_freq(3.0, seconds) * t) + 0.06 * L.loop_drift(rng, seconds, 4.0, 0.3)
    return (0.62 * motor + 0.28 * second + 0.2 * flow) * flutter


@sound("HydraulicHiss", "Movement",
       "Hydraulic valve opening: a valve tick, a pressurised hiss falling in pitch as pressure "
       "drops, fluid gurgle, and the valve closing.")
def hydraulic_hiss(rng):
    total = 1.25
    n = ns(total)
    out = 0.6 * L.tick(n, rng, 0.0, 3900)
    out += L.hiss(n, rng, 0.008, 0.02, 0.3, 3700, 1500, 0.75, q=1.3, hold=0.12)
    out += 0.18 * norm(lowpass(white(n, rng), 600)) * ar(n, 0.03, 0.25, 0.02)
    out += 0.35 * L.tick(n, rng, 0.82, 2800, 0.005)
    return fade(out, 0, 0.1)


def foot_core(n: int, rng, thud: float = 1.0, metal: float = 1.0, hyd: float = 1.0) -> np.ndarray:
    """The walker's own foot: the leg's weight arriving (low thump), the steel
    foot and ankle ringing briefly, the shock absorber sighing and a servo tick."""
    body = thump(n, 66, 36, 0.05, 0.17) + 0.5 * thump(n, 125, 72, 0.02, 0.06)
    leg = metal_hit(n, rng, 410, 18, 0.16, 0.55, start=0.004, click=0.15)
    absorber = L.hiss(n, rng, 0.035, 0.03, 0.12, 2600, 1400, 0.2, q=1.1)
    servo_tick = L.tick(n, rng, 0.12, 2900, 0.004)
    return thud * body + metal * 0.32 * leg + hyd * 0.11 * absorber + 0.06 * servo_tick


@sound("FootstepMetal", "Movement",
       "Heavy foot on steel deck: deep thump and a long, bright plate clang.")
def foot_metal(rng):
    n = ns(1.4)
    plate = metal_hit(n, rng, 172, 34, 0.55, 0.78, click=0.6, spread=0.95)
    plate2 = metal_hit(n, rng, 236, 22, 0.35, 0.7, start=0.002, click=0.0, spread=1.02)
    out = foot_core(n, rng, 1.0, 1.4) + 0.55 * plate + 0.3 * plate2
    out = eq(out, [lp_gain(9500, 2)])
    return outdoor(fade(out, 0, 0.15), rng, -15)


@sound("FootstepConcrete", "Movement",
       "Heavy foot on concrete or rock: hard crack, gritty scrape and a tight slap echo.")
def foot_concrete(rng):
    n = ns(1.15)
    crack = noise_burst(n, rng, 0.0, 0.0005, 0.018, 700, 7500)
    grit = crackle(n, rng, env_points(n, [(0.0, 5000), (0.12, 600), (0.25, 0)]), 1800, 8000, 0.0008)
    grit *= ar(n, 0.001, 0.05)
    scrape = norm(band(white(n, rng), 1200, 5000)) * ar(n, 0.01, 0.06, 0.02) * 0.4
    out = foot_core(n, rng, 1.1, 0.8) + 0.42 * crack + 0.3 * grit + 0.2 * scrape
    return outdoor(fade(out, 0, 0.12), rng, -12, 0.7)


@sound("FootstepDirt", "Movement",
       "Heavy foot on earth or mud: dull thud, crumbling crunch and loose clods settling.")
def foot_dirt(rng):
    n = ns(1.15)
    dull = noise_burst(n, rng, 0.0, 0.002, 0.06, 50, 700, 1.0)
    crunch = crackle(n, rng, env_points(n, [(0.0, 2600), (0.2, 300), (0.35, 0)]), 450, 3200, 0.002)
    crunch *= ar(n, 0.003, 0.09)
    clods = L.debris(n, rng, 0.08, 0.7, 16, 700, 3000, metallic=0.0, falloff=1.8)
    out = foot_core(n, rng, 1.15, 0.6) + 0.45 * dull + 0.3 * crunch + 0.18 * clods
    return outdoor(fade(out, 0, 0.12), rng, -16)


@sound("FootstepSand", "Movement",
       "Heavy foot sinking into sand: soft-edged thump and a dense shifting-grain hiss.")
def foot_sand(rng):
    n = ns(1.15)
    shh = norm(band(white(n, rng), 1700, 8500)) * ar(n, 0.014, 0.15)
    grains_ = crackle(n, rng, env_points(n, [(0.0, 7000), (0.3, 500), (0.45, 0)]), 2500, 9500, 0.0006)
    grains_ *= ar(n, 0.01, 0.14)
    slide = norm(band(white(n, rng), 500, 2500)) * ar(n, 0.04, 0.12, 0.05) * 0.5
    core = lowpass(foot_core(n, rng, 1.0, 0.45, 0.8), 2400)
    out = core + 0.3 * shh + 0.3 * grains_ + 0.16 * slide
    return outdoor(fade(out, 0.001, 0.12), rng, -18)


@sound("FootstepGrass", "Movement",
       "Heavy foot on grass: muffled thump, crushed-blade rustle and a few stem snaps.")
def foot_grass(rng):
    n = ns(1.1)
    rustle = crackle(n, rng, env_points(n, [(0.0, 3200), (0.25, 400), (0.4, 0)]), 1300, 7000, 0.003)
    rustle *= ar(n, 0.006, 0.12)
    swish = sweep_bp(white(n, rng), curve([(0.0, 5200), (0.2, 2300)]), 1.0) * ar(n, 0.01, 0.08)
    snaps = sum(L.tick(n, rng, rng.uniform(0.005, 0.09), rng.uniform(1800, 3200), 0.002, rng.uniform(0.3, 0.7))
                for _ in range(4))
    core = lowpass(foot_core(n, rng, 1.0, 0.5), 3500)
    out = core + 0.32 * rustle + 0.18 * norm(swish) + 0.25 * snaps
    return outdoor(fade(out, 0, 0.12), rng, -17)


@sound("FootstepWater", "Movement",
       "Heavy foot plunging into shallow water: muted thump, splash, bubbles and falling droplets.")
def foot_water(rng):
    n = ns(1.4)
    splash = sweep_bp(white(n, rng), curve([(0.0, 2600), (0.35, 850)]), 0.7) * ar(n, 0.004, 0.17)
    times = [0.01 + (rng.random() ** 2) * 0.65 for _ in range(80)]
    bub = L.bubbles(n, rng, times, 350, 2000)
    drops = np.zeros(n)
    for _ in range(14):
        t0 = rng.uniform(0.15, 1.1)
        m = ns(0.06)
        f = rng.uniform(1400, 4200) * (1 + 0.8 * tvec(m) / 0.06)
        place(drops, np.sin(phase(f, m)) * np.exp(-tvec(m) / 0.012), ns(t0), rng.uniform(0.2, 0.7) * (1.2 - t0))
    core = lowpass(foot_core(n, rng, 0.8, 0.25, 0.3), 1800)
    out = core + 0.5 * norm(splash) + 0.22 * norm(bub) + 0.12 * drops
    return outdoor(fade(out, 0.001, 0.15), rng, -18)


@sound("FootstepSnow", "Movement",
       "Heavy foot compressing snow: muffled thump and a squeaky, packed crunch.")
def foot_snow(rng):
    n = ns(1.1)
    crunch = crackle(n, rng, env_points(n, [(0.0, 5200), (0.18, 2500), (0.32, 0)]), 650, 4200, 0.0025)
    crunch = eq(crunch * ar(n, 0.012, 0.1), [peak_gain(1300, 6, 8), peak_gain(2600, 8, 6)])
    soft = norm(band(white(n, rng), 400, 2000)) * ar(n, 0.02, 0.09) * 0.4
    core = lowpass(foot_core(n, rng, 1.0, 0.3, 0.5), 1500)
    out = core + 0.4 * norm(crunch) + 0.2 * soft
    return outdoor(fade(out, 0.001, 0.12), rng, -18)


@sound("JumpCharge", "Movement",
       "Jump preparation (Config.Jump.PrepTime): hydraulic pump whine and pressure rising, an "
       "accelerating ratchet, the legs groaning under compression, then the valve locking.")
def jump_charge(rng):
    prep = TIMINGS.jump_prep
    total = prep + 0.35
    n = ns(total)
    t = tvec(n)
    pump = L.servo(n, rng, env_points(n, [(0.0, 120), (prep, 430)], "exp"), gear_ratio=6)
    pump *= smoothstep(t / (prep * 0.5)) * window_env(n, 0, prep + 0.05, 0.02, 0.04)
    press = L.hydraulic_flow(n, rng, curve([(0.0, 1100), (prep, 4200)]), q=1.8)
    press *= np.clip(t / prep, 0, 1) ** 1.5 * window_env(n, 0, prep + 0.08, 0.02, 0.05)
    ratchet = np.zeros(n)
    tt = 0.02
    interval = 0.06
    while tt < prep:
        ratchet += L.tick(n, rng, tt, rng.uniform(2300, 2700), 0.003, 0.6 + 0.4 * tt / prep)
        tt += interval
        interval = max(0.022, interval * 0.86)
    groan = L.creak(n, rng, 0.0, prep, 9, 26, 190, 0.07)
    lock = L.clunk(n, rng, prep, weight=0.6, pitch=1.25) + 0.6 * L.tick(n, rng, prep + 0.005, 3200)
    out = 0.35 * pump + 0.4 * press + 0.18 * ratchet + 0.2 * groan + 0.7 * lock
    return outdoor(fade(out, 0.002, 0.08), rng, -16)


@sound("JumpLaunch", "Movement",
       "Take-off: explosive hydraulic release, a deep push-off thump, steel legs snapping to full "
       "extension and the rush of air.")
def jump_launch(rng):
    n = ns(1.5)
    boom = thump(n, 78, 34, 0.06, 0.32)
    crack = noise_burst(n, rng, 0.0, 0.0004, 0.01, 400, 9000)
    burst = L.hiss(n, rng, 0.0, 0.004, 0.42, 5200, 1300, 0.6, q=0.7, air=0.6)
    extend = metal_hit(n, rng, 250, 22, 0.3, 0.6, start=0.06, click=0.4)
    extend2 = L.clunk(n, rng, 0.1, weight=1.2, pitch=0.9)
    whoosh = sweep_bp(pink(n, rng), curve([(0.05, 350), (0.45, 1300), (1.1, 700)]), 1.2)
    whoosh = norm(whoosh) * window_env(n, 0.05, 1.2, 0.15, 0.6)
    out = 1.0 * boom + 0.5 * crack + 0.6 * burst + 0.35 * extend + 0.5 * extend2 + 0.3 * whoosh
    out = saturate(out / 1.3, 1.8)
    return outdoor(fade(out, 0, 0.15), rng, -13)


@sound("LandingHeavy", "Movement",
       "Heavy landing: ground-shaking impact, both legs' struts crashing, shock absorbers venting, "
       "debris rattling and the frame creaking as it settles.")
def landing_heavy(rng):
    n = ns(2.0)
    boom = thump(n, 58, 27, 0.09, 0.5)
    crunch = noise_burst(n, rng, 0.0, 0.001, 0.12, 60, 2200, 1.0)
    strut_l = metal_hit(n, rng, 148, 26, 0.6, 0.6, click=0.5)
    strut_r = metal_hit(n, rng, 191, 26, 0.55, 0.6, start=0.024, click=0.5)
    vent = L.hiss(n, rng, 0.05, 0.02, 0.4, 3600, 1300, 0.6, q=0.9)
    rattle = L.debris(n, rng, 0.05, 1.1, 30, 900, 5000, metallic=0.4)
    groan = L.creak(n, rng, 0.38, 0.6, 22, 8, 210, 0.06)
    out = 1.0 * boom + 0.6 * crunch + 0.4 * strut_l + 0.35 * strut_r + 0.3 * vent + 0.2 * rattle + 0.15 * groan
    out = saturate(out / 1.4, 2.0)
    return outdoor(fade(out, 0, 0.2), rng, -12, 1.2)


@sound("CrouchHydraulic", "Movement",
       "Crouch / rise: hydraulic actuators driving the legs with pump ripple and motor whine, "
       "ending on a soft hydraulic end-stop.")
def crouch_hydraulic(rng):
    total = 1.45
    n = ns(total)
    flow = L.hydraulic_flow(n, rng, curve([(0.0, 1500), (1.0, 700)]), q=1.8, ripple_hz=34)
    flow *= window_env(n, 0.0, 1.05, 0.1, 0.12)
    motor = L.servo(n, rng, env_points(n, [(0.0, 165), (1.0, 112)], "exp")) * window_env(n, 0.02, 1.05, 0.12, 0.15)
    stop = L.clunk(n, rng, 1.02, weight=0.9, pitch=0.85) * 0.8
    release = L.hiss(n, rng, 1.05, 0.01, 0.12, 3000, 1800, 0.2) * 0.2
    out = 0.5 * flow + 0.3 * motor + stop + release + 0.4 * L.tick(n, rng, 0.0, 3300)
    return outdoor(fade(out, 0.002, 0.1), rng, -16)


@sound("DeployUnfold", "Movement",
       "Deployment (Config.Deployment.DeployTime): transport latches releasing, several actuators "
       "unfolding the legs and hull in stages with hydraulic pushes and creaks, final locking clunk.")
def deploy_unfold(rng):
    dt = TIMINGS.deploy_time
    k = dt / 4.2  # the timeline below was laid out for 4.2 s and scales with the config
    total = dt + 0.5
    n = ns(total)
    out = 0.7 * L.tick(n, rng, 0.05 * k, 3600) + 0.7 * L.tick(n, rng, 0.2 * k, 3300)
    out += 0.2 * L.hiss(n, rng, 0.22 * k, 0.01, 0.15, 4000, 2200, 0.2)
    out += 0.3 * L.servo(n, rng, env_points(n, [(0.3 * k, 140), (1.6 * k, 265)], "exp")) * window_env(
        n, 0.3 * k, 1.6 * k, 0.15, 0.15)
    out += 0.35 * L.hydraulic_flow(n, rng, curve([(0.5 * k, 900), (1.4 * k, 1700)])) * window_env(
        n, 0.5 * k, 1.45 * k, 0.15, 0.15)
    out += 0.7 * L.clunk(n, rng, 1.5 * k, 1.0, 0.9)
    out += 0.28 * L.servo(n, rng, env_points(n, [(1.6 * k, 215), (2.9 * k, 330)], "exp"), gear_ratio=7) * window_env(
        n, 1.6 * k, 2.9 * k, 0.15, 0.2)
    out += 0.22 * L.creak(n, rng, 1.8 * k, 0.6 * k, 12, 28, 230)
    out += 0.35 * L.hydraulic_flow(n, rng, curve([(2.2 * k, 800), (3.2 * k, 2000)])) * window_env(
        n, 2.2 * k, 3.2 * k, 0.15, 0.15)
    out += 0.75 * L.clunk(n, rng, 3.0 * k, 1.1, 0.85)
    out += 0.3 * L.servo(n, rng, env_points(n, [(3.2 * k, 180), (3.9 * k, 240)], "exp")) * window_env(
        n, 3.2 * k, 3.95 * k, 0.1, 0.1)
    lock = dt - 0.2
    out += 1.0 * L.clunk(n, rng, lock, 1.4, 0.75) + 0.7 * L.tick(n, rng, lock + 0.06, 3000, 0.006)
    out += 0.25 * L.hiss(n, rng, lock + 0.08, 0.01, 0.18, 3600, 1800, 0.3)
    return outdoor(fade(out, 0.002, 0.15), rng, -15)


@sound("StowFold", "Movement",
       "Storage (Config.Deployment.StowTime): latches unlocking, actuators folding the legs down with "
       "hydraulic release and creaks, transport locks engaging.")
def stow_fold(rng):
    st = TIMINGS.stow_time
    k = st / 3.2
    total = st + 0.5
    n = ns(total)
    out = 0.7 * L.tick(n, rng, 0.0, 3400) + 0.2 * L.hiss(n, rng, 0.02, 0.01, 0.15, 4200, 2400, 0.2)
    out += 0.3 * L.servo(n, rng, env_points(n, [(0.2 * k, 300), (1.4 * k, 150)], "exp")) * window_env(
        n, 0.2 * k, 1.4 * k, 0.15, 0.15)
    out += 0.35 * L.hydraulic_flow(n, rng, curve([(0.3 * k, 1900), (1.6 * k, 750)])) * window_env(
        n, 0.3 * k, 1.6 * k, 0.15, 0.2)
    out += 0.22 * L.creak(n, rng, 1.0 * k, 0.5 * k, 26, 10, 220)
    out += 0.7 * L.clunk(n, rng, 1.5 * k, 1.0, 0.85)
    out += 0.28 * L.servo(n, rng, env_points(n, [(1.6 * k, 260), (2.7 * k, 150)], "exp"), gear_ratio=7) * window_env(
        n, 1.6 * k, 2.75 * k, 0.15, 0.2)
    lock = st - 0.2
    out += 1.0 * L.clunk(n, rng, lock, 1.3, 0.8) + 0.7 * L.tick(n, rng, lock + 0.05, 3200, 0.006)
    out += 0.6 * L.tick(n, rng, lock + 0.17, 3500, 0.005)
    return outdoor(fade(out, 0.002, 0.15), rng, -15)


# ===========================================================================
# COMBAT
# ===========================================================================

@sound("BlasterFire", "Combat",
       "Hull cannon discharge: capacitor crack, a low FM plasma thump, electrical sizzle, the gun's "
       "recoil mechanism cycling and an open-air slap echo.")
def blaster_fire(rng):
    n = ns(1.0)
    t = tvec(n)
    crack = noise_burst(n, rng, 0.0, 0.0002, 0.0025, 1200, 16000)
    zf = env_points(n, [(0.0, 215), (0.09, 118)], "exp")
    plasma = fm(zf, n, 1.414, 6.0 * np.exp(-t / 0.03) + 0.4) * ar(n, 0.0008, 0.075)
    body = thump(n, 96, 46, 0.03, 0.095)
    flicker = crackle(n, rng, env_points(n, [(0.0, 2600), (0.3, 120)], "exp"), 2200, 9000, 0.0007)
    sizzle = (0.5 * norm(band(white(n, rng), 2600, 8000)) * (0.4 + 0.6 * np.abs(flicker)) + 0.5 * flicker)
    sizzle *= ar(n, 0.002, 0.1)
    mech = metal_hit(n, rng, 520, 14, 0.08, 0.6, start=0.024, click=0.3)
    cycle = L.tick(n, rng, 0.17, 3300, 0.004)
    out = 0.55 * crack + 0.9 * plasma + 0.8 * body + 0.35 * sizzle + 0.28 * mech + 0.12 * cycle
    out = saturate(out / 1.2, 2.0)
    return outdoor(fade(out, 0, 0.12), rng, -11, 0.9)


@sound("BoltImpactArmor", "Combat",
       "Bolt striking armour plate: hard metallic clang, plasma splash sizzle and a spray of sparks.")
def bolt_impact_armor(rng):
    n = ns(1.1)
    crack = noise_burst(n, rng, 0.0, 0.0002, 0.004, 900, 15000)
    clang = metal_hit(n, rng, 340, 26, 0.38, 0.8, click=0.5)
    sizzle = norm(band(white(n, rng), 2000, 8500)) * ar(n, 0.001, 0.09)
    sparks = crackle(n, rng, env_points(n, [(0.0, 2500), (0.6, 30)], "exp"), 3000, 11000, 0.0006)
    sparks *= ar(n, 0.002, 0.25)
    thud = thump(n, 125, 60, 0.02, 0.06)
    out = 0.5 * crack + 0.6 * clang + 0.3 * sizzle + 0.22 * sparks + 0.5 * thud
    out = saturate(out, 1.4)
    return outdoor(fade(out, 0, 0.12), rng, -15, 0.7)


@sound("BoltImpactWorld", "Combat",
       "Bolt striking ground or rock: sharp crack, heavy thud, a burst of dirt and scattering debris.")
def bolt_impact_world(rng):
    n = ns(1.2)
    crack = noise_burst(n, rng, 0.0, 0.0002, 0.005, 700, 14000)
    thud = thump(n, 85, 40, 0.035, 0.12)
    dirt = noise_burst(n, rng, 0.002, 0.002, 0.08, 80, 2600, 1.0)
    scatter = L.debris(n, rng, 0.04, 0.95, 28, 900, 4500, metallic=0.1, falloff=1.7)
    sizzle = norm(band(white(n, rng), 2500, 8000)) * ar(n, 0.001, 0.05)
    out = 0.6 * crack + 0.9 * thud + 0.6 * dirt + 0.28 * scatter + 0.18 * sizzle
    out = saturate(out / 1.2, 1.6)
    return outdoor(fade(out, 0, 0.12), rng, -12, 0.9)


@sound("ShieldHitZap", "Combat",
       "Energy barrier absorbing a hit: glassy inharmonic FM ring, shimmer, a crackling discharge "
       "and a soft pressure whump.")
def shield_hit_zap(rng):
    n = ns(0.85)
    t = tvec(n)
    ring = fm(env_points(n, [(0.0, 640), (0.25, 520)], "exp"), n, 2.76, 4.0 * np.exp(-t / 0.06) + 0.5)
    ring *= ar(n, 0.001, 0.2)
    shimmer = (np.sin(2 * np.pi * 1240 * t) + np.sin(2 * np.pi * 1263 * t) + 0.6 * np.sin(2 * np.pi * 1871 * t))
    shimmer *= ar(n, 0.002, 0.16) / 2.6
    crack = crackle(n, rng, env_points(n, [(0.0, 6000), (0.15, 200)], "exp"), 3000, 12000, 0.0005) * ar(n, 0.001, 0.07)
    whump = thump(n, 150, 70, 0.02, 0.07)
    whoosh = sweep_bp(white(n, rng), curve([(0.0, 2200), (0.25, 800)]), 1.5) * ar(n, 0.002, 0.08)
    out = 0.6 * ring + 0.35 * shimmer + 0.3 * crack + 0.45 * whump + 0.25 * norm(whoosh)
    return outdoor(fade(out, 0, 0.1), rng, -17, 0.6)


def energy_sweep(n: int, rng, ratio_points, cutoff_points, amp_env) -> np.ndarray:
    """Detuned saw stack through a moving low-pass (shield power changes)."""
    ratio = env_points(n, ratio_points, "exp")
    stack = np.zeros(n)
    for base, detune, g in ((110.0, 1.0, 1.0), (110.0, 1.0065, 0.8), (110.0, 0.9942, 0.8), (220.0, 1.003, 0.45)):
        stack += g * saw(base * detune * ratio, n, harmonics=48)
    swept = sweep_lp(stack, curve(cutoff_points), order=2)
    return norm(swept) * amp_env


@sound("ShieldUp", "Combat",
       "Shield activation: a low whump, a rising detuned energy swell opening up, shimmer and a "
       "clear bell-like lock-in tone when the barrier stabilises.")
def shield_up(rng):
    n = ns(1.7)
    t = tvec(n)
    swell = energy_sweep(n, rng, [(0.0, 1.0), (1.1, 1.55)], [(0.0, 280), (1.0, 5200), (1.6, 2600)],
                         window_env(n, 0.0, 1.7, 0.22, 0.55))
    shimmer = fm(1800 * (1 + 0.004 * np.sin(2 * np.pi * 6 * t)), n, 1.5, 0.8) * window_env(n, 0.45, 1.55, 0.45, 0.4)
    bell = fm(1320.0, n, 3.5, 2.5 * decay(n, 0.12, 1.08) + 0.2) * ar(n, 0.002, 0.32, 1.08)
    crack = crackle(n, rng, env_points(n, [(0.0, 50), (0.9, 900), (1.15, 30)]), 3000, 11000, 0.0005)
    whump = thump(n, 120, 55, 0.03, 0.1)
    out = 0.7 * swell + 0.12 * shimmer + 0.35 * bell + 0.12 * crack + 0.4 * whump
    return outdoor(fade(out, 0.002, 0.2), rng, -17)


@sound("ShieldDown", "Combat",
       "Shield deactivation: the energy swell falling and closing down to a soft fizzle and click.")
def shield_down(rng):
    n = ns(1.3)
    swell = energy_sweep(n, rng, [(0.0, 1.45), (0.95, 0.72)], [(0.0, 5000), (0.9, 260)],
                         window_env(n, 0.0, 1.0, 0.03, 0.45))
    fizz = crackle(n, rng, env_points(n, [(0.6, 1500), (1.1, 20)], "exp"), 2500, 10000, 0.0006) * ar(n, 0.05, 0.2, 0.6)
    out = 0.8 * swell + 0.18 * fizz + 0.35 * L.tick(n, rng, 0.95, 2400, 0.004)
    return outdoor(fade(out, 0.002, 0.15), rng, -17)


@sound("ShieldLoop", "Combat",
       "Active shield: a soft beating hum with a faint airy shimmer and the occasional crackle. "
       "Seamless 4 s loop; level follows shield energy.", loop=4.0)
def shield_loop(rng):
    seconds = 4.0
    n = ns(seconds)
    t = tvec(n)
    q = lambda f: loop_freq(f, seconds)  # noqa: E731
    hum = (np.sin(2 * np.pi * q(82.5) * t) + 0.8 * np.sin(2 * np.pi * q(83.0) * t)
           + 0.5 * np.sin(2 * np.pi * q(165.0) * t) + 0.45 * np.sin(2 * np.pi * q(165.75) * t)
           + 0.22 * np.sin(2 * np.pi * q(247.5) * t))
    hum *= 0.85 + 0.15 * np.sin(2 * np.pi * q(0.75) * t)
    air = norm(band(white(n, rng), 1800, 5200, circular=True)) * (0.6 + 0.4 * L.loop_drift(rng, seconds, 0.8, 0.8))
    warble = np.sin(phase(q(1320) * (1 + 0.002 * np.sin(2 * np.pi * q(5.0) * t)), n))
    crack = crackle(n, rng, 6.0, 3000, 11000, 0.0005, circular=True)
    return norm(hum) * 1.0 + 0.08 * air + 0.05 * warble + 0.07 * crack


@sound("ShieldDepleted", "Combat",
       "Shield collapse: the hum stuttering, an electrical pop and crackle burst, a falling "
       "power-down sweep and a fizzling tail.")
def shield_depleted(rng):
    n = ns(1.9)
    t = tvec(n)
    hum = np.sin(2 * np.pi * 82.5 * t) + 0.5 * np.sin(2 * np.pi * 165 * t) + 0.3 * np.sin(2 * np.pi * 247.5 * t)
    gate = np.zeros(n)
    tt = 0.0
    while tt < 0.8:
        on = rng.uniform(0.03, 0.09)
        gate += window_env(n, tt, tt + on, 0.004, 0.006)
        tt += on + rng.uniform(0.02, 0.07)
    stutter = hum * gate * np.clip(1.05 - t / 0.85, 0, 1)
    fall = fm(env_points(n, [(0.75, 420), (1.5, 70)], "exp"), n, 1.5, 2.0) * window_env(n, 0.75, 1.6, 0.01, 0.4)
    pop = noise_burst(n, rng, 0.85, 0.0003, 0.02, 200, 12000) + thump(n, 140, 60, 0.02, 0.08, 0.85)
    crack = crackle(n, rng, env_points(n, [(0.8, 5000), (1.7, 40)], "exp"), 2500, 11000, 0.0007) * ar(n, 0.002, 0.3, 0.85)
    out = 0.5 * stutter + 0.35 * fall + 0.7 * pop + 0.3 * crack
    return outdoor(fade(out, 0.002, 0.2), rng, -16)


@sound("WeaponOverheat", "Combat",
       "Gun overheat lockout: a two-pulse warning buzz, cooling vents blasting open with a long "
       "steam-like hiss, and barrel metal ticking as it cools.")
def weapon_overheat(rng):
    n = ns(2.7)
    buzz = sum(tone(n, s, 0.14, 330.0, [(k, 1 / k) for k in range(1, 26, 2)], 0.004, 0.02) for s in (0.0, 0.2))
    buzz = bandpass(buzz, 1200, 0.9)
    vent = L.hiss(n, rng, 0.26, 0.03, 0.75, 6200, 2600, 1.8, q=0.8, air=0.7, hold=0.15)
    vent = eq(vent, [peak_gain(5000, 2, 4)])
    times = poisson_times(rng, 0.7, 2.5, lambda x: 6.0, 6.0)
    ticks = sum(L.tick(n, rng, x, rng.uniform(2500, 5200), 0.003, rng.uniform(0.2, 0.6)) for x in times)
    sizzle = crackle(n, rng, 400.0, 3000, 10000, 0.0005) * ar(n, 0.05, 0.5, 0.3)
    out = 0.5 * norm(buzz) + 0.5 * vent + 0.15 * ticks + 0.08 * sizzle
    return cockpit(fade(out, 0.002, 0.2), rng)


@sound("WeaponJam", "Combat",
       "Weapon malfunction: the breech clunking against a jam, a grinding ratchet and a dull "
       "rejection buzz.")
def weapon_jam(rng):
    n = ns(0.85)
    clunk = L.clunk(n, rng, 0.0, 1.0, 1.0)
    rate = 45 * (1 + 0.2 * np.sin(2 * np.pi * 7 * tvec(n)))
    clicks = np.zeros(n)
    tt = 0.05
    while tt < 0.38:
        clicks += L.tick(n, rng, tt, rng.uniform(1500, 2600), 0.003, rng.uniform(0.4, 1.0))
        tt += 1 / 45 + rng.uniform(-0.004, 0.004)
    grind = norm(band(white(n, rng), 700, 3500)) * window_env(n, 0.05, 0.4, 0.02, 0.05)
    grind *= 0.6 + 0.4 * np.sin(2 * np.pi * rate * tvec(n))
    buzz = bandpass(tone(n, 0.43, 0.22, 150.0, [(k, 1 / k) for k in range(1, 40, 2)], 0.004, 0.03), 650, 0.8)
    out = 0.8 * clunk + 0.3 * clicks + 0.18 * grind + 0.5 * norm(buzz)
    return cockpit(fade(out, 0.001, 0.08), rng)


@sound("WeaponReady", "Combat",
       "Weapon back online: a rising capacitor charge, a breech latch click and a short ready tone.")
def weapon_ready(rng):
    n = ns(0.7)
    t = tvec(n)
    charge = triangle(env_points(n, [(0.0, 600), (0.34, 2400)], "exp"), n) * smoothstep(t / 0.34) * window_env(
        n, 0, 0.36, 0.02, 0.02)
    latch = L.tick(n, rng, 0.36, 2900, 0.005) + 0.5 * L.clunk(n, rng, 0.365, 0.3, 1.8)
    ready = tone(n, 0.4, 0.22, 1760.0, [(1, 1.0), (1.5, 0.35), (2, 0.2)], 0.004, 0.15)
    out = 0.35 * charge + 0.6 * latch + 0.35 * ready
    return cockpit(fade(out, 0.001, 0.08), rng)


@sound("LockAcquiring", "Combat",
       "Target acquisition: a steady radar-style tick pattern. Seamless 0.5 s loop; the controller "
       "raises its pitch and rate as the lock builds.", loop=0.5)
def lock_acquiring(rng):
    seconds = 0.5
    n = ns(seconds)
    f = loop_freq(1500, seconds)
    out = np.zeros(n)
    for i, g in enumerate((1.0, 0.6, 0.8, 0.6)):
        out += g * tone(n, i * 0.125, 0.032, f, [(1, 1.0), (2, 0.25), (3, 0.08)], 0.002, 0.012)
    return out


@sound("LockAchieved", "Combat",
       "Target locked: two quick rising chirps resolving into a steady high confirmation tone.")
def lock_achieved(rng):
    n = ns(0.85)
    t = tvec(n)
    out = tone(n, 0.0, 0.045, 1800.0, [(1, 1.0), (2, 0.2)], 0.002, 0.01)
    out += tone(n, 0.07, 0.045, 2400.0, [(1, 1.0), (2, 0.2)], 0.002, 0.01)
    steady_f = 2400.0 * (1 + 0.003 * np.sin(2 * np.pi * 9 * t))
    out += tone(n, 0.14, 0.4, steady_f, [(1, 1.0), (2, 0.15)], 0.004, 0.25) * 0.8
    return cockpit(fade(out, 0, 0.1), rng, -20)


@sound("LockLost", "Combat",
       "Target lock lost: a falling two-tone with a short burst of static.")
def lock_lost(rng):
    n = ns(0.6)
    out = triangle(1500.0, n) * window_env(n, 0.0, 0.12, 0.003, 0.02)
    out += triangle(900.0, n) * window_env(n, 0.14, 0.3, 0.003, 0.08)
    static = norm(band(white(n, rng), 1500, 7000)) * ar(n, 0.002, 0.05, 0.0) * 0.25
    return cockpit(fade(0.8 * out + static, 0, 0.1), rng, -20)


# ===========================================================================
# DAMAGE
# ===========================================================================

def alarm_wave(freq: float, n: int) -> np.ndarray:
    """Hard-edged but not piercing alarm timbre: odd harmonics through a formant."""
    raw = additive(freq, n, [(k, 1 / k) for k in range(1, 22, 2)])
    return eq(raw, [peak_gain(1400, 1.5, 6), lp_gain(5000, 2)], circular=True)


@sound("AlarmCritical", "Damage",
       "Critical damage alarm: an urgent alternating two-tone. Seamless 1 s loop (cockpit only).", loop=1.0)
def alarm_critical(rng):
    seconds = 1.0
    n = ns(seconds)
    hi, lo = alarm_wave(loop_freq(960, seconds), n), alarm_wave(loop_freq(720, seconds), n)
    gate_hi = np.zeros(n)
    gate_lo = np.zeros(n)
    for i in range(4):
        s = i * 0.25
        gate_hi += window_env(n, s, s + 0.11, 0.005, 0.01)
        gate_lo += window_env(n, s + 0.125, s + 0.235, 0.005, 0.01)
    return saturate(norm(hi * gate_hi + lo * gate_lo), 1.3)


@sound("AlarmWarning", "Damage",
       "Warning alarm (overheating): a calmer single tone repeating every 0.8 s. Seamless 1.6 s loop.", loop=1.6)
def alarm_warning(rng):
    seconds = 1.6
    n = ns(seconds)
    f = loop_freq(840, seconds)
    voice = additive(f, n, [(1, 1.0), (2, 0.3), (3, 0.12), (5, 0.04)])
    gate = window_env(n, 0.0, 0.24, 0.008, 0.06) + window_env(n, 0.8, 1.04, 0.008, 0.06)
    return voice * gate


@sound("SparksLoop", "Damage",
       "Damaged wiring arcing: irregular bursts of crackling sparks with brief arc buzz over a "
       "faint fizz. Seamless 3 s loop.", loop=3.0)
def sparks_loop(rng):
    seconds = 3.0
    n = ns(seconds)
    t = tvec(n)
    out = np.zeros(n)
    chop = np.abs(np.sin(np.pi * loop_freq(100, seconds) * t)) ** 6
    for _ in range(7):
        start = rng.uniform(0, seconds)
        dur = rng.uniform(0.05, 0.3)
        m = ns(dur + 0.05)
        burst = crackle(m, rng, 2500.0, 2500, 12000, 0.0006) * ar(m, 0.002, dur / 2.5)
        place(out, burst, ns(start), rng.uniform(0.4, 1.0), circular=True)
        if rng.random() < 0.5:
            m2 = ns(dur)
            idx = (ns(start) + np.arange(m2)) % n
            buzz = norm(band(white(m2, rng), 900, 7000)) * chop[idx] * window_env(m2, 0, dur, 0.004, 0.02)
            place(out, buzz * 0.4, ns(start), 1.0, circular=True)
    fizz = crackle(n, rng, 40.0, 4000, 12000, 0.0004, circular=True)
    return out + 0.12 * fizz * (1.0 + 0.5 * L.loop_drift(rng, seconds, 3.0, 0.3))


@sound("MetalStress", "Damage",
       "Damaged structure under load: a deep straining groan, stick-slip creaking of steel joints "
       "and a final sharp ping as something gives.")
def metal_stress(rng):
    n = ns(2.4)
    creak = L.creak(n, rng, 0.05, 1.75, 9, 30, 235, 0.08) * 0.4
    creak2 = L.creak(n, rng, 0.0, 1.8, 6, 12, 180, 0.11) * 0.25
    groan = sweep_bp(white(n, rng), curve([(0.0, 95), (1.0, 140), (1.8, 105)]), 8.0, win=2048, hop=512)
    groan = norm(groan) * window_env(n, 0.0, 1.9, 0.35, 0.4)
    ping = metal_hit(n, rng, 1250, 10, 0.35, 0.8, start=1.78, click=0.6)
    out = creak + creak2 + 0.45 * groan + 0.3 * ping
    return outdoor(fade(out, 0.01, 0.2), rng, -14)


@sound("ComponentFailure", "Damage",
       "A component failing: an electrical blow-out with a hard pop, crunching metal, an arc buzz "
       "and a shower of sparks.")
def component_failure(rng):
    n = ns(1.7)
    pop = noise_burst(n, rng, 0.0, 0.0002, 0.01, 300, 15000) + 0.9 * thump(n, 105, 48, 0.025, 0.12)
    arc = L.arc_buzz(n, rng, 0.005, 0.35)
    crunch = metal_hit(n, rng, 290, 20, 0.2, 0.55, start=0.02, click=0.4) + 0.6 * noise_burst(
        n, rng, 0.02, 0.002, 0.06, 150, 4000, 1.0)
    sparks = crackle(n, rng, env_points(n, [(0.03, 3500), (1.3, 20)], "exp"), 3000, 12000, 0.0006) * ar(n, 0.002, 0.4)
    out = 0.8 * pop + 0.4 * arc + 0.45 * crunch + 0.25 * sparks
    out = saturate(out / 1.1, 1.6)
    return outdoor(fade(out, 0, 0.2), rng, -14)


@sound("ExplosionLarge", "Damage",
       "Walker destruction: violent detonation with a ground-shaking boom, roaring fireball, "
       "secondary cook-offs, burning crackle, falling steel debris and a long rolling tail.")
def explosion_large(rng):
    n = ns(5.2)
    return fade(L.explosion(n, rng, 1.0), 0, 0.6)


@sound("ExplosionSmall", "Damage",
       "Target destruction: a sharp blast, a shorter fireball and scattering debris.")
def explosion_small(rng):
    n = ns(2.6)
    return fade(L.explosion(n, rng, 0.25), 0, 0.4)


# ===========================================================================
# COCKPIT / INTERFACE
# ===========================================================================

@sound("UiClick", "Cockpit", "Cockpit button press: a crisp tactile click with a short electronic blip.")
def ui_click(rng):
    n = ns(0.12)
    snap = noise_burst(n, rng, 0.0, 0.0002, 0.0012, 2000, 14000)
    blip = np.sin(2 * np.pi * 2400 * tvec(n)) * ar(n, 0.0005, 0.012)
    thock = thump(n, 220, 160, 0.01, 0.014)
    return cockpit(fade(0.5 * snap + 0.4 * blip + 0.5 * thock, 0, 0.03), rng)


@sound("UiHover", "Cockpit", "Cursor over a control: a very soft, short high tick.")
def ui_hover(rng):
    n = ns(0.09)
    t = tvec(n)
    blip = (np.sin(2 * np.pi * 3200 * t) + 0.25 * np.sin(2 * np.pi * 6400 * t)) * ar(n, 0.001, 0.01)
    return cockpit(fade(blip, 0, 0.02), rng)


@sound("UiDenied", "Cockpit", "Control unavailable: two short low buzzes.")
def ui_denied(rng):
    n = ns(0.32)
    voice = [(k, 1 / k) for k in range(1, 30, 2)]
    out = tone(n, 0.0, 0.07, 196.0, voice, 0.003, 0.012) + tone(n, 0.11, 0.07, 196.0, voice, 0.003, 0.012)
    return cockpit(fade(bandpass(out, 700, 0.8), 0, 0.05), rng)


@sound("UiConfirm", "Cockpit", "System confirmation: two rising clean tones with a light shimmer.")
def ui_confirm(rng):
    n = ns(0.5)
    a = fm(1046.5, n, 2.0, 0.6 * decay(n, 0.05)) * window_env(n, 0.0, 0.08, 0.003, 0.02)
    b = fm(1568.0, n, 2.0, 0.6 * decay(n, 0.05, 0.08)) * ar(n, 0.003, 0.14, 0.08)
    return cockpit(fade(0.7 * a + 0.8 * b, 0, 0.08), rng)


@sound("DisplayBoot", "Cockpit",
       "Cockpit displays powering on: an electrical thunk, a rising high whine, a burst of data "
       "chirps and a settling tone.")
def display_boot(rng):
    n = ns(1.5)
    thunk = thump(n, 110, 70, 0.02, 0.05) + 0.3 * noise_burst(n, rng, 0.0, 0.0003, 0.006, 500, 8000)
    whine = sine(env_points(n, [(0.02, 5800), (0.6, 11500)], "exp"), n) * window_env(n, 0.02, 0.7, 0.3, 0.12)
    chirps = np.zeros(n)
    for _ in range(14):
        s = rng.uniform(0.22, 0.88)
        chirps += tone(n, s, rng.uniform(0.018, 0.032), float(rng.choice([1320, 1760, 2093, 2637, 3136])),
                       [(1, 1.0), (2, 0.2)], 0.001, 0.006) * rng.uniform(0.3, 0.8)
    settle = tone(n, 0.95, 0.5, 1320.0, [(1, 1.0), (1.5, 0.4), (2, 0.15)], 0.004, 0.4)
    out = 0.45 * thunk + 0.06 * whine + 0.22 * chirps + 0.3 * settle
    return cockpit(fade(out, 0, 0.1), rng)


@sound("NotificationPing", "Cockpit", "Information notice: a soft two-note bell ping.")
def notification_ping(rng):
    n = ns(0.7)
    a = fm(1760.0, n, 1.4, 1.5 * decay(n, 0.08)) * ar(n, 0.002, 0.18)
    b = fm(2349.3, n, 1.4, 1.5 * decay(n, 0.08, 0.09)) * ar(n, 0.002, 0.22, 0.09)
    return cockpit(fade(0.6 * a + 0.6 * b, 0, 0.12), rng)


@sound("NotificationWarning", "Cockpit", "Warning notice: two firm mid-pitched alert tones.")
def notification_warning(rng):
    n = ns(0.6)
    voice = [(1, 1.0), (3, 0.18), (5, 0.06), (2, 0.12)]
    out = tone(n, 0.0, 0.13, 740.0, voice, 0.004, 0.03) + tone(n, 0.18, 0.13, 740.0, voice, 0.004, 0.05)
    return cockpit(fade(saturate(out, 1.4), 0, 0.1), rng)


@sound("SystemFailure", "Cockpit", "System failure notice: a descending three-tone error with static.")
def system_failure(rng):
    n = ns(0.9)
    voice = [(k, 1 / k) for k in range(1, 18, 2)]
    out = np.zeros(n)
    for i, f in enumerate((880.0, 660.0, 440.0)):
        out += tone(n, i * 0.16, 0.14, f, voice, 0.004, 0.03)
    out = bandpass(out, 1100, 0.7)
    static = norm(band(white(n, rng), 1200, 6000)) * ar(n, 0.003, 0.08, 0.48) * 0.25
    return cockpit(fade(norm(out) + static, 0, 0.1), rng)


@sound("ScanPulse", "Cockpit",
       "Area scan: a rising sensor chirp releasing a ping that echoes away into the distance.")
def scan_pulse(rng):
    n = ns(2.8)
    chirp = tone(n, 0.0, 0.26, env_points(n, [(0.0, 420), (0.26, 2400)], "exp"), [(1, 1.0), (2, 0.25)], 0.02, 0.01)
    ping = fm(2400.0, n, 1.5, 0.8 * decay(n, 0.1, 0.26)) * ar(n, 0.002, 0.28, 0.26)
    dry = 0.5 * chirp + 0.8 * ping
    echoes = np.zeros(n)
    for k, (d, g) in enumerate(((0.36, 0.45), (0.72, 0.28), (1.08, 0.17), (1.44, 0.1))):
        shifted = np.zeros(n)
        s = ns(d)
        shifted[s:] = dry[:n - s]
        echoes += g * lowpass(shifted, 5000 / (k + 1.5), 1)
    swell = norm(band(white(n, rng), 800, 3000)) * window_env(n, 0.0, 0.5, 0.2, 0.25) * 0.05
    return fade(dry + echoes + swell, 0, 0.3)


# ===========================================================================
# Mastering, encoding, manifest
# ===========================================================================

def seed_for(name: str) -> int:
    return zlib.crc32(name.encode("utf-8")) ^ SEED_SALT


def master(x: np.ndarray, loop: bool) -> np.ndarray:
    """DC / subsonic removal, click-free edges and peak normalisation."""
    x = np.nan_to_num(x.astype(np.float64))
    x = highpass(x, 28, order=2, circular=loop)
    if loop:
        x = x - np.mean(x)
    else:
        x = fade(x, 0.0008, 0.02)
        x = x - np.mean(x) * window_env(len(x), 0, len(x) / SR, 0.01, 0.05)
    return norm(x, undb(MASTER_PEAK_DB))


def encode(x: np.ndarray, path: Path) -> None:
    pcm = x.astype("<f4").tobytes()
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "f32le", "-ar", str(SR), "-ac", "1",
           "-i", "pipe:0", "-c:a", "libvorbis", "-q:a", "6", "-fflags", "+bitexact", "-flags:a", "+bitexact",
           "-map_metadata", "-1", str(path)]
    subprocess.run(cmd, input=pcm, check=True)


def decode(path: Path) -> np.ndarray:
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(path), "-f", "f32le", "-ac", "1",
           "-ar", str(SR), "pipe:1"]
    out = subprocess.run(cmd, capture_output=True, check=True).stdout
    return np.frombuffer(out, dtype="<f4").astype(np.float64)


def loudness(x: np.ndarray) -> tuple[float, float]:
    """(overall RMS dBFS, loudest 300 ms RMS dBFS)."""
    rms = db(float(np.sqrt(np.mean(x ** 2))))
    w = ns(0.3)
    if len(x) <= w:
        return rms, rms
    c = np.cumsum(np.concatenate([[0.0], x ** 2]))
    win = (c[w:] - c[:-w]) / w
    return rms, db(float(np.sqrt(np.max(win))))


def build_one(spec: Spec) -> dict:
    rng = np.random.default_rng(seed_for(spec.name))
    raw = spec.build(rng)
    loop = spec.loop > 0
    if loop and len(raw) != ns(spec.loop):
        raise RuntimeError(f"{spec.name}: loop buffer is {len(raw)} samples, expected {ns(spec.loop)}")
    x = master(raw, loop)
    path = OUT_DIR / f"{spec.name}.ogg"
    gain = 1.0
    for _ in range(6):
        encode(x * gain, path)
        peak = float(np.max(np.abs(decode(path))))
        if db(peak) <= MAX_DECODED_PEAK_DB:
            break
        gain *= undb(MAX_DECODED_PEAK_DB - 0.15) / peak
    else:
        raise RuntimeError(f"{spec.name}: could not bring the decoded peak under {MAX_DECODED_PEAK_DB} dBFS")
    decoded = decode(path)
    rms, loud = loudness(decoded)
    data = path.read_bytes()
    entry = {
        "file": f"assets/audio/{spec.name}.ogg",
        "group": spec.group,
        "description": spec.description,
        "loop": loop,
        "duration": round(len(x) / SR, 4),
        "peakDb": round(db(float(np.max(np.abs(decoded)))), 2),
        "rmsDb": round(rms, 2),
        "loudDb": round(loud, 2),
        "sha256": hashlib.sha256(data).hexdigest(),
        "bytes": len(data),
    }
    if spec.name == "EngineStartup":
        # Level of the engine just before the hand-over, for matching the idle loop's volume.
        done = max(TIMINGS.startup.values()) + STAGE_TAIL
        a, b = ns(done - STARTUP_XFADE - 0.6), ns(done - STARTUP_XFADE)
        entry["engineTailRmsDb"] = round(db(float(np.sqrt(np.mean(decoded[a:b] ** 2)))), 2)
    if spec.name == "EngineShutdown":
        a, b = ns(SHUTDOWN_XFADE), ns(SHUTDOWN_XFADE + 0.3)
        entry["engineHeadRmsDb"] = round(db(float(np.sqrt(np.mean(decoded[a:b] ** 2)))), 2)
    return entry


def main(argv: list[str]) -> int:
    global TIMINGS
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("patterns", nargs="*", help="sound names or fnmatch patterns (default: all)")
    parser.add_argument("--list", action="store_true", help="list every sound and exit")
    args = parser.parse_args(argv)

    if args.list:
        for spec in SOUNDS.values():
            kind = f"loop {spec.loop:g}s" if spec.loop else "one-shot"
            print(f"{spec.name:22s} {spec.group:9s} {kind:10s} {spec.description}")
        return 0
    if shutil.which("ffmpeg") is None:
        print("generate.py: ffmpeg (with libvorbis) must be on PATH", file=sys.stderr)
        return 2

    TIMINGS = read_timings()
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    names = list(SOUNDS)
    if args.patterns:
        names = [n for n in names if any(fnmatch.fnmatchcase(n, p) for p in args.patterns)]
        if not names:
            print("generate.py: no sound matches", args.patterns, file=sys.stderr)
            return 2

    manifest = {"sampleRate": SR, "sounds": {}}
    if MANIFEST_PATH.exists() and args.patterns:
        manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    for name in names:
        entry = build_one(SOUNDS[name])
        manifest["sounds"][name] = entry
        flag = "loop" if entry["loop"] else "    "
        print(f"  {name:22s} {flag} {entry['duration']:6.2f}s  peak {entry['peakDb']:6.2f} dBFS  "
              f"loud {entry['loudDb']:6.1f} dBFS  {entry['bytes'] / 1024:6.1f} KiB")
    # Drop entries for sounds that no longer exist.
    manifest["sounds"] = {k: v for k, v in sorted(manifest["sounds"].items()) if k in SOUNDS}
    manifest["timings"] = {
        "startupStages": TIMINGS.startup,
        "shutdownStages": TIMINGS.shutdown,
        "deployTime": TIMINGS.deploy_time,
        "stowTime": TIMINGS.stow_time,
        "jumpPrepTime": TIMINGS.jump_prep,
        "startupCrossfade": STARTUP_XFADE,
        "shutdownCrossfade": SHUTDOWN_XFADE,
    }
    manifest["engine"] = {
        "idle": {"pulseRate": loop_freq(IDLE_RATE, 4.0), "whine": loop_freq(IDLE_WHINE, 4.0)},
        "run": {"pulseRate": loop_freq(RUN_RATE, 4.0), "whine": loop_freq(RUN_WHINE, 4.0)},
    }
    MANIFEST_PATH.write_text(json.dumps(manifest, indent=2, sort_keys=False) + "\n", encoding="utf-8")
    print(f"Wrote {len(names)} sound(s) to {OUT_DIR.relative_to(ROOT)} and {MANIFEST_PATH.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
