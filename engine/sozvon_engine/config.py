"""Engine settings: environment variables on top of .env in the data dir (docs/CONTRACT.md, section 2).

An environment variable overrides the value from .env.
"""
import os
from dataclasses import dataclass
from pathlib import Path

from . import models, paths


@dataclass(frozen=True)
class Settings:
    model: str = models.DEFAULT_MODEL
    hf_token: str = ""
    threads: int | None = None


def read_env_file(path: Path) -> dict:
    """Keys from .env. Uses python-dotenv if available, otherwise a simple KEY=VALUE parser."""
    path = Path(path)
    if not path.is_file():
        return {}
    try:
        from dotenv import dotenv_values
        return {k: v for k, v in dotenv_values(path).items() if v is not None}
    except ImportError:
        out = {}
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                out[k.strip()] = v.strip().strip('"').strip("'")
        return out


def load(env_file: Path | None = None, environ=None) -> Settings:
    environ = os.environ if environ is None else environ
    file_vals = read_env_file(env_file if env_file is not None else paths.engine_dir().env_file)

    def get(name, default=""):
        return environ.get(name, "").strip() or file_vals.get(name, "").strip() or default

    threads = environ.get("SOZVON_THREADS", "").strip()
    return Settings(
        model=get("SOZVON_MODEL", models.DEFAULT_MODEL),
        hf_token=get("HF_TOKEN"),
        threads=int(threads) if threads.isdigit() and int(threads) > 0 else None,
    )
