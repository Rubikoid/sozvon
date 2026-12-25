"""ffmpeg: decoding to 16 kHz mono and wav preparation. All engine ffmpeg calls live here."""
import os
import subprocess
from pathlib import Path

SR = 16000


class FfmpegError(RuntimeError):
    """ffmpeg failed to read or write the file (corrupted recording)."""

    def __init__(self, file, detail: str = ""):
        super().__init__(f"{file}: {detail}".strip(": "))
        self.file = Path(file)
        self.detail = detail


class FfmpegMissing(RuntimeError):
    """ffmpeg not found: the engine environment is not built."""


def _run(args: list, src) -> bytes:
    try:
        r = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", *args], capture_output=True)
    except FileNotFoundError as e:
        raise FfmpegMissing("ffmpeg") from e
    if r.returncode != 0:
        raise FfmpegError(src, r.stderr.decode("utf-8", "replace").strip()[-300:])
    return r.stdout


PIECE = 60 * SR  # samples read at a time from a working wav


def _working_wav(path):
    """A 16 kHz mono 16-bit wav (every working track of a call) -> float32, read a minute at a time; anything
    else -> None. Through ffmpeg the whole track is in memory twice while its output is collected, and the
    result cannot be written to: 0.6 GB instead of 0.3 for 75 minutes, on every reading of a track."""
    import wave

    import numpy as np
    try:
        with wave.open(str(path), "rb") as w:
            if (w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getcomptype()) != (1, 2, SR, "NONE"):
                return None
            total = min(w.getnframes(), os.path.getsize(path) // 2)   # a header may promise more than the file has
            out, n = np.empty(total, dtype=np.float32), 0
            while n < total:
                piece = np.frombuffer(w.readframes(min(PIECE, total - n)), dtype="<i2")
                if not len(piece):
                    break
                out[n:n + len(piece)] = piece
                n += len(piece)
    except (wave.Error, EOFError, OSError):
        return None
    out = out[:n]
    out /= 32768.0     # as ffmpeg scales 16-bit samples
    return out


def decode(path) -> "np.ndarray":  # noqa: F821
    """Any file -> 16 kHz mono float32."""
    import numpy as np
    x = _working_wav(path)
    if x is not None:
        return x
    raw = _run(["-i", str(path), "-f", "f32le", "-ac", "1", "-ar", str(SR), "-"], path)
    return np.frombuffer(raw, dtype=np.float32)


def decode_span(path, start: float, duration: float) -> "np.ndarray":  # noqa: F821
    """A piece of a file -> 16 kHz mono float32, without decoding the rest (low memory on long calls)."""
    import numpy as np
    raw = _run(["-ss", f"{max(0.0, start):.3f}", "-t", f"{max(0.0, duration):.3f}", "-i", str(path),
                "-f", "f32le", "-ac", "1", "-ar", str(SR), "-"], path)
    return np.frombuffer(raw, dtype=np.float32)
