"""Speaker embeddings for Swift's diarization and voice matching."""
import numpy as np

from . import audio, config, paths
from .i18n import t

EMBEDDING = "pyannote/wespeaker-voxceleb-resnet34-LM"
DIM = 256
# What a record's "model" says about its embedding. A record without the field is of this model.
MODEL = f"{EMBEDDING.split('/')[-1]}/{DIM}"
MAX_SPEECH = 60.0        # seconds of speech embedded for one voice (longest clean pieces first)
MIN_MATCH_SPEECH = 2.0   # seconds of clean speech a cluster needs to be matched at all
WINDOW = 10.0            # seconds per embedding window (memory stays flat on long pieces)
MIN_PIECE = 0.5          # seconds


class VoiceUnavailable(RuntimeError):
    """The speaker embedding model could not be loaded."""


def unit(v) -> np.ndarray:
    v = np.asarray(v, dtype=np.float64).reshape(-1)
    n = float(np.linalg.norm(v))
    return v / n if n > 0 else v


def speech_pieces(x: np.ndarray, sr: int = audio.SR) -> list:
    """Speech parts of a mono signal (rough energy VAD, 30 ms frames, short gaps bridged). -> [array]."""
    if len(x) == 0:
        return []
    peak = float(np.percentile(np.abs(x), 99.5))
    if 1e-4 < peak < 0.1:  # a quiet track: level it like tracks.boost before the energy threshold
        x = np.clip(x * min(0.5 / peak, 31.6), -1.0, 1.0)
    frame = int(sr * 0.03)
    n = len(x) // frame
    if n == 0:
        return []
    rms = np.sqrt((x[: n * frame].reshape(n, frame).astype(np.float64) ** 2).mean(axis=1))
    active = rms > 0.01
    spans, start, quiet = [], None, 0
    gap = int(0.3 / 0.03)
    for i, a in enumerate(list(active) + [False] * (gap + 1)):
        if a:
            if start is None:
                start = i
            quiet = 0
        elif start is not None:
            quiet += 1
            if quiet > gap:
                spans.append((start, i - quiet + 1))
                start, quiet = None, 0
    return [x[s * frame:e * frame] for s, e in spans if (e - s) * 0.03 >= MIN_PIECE]


def seconds_of(pieces: list, sr: int = audio.SR) -> float:
    return float(sum(len(p) for p in pieces)) / sr


_inference = None


def available() -> bool:
    return paths.engine_dir().wespeaker_cache.is_dir() or bool(config.load().hf_token)


def _load():
    """The embedding model, once per process, on the CPU (small and fast enough; no GPU memory)."""
    global _inference
    if _inference is not None:
        return _inference
    if not available():
        raise VoiceUnavailable(t("voice_no_model"))
    settings = config.load()
    try:
        import torch
        if settings.threads:
            torch.set_num_threads(settings.threads)
        from pyannote.audio import Inference, Model
        model = Model.from_pretrained(EMBEDDING, token=settings.hf_token or None)
    except ImportError:
        raise
    except Exception as e:  # noqa: BLE001  a broken or missing cache: the caller goes on without voices
        raise VoiceUnavailable(t("voice_model_failed", err=e)) from e
    if model is None:
        raise VoiceUnavailable(t("voice_no_model"))
    model.eval()
    _inference = Inference(model, window="whole", device=torch.device("cpu"))
    return _inference


def embed(pieces: list, sr: int = audio.SR) -> np.ndarray | None:
    """Speech pieces of one voice -> L2-normalized embedding (windows weighted by length), None if nothing usable."""
    import torch
    inf = _load()
    vecs, weights = [], []
    step = int(WINDOW * sr)
    for p in pieces:
        for i in range(0, len(p), step):
            w = p[i:i + step]
            if len(w) < MIN_PIECE * sr:
                continue
            with torch.inference_mode():
                v = np.asarray(inf({"waveform": torch.from_numpy(np.array(w, dtype=np.float32)).unsqueeze(0),
                                    "sample_rate": sr}), dtype=np.float64).reshape(-1)
            if v.shape[0] == DIM and np.all(np.isfinite(v)) and np.linalg.norm(v) > 0:
                vecs.append(unit(v))
                weights.append(len(w))
    if not vecs:
        return None
    return unit(np.average(np.stack(vecs), axis=0, weights=weights))


