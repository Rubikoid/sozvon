# Using Sozvon

Build with `./build.sh` (or `SIGN_ID=- ./build.sh` for local ad-hoc signing)
and open **build/Sozvon.app**. There is one application. It keeps the bundle ID
`io.github.rubikoid.sozvon.library` and the data directory of the former
Library build, `~/Library/Application Support/Sozvon Library`. Quit that
build before launching this one. No database move or archive scan is needed.

The catalogue, recordings, voice references and new engine installs use this
directory. If available, Sozvon can reuse an existing Python environment and
downloaded models in `~/Library/Application Support/Sozvon`. It does not
install anything there. Recording does not require a model.

Start a recording or use **Settings → General → Permissions** to request
**Microphone** and **System Audio Recording Only**. If system audio is
denied, enable **Sozvon** under Privacy & Security → Screen & System Audio
Recording, in the audio-only list. Screen Recording is not required.

Stopping saves a draft without opening a window or changing the selected
call. Select a draft and choose **Describe… → Transcribe** to start audio
preparation, diarization and recognition. **Later** keeps your entries
without starting processing, even after a restart.

## Where to find things

- Switch between **Calls**, **Projects**, **Commitments**, and **Voices** in the
  sidebar. The search and call list stay below the section links, so you
  can open a call from any section. Projects includes their vocabularies;
  opening a commitment returns to its call. Opening a specific call
  removes only the filters that hide it. Settings is still a separate window.
- **Settings → Recognition** installs Whisper large-v3 or GigaAM v4. The
  picker there chooses what to install, not the default for future calls.
  Choose which model to use in the confirmation form for each call. New
  forms start with Whisper large-v3.
- **Voices** manages saved voices and reference clips. **Settings → General → Voices**
  opens the same section. In a call, use **Identify Speaker** on a speaker's
  name to open **Who is this?**. Choose an existing person, enter a name for
  a new person, or leave the speaker unidentified. Naming an existing unnamed
  voice uses the same voice in all calls; assigning it affects only this call.
  Check **Use excerpts from this call for future recognition** to add a reference
  sample. If the sample fails, the identity stays saved; retry with **Save**
  or leave the sheet without a sample with **Cancel**.
- **Settings → Assistants** holds Codex settings, including `CODEX_HOME` and
  its environment. With summaries enabled, choose a **Summary model** and
  click **Save**. **Codex default** follows the profile. Refresh the list
  after editing the profile or environment. **Check Codex** uses the current
  selection even before saving. This tab also shows MCP status and **Copy TOML for Codex**.
  The endpoint is `http://127.0.0.1:47817/mcp` and uses this library's
  token. Nothing edits client configuration.
  An occupied port is reported rather than using another server.
- In a call, use **Microphone**, **Speaker**, or **Mix** just above the
  player. Switching source retains the current position and play/pause
  state. Click a timestamp next to **Bookmarks** to jump to it.
- **Copy** uses the active tab: Markdown for the summary, plain text for the
  transcript. **Markdown** exports the whole call, including the transcript
  and notes. Both use the same summary with decisions, task checkboxes
  reflecting current status, and open questions.
- Use the call toolbar to open **Versions** and project settings or refresh
  the **Summary** (circular arrow).
  The history can rerun diarization against the selected version's ASR,
  or rerun ASR with another model. A failed rerun leaves the previous full
  text usable.
- In the **Transcript** tab, press **⌘F** to find words in the call.
  **⌥⌘F** always searches across calls.

The import button above the calls list makes a new call from a compatible
`mic.m4a` / `system.m4a` pair and its capture timing; it does not load old
transcripts or move the originals.

## Local checks

```sh
./test.sh
./build.sh
SOZVON_LIBRARY_HEADLESS=1 tools/call-quality/smoke_app.sh large-v3
```

`SOZVON_LIBRARY_DIR` can explicitly point the app at an absolute test
directory. The packaged release scorer additionally requires headless
`score`, a new empty directory under the system temporary directory and
an unmodified checked-in synthetic copy next to it. It rejects ordinary
library paths and other audio. The [quality runner](candidate.md#reproduce)
sets this up and uses the optimized packaged executable and embedded engine.

The debug headless app smoke copies a synthetic pair into the catalogue
finalization path, confirms that all stages wait for approval, reopens the same
SQLite ID, checks composition and seek with the normal AVPlayer wrapper,
and simulates a directory that goes offline and returns. It does not prove
a physical remount, audio capture from a Mac, or GUI accessibility.

For actual HTTP and Codex checks, use temporary directories. Here
`$test_engine_data` contains symlinks only to the installed `models` and
`hf-cache`, and `$test_library` is a new path with an existing temporary parent:

```sh
debug="$(swift build --disable-sandbox --show-bin-path)/Sozvon"
engine/.venv/bin/python tools/call-quality/smoke_mcp.py \
  "build/Sozvon.app" "$test_engine_data" "$test_library" "$debug"
engine/.venv/bin/python tools/call-quality/smoke_codex.py \
  "$debug" "$(mktemp -d /private/tmp/sozvon-codex-smoke.XXXXXX)"
```

The MCP smoke runs the embedded transport with the packaged executable on
a disposable port. The debug executable only seeds the synthetic summary
and voice; HTTP tool requests go through the packaged executable. The
Codex smoke uses only local mock providers and verifies two profiles,
literal environment values and no effective tools. An untested Codex CLI
version fails instead of running a less restrictive command.

The package and headless checks are not a substitute for opening the app,
starting and stopping a real recording, and listening to both tracks on
the target Mac.
