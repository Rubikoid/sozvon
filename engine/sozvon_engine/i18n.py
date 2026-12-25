"""Installer and inference messages in the app language."""
import os

MESSAGES = {
    "err_no_pyannote": ('нет моделей pyannote: переустанови движок', 'no pyannote models: reinstall the engine'),
    "install_done": ('Готово', 'Done'),
    "install_model": ('Скачиваю модель {model} (один раз)', 'Downloading the {model} model (once)'),
    "install_no_diarization": ('ВНИМАНИЕ: модели разбивки по голосам не скачались, расшифровка будет без неё.', 'WARNING: speaker separation models failed to download; transcripts will not separate speakers.'),
    "install_pyannote": ('Скачиваю модели разбивки по голосам (31 МБ)', 'Downloading speaker separation models (31 MB)'),
    "voice_model_failed": ('модель образцов голосов не загрузилась: {err}', 'the voice print model failed to load: {err}'),
    "voice_no_model": ('нет модели образцов голосов: переустанови движок', 'the voice print model is missing: reinstall the engine'),
}


def lang() -> str:
    """ru if the app is in Russian; otherwise en."""
    return "ru" if (os.environ.get("SOZVON_UI_LANG") or "ru").lower().startswith("ru") else "en"


def t(key: str, **kw) -> str:
    ru, en = MESSAGES[key]
    return (ru if lang() == "ru" else en).format(**kw)
