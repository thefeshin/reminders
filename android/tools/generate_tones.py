#!/usr/bin/env python3
"""
Reproducible tone generator for Work Reminders Android.

Ports the synthesis parameters from `ios/WorkReminders/Shared/ToneSynth.swift`
and pre-renders 44.1 kHz 16-bit mono PCM WAV files into
`android/app/src/main/res/raw/wr_<tone>.wav`.

Usage:
    python3 android/tools/generate_tones.py
"""

from __future__ import annotations

import math
import os
import struct
from pathlib import Path
from typing import Callable

SAMPLE_RATE = 44_100
CHANNEL_COUNT = 1
BITS_PER_SAMPLE = 16
# Target peak level: -3 dBFS (~0.7079 of full scale).
TARGET_PEAK_LINEAR = 10.0 ** (-3.0 / 20.0)


def _add_tone_note(
    buf: list[float],
    *,
    start: float,
    duration: float,
    freq: float,
    amp: float,
    attack: float,
    decay_rate: float,
    harmonic2: float,
) -> None:
    sr = float(SAMPLE_RATE)
    start_idx = max(0, int(start * sr))
    length = int(duration * sr)
    end_idx = min(len(buf), start_idx + length)
    attack_samples = max(1, int(attack * sr))
    release_samples = max(1, int(0.025 * sr))
    two_pi_freq = 2.0 * math.pi * freq

    for i in range(start_idx, end_idx):
        local = i - start_idx
        remaining = end_idx - 1 - i
        t = local / sr

        att = min(1.0, local / attack_samples)
        rel = min(1.0, remaining / release_samples)
        env = (
            (att * att * (3.0 - 2.0 * att))
            * (rel * rel * (3.0 - 2.0 * rel))
            * math.exp(-decay_rate * t)
        )

        phase = two_pi_freq * t
        wave = math.sin(phase) + harmonic2 * math.sin(2.0 * phase)
        buf[i] += amp * env * wave


def _add_gated_beep(
    buf: list[float],
    *,
    start: float,
    duration: float,
    freq: float,
    amp: float,
    attack: float,
    release: float,
    harmonic2: float = 0.0,
    harmonic3: float = 0.0,
) -> None:
    sr = float(SAMPLE_RATE)
    start_idx = max(0, int(start * sr))
    length = int(duration * sr)
    end_idx = min(len(buf), start_idx + length)
    attack_samples = max(1, int(attack * sr))
    release_samples = max(1, int(release * sr))
    two_pi_freq = 2.0 * math.pi * freq

    for i in range(start_idx, end_idx):
        local = i - start_idx
        remaining = end_idx - 1 - i
        t = local / sr

        att = min(1.0, local / attack_samples)
        rel = min(1.0, remaining / release_samples)
        env = (att * att * (3.0 - 2.0 * att)) * (rel * rel * (3.0 - 2.0 * rel))

        phase = two_pi_freq * t
        wave = (
            math.sin(phase)
            + harmonic2 * math.sin(2.0 * phase)
            + harmonic3 * math.sin(3.0 * phase)
        )
        buf[i] += amp * env * wave


def render_chime() -> list[float]:
    """Two-note warm sine chime with gentle decay (~1.3 s)."""
    buf = [0.0] * int(1.30 * SAMPLE_RATE)
    _add_tone_note(
        buf,
        start=0.01,
        duration=1.05,
        freq=1046.50,
        amp=1.0,
        attack=0.010,
        decay_rate=3.8,
        harmonic2=0.14,
    )
    _add_tone_note(
        buf,
        start=0.18,
        duration=1.08,
        freq=1318.51,
        amp=0.92,
        attack=0.010,
        decay_rate=3.4,
        harmonic2=0.12,
    )
    return buf


def render_bell() -> list[float]:
    """Inharmonic decaying bell partials (~1.8 s)."""
    count = int(1.80 * SAMPLE_RATE)
    buf = [0.0] * count
    base_freq = 880.0
    partials = [
        (1.000, 1.00, 2.6),
        (2.000, 0.45, 3.8),
        (2.756, 0.34, 4.9),
        (4.070, 0.20, 6.2),
        (5.404, 0.14, 7.6),
    ]
    start_index = int(0.01 * SAMPLE_RATE)
    attack_samples = max(1, int(0.008 * SAMPLE_RATE))
    sr = float(SAMPLE_RATE)
    two_pi = 2.0 * math.pi

    for i in range(start_index, count):
        local = i - start_index
        t = local / sr
        attack = min(1.0, local / attack_samples)
        smooth_attack = attack * attack * (3.0 - 2.0 * attack)
        value = 0.0
        for ratio, amp, decay in partials:
            value += amp * math.exp(-decay * t) * math.sin(two_pi * base_freq * ratio * t)
        buf[i] = value * smooth_attack
    return buf


def render_pulse() -> list[float]:
    """Three crisp short beeps (~0.85 s)."""
    buf = [0.0] * int(0.85 * SAMPLE_RATE)
    for start in (0.02, 0.26, 0.50):
        _add_gated_beep(
            buf,
            start=start,
            duration=0.12,
            freq=880.0,
            amp=1.0,
            attack=0.010,
            release=0.022,
            harmonic2=0.12,
        )
    return buf


