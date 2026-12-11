#!/bin/zsh
# Compiles the protocol drivers with the test file and runs it.
set -e
cd "${0:A:h}/.."
OUT=$(mktemp -d)/tests
swiftc -swift-version 5 -target arm64-apple-macos14.0 Sources/Driver.swift Sources/NothingDriver.swift \
  Sources/SoundcoreDriver.swift Sources/RealmeDriver.swift tests/main.swift -o "$OUT"
"$OUT"
