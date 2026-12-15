#!/bin/bash
set -euo pipefail
cd "$ROOT"
exec > >(tee test.log) 2>&1
app=Payload/JavaProbe.app
fw="$app/Frameworks/OpenJDKRuntime.framework"
mkdir -p "$fw/lib/lib"
cp vm/OpenJDKRuntime "$fw/"
target=arm64-apple-tvos17.0
platform=AppleTVOS
if [[ "$SDK" == appletvsimulator ]]; then target+=-simulator; platform=AppleTVSimulator; fi
curl -fsSL https://github.com/1Selxo/Mangatan/releases/download/embedded-openjdk-ios13-v16/java_bundle-device.zip -o data.zip
echo '15369b9bb9dfdd400c18c56b30e2f6cf316b81d4e0bae5ddd6b1fe72355c4b0b  data.zip' | shasum -a 256 -c -
unzip -q data.zip
cp -R java_bundle-device/lib/{modules,tzdb.dat,security} "$fw/lib/lib/"
cp -R java_bundle-device/{conf,release} "$fw/lib/"
javac --release 21 -d . "$GITHUB_WORKSPACE/TVJava/Probe.java"
jar cf "$app/probe.jar" Probe.class
xcrun --sdk "$SDK" clang -target "$target" -isysroot "$(xcrun --sdk "$SDK" --show-sdk-path)" \
  -fobjc-arc -framework UIKit -framework Foundation -I"$GITHUB_WORKSPACE/Yomi/Features/Keiyoushi/JNI" \
  "$GITHUB_WORKSPACE/TVJava/main.m" -o "$app/JavaProbe"
python3 - "$app" "$fw" "$platform" <<'PY'
import plistlib,sys
app,fw,platform=sys.argv[1:]
for folder,name,kind in [(app,'JavaProbe','APPL'),(fw,'OpenJDKRuntime','FMWK')]:
    info=dict(CFBundleExecutable=name,CFBundleName=name,CFBundlePackageType=kind,
              CFBundleIdentifier='com.panelpunk.test.'+name,CFBundleVersion='1',
              CFBundleShortVersionString='1.0',MinimumOSVersion='17.0',
              CFBundleSupportedPlatforms=[platform],UIDeviceFamily=[3])
    if folder==app: info.update(UILaunchScreen={},CFBundleDisplayName='PanelPunk Java Test')
    with open(folder+'/Info.plist','wb') as f: plistlib.dump(info,f)
PY
for bin in "$app/JavaProbe" "$fw/OpenJDKRuntime"; do
  xcrun vtool -show-build "$bin" | grep -i "platform $(echo "${platform#Apple}" | sed s/TVSimulator/TVOSSIMULATOR/)"
done
if [[ "$SDK" == appletvos ]]; then
  zip -qry JavaProbe.ipa Payload
  exit
fi
codesign -fs - "$fw"
codesign -fs - "$app"
device() {
  xcrun simctl list devices available -j | python3 -c 'import sys,json;print(next((d["udid"] for k,v in json.load(sys.stdin)["devices"].items() if "tvOS" in k for d in v),""))'
}
id=$(device)
if [[ -z "$id" ]]; then xcodebuild -downloadPlatform tvOS; id=$(device); fi
test -n "$id"
xcrun simctl bootstatus "$id" -b
xcrun simctl install "$id" "$app"
bundle=com.panelpunk.test.JavaProbe
xcrun simctl launch --stderr="$ROOT/stderr.log" "$id" "$bundle"
file="$(xcrun simctl get_app_container "$id" "$bundle" data)/tmp/result.txt"
for i in {1..60}; do [[ -s "$file" ]] && break; sleep 1; done
sleep 2
xcrun simctl io "$id" screenshot "$ROOT/probe.png"
cat "$file"
grep -q '^PASS' "$file"
