# Verifies the admin + auto-update setup (AGENTS.md sections 8-9). ASCII only.
# Read-only: reports app integrity levels, shim presence, task RunLevel.
$ErrorActionPreference = 'Continue'
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class IL {
  [DllImport("kernel32.dll", SetLastError=true)] public static extern IntPtr OpenProcess(uint a, bool i, uint p);
  [DllImport("advapi32.dll", SetLastError=true)] public static extern bool OpenProcessToken(IntPtr h, uint a, out IntPtr t);
  [DllImport("advapi32.dll", SetLastError=true)] public static extern bool GetTokenInformation(IntPtr t, int c, IntPtr b, uint s, out uint r);
  [DllImport("advapi32.dll")] public static extern IntPtr GetSidSubAuthority(IntPtr s, uint n);
  [DllImport("advapi32.dll")] public static extern IntPtr GetSidSubAuthorityCount(IntPtr s);
  [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
  public static string Level(uint pid) {
    IntPtr h = OpenProcess(0x0400, false, pid);
    if (h == IntPtr.Zero) return "OpenProcess-denied";
    IntPtr t; if (!OpenProcessToken(h, 8, out t)) { CloseHandle(h); return "token-denied"; }
    uint r; GetTokenInformation(t, 25, IntPtr.Zero, 0, out r);
    IntPtr b = Marshal.AllocHGlobal((int)r);
    string lvl = "unknown";
    if (GetTokenInformation(t, 25, b, r, out r)) {
      IntPtr sid = Marshal.ReadIntPtr(b);
      byte cnt = Marshal.ReadByte(GetSidSubAuthorityCount(sid));
      uint rid = (uint)Marshal.ReadInt32(GetSidSubAuthority(sid, (uint)(cnt - 1)));
      if (rid >= 0x4000) lvl = "System";
      else if (rid >= 0x3000) lvl = "High(admin)";
      else if (rid >= 0x2000) lvl = "Medium";
      else lvl = "Low";
    }
    Marshal.FreeHGlobal(b); CloseHandle(t); CloseHandle(h); return lvl;
  }
}
'@
$appExe = Join-Path $env:LOCALAPPDATA 'Programs\@opencode-aidesktop\opencode-desktop.exe'
if (!(Test-Path $appExe)) { $appExe = Join-Path $env:LOCALAPPDATA 'Programs\@opencode-aidesktop\OpenCode.exe' }
if (!(Test-Path $appExe)) { $appExe = Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\OpenCode.exe' }
Write-Output '--- app processes:'
$found = $false
foreach ($p in (Get-CimInstance Win32_Process -Filter "Name='opencode-desktop.exe' OR Name='OpenCode.exe'" -ErrorAction SilentlyContinue)) {
  $found = $true
  $t = 'MAIN'
  if ($p.CommandLine -match '--type=([a-z-]+)') { $t = $Matches[1] }
  Write-Output ("pid=" + $p.ProcessId + " name=" + $p.Name + " kind=" + $t + " IL=" + [IL]::Level($p.ProcessId))
}
if (-not $found) { Write-Output '(not running)' }
Write-Output '--- shim:'
try { Get-ItemPropertyValue -Path 'HKLM:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers' -Name $appExe }
catch { Write-Output ('MISSING: ' + $_.Exception.Message) }
Write-Output '--- task:'
schtasks /Query /TN 'OpenCode Desktop auto-update' /XML 2>$null | Select-String -Pattern 'RunLevel|Enabled>true' | Select-Object -First 3
Write-Output '--- versions:'
$iv = $null
try {
  $dll = Join-Path (Split-Path -Parent $appExe) 'opencode-desktop.dll'
  if (Test-Path $dll) { $iv = (Get-Item $dll).VersionInfo.FileVersion }
  else { $iv = (Get-Item $appExe -ErrorAction Stop).VersionInfo.FileVersion }
  Write-Output ('installed: ' + $iv)
} catch { Write-Output '(not installed)' }
$sv = @()
Get-ChildItem (Join-Path $env:LOCALAPPDATA '@opencodedesktop-updater\pending\opencode-desktop-win-*.exe') -ErrorAction SilentlyContinue |
  ForEach-Object { $sv += $_.VersionInfo.FileVersion; Write-Output ('staged: ' + $_.VersionInfo.FileVersion) }
if ($iv -and $sv.Count -gt 0) {
  try {
    if ([Version]$sv[0] -gt [Version]$iv) { Write-Output 'verdict: staged newer -> update pending' }
    else { Write-Output 'verdict: staged older/equal -> updater will no-op (already current)' }
  } catch { Write-Output 'verdict: could not compare versions' }
}
Write-Output '--- verdict:'
$mainIL = $null
foreach ($p in (Get-CimInstance Win32_Process -Filter "Name='opencode-desktop.exe' OR Name='OpenCode.exe'" -ErrorAction SilentlyContinue)) {
  if ($p.CommandLine -notmatch '--type=') { $mainIL = [IL]::Level($p.ProcessId) }
}
if (-not $mainIL) { Write-Output 'app not running - IL check skipped (launch it, expect High once shim applies)' }
elseif ($mainIL -eq 'High(admin)') { Write-Output 'OK: MAIN is High(admin)' }
else { Write-Output ("MISMATCH: MAIN is {0} - relaunch from Start/Explorer (shim) or elevated shell; force-close will still work from the HighestAvailable task" -f $mainIL) }
