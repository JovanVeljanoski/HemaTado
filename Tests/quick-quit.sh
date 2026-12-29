#!/bin/bash
set -eu
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}" CLANG_MODULE_CACHE_PATH=$PWD/.tools/modules
swiftc -D SMOKE -target arm64-apple-macos15.0 -I build -import-objc-header build/engine.h Sources/*.swift build/libengine.a build/BigInt.o -o build/QuickQuit
