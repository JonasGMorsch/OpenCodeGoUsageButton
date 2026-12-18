#!/usr/bin/env bash
# OpenCode Go usage button -- updater (macOS/Linux)
# Fast path: if the installed copies match this folder, does nothing.
# Otherwise runs install.sh.
# Run from this folder:  bash update.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
plug="$HOME/.config/opencode/plugins/go-usage"
if [ "$(uname -s)" = "Darwin" ]; then
  data="$HOME/Library/Application Support/rune-opencode.stable"
  [ -d "$data" ] || data="$HOME/Library/Application Support/rune-opencode"
else
  data="${XDG_DATA_HOME:-$HOME/.local/share}/rune-opencode.stable"
  [ -d "$data" ] || data="${XDG_DATA_HOME:-$HOME/.local/share}/rune-opencode"
fi
gui="$data/plugins/go-usage"

same() { [ -f "$1" ] && [ -f "$2" ] && [ "$(sha256sum < "$1" | cut -d' ' -f1)" = "$(sha256sum < "$2" | cut -d' ' -f1)" ]; }

current=1
for f in server.ts tui.tsx package.json; do
  same "$here/plugins/go-usage/$f" "$plug/$f" || { current=0; break; }
done
if [ "$current" -eq 1 ]; then
  for f in plugin.toml init.js; do
    same "$here/plugins/go-usage/$f" "$gui/$f" || { current=0; break; }
  done
fi
if [ "$current" -eq 1 ]; then
  for f in update-desktop.ps1 register-update-task.ps1 check-admin.ps1 restart-desktop.ps1 go-key-rescue.py; do
    same "$here/scripts/$f" "$HOME/.config/opencode/scripts/$f" || { current=0; break; }
  done
fi
if [ "$current" -eq 1 ] && [ ! -d "$plug/dist" ]; then
  echo 'Up to date: installed copies match this folder.'
  exit 0
fi
echo 'Update needed: running full install.'
bash "$here/install.sh"
