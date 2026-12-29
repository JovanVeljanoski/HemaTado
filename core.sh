#!/bin/sh
set -eu
cd engine
export PATH="$PWD/../.tools:$PATH"
blood check
blood test
blood build engine --release --opt z --emit staticlib -o ../build/libengine.a --emit-header ../build/engine.h