def render_rise() -> list[float]:
    """Ascending 3-note arpeggio (~1.15 s)."""
    buf = [0.0] * int(1.15 * SAMPLE_RATE)
    _add_tone_note(
        buf,
        start=0.01,
        duration=0.55,
        freq=783.99,
        amp=0.82,
        attack=0.010,
        decay_rate=5.0,
        harmonic2=0.12,
    )
    _add_tone_note(
        buf,
        start=0.15,
        duration=0.65,
        freq=987.77,
        amp=0.90,
        attack=0.010,
        decay_rate=4.5,
        harmonic2=0.12,
    )
    _add_tone_note(
        buf,
        start=0.29,
        duration=0.82,
        freq=1174.66,
        amp=1.00,
        attack=0.010,
        decay_rate=3.6,
        harmonic2=0.15,
    )
    return buf


def render_soft() -> list[float]:
    """Gentle low tone (~1.1 s)."""
    buf = [0.0] * int(1.10 * SAMPLE_RATE)
    _add_tone_note(
        buf,
        start=0.01,
        duration=1.04,
        freq=293.66,
        amp=0.85,
        attack=0.045,
        decay_rate=2.8,
        harmonic2=0.06,
    )
    _add_tone_note(
        buf,
        start=0.01,
        duration=1.04,
        freq=440.00,
        amp=0.55,
        attack=0.055,
        decay_rate=3.1,
        harmonic2=0.04,
    )
    return buf


def render_alarm() -> list[float]:
    """Repeating urgent alarm bursts (5.6 s)."""
    buf = [0.0] * int(5.60 * SAMPLE_RATE)
    for cycle in range(4):
        cycle_start = 0.02 + cycle * 1.38
        for pulse in range(3):
            start = cycle_start + pulse * 0.20
            _add_gated_beep(
                buf,
                start=start,
                duration=0.12,
                freq=987.77,
                amp=1.0,
                attack=0.008,
                release=0.016,
                harmonic2=0.24,
                harmonic3=0.14,
            )
    return buf


def _round_half_away_from_zero(value: float) -> int:
    # Matches Swift Double.rounded() (.toNearestOrAwayFromZero).
    if value >= 0.0:
        return int(math.floor(value + 0.5))
    return -int(math.floor(-value + 0.5))


def finalize(raw: list[float]) -> list[int]:
    """Apply edge anti-click fade and peak-normalize to -3 dBFS."""
    if not raw:
        return []
    buf = list(raw)
    n = len(buf)

    fade_in = min(512, n // 4)
    fade_out = min(768, n // 4)
    if fade_in > 0:
        for i in range(fade_in):
            x = i / fade_in
            buf[i] *= x * x * (3.0 - 2.0 * x)
    if fade_out > 0:
        for i in range(fade_out):
            x = i / fade_out
            idx = n - 1 - i
            buf[idx] *= x * x * (3.0 - 2.0 * x)

    max_abs = max((abs(s) for s in buf), default=0.0)
    if max_abs <= 0.0:
        return [0] * n

    scale = (TARGET_PEAK_LINEAR * 32767.0) / max_abs
    out: list[int] = []
    for sample in buf:
        scaled = _round_half_away_from_zero(sample * scale)
        clamped = max(-32768, min(32767, scaled))
        out.append(clamped)
    return out


def encode_pcm16_wav(samples: list[int], sample_rate: int = SAMPLE_RATE) -> bytes:
    data_size = len(samples) * 2
    riff_chunk_size = 36 + data_size
    byte_rate = sample_rate * CHANNEL_COUNT * (BITS_PER_SAMPLE // 8)
    block_align = CHANNEL_COUNT * (BITS_PER_SAMPLE // 8)

    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        riff_chunk_size,
        b"WAVE",
        b"fmt ",
        16,
        1,
        CHANNEL_COUNT,
        sample_rate,
        byte_rate,
        block_align,
        BITS_PER_SAMPLE,
        b"data",
        data_size,
    )
    pcm = struct.pack(f"<{len(samples)}h", *samples)
    return header + pcm


TONES: dict[str, Callable[[], list[float]]] = {
    "chime": render_chime,
    "bell": render_bell,
    "pulse": render_pulse,
    "rise": render_rise,
    "soft": render_soft,
    "alarm": render_alarm,
}


def main() -> None:
    tools_dir = Path(__file__).resolve().parent
    android_root = tools_dir.parent
    raw_dir = android_root / "app" / "src" / "main" / "res" / "raw"
    raw_dir.mkdir(parents=True, exist_ok=True)

    for name, renderer in TONES.items():
        samples = finalize(renderer())
        wav_bytes = encode_pcm16_wav(samples, SAMPLE_RATE)
        out_path = raw_dir / f"wr_{name}.wav"
        out_path.write_bytes(wav_bytes)
        print(f"Wrote {out_path.relative_to(android_root)} ({len(wav_bytes)} bytes, {len(samples) / SAMPLE_RATE:.2f}s)")


if __name__ == "__main__":
    main()