def longest(spans: list, limit: float = MAX_SPEECH, *, minimum: float = MIN_PIECE) -> list:
    """The longest spans (start, end) until their total reaches limit; the last one is cut to fit."""
    out, total = [], 0.0
    for s, e in sorted(spans, key=lambda p: p[1] - p[0], reverse=True):
        if total >= limit:
            break
        e = min(e, s + (limit - total))
        if e - s >= minimum:
            out.append((s, e))
            total += e - s
    return sorted(out)


def clean_spans(diar: list, label, *, minimum: float = MIN_PIECE) -> list:
    """Turns of one voice that no other voice overlaps (the parts that do are cut away)."""
    others = sorted((s, e) for s, e, lab in diar if lab != label)
    out = []
    for s, e, lab in diar:
        if lab != label:
            continue
        pieces = [(s, e)]
        for os_, oe in others:
            nxt = []
            for ps, pe in pieces:
                if oe <= ps or os_ >= pe:
                    nxt.append((ps, pe))
                    continue
                if os_ > ps:
                    nxt.append((ps, os_))
                if oe < pe:
                    nxt.append((oe, pe))
            pieces = nxt
        out += [(ps, pe) for ps, pe in pieces if pe - ps >= minimum]
    return out


def speech_of_spans(path, spans: list) -> list:
    """Decode only these spans of a file and keep their speech parts."""
    pieces = []
    for s, e in spans:
        pieces += speech_pieces(audio.decode_span(path, s, e - s))
    return pieces


def _limit(pieces: list, limit: float = MAX_SPEECH, sr: int = audio.SR) -> list:
    """The longest pieces up to limit seconds."""
    out, total = [], 0
    for p in sorted(pieces, key=len, reverse=True):
        if total >= limit * sr:
            break
        p = p[: int(limit * sr - total)]
        out.append(p)
        total += len(p)
    return out


def cluster_vectors(path, diar: list, known: dict | None = None) -> dict:
    """{raw label: embedding, or None for a cluster with too little clean speech} of one track's clusters.

    known: what this run has embedded so far, by (track, raw label). It is read and filled in, so one voice
    is embedded once however many steps compare it.
    """
    known = {} if known is None else known
    out = {}
    for label in dict.fromkeys(lab for *_, lab in diar):
        key = (str(path), label)
        if key not in known:
            pieces = _limit(speech_of_spans(path, longest(clean_spans(diar, label))))
            known[key] = embed(pieces) if seconds_of(pieces) >= MIN_MATCH_SPEECH else None
        out[label] = known[key]
    return out


def reply_vectors(path, diar: list, label: str) -> list:
    """Embed separate clean replies without the energy filter for longer turns."""
    spans = [(s, e) for s, e, k in diar if k == label]
    replies = longest(spans)
    if len(replies) < 2:
        return []
    if any(s < end and start < e for s, e in spans for start, end, k in diar if k != label):
        return []
    vectors = []
    for s, e in replies:
        vec = embed([audio.decode_span(path, s, e - s)])
        if vec is None:
            return []
        vectors.append(vec)
    return vectors


def fragment_vectors(path, diar: list, label: str) -> list:
    """Independent voice evidence from the exclusive edges of an overlapping group.

    A simultaneous speaker contaminates only the overlapping time, not the full
    group. Use the usual reply extractor first. When clean edges are all that
    remains, accept up to 100 ms of padding to the embedding's usual 500 ms
    floor, without including any samples from an overlapping region.
    """
    spans = [(s, e) for s, e, name in diar if name == label]
    mixed = any(s < to and start < e for s, e in spans for start, to, name in diar if name != label)
    if not mixed:
        return reply_vectors(path, diar, label)

    minimum = MIN_PIECE - 0.1
    pieces = longest(clean_spans(diar, label, minimum=minimum), minimum=minimum)
    if len(pieces) < 2:
        return []
    vectors = []
    for start, end in pieces:
        pcm = audio.decode_span(path, start, end - start)
        if len(pcm) < int(minimum * audio.SR):
            return []
        padding = max(0, int(MIN_PIECE * audio.SR) - len(pcm))
        vector = embed([np.pad(pcm, (0, padding))])
        if vector is None:
            return []
        vectors.append(vector)
    return vectors
