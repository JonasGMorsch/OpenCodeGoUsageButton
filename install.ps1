# OpenCode Go usage button -- installer (Windows PowerShell)
# Copies the plugin into the global OpenCode config (server half) and into the
# desktop app's data dir (Psychoscript window half: plugin.toml + init.js).
# (/usage was removed: superseded by the pill dialog + palette command.)
# Run from this folder:  powershell -ExecutionPolicy Bypass -File install.ps1

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
# Preflight: Node 18+ must be on PATH (npm install for the server half below).
# Fresh shells inherit PATH at start, so after installing Node open a NEW
# shell before re-running. Keep this block pure ASCII (PS 5.1).
if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Write-Output 'node not found on PATH. Install Node.js 18+ (e.g. winget install --id OpenJS.NodeJS.LTS --exact), open a NEW shell, then re-run.'; exit 1 }
if (-not (Get-Command npm -ErrorAction SilentlyContinue)) { Write-Output 'npm not found on PATH. Reinstall Node.js 18+ (npm ships with it), open a NEW shell, then re-run.'; exit 1 }
$cfg  = Join-Path $env:USERPROFILE '.config\opencode'

# Desktop data dir: the 2.6+ Rune app uses rune-opencode[-<channel>]; the
# Electron app (<=2.5) used ai.opencode.desktop. Prefer whichever exists.
$data = Join-Path $env:APPDATA 'rune-opencode.stable'
if (!(Test-Path $data)) {
  $other = Get-ChildItem $env:APPDATA -Directory -Filter 'rune-opencode*' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($other) { $data = $other.FullName } else { $data = Join-Path $env:APPDATA 'rune-opencode' }
}

Write-Output "== 1/3 copy server plugin =="
$plugDst = Join-Path $cfg 'plugins\go-usage'
New-Item -ItemType Directory -Force $plugDst | Out-Null
Copy-Item (Join-Path $here 'plugins\go-usage\server.ts')    $plugDst -Force
Copy-Item (Join-Path $here 'plugins\go-usage\tui.tsx')      $plugDst -Force
Copy-Item (Join-Path $here 'plugins\go-usage\package.json') $plugDst -Force
# Drop the retired Electron GUI bundle so the server stops warning about it.
Remove-Item (Join-Path $plugDst 'dist') -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $plugDst 'src') -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $plugDst 'vite.config.ts') -Force -ErrorAction SilentlyContinue

Write-Output "== 2/3 npm install =="
Push-Location $plugDst
npm install --no-audit --no-fund
Pop-Location

Write-Output "== 3/3 copy Psychoscript GUI plugin =="
$guiDst = Join-Path $data 'plugins\go-usage'
New-Item -ItemType Directory -Force $guiDst | Out-Null
Copy-Item (Join-Path $here 'plugins\go-usage\plugin.toml') $guiDst -Force
Copy-Item (Join-Path $here 'plugins\go-usage\init.js')     $guiDst -Force

New-Item -ItemType Directory -Force (Join-Path $cfg 'scripts') | Out-Null
Copy-Item (Join-Path $here 'scripts\update-desktop.ps1')      (Join-Path $cfg 'scripts\') -Force
Copy-Item (Join-Path $here 'scripts\register-update-task.ps1') (Join-Path $cfg 'scripts\') -Force
Copy-Item (Join-Path $here 'scripts\check-admin.ps1') (Join-Path $cfg 'scripts\') -Force
Copy-Item (Join-Path $here 'scripts\restart-desktop.ps1') (Join-Path $cfg 'scripts\') -Force
Copy-Item (Join-Path $here 'scripts\go-key-rescue.py')    (Join-Path $cfg 'scripts\') -Force

Write-Output ""
Write-Output "DONE. Restart OpenCode Desktop (tray -> Quit, reopen), approve the"
Write-Output "plugin prompt on first run, then look for 'Usage: N%' in the session header."
