#!/bin/bash
# Run this yourself: `lidawake install` asks for your admin password (sudo).
set -euo pipefail
cd "$(dirname "$0")/.."

bash scripts/build-app.sh
BIN="$(swift build -c release --show-bin-path)"   # build-app.sh already built release

mkdir -p "$HOME/Applications" "$HOME/.local/bin"

# Free any lease held through the old binary before replacing it.
if [ -x "$HOME/.local/bin/lidawake" ]; then
  "$HOME/.local/bin/lidawake" release --all || true
fi

# Fresh inode for the CLI: overwriting a signed binary in place makes macOS SIGKILL it.
install -m 0755 "$BIN/lidawake" "$HOME/.local/bin/lidawake.new"
mv -f "$HOME/.local/bin/lidawake.new" "$HOME/.local/bin/lidawake"

# Quit the running app, then copy a fresh bundle.
osascript -e 'quit app "LidAwake"' || true
rm -rf "$HOME/Applications/LidAwake.app"
cp -R build/LidAwake.app "$HOME/Applications/LidAwake.app"

"$HOME/.local/bin/lidawake" install
open "$HOME/Applications/LidAwake.app"
