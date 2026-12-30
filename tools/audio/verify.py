#!/usr/bin/env python3
"""Checks the generated sound library: every manifest entry has a file that
decodes, matches its recorded duration, is not silent, stays below the peak
ceiling, contains no clipping runs, and loops without an audible seam.

Usage: python3 tools/audio/verify.py   (exit code 1 on any failure)
Requirements: numpy, ffmpeg on PATH.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
AUDIO_DIR = ROOT / "assets" / "audio"
MANIFEST = AUDIO_DIR / "manifest.json"
SR = 44100
PEAK_CEILING_DB = -0.9
MIN_LOUDNESS_DB = -40.0
SEAM_FACTOR = 1.5  # loop seam step may not exceed 1.5x the largest step inside the sound (99.9th pct)


def decode(path: Path) -> np.ndarray:
    raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", str(path), "-f", "f32le", "-ac", "1", "-ar", str(SR), "-"],
        check=True, capture_output=True,
    ).stdout
    return np.frombuffer(raw, dtype=np.float32)


def db(x: float) -> float:
    return 20 * np.log10(max(x, 1e-12))


def main() -> int:
    sounds = json.loads(MANIFEST.read_text())["sounds"]
    failures = []
    for name, info in sorted(sounds.items()):
        path = AUDIO_DIR / f"{name}.ogg"
        if not path.exists():
            failures.append(f"{name}: file missing")
            continue
        try:
            x = decode(path)
        except subprocess.CalledProcessError as error:
            failures.append(f"{name}: decode failed {error.stderr[:200]!r}")
            continue
        if x.size == 0 or not np.all(np.isfinite(x)):
            failures.append(f"{name}: empty or non-finite samples")
            continue
        duration = x.size / SR
        expected = float(info.get("duration", duration))
        if abs(duration - expected) > 0.05:
            failures.append(f"{name}: duration {duration:.2f}s, manifest {expected:.2f}s")
        peak = db(float(np.max(np.abs(x))))
        if peak > PEAK_CEILING_DB:
            failures.append(f"{name}: peak {peak:.2f} dBFS above {PEAK_CEILING_DB}")
        rms = db(float(np.sqrt(np.mean(x.astype(np.float64) ** 2))))
        if rms < MIN_LOUDNESS_DB:
            failures.append(f"{name}: nearly silent ({rms:.1f} dBFS RMS)")
        clipped = np.abs(x) > 0.999
        if np.count_nonzero(clipped[1:] & clipped[:-1]) > 2:
            failures.append(f"{name}: clipping")
        if info.get("loop"):
            # The step across the loop point must look like any other step in
            # the sound; a click shows up as an outlier.
            steps = np.abs(np.diff(x))
            typical = float(np.percentile(steps, 99.9))
            jump = abs(float(x[0]) - float(x[-1]))
            if jump > max(0.01, SEAM_FACTOR * typical):
                failures.append(f"{name}: loop seam step {jump:.3f} vs typical {typical:.3f}")
        print(f"  {name:<22} {duration:5.2f}s  peak {peak:6.2f} dBFS  rms {rms:6.1f} dBFS{'  loop' if info.get('loop') else ''}")
    if failures:
        print("\nFAILURES:")
        for f in failures:
            print("  " + f)
        return 1
    print(f"\nAll {len(sounds)} sounds OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
