#!/bin/bash
# One app-hosted XCTest bundle. No system event posting or screen recording.
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )) || [[ $# == 1 && $1 != --interactive ]]; then
    echo "Usage: tools/uitest.sh [--interactive]" >&2
    exit 64
fi
mkdir -p build
run=$(mktemp -d "$PWD/build/hosted.XXXXXXXX")
derived="$PWD/build/hosted-derived"
mkdir "$run/attachments"
echo "Hosted XCTest: $run"
flags=(-quiet -project tools/uitest/SozvonUI.xcodeproj -scheme SozvonHosted
    -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO
    -derivedDataPath "$derived" SOZVON_RUN_DIR="$run")
if (( $# == 0 )); then
    flags+=('SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SOZVON_BACKGROUND_TESTS')
fi

if [[ "${CODEX_SANDBOX:-}" == seatbelt ]]; then
    # SwiftUI macros cannot start another sandbox inside Seatbelt. The outer sandbox stays on.
    xcodebuild build-for-testing "${flags[@]}" "OTHER_SWIFT_FLAGS=-Xfrontend -disable-sandbox"
    app="$derived/Build/Products/Debug/Sozvon.app"
    codesign --verify --strict --deep "$app"
    # Text fields can repeat the same denied ViewBridge lookup thousands of times.
    SOZVON_LIBRARY_DIR="$run/library" "$app/Contents/MacOS/Sozvon" --run-hosted-tests \
        -engineDir "$run/library/engine" -AppleLanguages '(ru)' 2>&1 |
        awk '/NSXPCSharedListener.*com.apple.view-bridge.*Connection invalid/ && ++n > 1 { next }
             { print; fflush() }
             END { if (n > 1) print "ViewBridge message repeated", n - 1, "times" }' |
        tee "$run/test.log"
else
    result="$run/Sozvon.xcresult"
    status=0
    xcodebuild test "${flags[@]}" -resultBundlePath "$result" || status=$?
    if [[ -f "$result/Info.plist" ]]; then
        xcrun xcresulttool get test-results summary --path "$result" > "$run/summary.json"
    fi
    if [[ $status != 0 ]]; then exit "$status"; fi
    if [[ $(plutil -extract skippedTests raw "$run/summary.json") != 0 ]]; then
        echo "Skipped hosted tests. See $result" >&2
        exit 1
    fi
fi

# Closing the app early can return 0 without completing XCTest. Each case must leave evidence.
for shot in calls-5 new-project settings-rapid capsule transcript-light transcript-dark transcript-confirmed \
            voice-links voice-linked-call voice-cancel voice-confirm voice-remaining voice-transcript; do
    if [[ ! -s "$run/attachments/$shot.png" ]]; then
        echo "Incomplete hosted run: missing $shot.png in $run/attachments" >&2
        exit 1
    fi
done
