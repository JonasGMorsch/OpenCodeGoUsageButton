# OpenCode Desktop idle auto-updater (Windows, ASCII only).
# Run by Task Scheduler: ONIDLE trigger + 15-min repeating idle-gated
# trigger, AC power only. The scheduler owns WHEN (idle, power);
# this script owns WHAT (staged? quiet? closed? installed?).
# Lifecycle: check -> wait for quiet -> close app -> install -> relaunch.
# Never force-kills interactively, never installs over a running app.
# Never touches sleep/hibernate: no SetSuspendState anywhere in this
# script. Power policy is the OS/user's business; an updater that
# re-sleeps an idle PC breaks unattended work (long runs, crawls).
param(
  [int]$QuietMinutes = 5,
  [int]$CloseTimeoutSec = 60,
  [int]$InstallTimeoutSec = 600,
  [int]$WaitTimeoutMin = 45,
  [int]$UserIdleSec = 120,
  [bool]$AllowForceClose = $true,
  [switch]$DryRun,
  [switch]$Supervised
)
$ErrorActionPreference = 'Stop'
$script:IdleApiOk = $false
try {
  Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class IdleCheck {
  [DllImport("user32.dll")]
  public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
  [StructLayout(LayoutKind.Sequential)]
  public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
  public static uint Seconds() {
    LASTINPUTINFO i = new LASTINPUTINFO();
    i.cbSize = (uint)Marshal.SizeOf(i);
    if (!GetLastInputInfo(ref i)) return 0;
    return (uint)(Environment.TickCount - i.dwTime) / 1000;
  }
}
'@
  $script:IdleApiOk = $true
} catch { $script:IdleApiOk = $false }
$logDir = Join-Path $env:USERPROFILE '.local\share\opencode\log'
New-Item -ItemType Directory -Force $logDir | Out-Null
$log = Join-Path $logDir 'desktop-update.log'
function Log($m) {
  Add-Content $log ("[{0:yyyy-MM-dd HH:mm:ss}] {1}" -f (Get-Date), $m)
}
function Ver($p) {
  try { return [Version]((Get-Item $p).VersionInfo.FileVersion) } catch { return $null }
}
# The 2.6+ (Rune) launcher opencode-desktop.exe carries a stub 1.1.1 version,
# while the real app version lives on opencode-desktop.dll (and
# opencode-cli.version). Electron's OpenCode.exe carried the real version.
function InstalledVer($exe) {
  if (-not $exe) { return $null }
  $dir = Split-Path -Parent $exe
  $dll = Join-Path $dir 'opencode-desktop.dll'
  if (Test-Path $dll) { $v = Ver $dll; if ($v -and $v -ne [Version]'1.1.1') { return $v } }
  $cv = Join-Path $dir 'opencode-cli.version'
  if (Test-Path $cv) { try { return [Version]((Get-Content $cv -Raw).Trim()) } catch {} }
  return (Ver $exe)
}
function B64Sha512($p) {
  $h = (Get-FileHash -Path $p -Algorithm SHA512).Hash
  $b = New-Object byte[] ($h.Length / 2)
  for ($i = 0; $i -lt $b.Length; $i++) { $b[$i] = [Convert]::ToByte($h.Substring($i * 2, 2), 16) }
  return [Convert]::ToBase64String($b)
}
$script:BusyWhy = ''
$script:PresentWhy = ''
$script:SidecarBase = $null
# 2.6+ (Rune) names the app process opencode-desktop; the Electron builds
# (<= 2.5) used OpenCode. Both are accepted so the script survives a mix.
function Get-AppProcs {
  return @(Get-Process -Name 'opencode-desktop','OpenCode' -ErrorAction SilentlyContinue)
}
function Test-Sidecar($base) {
  try {
    $pw = (Get-Content (Join-Path $env:USERPROFILE '.config\opencode\service.json') -Raw | ConvertFrom-Json).password
    if (-not $pw) { return $false }
    $b = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("opencode:$pw"))
    $r = Invoke-RestMethod -Uri "$base/api/info" -Headers @{Authorization = "Basic $b"} -TimeoutSec 8
    return ($null -ne $r.version)
  } catch { return $false }
}
function Find-Sidecar() {
  if ($script:SidecarBase -and (Test-Sidecar $script:SidecarBase)) { return $script:SidecarBase }
  $pids = Get-Process opencode-desktop,OpenCode,opencode-cli,opencode -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id -Unique
  $ports = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
    Where-Object { $_.LocalAddress -eq '127.0.0.1' -and ($pids -contains $_.OwningProcess) } |
    Select-Object -ExpandProperty LocalPort -Unique
  foreach ($port in @($ports)) {
    $base = "http://127.0.0.1:$port"
    if (Test-Sidecar $base) { $script:SidecarBase = $base; return $base }
  }
  return $null
}
function BackendBusy() {
  $base = Find-Sidecar
  if ($base) {
    try {
      $pw = (Get-Content (Join-Path $env:USERPROFILE '.config\opencode\service.json') -Raw | ConvertFrom-Json).password
      $b = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("opencode:$pw"))
      $r = Invoke-RestMethod -Uri "$base/api/session/active" -Headers @{Authorization = "Basic $b"} -TimeoutSec 8
      $n = 0
      if ($r.data) { $n = @($r.data.PSObject.Properties).Count }
      $script:BusyWhy = "active sessions: $n"
      return ($n -gt 0)
    } catch { $script:BusyWhy = 'api error, using mtime gate' }
  } else {
    $script:BusyWhy = 'sidecar unreachable, using mtime gate'
  }
  $dbDir = Join-Path $env:USERPROFILE '.local\share\opencode'
  $last = Get-ChildItem (Join-Path $dbDir 'opencode.db*') -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if (-not $last) { $script:BusyWhy = 'no db activity ever'; return $false }
  $sec = [int]((Get-Date) - $last.LastWriteTime).TotalSeconds
  $script:BusyWhy = "last backend write ${sec}s ago ($($last.Name))"
  return ($sec -lt ($QuietMinutes * 60))
}
function Get-AppTree() {
  try {
    $list = @()
    foreach ($p in (Get-CimInstance Win32_Process -Filter "Name='opencode-desktop.exe' OR Name='OpenCode.exe'" -ErrorAction Stop)) {
      $t = 'MAIN'
      if ($p.CommandLine -match '--type=([a-z-]+)') { $t = $Matches[1] }
      $list += New-Object PSObject -Property @{ Id = $p.ProcessId; Kind = $t }
    }
    return $list
  } catch { return @() }
}
function Kill-One($id) {
  for ($try = 1; $try -le 3; $try++) {
    try { Stop-Process -Id $id -Force -ErrorAction Stop; return $true }
    catch {
      $msg = $_.Exception.Message
      if ($msg -match 'has exited|Cannot find') { return $true }
      if ($try -lt 3) { Start-Sleep 2 } else { Log ("kill FAILED pid {0}: {1}" -f $id, $msg); return $false }
    }
  }
  return $false
}
function IdleSeconds() {
  if (-not $script:IdleApiOk) { return -1 }
  try { return [IdleCheck]::Seconds() } catch { return -1 }
}
function PowerBlocked() {
  try {
    $out = powercfg /requests 2>$null
  } catch { return $false }
  $section = ''
  foreach ($line in $out) {
    $t = "$line".Trim()
    if ($t -match '^([A-Z ]+):$') { $section = $Matches[1]; continue }
    if ($t -ne '' -and $t -ne 'None.' -and ($section -eq 'DISPLAY' -or $section -eq 'SYSTEM' -or $section -eq 'AWAYMODE' -or $section -eq 'EXECUTION')) { $script:PresentWhy = ("power request {0} {1}" -f $section, $t); return $true }
  }
  return $false
}
function UserPresent() {
  $idle = IdleSeconds
  if ($idle -ge 0 -and $idle -lt $UserIdleSec) { $script:PresentWhy = ("idle {0}s" -f $idle); return $true }
  if ($idle -lt 0) { $script:PresentWhy = 'idle unknown' }
  if (PowerBlocked) { return $true }
  if (-not $script:PresentWhy) { $script:PresentWhy = 'clear' }
  return $false
}
$pendingDir = Join-Path $env:LOCALAPPDATA '@opencodedesktop-updater\pending'
$infoPath = Join-Path $pendingDir 'update-info.json'
$oldInstaller = Get-ChildItem (Join-Path $pendingDir 'opencode-desktop-win-*.exe') -ErrorAction SilentlyContinue |
  Sort-Object LastWriteTime -Descending | Select-Object -First 1
