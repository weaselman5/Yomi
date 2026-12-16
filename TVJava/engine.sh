#!/bin/bash
set -euo pipefail
export KEIYOUSHI_POC_WORK="$RUNNER_TEMP/java-build"
KEIYOUSHI_TV_MODELS=1 KEIYOUSHI_JARS_ONLY=1 bash scripts/keiyoushi-poc/setup.sh
out="$RUNNER_TEMP/engine"
mkdir -p "$out"
cp "$KEIYOUSHI_POC_WORK"/M-Extension-Server/server/build/MExtensionServer-*.jar "$out/MExtensionServer.jar"
cp "$KEIYOUSHI_POC_WORK/harness/java-logging-shim.jar" "$out/"
unzip -Z1 "$out/MExtensionServer.jar" > "$RUNNER_TEMP/classes"
grep -qx 'mextensionserver/YomiHost.class' "$RUNNER_TEMP/classes"
if grep -q '^org/schabi/' "$RUNNER_TEMP/classes"; then exit 1; fi
