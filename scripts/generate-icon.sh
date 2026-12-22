#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Assets .build/module-cache
xcrun swiftc -O -module-cache-path "$PWD/.build/module-cache" scripts/GenerateAppIcon.swift -o .build/generate-app-icon
.build/generate-app-icon .build/AppIcon.iconset
iconutil -c icns .build/AppIcon.iconset -o Assets/AppIcon.icns
cp .build/AppIcon.iconset/icon_512x512@2x.png Assets/AppIcon.png
cp .build/AppIcon.iconset/icon_128x128@2x.png Assets/AppIcon-preview.png
echo "Generated the waveform app icon."
