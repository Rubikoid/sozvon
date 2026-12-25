"""Acoustic evidence on the shared call timeline. Never suppress or rewrite audio."""
from scipy.signal import fftconvolve
import numpy as np

from . import audio

SAMPLE_RATE = audio.SR
MIN_DELAY = 0.012                   # milliseconds of device/acoustic path, not a text window
MAX_DELAY = 0.6                     # same maximum delay as the existing AEC
EDGE_PAD = 0.2                      # ASR edges can lead or trail activity a little


def evidence(mic, far, mic_offset, far_offset, start, end):
    start_index = max(0, round((start - EDGE_PAD - mic_offset) * SAMPLE_RATE))
    end_index = min(len(mic), round((end + EDGE_PAD - mic_offset) * SAMPLE_RATE))
    window = mic[start_index:end_index].astype(np.float64)
    if len(window) < 0.15 * SAMPLE_RATE or np.linalg.norm(window) < 0.002 * np.sqrt(len(window)):
        return None
    actual_start = mic_offset + start_index / SAMPLE_RATE
    far_first = round((actual_start - MAX_DELAY - far_offset) * SAMPLE_RATE)
    far_last = round((actual_start - MIN_DELAY - far_offset) * SAMPLE_RATE)
    reference = np.zeros(far_last - far_first + len(window), dtype=np.float64)
    lo, hi = max(0, far_first), min(len(far), far_first + len(reference))
    if hi > lo:
        reference[lo - far_first:hi - far_first] = far[lo:hi]
    # The normalization uses the full mic window on every delay; matching one
    # phoneme from a longer independent response cannot confirm the entire window.
    numerator = fftconvolve(reference, window[::-1], mode="valid")
    square = np.concatenate(([0.0], np.cumsum(reference * reference)))
    energy = np.maximum(0, square[len(window):] - square[:-len(window)])
    signal = energy >= len(window) * 0.002 ** 2
    if not signal.any():
        return {"coherence": 0.0, "delay": 0.0}
    similarity = np.zeros_like(numerator)
    similarity[signal] = np.abs(numerator[signal]) / (np.linalg.norm(window) * np.sqrt(energy[signal]))
    best = int(np.argmax(similarity))
    return {"coherence": min(1.0, float(similarity[best])), "delay": MAX_DELAY - best / SAMPLE_RATE}


def compare(tracks, windows):
    paths = {track["source"]: track for track in tracks}
    if not windows or not {"mic", "system"} <= paths.keys():
        return []
    close, far = paths["mic"], paths["system"]
    mic, system = audio.decode(close["path"]), audio.decode(far["path"])
    return [
        dict(window, **measured) for window in windows
        if (measured := evidence(mic, system, close["offset"], far["offset"], window["start"], window["end"])) is not None
    ]
