#!/bin/zsh
# Runs the tool as its own app (so macOS grants Bluetooth to it) and prints its output.
DIR="${0:A:h}"; OUT=$(mktemp)
open -W -n "$DIR/CMFControl.app" --stdout "$OUT" --stderr "$OUT" --args "$@"
cat "$OUT"; rm -f "$OUT"
