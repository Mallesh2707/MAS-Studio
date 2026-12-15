#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build/modules
cache="$PWD/.build/modules"
app="$PWD/.build/MAS Studio.app"
contents="$app/Contents"
assets="$contents/Resources"
mkdir -p "$contents/MacOS" "$assets/Sources" "$assets/Engine" "$assets/Integration/examples" "$assets/Integration/Upstream" .build/Studio.iconset
cp Sources/worker.py Sources/assembler.py Sources/local_voice.py Sources/court_voice.py Sources/audit.py "$assets/Sources/"
cp Engine/render.py Engine/detail.py "$assets/Engine/"
cp Integration/import_oga.py "$assets/Integration/"
cp Integration/examples/video_history.json Integration/examples/settings.json "$assets/Integration/examples/"
cp Integration/Upstream/wan2gpCatalog.js Integration/Upstream/LICENSE "$assets/Integration/Upstream/"
cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MAS Studio</string>
  <key>CFBundleDisplayName</key><string>MAS Studio</string>
  <key>CFBundleExecutable</key><string>MASStudio</string>
  <key>CFBundleIdentifier</key><string>studio.magicastra.mas-desktop</string>
  <key>CFBundleIconFile</key><string>Studio</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>4</string>
  <key>CFBundleShortVersionString</key><string>2.2</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>Read the local MagicAstra engine and model files you installed.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Read your selected projects and local review cuts.</string>
</dict></plist>
PLIST
xcrun swiftc -module-cache-path "$cache" Tools/MakeIcon.swift -o .build/MakeIcon
.build/MakeIcon .build/Studio.iconset
if [ ! -f "$assets/Studio.icns" ] || [ Tools/MakeIcon.swift -nt "$assets/Studio.icns" ]; then
    iconutil -c icns .build/Studio.iconset -o "$assets/Studio.icns"
fi
xcrun swiftc -module-cache-path "$cache" -parse-as-library Sources/*.swift -o "$contents/MacOS/MASStudio"
plutil -lint "$contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
printf 'Built %s\n' "$app"
