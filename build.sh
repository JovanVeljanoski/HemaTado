#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"
export XDG_CACHE_HOME="$PWD/.tools/cache" CLANG_MODULE_CACHE_PATH="$PWD/.tools/modules"
mkdir -p build .tools
if [[ ! -x .tools/blood ]]; then
  (cd .tools && curl -fsSL --max-filesize 155000000 -o blood.tar.gz https://github.com/anomalyco/blood/releases/download/v0.0.26/blood-0.0.26-macos-arm64.tar.gz &&
   echo 'd057a989731a975d68da322a5cee546b72dff5a0553ae9a7df0bf3cdbe2bf028  blood.tar.gz' | shasum -a 256 -c - && tar xzf blood.tar.gz)
fi
if [[ ! -d .tools/BigInt-5.7.0 ]]; then
  (cd .tools && curl -fsSL --max-filesize 5000000 -o BigInt.tar.gz https://codeload.github.com/attaswift/BigInt/tar.gz/refs/tags/v5.7.0 &&
   echo '409dcc93777d7e96c9a6fb5b73a416e901b95bb7172f2e852ec4d8bfd569fb0d  BigInt.tar.gz' | shasum -a 256 -c - && tar xzf BigInt.tar.gz)
fi
sh core.sh
flags=(-target arm64-apple-macos15.0 -Osize -whole-module-optimization -swift-version 5)
if [[ ! -f build/BigInt.o ]]; then
  swiftc "${flags[@]}" -parse-as-library -emit-module -module-name BigInt -emit-module-path build/BigInt.swiftmodule -emit-object .tools/BigInt-5.7.0/Sources/*.swift -o build/BigInt.o
fi
app=HemaTado.app/Contents
mkdir -p "$app"/{MacOS,Resources}
cp Info.plist "$app/"
cp Credits.rtf "$app/Resources/"
cp .tools/BigInt-5.7.0/LICENSE* "$app/Resources/BigInt.txt"
cp .tools/LICENSE "$app/Resources/Blood.txt"
swiftc "${flags[@]}" -I build -import-objc-header build/engine.h Sources/*.swift build/libengine.a build/BigInt.o -Xlinker -dead_strip -Xlinker -no_exported_symbols -o "$app/MacOS/HemaTado"
strip -x "$app/MacOS/HemaTado"
bash icon.sh
codesign --force --sign - HemaTado.app
du -sh HemaTado.app
