#!/bin/bash
set -eu
cd "$(dirname "$0")"/..
.tools/sim/bin/python Tests/simulator.py >build/simulator.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for i in {1..50}; do grep -q '^ready' build/simulator.log && break; sleep .1; done
grep -q '^ready' build/simulator.log || { cat build/simulator.log;exit 1; }
./build/check "$@"
