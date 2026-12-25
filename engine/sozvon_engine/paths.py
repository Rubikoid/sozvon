"""The worker reads model data, not the call catalogue."""
import os
from dataclasses import dataclass
from pathlib import Path

CODE_DIR = Path(__file__).resolve().parent.parent


@dataclass(frozen=True)
class EngineDir:
    root: Path

    @property
    def env_file(self) -> Path:
        return self.root / ".env"

    @property
    def hf_cache(self) -> Path:
        cache = os.environ.get("SOZVON_LIBRARY_HF_CACHE")
        return Path(cache) if cache else self.root / "hf-cache"

    @property
    def pyannote_cache(self) -> Path:
        return self.hf_cache / "models--pyannote--speaker-diarization-3.1"

    @property
    def wespeaker_cache(self) -> Path:
        return self.hf_cache / "models--pyannote--wespeaker-voxceleb-resnet34-LM"

    @property
    def no_diarization(self) -> Path:
        return self.root / ".no-diarization"


def data_dir() -> Path:
    return Path(os.environ.get("SOZVON_DATA_DIR") or CODE_DIR).expanduser()


def engine_dir() -> EngineDir:
    return EngineDir(data_dir())
