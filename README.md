# Sozvon

[По-русски](README.ru.md) · [User guide](docs/call-quality/local-library.md) · [Engine contract](docs/CONTRACT.md)

Sozvon records microphone and system audio separately on a Mac. It transcribes
calls locally, separates speakers and links transcript text to playback.
The same window holds calls, projects, commitments and saved voices.

## Build and run

On Apple silicon with macOS 15 or later and Xcode 26:

```sh
./build.sh                  # build/Sozvon.app
./build.sh install          # also copy it to ~/Applications
./build.sh dmg              # build/Sozvon.dmg
```

Without the configured development certificate, use `SIGN_ID=- ./build.sh`
for a local ad-hoc build. See [Signing](docs/SIGNING.md) for distribution.

1. Open **Sozvon.app**. In **Settings → Recognition**, install Whisper large-v3
   or GigaAM v4. You can record before a model is installed.
2. Start recording from the menu bar or the floating panel. Allow microphone
   and system audio access. Stop to save a draft.
3. Select the draft in **Calls**, choose **Describe…**, select a model and
   transcribe. The transcript, notes and versions stay in the local catalogue.

There is one app. It retains the previous SQLite build's preferences, bundle
ID and data directory, `~/Library/Application Support/Sozvon Library`.
Quit the old build before switching. The folder archive is not migrated
automatically. **Import** copies a compatible pair of original recordings
and their timing into a new call, not old transcripts.

## What goes online

- Installation downloads dependencies and model weights. Audio processing
  runs on the Mac.
- Optional summaries send call text and context to the configured Codex
  provider. Check that provider before enabling summaries.
- The local MCP endpoint is `http://127.0.0.1:47817/mcp`. **Settings →
  Assistants** can copy a Codex configuration including the private token.
  Connected clients can read call data and edit notes; they decide what
  to send to their own providers.

## Tests

Run `./test.sh` with [uv](https://docs.astral.sh/uv/) installed for Python,
localization and Swift checks. The [packaged quality check](docs/call-quality/candidate.md#reproduce)
runs both models on synthetic audio.

Run `tools/uitest.sh` on an Apple silicon Mac with Xcode 26 or later and an
active desktop. It builds the app and its **hosted XCTest** bundle from source,
opens real windows with a fresh library and saves window renders in the printed
`build/hosted.*/attachments/` directory. No Accessibility, Screen Recording
or UI Automation grants are needed. The PNGs are AppKit renders, not desktop
captures: the draft banner may appear as a black bar in them.

By default, test windows are transparent, ignore physical clicks and don't take
focus. Run `tools/uitest.sh --interactive` to watch the tests in the foreground.

The tests check call selection and the detail card that appears, sidebar
navigation and the new project sheet, Settings tabs and the Record capsule.
The capsule test simulates window displacement during a press, not a physical
drag by WindowServer. It replaces the recording action with a counter.

The same command runs under Xcode locally and in CI (`Sozvon.xcresult` and
`summary.json`). Inside Codex Seatbelt, where `testmanagerd` is unavailable,
the test app runs the same embedded suite and writes `test.log` instead.
Add scenarios to [HostedUITests](tools/uitest/HostedUITests.swift).

## License

[MIT](LICENSE). Model licenses: Whisper (MIT), pyannote (MIT, CC BY 4.0), GigaAM (MIT).
