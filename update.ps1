# OpenCode Go usage button -- updater (Windows PowerShell)
# Fast path: if the installed copies match this folder, does nothing.
# Otherwise runs install.ps1.
# Run from this folder:  powershell -ExecutionPolicy Bypass -File update.ps1
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$plug = Join-Path $env:USERPROFILE '.config\opencode\plugins\go-usage'
$data = Join-Path $env:APPDATA 'rune-opencode.stable'
if (!(Test-Path $data)) {
  $other = Get-ChildItem $env:APPDATA -Directory -Filter 'rune-opencode*' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($other) { $data = $other.FullName } else { $data = Join-Path $env:APPDATA 'rune-opencode' }
}
$gui = Join-Path $data 'plugins\go-usage'
$files = @('server.ts','tui.tsx','package.json')

$current = $true
foreach ($f in $files) {
  $a = Join-Path (Join-Path $here 'plugins\go-usage') $f
  $b = Join-Path $plug $f
  if (!(Test-Path $a) -or !(Test-Path $b)) { $current = $false; break }
  if ((Get-FileHash $a).Hash -ne (Get-FileHash $b).Hash) { $current = $false; break }
}
foreach ($f in @('plugin.toml','init.js')) {
  $a = Join-Path (Join-Path $here 'plugins\go-usage') $f
  $b = Join-Path $gui $f
  if (!(Test-Path $a) -or !(Test-Path $b)) { $current = $false; break }
  if ((Get-FileHash $a).Hash -ne (Get-FileHash $b).Hash) { $current = $false; break }
}
$scriptDir = Join-Path $env:USERPROFILE '.config\opencode\scripts'
foreach ($f in @('update-desktop.ps1','register-update-task.ps1','check-admin.ps1','restart-desktop.ps1','go-key-rescue.py')) {
  $a = Join-Path (Join-Path $here 'scripts') $f
  $b = Join-Path $scriptDir $f
  if (!(Test-Path $a) -or !(Test-Path $b)) { $current = $false; break }
  if ((Get-FileHash $a).Hash -ne (Get-FileHash $b).Hash) { $current = $false; break }
}
if ($current -and (Test-Path (Join-Path $plug 'dist'))) { $current = $false }
if ($current) {
  Write-Output 'Up to date: installed copies match this folder.'
  exit 0
}
Write-Output 'Update needed: running full install.'
& (Join-Path $here 'install.ps1')
