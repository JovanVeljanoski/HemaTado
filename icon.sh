#!/bin/bash
set -eu
{ sed '/final class Chart/,$d' Sources/Chart.swift; sed -n '/^func mark(/,/^}/p' Sources/Interface.swift; cat Icon.swift; } > build/Icon.swift
swift -target arm64-apple-macos15.0 build/Icon.swift
