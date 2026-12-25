#!/bin/zsh
# Exercise the debug app on a fresh, synthetic library; never ask for capture permissions.
set -euo pipefail
cd "${0:A:h}/../.."
repo="$PWD"
model="${1:-large-v3}"
scratch="$(mktemp -d /private/tmp/sozvon-library-smoke.XXXXXX)"
printf 'Smoke directory: %s\n' "$scratch"
swift build --disable-sandbox
binary="$(swift build --disable-sandbox --show-bin-path)/Sozvon"
app="$scratch/Sozvon.app"
cp -R build/Sozvon.app "$app"
cp "$binary" "$app/Contents/MacOS/Sozvon"
/usr/libexec/PlistBuddy -c 'Set CFBundleIdentifier io.github.rubikoid.sozvon.smoke' "$app/Contents/Info.plist"
codesign --force --deep --sign - "$app"
mkdir "$scratch/engine"
for cache in models hf-cache; do
    ln -s "$HOME/Library/Application Support/Sozvon/$cache" "$scratch/engine/$cache"
done
export SOZVON_LIBRARY_DIR="$scratch/library"
export SOZVON_LIBRARY_PYTHON="$repo/engine/.venv/bin/python3"
runner="$app/Contents/MacOS/Sozvon"
flags=(-engineDir "$scratch/engine" -scriptsDir "$repo/engine/bin")
"$runner" --library-smoke record "$repo/Tests/Fixtures/speaker-turns" "$model" "${flags[@]}" 2>&1 | tee "$scratch/record.log"
id="$(awk '/^SMOKE OK / { print $3 }' "$scratch/record.log")"
[[ -n "$id" ]]
"$runner" --library-smoke reopen "$id" "${flags[@]}" 2>&1 | tee "$scratch/reopen.log"
if [[ "${SOZVON_LIBRARY_HEADLESS:-}" == 1 ]]; then
    recordings="$SOZVON_LIBRARY_DIR/recordings"
    mv "$recordings" "$scratch/offline-audio"
    if "$runner" --library-smoke reopen "$id" "${flags[@]}" >"$scratch/offline.log" 2>&1; then
        mv "$scratch/offline-audio" "$recordings"
        print -u2 "Expected playback to fail with the simulated disk offline"
        exit 1
    fi
    mv "$scratch/offline-audio" "$recordings"
    grep -q 'No playable two-track fixture' "$scratch/offline.log"
    "$runner" --library-smoke reopen "$id" "${flags[@]}" 2>&1 | tee "$scratch/remount.log"
fi
