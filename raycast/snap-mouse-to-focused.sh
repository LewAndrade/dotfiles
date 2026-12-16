#!/usr/bin/env bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Snap Mouse to Focused Window
# @raycast.mode silent

# Optional parameters:
# @raycast.icon 🖱️
# @raycast.packageName Keyboard

set -euo pipefail

BIN="${HOME}/.local/bin/snap-mouse-to-focused"
SRC="${HOME}/dotfiles/scripts/.local/bin/snap-mouse-to-focused.swift"

if [[ ! -x "$BIN" ]] || [[ "$SRC" -nt "$BIN" ]]; then
  mkdir -p "$(dirname "$BIN")"
  swiftc -O "$SRC" -o "$BIN"
fi

"$BIN"
