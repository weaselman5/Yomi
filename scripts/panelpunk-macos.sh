#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:?Pass an absolute derived data directory}"
[[ "$out" == /* ]]
if [[ ! -f Yomi/Config/AppSecrets.swift ]]; then
  cp Yomi/Config/AppSecrets.swift{.template,}
fi
swift scripts/panelpunk-brand.swift
xcodebuild -project Yomi.xcodeproj -scheme Yomi -configuration Release \
  -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' \
  -derivedDataPath "$out" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  DEVELOPMENT_TEAM= TARGETED_DEVICE_FAMILY=1,2 SUPPORTS_MACCATALYST=YES \
  YOMI_EMBED_KEIYOUSHI=NO 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PANELPUNK_SIDELOAD' build
app="$out/Build/Products/Release-maccatalyst/Yomi.app"
xcrun vtool -show-build "$app/Contents/MacOS/Yomi" | grep MACCATALYST
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" "$out/PanelPunk-Mac.zip"
