"""Speaker diarization (pyannote speaker-diarization-3.1).

The installer puts the models in <data>/hf-cache. One worker processes the system track
and releases the pipeline before computing speaker embeddings. Swift assigns speaker names.
"""
from . import audio, config, i18n, paths

PIPELINE = "pyannote/speaker-diarization-3.1"
# Windows per pass through the models. pyannote's own 32 keep 4 GB on the GPU for a 75-minute track; 8 give
# the same turns out of 1.3 GB, about a tenth slower (the allocator's watermark and emptying its cache between
# batches change nothing: the memory is the batch itself).
BATCH = 8


class DiarizationUnavailable(RuntimeError):
    pass


def available() -> bool:
    """Installer models are present or a Hugging Face token is set."""
    return paths.engine_dir().pyannote_cache.is_dir() or bool(config.load().hf_token)


def load_pipeline():
    if not available():
        raise DiarizationUnavailable(i18n.t("err_no_pyannote"))
    settings = config.load()
    import torch
    if settings.threads:
        torch.set_num_threads(settings.threads)
    from pyannote.audio import Pipeline
    pipeline = Pipeline.from_pretrained(PIPELINE, token=settings.hf_token or None)
    pipeline.embedding_batch_size = pipeline.segmentation_batch_size = BATCH
    pipeline.to(torch.device("mps" if torch.backends.mps.is_available() else "cpu"))
    return pipeline


def load_waveform(path) -> dict:
    """File -> {"waveform", "sample_rate"} for pyannote.

    Decoded by our ffmpeg: pyannote never touches torchcodec (it needs ffmpeg shared libraries),
    and the sample count does not drift at chunk boundaries on VBR mp3.
    """
    import torch
    x = audio.decode(path)
    if not x.flags.writeable:     # torch wants its own memory only for what ffmpeg returned
        x = x.copy()
    return {"waveform": torch.from_numpy(x).unsqueeze(0), "sample_rate": audio.SR}


def release_memory() -> None:
    """Give back what torch keeps on the GPU for reuse (several GB after a long call)."""
    import gc
    gc.collect()
    try:
        import torch
        if torch.backends.mps.is_available():
            torch.mps.empty_cache()
    except Exception:  # noqa: BLE001 - only a cache: never fail the call over it
        pass


def run(path) -> list:
    """-> [(start, end, raw_label)] who spoke when."""
    pipeline = load_pipeline()
    try:
        output = pipeline(load_waveform(path))
    finally:
        del pipeline
        release_memory()
    # pyannote>=4 wraps the result in DiarizeOutput, older versions return an Annotation.
    annotation = getattr(output, "speaker_diarization", output)
    return [(turn.start, turn.end, label) for turn, _, label in annotation.itertracks(yield_label=True)]
