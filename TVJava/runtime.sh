#!/bin/bash
# Based on Mangatan's embedded-openjdk-ios13-v16 build. Reuse its Java
# module data only. All native code is compiled against the selected tvOS SDK.
set -euo pipefail
cd "$ROOT"
exec > >(tee runtime.log) 2>&1
brew install autoconf automake libtool make
export PATH="$(brew --prefix make)/libexec/gnubin:$(brew --prefix libtool)/libexec/gnubin:$PATH"
fetch() {
  git init -q "$1"
  git -C "$1" fetch -q --depth 1 "https://github.com/$2.git" "$3"
  git -C "$1" checkout -q --detach FETCH_HEAD
  test "$(git -C "$1" rev-parse HEAD)" = "$3"
}
fetch ffi libffi/libffi 6a99edb8082f75e523e0d6ebaba42218b80e10c8
sdk=$(xcrun --sdk "$SDK" --show-sdk-path)
target=arm64-apple-tvos17.0
if [[ "$SDK" == appletvsimulator ]]; then target+=-simulator; fi
(
  cd ffi
  bash autogen.sh
  flags="-target $target -isysroot $sdk"
  CC=clang CFLAGS="$flags" CPPFLAGS="$flags" LDFLAGS="$flags" \
    ./configure --host=aarch64-apple-darwin --prefix="$ROOT/support" --disable-shared --enable-static --disable-docs
  make -j4 install
)
fetch mobile openjdk/mobile fc10224720ee1c109b1207daeba8878822bb5363
fetch tools openjdk-mobile/ios-tools f8524c91c012040e40e7f8af34e7a0f11af0da83
for name in 8378080-zero-jni-env-lifetime ios-libjava-global-symbols ios-zero-runtime; do
  curl -fsSL "https://raw.githubusercontent.com/1Selxo/Mangatan/effe3f74adfad194cfebe69205fbac4200a70aa9/tool/openjdk/$name.patch" -o "$name.patch"
  git -C mobile apply "$ROOT/$name.patch"
done
cp tools/openjdk-ext/src/hotspot/symbol_keeper.cpp mobile/src/hotspot/os/bsd/
cd mobile
python3 "$GITHUB_WORKSPACE/TVJava/no-subprocess.py"
# Select the upstream mobile Zero configuration and use Clang's explicit tvOS triple.
bash configure --with-conf-name=tv --disable-warnings-as-errors \
  --openjdk-target=aarch64-macos-ios --with-sysroot="$sdk" \
  --with-libffi-include="$ROOT/support/include" --with-libffi-lib="$ROOT/support/lib" \
  --with-cups-include="$(xcrun --sdk macosx --show-sdk-path)/usr/include" \
  --with-extra-cflags="-target $target" --with-extra-cxxflags="-target $target" \
  --with-extra-ldflags="-target $target"
make CONF=tv static-libs-image
mkdir -p "$ROOT/vm"
lib=build/tv/images/static-libs/lib
xcrun --sdk "$SDK" clang++ -target "$target" -isysroot "$sdk" -dynamiclib \
  -Wl,-all_load "$lib/zero/libjvm.a" "$ROOT/support/lib/libffi.a" \
  "$lib"/lib{java,zip,net,nio,jimage,verify}.a -lz -framework Foundation \
  -framework CoreFoundation -framework Security \
  -Wl,-install_name,@rpath/OpenJDKRuntime.framework/OpenJDKRuntime -o "$ROOT/vm/OpenJDKRuntime"
