"""GigaAM v4 E2E RNN-T on MLX. Word times are absolute on the prepared track."""
from contextlib import contextmanager

from . import models


@contextmanager
def raw_recognizer(data_dir, model):
    import mlx.core as mx
    from gigaam_mlx import load_model, load_vad_model, transcribe_file

    network, tokenizer = load_model("v4_e2e_rnnt", repo_id=str(models.model_dir(data_dir, model)))
    vad = load_vad_model(repo_id=str(models.vad_dir(data_dir, models.MODELS[model]["vad"])))
    try:
        def recognize(wav):
            return transcribe_file(str(wav), model=network, tokenizer=tokenizer, vad=vad,
                                   word_timestamps=True, verbose=False)
        yield recognize
    finally:
        network = vad = None
        mx.clear_cache()
