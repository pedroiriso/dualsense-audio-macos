#!/bin/bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app="${repo_root}/build/DualSense Audio.app"
mkdir -p "${app}/Contents/MacOS"
install -m 644 "${repo_root}/app/Info.plist" "${app}/Contents/Info.plist"
swiftc -O -parse-as-library -framework AppKit -framework CoreAudio \
    "${repo_root}/app/DualSenseAudioApp.swift" -o "${app}/Contents/MacOS/DualSense Audio"
codesign --force --sign - "${app}"
echo "Built ${app}"
