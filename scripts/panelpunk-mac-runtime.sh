#!/bin/bash
# Embed a private Java 21 runtime. No system Java installation needed at launch.
set -euo pipefail
cd "$(dirname "$0")/.."
payload="${1:?Destination inside the Mac app}"
work="${KEIYOUSHI_POC_WORK:?Choose a dedicated build workspace}"
PANELPUNK_MAC=1 bash scripts/keiyoushi-poc/setup.sh
jars=("$work"/M-Extension-Server/server/build/MExtensionServer-*.jar)
[[ ${#jars[@]} == 1 && -f "${jars[0]}" ]]
unzip -Z1 "${jars[0]}" > "$work/classes.txt"
if grep -q '^org/schabi/' "$work/classes.txt"; then
  echo "Unexpected NewPipe classes" >&2
  exit 1
fi
grep -qx 'mextensionserver/YomiHost.class' "$work/classes.txt"
mkdir -p "$payload"
cp "${jars[0]}" "$payload/MExtensionServer.jar"
cp "$work/harness/java-logging-shim.jar" "$payload/"
ditto "$work/jre-base" "$payload/runtime"
find "$payload/runtime" -type f \( -name '*.dylib' -o -path '*/bin/*' \) -exec codesign --force --sign - {} \;
"$payload/runtime/bin/java" -version
