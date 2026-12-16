# Sourced by test.sh and reader.sh with fw and SDK set.
target=arm64-apple-tvos17.0
platform=AppleTVOS; macho=TVOS
if [[ "$SDK" == appletvsimulator ]]; then target+=-simulator; platform=AppleTVSimulator; macho=TVOSSIMULATOR; fi
sdk=$(xcrun --sdk "$SDK" --show-sdk-path)
lib=vm
xcrun --sdk "$SDK" clang++ -target "$target" -isysroot "$sdk" -dynamiclib \
  -Wl,-all_load "$lib/libjvm.a" "$lib/libffi.a" \
  "$lib"/lib{java,zip,net,nio,jimage,verify}.a -lz -framework Foundation \
  -framework CoreFoundation -framework Security \
  -Wl,-install_name,@rpath/OpenJDKRuntime.framework/OpenJDKRuntime -o "$fw/OpenJDKRuntime"
curl -fsSL https://github.com/1Selxo/Mangatan/releases/download/embedded-openjdk-ios13-v16/java_bundle-device.zip -o data.zip
echo '15369b9bb9dfdd400c18c56b30e2f6cf316b81d4e0bae5ddd6b1fe72355c4b0b  data.zip' | shasum -a 256 -c -
unzip -q data.zip
cp -R java_bundle-device/lib/{modules,tzdb.dat,security} "$fw/lib/lib/"
cp -R java_bundle-device/{conf,release} "$fw/lib/"
