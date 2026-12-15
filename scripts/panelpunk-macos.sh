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
  DEVELOPMENT_TEAM= SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=incremental TARGETED_DEVICE_FAMILY=1,2 SUPPORTS_MACCATALYST=YES \
  YOMI_EMBED_KEIYOUSHI=NO 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PANELPUNK_SIDELOAD' build
app="$out/Build/Products/Release-maccatalyst/Yomi.app"
xcrun vtool -show-build "$app/Contents/MacOS/Yomi" | grep MACCATALYST
for key in CFBundleName CFBundleDisplayName; do
  plutil -replace "$key" -string PanelPunk "$app/Contents/Info.plist"
done
stage="$(mktemp -d "$out/stage.XXXXXX")"
mv "$app" "$stage/PanelPunk.app"
app="$stage/PanelPunk.app"
verify_app() (
set -euo pipefail
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
if [[ "${PANELPUNK_SMOKE:-0}" == 1 ]]; then
  marker=PANELPUNK_DATABASE_READY
  [[ "$1" != PanelPunk-Mac ]] || marker=PANELPUNK_ENGINE_READY
  "$app/Contents/MacOS/Yomi" -panelpunk-smoke >"$out/startup.log" 2>&1 &
  pid=$!
  trap 'kill -KILL "$pid" 2>/dev/null || true' EXIT
  for ((i=0; i<60; i++)); do
    kill -0 "$pid" 2>/dev/null || break
    grep -q "$marker" "$out/startup.log" && break
    sleep 1
  done
  cat "$out/startup.log"
  grep -q "$marker" "$out/startup.log"
  sleep 3
  kill -0 "$pid"
fi
ditto -c -k --keepParent "$app" "$out/$1.zip"
)
verify_app PanelPunk-Reader
if [[ "${PANELPUNK_MAC_RUNTIME:-0}" == 1 ]]; then
  export KEIYOUSHI_POC_WORK="$out/java-work"
  bash scripts/panelpunk-mac-runtime.sh "$app/Contents/Resources/Keiyoushi"
  verify_app PanelPunk-Mac
fi
