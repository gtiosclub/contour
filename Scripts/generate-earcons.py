#!/usr/bin/env python3
"""Regenerate the app's three earcons: the listening ding, the Ready chime and
the thinking tick.

Standard library only, so it runs anywhere with `python3 -I`. Each sound is a
few soft bell notes: a sine with two quiet overtones, a smooth 4 ms attack, an
exponential decay and a fade to silence, so nothing clicks. 44.1 kHz mono
16-bit, at most 0.4 s, and well below full scale. The app only plays the WAVs;
it never runs this script.
"""
import math
from pathlib import Path
import struct
import wave

RATE = 44100

# (name, length in seconds, peak level, notes as (onset s, frequency Hz, decay s))
EARCONS = [
    # One clear A5, like a small bell: the microphone is about to open.
    ('earcon_listening', 0.32, 0.45, [(0.0, 880.0, 0.085)]),
    # C5, E5, G5 rising: the panel is ready.
    ('earcon_ready', 0.40, 0.40, [(0.0, 523.25, 0.10), (0.07, 659.25, 0.10), (0.14, 783.99, 0.12)]),
    # A quiet, short wooden tick while the server thinks.
    ('earcon_thinking', 0.06, 0.20, [(0.0, 1400.0, 0.012)]),
]


def render(length, peak, notes):
    count = int(RATE * length)
    samples = []
    for index in range(count):
        time = index / RATE
        value = 0.0
        for onset, frequency, decay in notes:
            t = time - onset
            if t < 0:
                continue
            attack = math.sin(min(t / 0.004, 1) * math.pi / 2) ** 2
            envelope = attack * math.exp(-t / decay)
            value += envelope * (
                math.sin(2 * math.pi * frequency * t)
                + 0.20 * math.sin(2 * math.pi * 2 * frequency * t) * math.exp(-t / (decay / 2))
                + 0.06 * math.sin(2 * math.pi * 3.01 * frequency * t) * math.exp(-t / (decay / 3))
            )
        samples.append(value)
    # The last 30 ms fade to exactly zero.
    fade = int(RATE * 0.03)
    for step in range(fade):
        samples[count - 1 - step] *= math.sin(step / fade * math.pi / 2) ** 2
    loudest = max(abs(value) for value in samples)
    return [value / loudest * peak for value in samples]


def main():
    root = Path(__file__).resolve().parents[1]
    output = root / 'ContourApp/ContourApp/Voice/Earcons'
    output.mkdir(parents=True, exist_ok=True)
    for name, length, peak, notes in EARCONS:
        samples = render(length, peak, notes)
        destination = output / (name + '.wav')
        with wave.open(str(destination), 'wb') as result:
            result.setnchannels(1)
            result.setsampwidth(2)
            result.setframerate(RATE)
            result.writeframes(b''.join(struct.pack('<h', round(value * 32767)) for value in samples))
        print(f'{destination.name}: {len(samples) / RATE:.2f}s', flush=True)


if __name__ == '__main__':
    main()
