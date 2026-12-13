#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
app=".build/MAS Studio.app"
binary="$app/Contents/MacOS/MASStudio"
python=/opt/homebrew/bin/python3.13
codesign --verify --deep --strict "$app"
"$python" -I -B Integration/test_import_oga.py -v
"$python" -I -B Tests/engine.py -v
"$python" -I -B Tests/assembly.py "$app/Contents/Resources/Sources" "$binary"
"$binary" --test-studio "$PWD/Integration/examples/video_history.json"
"$binary" --test-studio "$PWD/Integration/examples/settings.json"
"$binary" --test-continuity "$PWD/Docs/Kingfisher.mp4"
