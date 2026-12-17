# Registers the idle auto-update task (run once per PC). ASCII only.
# Two triggers, both gated by the scheduler itself (no polling in task):
#   1. ONIDLE trigger: fires as soon as the PC has been idle 5 min.
#      (Idle triggers are single-shot per idle episode and flaky, hence 2.)
#   2. Daily trigger, repeated every 15 min, with RunOnlyIfIdle: the
#      backstop that catches every idle window the idle trigger misses.
# Conditions (scheduler-enforced, free): idle 5+ min, AC power only,
# stop if switched to battery. StopOnIdleEnd=false on purpose: killing
# NSIS mid-write corrupts the install (a returning user must never
# abort a running installer).
# Action: conhost --headless (no window at all, not even a flash).
# NOTE: conhost exit code does not propagate; task "Last Run Result"
# is meaningless, desktop-update.log is the truth.
# Remove with: schtasks /Delete /TN "OpenCode Desktop auto-update" /F
$ErrorActionPreference = 'Stop'
$script = Join-Path $env:USERPROFILE '.config\opencode\scripts\update-desktop.ps1'
if (!(Test-Path $script)) { Write-Output 'update-desktop.ps1 not installed; run install.ps1 first'; exit 1 }
$task = 'OpenCode Desktop auto-update'
# Admin shim (operator requirement, see AGENTS.md section 9): force every
# launch of the Desktop app to elevate, so the app and the HighestAvailable
# task below run at the same integrity level. Needs this elevated shell.
$appExe = Join-Path $env:LOCALAPPDATA 'Programs\@opencode-aidesktop\opencode-desktop.exe'
if (!(Test-Path $appExe)) { $appExe = Join-Path $env:LOCALAPPDATA 'Programs\@opencode-aidesktop\OpenCode.exe' }
if (!(Test-Path $appExe)) { $appExe = Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\OpenCode.exe' }
if (!(Test-Path $appExe)) { Write-Output 'OpenCode Desktop exe not found - install the Desktop app first'; exit 1 }
$layers = 'HKLM:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
# Drop shim entries left over from the pre-2.6 Electron layout.
$existing = Get-ItemProperty -Path $layers -ErrorAction SilentlyContinue
if ($existing) {
  foreach ($prop in $existing.PSObject.Properties) {
    if ($prop.Name -match '\\(OpenCode\.exe)$' -and $prop.Name -ne $appExe) {
      Remove-ItemProperty -Path $layers -Name $prop.Name -ErrorAction SilentlyContinue
      Write-Output ("stale shim removed: " + $prop.Name)
    }
  }
}
Set-ItemProperty -Path $layers -Name $appExe -Value '~ RUNASADMIN' -ErrorAction Stop
Write-Output "admin shim set: $appExe"
$start = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
$xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>OpenCode Desktop auto-update: applies staged updates when idle.</Description>
  </RegistrationInfo>
  <Triggers>
    <IdleTrigger>
      <Enabled>true</Enabled>
    </IdleTrigger>
    <CalendarTrigger>
      <StartBoundary>$start</StartBoundary>
      <Enabled>true</Enabled>
      <ScheduleByDay><DaysInterval>1</DaysInterval></ScheduleByDay>
      <Repetition>
        <Interval>PT15M</Interval>
        <Duration>P1D</Duration>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
    </CalendarTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>true</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>true</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>false</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <Duration>PT5M</Duration>
      <WaitTimeout>PT1H</WaitTimeout>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>true</RunOnlyIfIdle>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT2H</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>conhost.exe</Command>
      <Arguments>--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$script"</Arguments>
    </Exec>
  </Actions>
</Task>
"@
$tmp = Join-Path $env:TEMP 'go-update-task.xml'
$xml | Out-File -FilePath $tmp -Encoding Unicode
# Replace an existing registration. Guarded: on a fresh PC the task does not
# exist yet, and schtasks' "cannot find the file" lands on stderr, which
# $ErrorActionPreference='Stop' turns into a terminating error (2>$null does
# NOT suppress it in PS 5.1).
if (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue) {
  schtasks /Delete /TN $task /F | Out-Null
}
schtasks /Create /TN $task /XML $tmp
Remove-Item $tmp -ErrorAction SilentlyContinue
Get-ScheduledTask -TaskName $task | Select-Object TaskName, State
Write-Output 'Verify with: schtasks /Query /TN "OpenCode Desktop auto-update" /XML'
schtasks /Query /TN $task /XML | Select-String -Pattern 'RunLevel'
Get-ItemPropertyValue -Path $layers -Name $appExe
