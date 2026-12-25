"""Detect the spoken language of each track among the allowed languages."""
from pathlib import Path

import numpy as np

from . import audio as _audio

SR = _audio.SR
WIN = 30 * SR


def parse_languages(value: str):
    """'ru' -> ['ru']; 'ru,en' -> ['ru', 'en']; 'auto' or '' -> None (any)."""
    items = [x.strip().lower() for x in (value or "").split(",") if x.strip()]
    if not items or "auto" in items:
        return None
    return list(dict.fromkeys(items))


def load_audio(wav: Path) -> np.ndarray:
    return _audio.decode(wav)


def pick(probs: dict, allowed) -> tuple:
    """Best language among the allowed ones and its share among them. -> (lang, share)."""
    cands = {k: v for k, v in probs.items() if allowed is None or k in allowed}
    if not cands:
        return (allowed[0] if allowed else "en"), 0.0
    total = sum(cands.values()) or 1.0
    lang = max(cands, key=cands.get)
    return lang, cands[lang] / total


class Detector:
    """Lazy wrapper around the mlx-whisper model (the same one used for transcription)."""

    def __init__(self, model_path: str):
        self.repo = model_path
        self._model = None

    def model(self):
        if self._model is None:
            import mlx.core as mx
            from mlx_whisper.transcribe import ModelHolder
            self._model = ModelHolder.get_model(self.repo, mx.float16)
        return self._model

    def probs(self, chunk: np.ndarray) -> dict:
        import mlx.core as mx
        from mlx_whisper.audio import N_FRAMES, log_mel_spectrogram, pad_or_trim
        m = self.model()
        mel = log_mel_spectrogram(chunk, n_mels=m.dims.n_mels)
        mel = pad_or_trim(mel, N_FRAMES, axis=-2).astype(mx.float16)
        _, probs = m.detect_language(mel)
        return dict(probs[0] if isinstance(probs, list) else probs)


def speech_windows(audio: np.ndarray, n: int = 3) -> list:
    """Up to n non-overlapping 30-second windows with the highest energy."""
    if len(audio) <= WIN:
        return [audio]
    starts = range(0, len(audio) - WIN + 1, WIN)
    scored = sorted(starts, key=lambda s: float(np.mean(audio[s:s + WIN] ** 2)), reverse=True)
    return [audio[s:s + WIN] for s in scored[:n]]


def detect_track(audio: np.ndarray, allowed, probs_fn) -> tuple:
    """Track language: probabilities averaged over the most speech-heavy windows. -> (lang, share)."""
    acc: dict = {}
    for w in speech_windows(audio):
        for k, v in probs_fn(w).items():
            acc[k] = acc.get(k, 0.0) + v
    return pick(acc, allowed)