$appPaths = @()
$proc = Get-AppProcs | Select-Object -First 1
if ($proc -and $proc.Path) { $appPaths += $proc.Path }
$appPaths += Join-Path $env:LOCALAPPDATA 'Programs\@opencode-aidesktop\opencode-desktop.exe'
$appPaths += Join-Path $env:LOCALAPPDATA 'Programs\@opencode-aidesktop\OpenCode.exe'
$appPaths += Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\OpenCode.exe'
$installed = $null
foreach ($p in $appPaths) { if ($p -and (Test-Path $p)) { $installed = $p; break } }
if (-not $installed) { Log 'OpenCode Desktop exe not found - aborting'; exit 1 }
$rootDir = Split-Path -Parent $installed
$progsDir = Split-Path -Parent $rootDir
$iv = InstalledVer $installed

# 2.6.3+ updater stages an unpacked ready bundle beside the install root:
#   %LOCALAPPDATA%\Programs\.@opencode-aidesktop.ready-<sha256>-<pid>-<seq>
# with .@opencode-aidesktop.stage-receipt.json {dir, version, channel}.
# Older builds used an NSIS installer in @opencodedesktop-updater\pending.
$ready = $null
$receiptPath = Join-Path $progsDir '.@opencode-aidesktop.stage-receipt.json'
if (Test-Path $receiptPath) {
  try {
    $rc = Get-Content $receiptPath -Raw | ConvertFrom-Json
    $rname = [string]$rc.dir
    if ($rname -match '^\.@opencode-aidesktop\.ready-[0-9a-fA-F]{64}-[0-9]+-[0-9]+$') {
      $rdir = Join-Path $progsDir $rname
      $rex = Join-Path $rdir 'opencode-desktop.exe'
      $rdll = Join-Path $rdir 'opencode-desktop.dll'
      if ((Test-Path $rdir) -and (Test-Path $rex) -and (Test-Path $rdll)) {
        $rver = InstalledVer $rex
        $rv = $null
        try { $rv = [Version]([string]$rc.version) } catch {}
        if ($rver -and $rv -and $rver -eq $rv) {
          $rsha = ''
          if ($rname -match '^\.@opencode-aidesktop\.ready-([0-9a-fA-F]{64})-') { $rsha = $Matches[1].ToLower() }
          $ready = New-Object PSObject -Property @{ Dir = $rdir; Name = $rname; Version = $rver; Sha256 = $rsha }
        } else {
          Log ("ready stage version mismatch (receipt={0}, dll={1}) - ignoring" -f $rc.version, $rver)
        }
      } else {
        Log ("ready stage incomplete ({0}) - ignoring" -f $rname)
      }
    } elseif ($rname) {
      Log ("unexpected stage-receipt dir name ({0}) - ignoring" -f $rname)
    }
  } catch { Log ("stage-receipt unreadable ({0}) - ignoring" -f $_.Exception.Message) }
}
$mode = $null; $sv = $null; $staged = $null
if ($ready) { $mode = 'ready'; $sv = $ready.Version }
if ($oldInstaller) {
  $ov = Ver $oldInstaller.FullName
  if ($ov -and ((-not $sv) -or ($ov -gt $sv))) { $mode = 'nsis'; $sv = $ov; $staged = $oldInstaller }
}
if (-not $mode) { Log 'no staged update - nothing to do'; exit 0 }
if (-not $sv -or -not $iv) { Log 'could not read versions - aborting'; exit 1 }
Log ("staged={0} installed={1} (mode={2})" -f $sv, $iv, $mode)
if ($sv -le $iv) { Log 'already current - nothing to do'; exit 0 }
if ($mode -eq 'nsis' -and (Test-Path $infoPath)) {
  try {
    $info = Get-Content $infoPath -Raw | ConvertFrom-Json
    if ($info.fileName -and ($info.fileName -ne $staged.Name)) { Log ("update-info mismatch ({0}) - aborting" -f $info.fileName); exit 1 }
    if ($info.sha512) {
      $actual = B64Sha512 $staged.FullName
      if ($actual -ne $info.sha512) { Log 'staged hash mismatch (partial download?) - aborting'; exit 1 }
      Log 'staged hash OK'
    }
  } catch { Log ("update-info check failed: {0} - aborting" -f $_); exit 1 }
}
if ($DryRun) {
  $idle = IdleSeconds
  $busy = BackendBusy
  Log ("DRYRUN: staged {0} > installed {1}, idle={2}s, {3}" -f $sv, $iv, $idle, $(if ($busy) { 'BUSY: ' + $script:BusyWhy } else { 'QUIET: ' + $script:BusyWhy }))
  exit 0
}
$procs = Get-AppProcs
$wasRunning = ($procs.Count -gt 0)
if ($procs) {
  Log 'app running - waiting for quiet backend and continued idleness'
  if ($Supervised) { Log 'SUPERVISED: idle+quiet gates bypassed by operator - proceeding to close' }
  $deadline = (Get-Date).AddMinutes($WaitTimeoutMin)
  $quiet = $false
  if ($Supervised) { $quiet = $true }
  $polls = 0
  while ((-not $Supervised) -and ((Get-Date) -lt $deadline)) {
    if (UserPresent) { Log ("user returned - aborting, no changes made ({0})" -f $script:PresentWhy); exit 0 }
    if (-not (BackendBusy)) { $quiet = $true; break }
    $polls++
    if (($polls % 5) -eq 0) { Log ("still waiting - {0}" -f $script:BusyWhy) }
    Start-Sleep 60
  }
  if ((-not $quiet) -and (-not $Supervised)) { Log 'backend never quiet - retry next idle window'; exit 0 }
  Log 'closing Desktop gracefully'
  $procs | ForEach-Object { try { $_.CloseMainWindow() | Out-Null } catch {} }
  $waited = 0
  while ((Get-AppProcs).Count -gt 0 -and ($waited -lt $CloseTimeoutSec)) {
    Start-Sleep 2; $waited += 2
  }
}
$procs = Get-AppProcs
if ($procs) {
  if (-not $AllowForceClose) { Log 'app did not close in time - force disabled, aborting'; exit 0 }
  if ((-not $Supervised) -and (UserPresent)) { Log ("user returned during close wait - not forcing, aborting ({0})" -f $script:PresentWhy); exit 0 }
  if ((-not $Supervised) -and (BackendBusy)) { Log ("backend woke up ({0}) - not forcing, aborting" -f $script:BusyWhy); exit 0 }
  if ($Supervised) { Log 'SUPERVISED: skipping user/busy re-checks - operator is watching' }
  Log 'graceful close failed on a quiet backend - force closing'
  $before = @(Get-AppTree | Select-Object -ExpandProperty Id)
  $main = @(Get-AppTree | Where-Object { $_.Kind -eq 'MAIN' } | Select-Object -ExpandProperty Id)
  if ($main.Count -gt 0) {
    Log ("killing MAIN pid {0} first, children should follow" -f $main[0])
    if (Kill-One $main[0]) { Log ("killed pid {0}" -f $main[0]) }
    $waited = 0
    while ($waited -lt 20) {
      if ((Get-AppProcs).Count -eq 0) { break }
      Start-Sleep 2; $waited += 2
    }
  }
  $left = @(Get-AppTree | Select-Object -ExpandProperty Id)
  foreach ($id in $left) {
    if (Kill-One $id) { Log ("killed pid {0}" -f $id) }
  }
  Start-Sleep 5
  $after = @(Get-AppProcs | Select-Object -ExpandProperty Id)
  $fresh = @($after | Where-Object { $before -notcontains $_ })
  if ($after.Count -eq 0) { Log 'all app processes gone' }
  elseif ($fresh.Count -eq $after.Count) { Log ("PIDs all changed ({0}) - app relaunched itself" -f ($fresh -join ',')) }
  else { Log ("still running: {0}" -f ($after -join ',')) }
  if ($after.Count -gt 0) { Log 'force close failed - aborting'; exit 1 }
}
if ($mode -eq 'ready') {
  $now = InstalledVer $installed
  if ($now -and $now -ge $sv) { Log ("app already updated to {0} during quit - done" -f $now); exit 0 }
  if (-not (Test-Path $ready.Dir)) { Log ("ready bundle missing after close ({0}) - aborting" -f $ready.Name); exit 1 }
  Log ("installing {0} via --apply-update helper" -f $sv)
  try {
    $instJson = Join-Path $rootDir 'install.json'
    if (Test-Path $instJson) { Copy-Item $instJson (Join-Path $ready.Dir 'install.json') -Force }
    $updatesDir = Join-Path $env:LOCALAPPDATA 'rune-opencode.stable\Cache\Updates'
    New-Item -ItemType Directory -Force $updatesDir | Out-Null
    $hp = "opencode-update-helper-$PID"
    $helperExe = Join-Path $updatesDir ($hp + '.exe')
    $helperDll = Join-Path $updatesDir ($hp + '.dll')
    Copy-Item (Join-Path $ready.Dir 'opencode-desktop.exe') $helperExe -Force
    Copy-Item (Join-Path $ready.Dir 'opencode-desktop.dll') $helperDll -Force
  } catch { Log ("could not prepare update helper: {0} - aborting" -f $_.Exception.Message); exit 1 }
  $a = @('--apply-update','--wait','0','--root',$rootDir,'--staged',$ready.Dir,'--exe','opencode-desktop.exe',
    '--version',([string]$ready.Version),'--sha256',$ready.Sha256,'--updates',$updatesDir,'--cwd',$env:USERPROFILE)
  if ($wasRunning) { $a += '--relaunch' }
  $a += '--'
  $argStr = ($a | ForEach-Object { '"' + ([string]$_ -replace '"','\"') + '"' }) -join ' '
  $oldEnv = $env:RUNE_UPDATE_COMPANION_DLL
  $env:RUNE_UPDATE_COMPANION_DLL = 'opencode-desktop.dll'
  try {
    $p = Start-Process -FilePath $helperExe -ArgumentList $argStr -WorkingDirectory $updatesDir -PassThru -WindowStyle Hidden
  } catch { Log ("could not start update helper: {0} - aborting" -f $_.Exception.Message); exit 1 }
  if ($oldEnv) { $env:RUNE_UPDATE_COMPANION_DLL = $oldEnv } else { Remove-Item Env:RUNE_UPDATE_COMPANION_DLL -ErrorAction SilentlyContinue }
  $p | Wait-Process -Timeout $InstallTimeoutSec -ErrorAction SilentlyContinue
  if (-not $p.HasExited) { Log 'update helper still running after timeout - leaving it alone'; exit 1 }
  $new = InstalledVer $installed
  Log ("helper exit={0} installed now={1}" -f $p.ExitCode, $new)
  if ($new -and $new -ge $sv) {
    Log 'SUCCESS: Desktop updated'
    Start-Sleep 2
    if ((Get-AppProcs).Count -gt 0) { Log 'Desktop running again' }
    elseif ($wasRunning) {
      Log 'helper exited without relaunch - starting Desktop'
      try { Start-Process -FilePath $installed | Out-Null; Start-Sleep 3 } catch { Log ("relaunch failed: {0}" -f $_) }
      if ((Get-AppProcs).Count -gt 0) { Log 'Desktop running again' } else { Log 'WARNING: relaunch did not start' }
    }
    exit 0
  }
  Log 'WARNING: installed version did not reach staged version'
  exit 1
}
Log ("installing {0} silently" -f $staged.Name)
$p = Start-Process -FilePath $staged.FullName -ArgumentList '/S' -PassThru
$p | Wait-Process -Timeout $InstallTimeoutSec -ErrorAction SilentlyContinue
if (-not $p.HasExited) { Log 'installer still running after timeout - leaving it alone'; exit 1 }
$new = InstalledVer $installed
Log ("installer exit={0} installed now={1}" -f $p.ExitCode, $new)
if ($new -ge $sv) { Log 'SUCCESS: Desktop updated' } else { Log 'WARNING: installed version did not change' }
if ($wasRunning -and ($p.ExitCode -eq 0)) {
  if ((UserPresent) -and (-not $Supervised)) { Log ("user back - leaving relaunch to them ({0})" -f $script:PresentWhy) }
  else {
    Log 'relaunching Desktop (was running before update)'
    try { Start-Process -FilePath $installed | Out-Null; Start-Sleep 5 } catch { Log ("relaunch failed: {0}" -f $_) }
    if ((Get-AppProcs).Count -gt 0) { Log 'Desktop running again' } else { Log 'WARNING: relaunch did not start' }
  }
}
