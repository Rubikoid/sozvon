"""Each test gets an empty engine directory."""
import os
import sys
from pathlib import Path

import pytest

ENGINE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ENGINE))
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["SOZVON_UI_LANG"] = "ru"
for _k in ("SOZVON_MODEL", "HF_TOKEN", "SOZVON_THREADS", "SOZVON_MCP_TOKEN", "SOZVON_LIBRARY_HF_CACHE"):
    os.environ.pop(_k, None)


@pytest.fixture(autouse=True)
def data(tmp_path, monkeypatch):
    """Empty engine data folder instead of the real ones."""
    d = tmp_path / "data"
    d.mkdir()
    monkeypatch.setenv("SOZVON_DATA_DIR", str(d))
    monkeypatch.setenv("SOZVON_UI_LANG", "ru")
    return d


def fake_model(data: Path, name: str = "large-v3") -> Path:
    """A "downloaded" model without weights: placeholder files and a .complete marker."""
    from sozvon_engine import models
    d = models.model_dir(data, name)
    d.mkdir(parents=True, exist_ok=True)
    for f in models.MODELS[name]["files"]:
        (d / f).write_text("x")
    (d / models.COMPLETE).write_text("test\n")
    return d
