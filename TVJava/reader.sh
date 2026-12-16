#!/bin/bash
set -euo pipefail
cd "$ROOT"
exec > >(tee test.log) 2>&1
app=Payload/PanelPunkTV.app
fw="$app/Frameworks/OpenJDKRuntime.framework"
command -v xcodegen || brew install xcodegen
project="$GITHUB_WORKSPACE/PanelPunkTV"
xcodegen generate --spec "$project/project.yml"
xcodebuild -project "$project/PanelPunkTV.xcodeproj" -scheme PanelPunkTV -sdk "$SDK" \
  -configuration Release -derivedDataPath "$ROOT/derived" -arch arm64 \
  ENABLE_DEBUG_DYLIB=NO SWIFT_OPTIMIZATION_LEVEL=-Onone CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION="$GITHUB_RUN_NUMBER" build
mkdir -p Payload
ditto "$ROOT/derived/Build/Products/Release-$SDK/PanelPunkTV.app" "$app"
mkdir -p "$fw/lib/lib" "$app/Keiyoushi" "$app/Extensions"
cp engine/*.jar "$app/Keiyoushi/"
fetch_extension() {
  curl -fsSL --retry 3 "https://github.com/keiyoushi/extensions/releases/download/$2" -o "$app/Extensions/$1.apk"
  echo "$3  $app/Extensions/$1.apk" | shasum -a 256 -c -
}
fetch_extension batcave f8f1cfa-0/tachiyomi-en.batcave-v1.6.14.apk 07f967bc865e7923d0789c4769efab8b2e3a3b9d3394dbb97925a1f052b12092
fetch_extension xoxocomics f8f1cfa-1/tachiyomi-en.xoxocomics-v1.6.18.apk e5ab99b9e435429d0171b17afe6051c273751a5ad06cfe06d440e36856cc1ad0
source "$GITHUB_WORKSPACE/TVJava/framework.sh"
python3 - "$app" "$fw" "$platform" <<'PY'
import plistlib,sys
app,fw,platform=sys.argv[1:]
for folder,name,kind in [(fw,'OpenJDKRuntime','FMWK')]:
    info=dict(CFBundleExecutable=name,CFBundleName=name,CFBundlePackageType=kind,
              CFBundleIdentifier='com.panelpunk.test.'+name,CFBundleVersion='1',
              CFBundleShortVersionString='1.0',MinimumOSVersion='17.0',
              CFBundleSupportedPlatforms=[platform],UIDeviceFamily=[3])
    with open(folder+'/Info.plist','wb') as f: plistlib.dump(info,f)
PY
for bin in "$app/PanelPunkTV" "$fw/OpenJDKRuntime"; do
  xcrun vtool -show-build "$bin" | grep -E "platform +${macho}$"
done
if [[ "$SDK" == appletvos ]]; then
  zip -qry PanelPunkTV.ipa Payload
  exit
fi
codesign -fs - "$fw"
codesign -fs - "$app/PlugIns/PanelPunkTopShelf.appex"
codesign -fs - "$app"
device() {
  xcrun simctl list devices available -j | python3 -c 'import sys,json;print(next((d["udid"] for k,v in json.load(sys.stdin)["devices"].items() if "tvOS" in k for d in v),""))'
}
id=$(device)
if [[ -z "$id" ]]; then xcodebuild -downloadPlatform tvOS; id=$(device); fi
test -n "$id"
xcrun simctl bootstatus "$id" -b
xcrun simctl install "$id" "$app"
bundle=com.panelpunk.reader.tv
if [[ "${BATCAVE_CHECK:-0}" == 1 ]]; then
  data="$(xcrun simctl get_app_container "$id" "$bundle" data)"
  mkdir -p "$data/tmp"
  : > "$data/tmp/parity.txt"
  node "$GITHUB_WORKSPACE/TVJava/transfer/check.cjs" > "$data/tmp/fixture.json"
  xcrun simctl launch "$id" "$bundle" -parityCheck
  for i in {1..30}; do [[ -s "$data/tmp/parity.txt" ]] && break; sleep 1; done
  sleep 2
  xcrun simctl io "$id" screenshot "$ROOT/providers.png"
  cat "$data/tmp/parity.txt"
  echo
  xcrun simctl terminate "$id" "$bundle"
  grep -q '^PASS' "$data/tmp/parity.txt"
  for mode in full guided homeCheck appearance classic rows cinematic heroReturn edge wall detail shelves filters nav libraryRow reading roulette; do
    case "$mode" in
      full|guided) check=-readerCheck ;;
      *) check=-homeCheck; : > "$data/tmp/layout.txt" ;;
    esac
    xcrun simctl launch "$id" "$bundle" "$check" "-$mode"
    if [[ "$mode" == roulette ]]; then
      sleep 2
      xcrun simctl io "$id" screenshot "$ROOT/shuffle.png"
      sleep 3
    else
      sleep 5
    fi
    if [[ "$check" == -homeCheck ]]; then
      for i in {1..15}; do [[ -s "$data/tmp/layout.txt" ]] && break; sleep 1; done
      echo "$mode: $(cat "$data/tmp/layout.txt")" | tee -a "$ROOT/layout.log"
    fi
    xcrun simctl io "$id" screenshot "$ROOT/$mode.png"
    if [[ "$mode" == wall ]]; then
      sleep 3
      xcrun simctl io "$id" screenshot "$ROOT/motion.png"
    fi
    xcrun simctl terminate "$id" "$bundle"
  done
  grep -qx 'homeCheck: Cinematic' layout.log
  grep -qx 'appearance: Classic' layout.log
  grep -qx 'classic: Classic' layout.log
  grep -qx 'rows: Restored' layout.log
  grep -qx 'cinematic: Cinematic' layout.log
  grep -qx 'heroReturn: Focused' layout.log
  grep -qx 'edge: Focused' layout.log
  grep -qx 'wall: Focused' layout.log
  grep -qx 'nav: Focused' layout.log
  grep -qx 'libraryRow: Focused' layout.log
  grep -qx 'reading: Reading' layout.log
  grep -qx 'roulette: Punk Roulette' layout.log
  xcrun simctl launch --stderr="$ROOT/batcheck.log" "$id" "$bundle" -batCheck
  file="$(xcrun simctl get_app_container "$id" "$bundle" data)/tmp/batcheck.txt"
  for i in {1..180}; do [[ -s "$file" ]] && break; sleep 1; done
  sleep 2
  xcrun simctl io "$id" screenshot "$ROOT/batcheck.png"
  cat "$file"
  echo
  exit 0
fi
xcrun simctl launch --stdout="$ROOT/stdout.log" --stderr="$ROOT/stderr.log" "$id" "$bundle" -checkExtensions
file="$(xcrun simctl get_app_container "$id" "$bundle" data)/tmp/result.txt"
for i in {1..300}; do [[ -s "$file" ]] && break; sleep 1; done
sleep 2
xcrun simctl io "$id" screenshot "$ROOT/probe.png"
if [[ ! -s "$file" ]]; then
  cat "$ROOT"/{stdout,stderr}.log || true
  for f in "$HOME"/Library/Logs/DiagnosticReports/PanelPunkTV*.ips; do
    if [[ -f "$f" ]]; then head -c 18000 "$f" | tee "$ROOT/crash.log"; fi
  done
  xcrun simctl spawn "$id" log show --last 2m --predicate 'process == "PanelPunkTV"' > "$ROOT/device.log" || true
  tail -15 "$ROOT/device.log"
  exit 1
fi
cat "$file"
grep -q '^PASS' "$file"
# Launch the normal Home path in a second process, with a fresh JVM.
xcrun simctl terminate "$id" "$bundle" || true
xcrun simctl launch --stderr="$ROOT/home.log" "$id" "$bundle"
sleep 45
xcrun simctl io "$id" screenshot "$ROOT/home.png"
