#!/bin/bash
# Run this yourself: `lidawake install` asks for your admin password (sudo).
set -euo pipefail
cd "$(dirname "$0")/.."

bash scripts/build-app.sh
BIN="$(swift build -c release --show-bin-path)"   # build-app.sh already built release

mkdir -p "$HOME/Applications" "$HOME/.local/bin"
rm -rf "$HOME/Applications/LidAwake.app"
cp -R build/LidAwake.app "$HOME/Applications/LidAwake.app"
cp "$BIN/lidawake" "$HOME/.local/bin/lidawake"

"$HOME/.local/bin/lidawake" install
open "$HOME/Applications/LidAwake.app"
