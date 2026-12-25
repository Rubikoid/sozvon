#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
echo "==> Python"
# ffmpeg from imageio-ffmpeg, as in setup.sh (a clean machine, e.g. CI, has no other)
(cd engine && uv sync --frozen -q && { [ -x .venv/bin/ffmpeg ] || ln -sf "$(.venv/bin/python -c 'import imageio_ffmpeg; print(imageio_ffmpeg.get_ffmpeg_exe())')" .venv/bin/ffmpeg; })
(cd engine && uv run --frozen pytest -q tests ../tools/call-quality/test_score.py)
echo "==> Localization"
python3 tools/l10n.py check | tail -1
echo "==> Swift"
swift test --disable-sandbox
