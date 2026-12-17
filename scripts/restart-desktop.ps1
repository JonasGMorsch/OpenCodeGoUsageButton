# Full restart of the Desktop app (Windows PowerShell). ASCII only.
# Tray Quit leaves the sidecar alive with the old GUI bundle pinned, so
# killing only OpenCode orphans it: kill ALL FOUR names, then relaunch.
# The sidecar is opencode-cli.exe (+ opencode-pty.exe) - bun-compiled, so
# Task Manager groups them as "Bun", but Get-Process bun never matches
# them. (If no bun process exists at all, the sidecar lives inside an
# OpenCode utility process - killing OpenCode covers it.)
# Instant by default: kills immediately, then relaunches as soon as every
# process is gone.
# Agent use: this kills your own host, so fire it detached and end the
# turn at once (no delay needed):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<repo>\scripts\restart-desktop.ps1" -Detached
# -Detached re-spawns this script hidden in its own process, so it
# survives the kill; OpenCode resumes the prompt after the relaunch.
# Relaunch: the RUNASADMIN shim is honored by shell launches (Explorer /
# Start menu), NOT by Start-Process from a non-elevated process - that
# yields a Medium app with the shim still in place (seen 2026-12-17).
# So: elevated shell -> plain start (no prompt); otherwise -Verb RunAs
# (one UAC consent) so the app really runs as admin.
# Logs to restart-desktop.log next to opencode.log.
param(
  [int]$DelaySeconds = 0,
  [switch]$NoRelaunch,
  [switch]$Detached
)
$ErrorActionPreference = 'Continue'
if ($Detached) {
  $argList = @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"' + $PSCommandPath + '"'))
  if ($DelaySeconds -gt 0) { $argList += @('-DelaySeconds', "$DelaySeconds") }
  if ($NoRelaunch) { $argList += '-NoRelaunch' }
  Start-Process powershell -WindowStyle Hidden -ArgumentList $argList
  return
}
$logDir = Join-Path $env:USERPROFILE '.local\share\opencode\log'
$log = Join-Path $logDir 'restart-desktop.log'
function Log($m) { $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $m"; $line | Out-File -FilePath $log -Append -Encoding ascii; Write-Output $line }
$names = @('opencode-desktop','opencode-cli','opencode-pty','bun')
$appExe = Join-Path $env:LOCALAPPDATA 'Programs\@opencode-aidesktop\opencode-desktop.exe'
if (!(Test-Path $appExe)) { $appExe = Join-Path $env:LOCALAPPDATA 'Programs\@opencode-aidesktop\OpenCode.exe' }
if (!(Test-Path $appExe)) { $appExe = Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\OpenCode.exe' }
if ($DelaySeconds -gt 0) { Log ("waiting {0}s before kill" -f $DelaySeconds); Start-Sleep -Seconds $DelaySeconds }
$before = (Get-Process $names -ErrorAction SilentlyContinue | Measure-Object).Count
Log ("stopping: found {0} processes" -f $before)
Get-Process $names -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$deadline = (Get-Date).AddSeconds(10)
$left = @(Get-Process $names -ErrorAction SilentlyContinue)
while (($left.Count -gt 0) -and ((Get-Date) -lt $deadline)) {
  Start-Sleep -Milliseconds 100
  $left = @(Get-Process $names -ErrorAction SilentlyContinue)
}
if ($left.Count -gt 0) { Log ("STILL ALIVE (need elevated shell?): " + (($left | ForEach-Object { $_.ProcessName + "=" + $_.Id }) -join ' ')); exit 1 }
Log 'all stopped'
if (-not $NoRelaunch) {
  if (!(Test-Path $appExe)) { Log 'OpenCode Desktop exe not found - not relaunching'; exit 1 }
  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if ($isAdmin) {
    Start-Process $appExe
    Log ("relaunched elevated (no prompt): {0}" -f $appExe)
  } else {
    try {
      Start-Process $appExe -Verb RunAs -ErrorAction Stop
      Log ("relaunched via RunAs - approve the UAC prompt: {0}" -f $appExe)
    } catch {
      Log ("elevated relaunch failed ({0}) - plain launch, app will be Medium" -f $_.Exception.Message)
      Start-Process $appExe
    }
  }
}
