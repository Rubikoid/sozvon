# Sozvon: Swift and Python

The macOS app owns capture, playback, the SQLite catalogue, processing jobs,
attribution, transcript versions and Codex summaries. Python provides local
model inference and HTTP transport. It does not maintain a second catalogue.

## 1. Storage

The default root is `~/Library/Application Support/Sozvon Library`.
An explicit `SOZVON_LIBRARY_DIR` must be absolute. `calls.sqlite3` is the
catalogue; `recordings/` contains originals. One GUI instance owns a root.
Import reads a selected microphone/system pair and its timing metadata
without writing into the source directory.

Settings installs into `<root>/engine`. Swift copies packaged code and
the dependency lock there, then runs `setup.sh` with `SOZVON_MODEL` set to
`large-v3` or `gigaam-v4`. An existing Python environment, ASR weights
or diarization cache under `~/Library/Application Support/Sozvon` can be
reused independently. Packaged workers always come from the app bundle.

## 2. Worker environment

- `SOZVON_DATA_DIR`: worker data directory. Installer settings come from
  the process environment before the engine's `.env`.
- `SOZVON_UI_LANG`: message language. `SOZVON_THREADS`: optional CPU limit.
- `SOZVON_LIBRARY_MODEL_DATA`: root containing the selected ASR model.
  `SOZVON_LIBRARY_HF_CACHE` and `HF_HUB_CACHE`: diarization and voice cache.
  Inference runs with `HF_HUB_OFFLINE=1`.
- `SOZVON_PYANNOTE_TAR`: bundled diarization archive for installation.

## 3. One inference per process

Swift creates `work/<lease>/` and runs
`python bin/call_inference.py request.json response.json` with paths to
the two files. The request has a `step`, prepared `tracks` and stage inputs.
Supported steps are `echo`, `diarize`, `words`, `voices` and `sample`.

Exit 0 returns JSON with `model`, `revision` and `result`. Timings refer to
the prepared tracks. Worker exceptions return a nonzero exit and, when
available, a JSON `failure` string. Swift handles failures and removes
temporary files. See [the controller](../Sources/Sozvon/LibraryPipelineController.swift)
and [the worker](../engine/sozvon_engine/call_inference.py).

## 4. Local MCP

Swift launches `bin/library_mcp.py` with `SOZVON_LIBRARY_EXECUTABLE`,
`SOZVON_LIBRARY_DIR`, `SOZVON_MCP_PORT` (47817) and `SOZVON_MCP_TOKEN`
(from `<root>/.mcp-token`). The server binds loopback, reports
`SOZVON_LIBRARY_MCP_BOUND` on stdout and exits with 73 for an occupied port.

Each HTTP tool invokes `Sozvon --library-rpc <root> <tool>` with a JSON
object on stdin. Swift opens the existing database and writes JSON to stdout
on success, or a diagnostic to stderr on failure. The eight tools are
`list_calls`, `get_call`, `search_calls`, `list_profiles`, `get_person`,
`get_commitments`, `add_note` and `delete_note`. See [the transport](../engine/bin/library_mcp.py)
and [the implementation](../Sources/SozvonCore/LibraryMCP.swift).
