#!/usr/bin/env bash
# OpenCode Go usage button -- installer (macOS/Linux)
# Copies the plugin into the global OpenCode config (server half) and into the
# desktop app's data dir (Psychoscript window half: plugin.toml + init.js).
# (/usage was removed: superseded by the pill dialog + palette command.)
# Run from this folder:  bash install.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cfg="$HOME/.config/opencode"

if [ "$(uname -s)" = "Darwin" ]; then
  data="$HOME/Library/Application Support/rune-opencode.stable"
  if [ ! -d "$data" ]; then
    alt="$(ls -d "$HOME/Library/Application Support"/rune-opencode* 2>/dev/null | head -n 1 || true)"
    data="${alt:-$HOME/Library/Application Support/rune-opencode}"
  fi
else
  data="${XDG_DATA_HOME:-$HOME/.local/share}/rune-opencode.stable"
  if [ ! -d "$data" ]; then
    alt="$(ls -d "${XDG_DATA_HOME:-$HOME/.local/share}"/rune-opencode* 2>/dev/null | head -n 1 || true)"
    data="${alt:-${XDG_DATA_HOME:-$HOME/.local/share}/rune-opencode}"
  fi
fi

echo "== 1/3 copy server plugin =="
mkdir -p "$cfg/plugins/go-usage"
cp "$here/plugins/go-usage/server.ts" "$here/plugins/go-usage/tui.tsx" \
   "$here/plugins/go-usage/package.json" "$cfg/plugins/go-usage/"
# Drop the retired Electron GUI bundle so the server stops warning about it.
rm -rf "$cfg/plugins/go-usage/dist" "$cfg/plugins/go-usage/src"
rm -f "$cfg/plugins/go-usage/vite.config.ts"

echo "== 2/3 npm install =="
cd "$cfg/plugins/go-usage"
npm install --no-audit --no-fund

echo "== 3/3 copy Psychoscript GUI plugin =="
mkdir -p "$data/plugins/go-usage"
cp "$here/plugins/go-usage/plugin.toml" "$here/plugins/go-usage/init.js" \
   "$data/plugins/go-usage/"

mkdir -p "$cfg/scripts"
cp "$here/scripts/update-desktop.ps1" "$here/scripts/register-update-task.ps1" \
   "$here/scripts/check-admin.ps1" "$here/scripts/restart-desktop.ps1" \
   "$here/scripts/go-key-rescue.py" \
   "$cfg/scripts/" 2>/dev/null || true

echo ""
echo "DONE. Restart OpenCode Desktop, approve the plugin prompt on first run,"
echo "then look for 'Usage: N%' in the session header."
