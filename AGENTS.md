# AGENTS.md — OpenCodeGoUsageButton

OpenCode enhancement project (Windows focus), three parts:
1. **Go usage pill**: a Psychoscript GUI plugin (OpenCode Desktop >= 2.6,
   Rune) shows `Usage: N%` (5-hour rolling window) in the session header,
   opening a detail dialog with bars for the 5h / weekly / monthly windows.
   `/usage` was removed 2026-11-15: superseded by the pill dialog + `Show Go
   usage` palette command. Headless check:
   `python3 scripts/go-key-rescue.py` prints the windows.
   No polling abuse: refresh at most every 5 minutes and after each
   prompt run ends.
2. **Run as admin**: the Desktop app runs elevated via a `RUNASADMIN`
   compat shim (operator requirement, intentional — see §9). Everything
   that manages the app must match that integrity level.
3. **Hands-free auto-update**: the Task Scheduler idle task applies the
   app's staged updates with no clicks (see §8); its principal runs
   with highest privileges so it can act on the elevated app.

Single-doc rule (2026-11-24): this file is the whole manual.
`KEY-RESCUE.md` and `TROUBLESHOOTING.md` are retired stubs pointing
here — do not split docs again, do not re-add a `/usage` command, do
not re-add a TitlebarItem.

## 2026-12-17: OpenCode 2.6 migration (READ FIRST)

The 2.6.0 desktop app is a rewrite: Electron is gone, the app runs on
Rune (Rust + WebView2). What changed for us:
- Install dir `%LOCALAPPDATA%\Programs\@opencode-aidesktop\` now holds
  `opencode-desktop.exe` (a 348 KB launcher whose FileVersion is a stub
  `1.1.1`), `opencode-desktop.dll` (the real app; FileVersion = app
  version), `opencode-cli.exe`, `opencode-cli.version`, `install.json`.
  The old `OpenCode.exe` / `ai.opencode.desktop` layout is gone.
- Process names: `opencode-desktop` (MAIN), `opencode-cli` (server
  sidecar), `opencode-pty`. `Get-Process OpenCode` matches nothing.
- App data moved to `%APPDATA%\rune-opencode.stable\` (`opencode.sqlite`,
  `cli\<version>-x64-<hash>\opencode-cli.exe`, `plugins\<id>\`). The
  server still keeps `~/.local/share/opencode/` (`opencode.db`,
  `auth.json`, `log/`), and `~/.config/opencode/` is still the config dir.
- **The Electron `gui-experimental` `.cjs` bundle is rejected** ("legacy
  Electron .cjs GUI bundle is no longer supported; migrate to
  Psychoscript plugin.toml"). GUI plugins are now Psychoscript: plain
  CommonJS `.js` + `plugin.toml`, loaded by the app from
  `<data>\plugins\<id>\` (no build step). Server plugins (`server.ts`,
  `tui.tsx` in `<config>\plugins\go-usage\`) are unchanged.

### Restart rule for agents: mid-prompt interruption is intended

Editing `init.js` / `plugin.toml` requires a full Desktop restart, and the
restart is ALWAYS INSTANT (there is no delay option). Fire it detached:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.config\opencode\scripts\restart-desktop.ps1" -Detached
```

That kills the app and the running agent session **mid-prompt on purpose**.
OpenCode reopens and resumes the same prompt; the resumed agent then runs
`check-admin.ps1`, confirms the plugin loaded, and finishes its checks.
Do not end the turn first, do not wait for a clean reply, and do not ask
the user to restart. A clean turn-end defeats the resume test.

## 0. Prerequisites (new machine / new account)

- Node.js 18+ on PATH (`node --version`) for `npm install` of the
  server half's `@opencode/plugin` dependency. If `node` is not
  recognized: `winget install --id OpenJS.NodeJS.LTS --exact`, then open
  a NEW shell before running anything (a running shell keeps the stale
  PATH). `install.ps1` preflights this and exits 1 with a hint.
- Network access to npm and `https://opencode.ai`.
- OpenCode Desktop >= 2.6.0 (Rune + Psychoscript plugins; 2.2–2.5 used
  the retired Electron GUI plugin API).
- An OpenCode Go subscription on that account: run `/connect` →
  OpenCode Go first, otherwise everything reports `MISSING_KEY`.
- Python 3 (`python3 --version`, stdlib only) for the rescue script.
- The project folder must be in sync before any diagnosis: a stale
  copy explains every ghost. Compare hashes of the repo copy with the
  installed copies:
  ```powershell
  (Get-FileHash "$env:APPDATA\rune-opencode.stable\plugins\go-usage\init.js").Hash
  (Get-FileHash ".\plugins\go-usage\init.js").Hash
  (Get-FileHash "$env:USERPROFILE\.config\opencode\plugins\go-usage\server.ts").Hash
  (Get-FileHash ".\plugins\go-usage\server.ts").Hash
  ```
- New-PC replication order: read §3 (file map), run `install.ps1`
  (Windows) or `bash install.sh` (macOS/Linux) in any shell; on Windows
  then run `scripts\register-update-task.ps1` from an ELEVATED shell
  (sets admin shim + `HighestAvailable` task — §8/§9, nothing else
  needs admin), FULLY quit Desktop (tray → Quit) and reopen (the shim
  elevates it), approve the plugin prompt (it requests the `network`
  capability), `/connect` Go, verify with
  §5 + `scripts\check-admin.ps1`.
  Exact Windows commands (run from this folder):
  `powershell -ExecutionPolicy Bypass -File install.ps1` (any shell),
  then elevated:
  `powershell -ExecutionPolicy Bypass -File scripts\register-update-task.ps1`,
  then `powershell -ExecutionPolicy Bypass -File scripts\check-admin.ps1`.
  Rollback needs no local file: installers live at versioned URLs,
  `https://opencode.ai/files/bin/<version>/opencode-desktop-win-x64.exe`
  (main.log shows the same URLs; adjust the version). To roll back:
  fully quit Desktop (tray → Quit), download the wanted version, run
  it, reopen. Never stage downloads in `pending\`.

## 1. What it talks to (the only moving part)

Undocumented endpoint (there is still no official public API):

```
GET https://opencode.ai/zen/go/v1/usage
Authorization: Bearer <Go API key>
User-Agent: <browser UA>   (opencode.ai 403s non-browser agents)
→ {"usage":{"rolling":{"status","percent","resetsAt"},"weekly":{...},"monthly":{...}}}
```

Aggregate account-wide limits only — `?group=model` does nothing and
there is no per-model/history endpoint. Rolling = 20% of monthly,
weekly = 50%.
The server's own `GET /api/experimental/usage/limits` (what the built-in
`usage` plugin reads) returns `data: null` for key-based logins that are
not signed in to an OpenCode Console workspace, so our plugin fetches
the endpoint above itself.

## 2. Where the Go key comes from (never print a key)

- **Psychoscript GUI half** (window): `GET /api/credential` through
  `ctx.GetService("Server").RequestAsync(...)`; picks the active
  `opencode-go` credential (`value.type == "key"` → `value.key`, or
  `"oauth"` → `value.access`). The key is used only in the
  `Authorization` header of the usage call; never logged or printed.
- **Server half** (`server.ts` agent tool): `OPENCODE_GO_API_KEY` env
  var → stored `~/.local/share/opencode/auth.json` (`opencode-go.key`,
  written by `/connect` or the rescue script).
- The rescue script (`scripts/go-key-rescue.py`) promotes the app's
  active credential from the sidecar `opencode.db` `credential` table
  into `auth.json`, tests it, never prints it.

## 3. Layout of this repo

```
plugins/go-usage/
  plugin.toml    Psychoscript manifest: id=go-usage, contract 1.15,
                 capabilities = ["network"] (REQUIRED: third-party
                 plugins are default-deny; without "network" the Http
                 service throws and the Plugins row reads
                 `Installed - Failed ... does not declare required
                 capability "network"`).
                 Installed to <data>\plugins\go-usage\ (NOT config).
  init.js        Psychoscript window half (contract 1.15):
                 - session.header slot: ui.pill "Usage: N%", tooltip,
                   click -> Dialog "detail"
                 - dialog: centered content column (max 420) with 3
                   bars (green <50%, orange 50-75%, red >75%) for
                   5h/Week/Month, percent row, reset line
                   (`Resets on HH:MM` / `Resets on DD/MM at HH:MM`,
                   local 24h), monthly pace projection line, centered
                   Refresh/Close; errors in red
                 - command `show` ("Show Go usage")
                 - Models.SetGoUsage(...) -> native model-picker meter
                 - refresh: every 300 s + on session.execution.succeeded/
                   failed (min 2 min gap) + manual Refresh; startup
                   failures retry at 1/2/3/5/8 s without flashing err
                   (sidecar may still be booting); error surfaces in
                   the dialog once retries are exhausted
                 - key from Server.RequestAsync("GET","/api/credential"),
                   usage via Http.FetchAsync (browser UA)
  server.ts      server part: registers `go_usage` tool (namespace `go`,
                 codemode); tool-only on purpose — never re-add server RPC.
  tui.tsx        TUI part: `Go N%|N%|N%` in home/prompt footer status,
                 60s + after session execution. Terminal only.
  package.json   exports ".", "./tui". No "./gui-experimental", no vite,
                 no solid-js. `dependencies["@opencode/plugin"]="^2.3.0"`
                 (floor, not exact, not `latest` — see §4).
scripts/go-key-rescue.py  stdlib-only rescue: copies the app's active
                 opencode-go credential (sidecar opencode.db) into
                 auth.json, tests it with a browser UA, never prints it.
                 Also prints the 3 windows — the headless check that
                 replaced `/usage` (removed 2026-11-15).
scripts/update-desktop.ps1  idle auto-updater for the Desktop app itself:
                 handles both staging layouts: 2.6.3+ ready bundle beside
                 root (`Programs\.@opencode-aidesktop.ready-<sha256>-<pid>-<seq>`
                 + `.@opencode-aidesktop.stage-receipt.json`) by carrying
                 `install.json` in and running the staged exe's
                 `--apply-update` helper from cache\Updates (swap, verify
                 ready, relaunch), and legacy NSIS `pending\` installers
                 (`/S`). Installed version read from opencode-desktop.dll
                 / opencode-cli.version, or OpenCode.exe on <=2.5; backend-busy gate (live
                 sidecar drains via local API with service.json Basic
                 auth, port auto-discovered; falling back to
                 opencode.db* mtimes, default 5 min), graceful close,
                 last-resort force close only on a re-verified quiet
                 backend, silent NSIS /S install, log to
                 desktop-update.log. No-op when already current.
                 `-Supervised` bypasses the idle+quiet gates for an
                 operator-watched test run only (scheduler never
                 passes it).
scripts/register-update-task.ps1  one-time registration (run once per PC,
                 from an ELEVATED shell): sets the `~ RUNASADMIN` admin
                 shim (§9) on opencode-desktop.exe (removes stale
                 OpenCode.exe shim entries) AND registers the task with
                 `HighestAvailable`, then reads back RunLevel + shim as
                 proof. Triggers: ONIDLE trigger for instant firing at
                 idle start PLUS a daily trigger repeating every 15 min
                 as backstop. Task XML is generated (schtasks /Create has
                 no /F with /XML), then verified by read-back.
                 StopOnIdleEnd=false so a returning user never kills a
                 running installer. Remove with:
                 `schtasks /Delete /TN "OpenCode Desktop auto-update" /F`
scripts/check-admin.ps1  read-only verifier for §§8–9: per-process
                 integrity levels (MAIN must read High), shim value,
                 task RunLevel, installed (dll) vs staged versions.
scripts/restart-desktop.ps1  full restart: kills opencode-desktop +
                 opencode-cli/opencode-pty/bun, verifies none remain,
                 relaunches the app (elevated via -Verb RunAs when the
                 caller is not elevated; UAC consents once).
                 ALWAYS instant (no delay option at all); `-Detached`
                 re-spawns the script hidden in its own process so it
                 survives the kill; `-NoRelaunch` stops without
                 relaunching.
                 AGENT WORKFLOW (standing rule): after changing plugin
                 files, reload = restart. Fire an INSTANT restart
                 mid-turn with `powershell -NoProfile -ExecutionPolicy
                 Bypass -File scripts\restart-desktop.ps1 -Detached` and
                 stop there: the restart kills the in-flight turn mid-prompt
                 on purpose, OpenCode RESUMES the same prompt after the
                 relaunch, and the resumed agent verifies check-admin +
                 the plugin/dialog. A clean turn-end before firing defeats
                 the resume test. Do not ask the user to restart or reload
                 by hand.
install.ps1 / install.sh  plugin copy (server half -> config plugins,
                 GUI half -> data plugins), npm install for the server
                 half, script copy (incl. key rescue).
update.ps1 / update.sh  updater: skips everything if plugin and
                 installed script copies match the repo (and no stale
                 dist/ remains), otherwise runs the installer. Run this
                 (not install) for routine updates.
```

Built with `@opencode/plugin` floor `^2.3.0` for the server half. The
Psychoscript GUI half has no build step: saving `init.js` in the data
plugins dir reloads it in place under `--plugin-hot`, or use Settings ›
Extensions › Plugins → Reload; a changed file re-asks trust.

## 4. Install

Automated (from this folder):

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1
```

`install.ps1` copies `server.ts` / `tui.tsx` / `package.json` to
`%USERPROFILE%\.config\opencode\plugins\go-usage`, removes any stale
`dist\`/`src\`/`vite.config.ts` (the retired Electron bundle), runs
`npm install` for the server half, copies `plugin.toml` + `init.js` to
`%APPDATA%\rune-opencode.stable\plugins\go-usage` (falls back to any
`rune-opencode*` data dir), and copies the scripts to
`%USERPROFILE%\.config\opencode\scripts`.
Do NOT also list the plugin in `opencode.jsonc` `plugins` — the global
plugins dir auto-loads, and an explicit entry loads it twice (two rows).
The first launch after installing asks *Enable plugin "OpenCode Go
usage"?* — approve it once per file hash.
Verification is the header pill, the `Show Go usage` palette command, or
the rescue script's printed percentages.

### SDK floor policy (binding — settled 2026-11-24)

`plugins/go-usage/package.json` carries
`dependencies["@opencode/plugin"]="^2.3.0"`: floor at the first
version the project was developed on, floating within v2. Bare `"latest"`
is BANNED (floats across majors someday). The installed server half
runs fine with 2.3.2 on the 2.6.3 app, so the floor keeps old installs
working; `update.ps1` hash-compares `package.json`, so a range change
alone triggers full copy + `npm install`. Exact pins only as fallback if
a future minor breaks an older app.

## 5. Verify

- Plugin appears in Settings › Extensions › Plugins as `go-usage` /
  "OpenCode Go usage" with no error. There is no separate switch to
  hunt for on the old Electron app; in 2.6 the row has a switch + Reload.
- Session header shows a `Usage: N%` pill (5-hour rolling); click →
  dialog with 3 bars (5h / Weekly / Monthly) + resets + Refresh/Close.
- `Show Go usage` palette command opens the same dialog.
- `go_usage` tool callable by agents (`go.usage`).
- `~/.local/share/opencode/log/opencode.log` must NOT contain
  `failed to load plugin ... plugin.id=go-usage` or
  `legacy Electron .cjs GUI bundle`.
- If the pill says `err`: open the dialog — the red `Error:` line names
  the reason (`MISSING_KEY`, `HTTP_401`, `HTTP_403`, ...). No `auth.json`
  → run the rescue (§10); after rescue the server tool works, the GUI
  reads `/api/credential` directly.
- Admin + auto-update (Windows): run `scripts\check-admin.ps1` —
  MAIN `opencode-desktop.exe` must report High, the `RUNASADMIN` shim
  value must exist on `...\@opencode-aidesktop\opencode-desktop.exe`,
  the task XML must read `HighestAvailable` (§§8–9);
  `desktop-update.log` shows the last run's decision.

## 6. Troubleshooting (run checks in order)

| Symptom | Cause → fix |
|---|---|
| Pill missing, no errors in `opencode.log`, `WARN legacy Electron .cjs GUI bundle` | Old Electron plugin still installed → run `install.ps1` / `update.ps1` (removes `dist\`), then fully quit + reopen the app and approve the plugin prompt. |
| Pill missing after upgrade to 2.6 | The Psychoscript half lives in `%APPDATA%\rune-opencode.stable\plugins\go-usage\{plugin.toml,init.js}`, not in `~/.config/opencode/plugins`. Run `install.ps1`, restart the app. |
| Dialog shows "Enable plugin" on launch | Normal first-run trust prompt for a new/changed Psychoscript file hash. Approve it. |
| Settings › Extensions › Plugins row says `Installed - Failed` with `Http: plugin "go-usage" does not declare required capability "network" in plugin.toml` | `plugin.toml` is missing `capabilities = ["network"]` (or the installed copy is stale). Fix `plugin.toml`, copy it to `<data>\plugins\go-usage\`, click Reload, approve the new trust prompt (the changed file hash re-asks). |
| `Usage: err` in pill, dialog says `MISSING_KEY` | No active `opencode-go` credential in the server: `/connect` → OpenCode Go, or run the rescue script (§10), then Restart/Reload. |
| Dialog says `HTTP_401` / `HTTP_403` | Stored credential dead or rejected (opencode.ai 403s non-browser agents; the plugin sends a browser UA). Reconnect Go, rerun the rescue script (§10). |
| Dialog says `HTTP_0` or fetch error | No network / opencode.ai unreachable / host HTTP blocked. Check network, then Refresh. |
| Pill shows `Usage: ...` forever | First fetch never completed: check the app isn't offline, click the pill to retry; verify `/api/credential` answers (below). |
| `install.ps1` dies with `TerminatorExpectedAtEndOfString` | Non-ASCII char under PowerShell 5.1 → keep scripts pure ASCII. |
| `node` / `npm` not recognized | Node missing or shell predates the install → `winget install --id OpenJS.NodeJS.LTS --exact`, open a NEW shell (`install.ps1` preflights this and exits 1). |
| `install.ps1` prints DONE but the shell reports exit code 1 | Benign: npm warnings land on stderr. Verify both installed copies' hashes; that is the truth, not the exit code. |
| `register-update-task.ps1` says exe not found | App not installed at `%LOCALAPPDATA%\Programs\@opencode-aidesktop\opencode-desktop.exe` — install Desktop first. |
| Rescue says `DEAD_KEY` but the key is good | `opencode.ai` 403s non-browser User-Agents (Python-urllib) → the script sends a browser UA. Node/host fetch may need the same (plugin sends one). |
| Force-close `Access is denied` on every pid, even MAIN | Integrity mismatch: task vs app levels must match → §8/§9 + `scripts\check-admin.ps1`. Task must be `HighestAvailable`, app elevated via shim. |
| Pill healthy but updater log says `staged=... installed=...` and keeps reinstalling | Version resolver broke: installed version comes from `opencode-desktop.dll` (or `opencode-cli.version`), NOT `opencode-desktop.exe` (stub 1.1.1). Fix `InstalledVer` in `update-desktop.ps1`. |

### Check the plugin's data path by hand

```powershell
$s = Get-Content "$env:USERPROFILE\.config\opencode\service.json" -Raw | ConvertFrom-Json
$b = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("opencode:$($s.password)"))
# find the sidecar port (service.json has no port; it is the opencode-cli listener)
$p = (Get-NetTCPConnection -State Listen | Where-Object { (Get-Process -Id $_.OwningProcess).ProcessName -eq 'opencode-cli' } | Select-Object -First 1).LocalPort
Invoke-RestMethod "http://127.0.0.1:$p/api/info" -Headers @{Authorization="Basic $b"}
# statuses shown in the dialog:
Invoke-RestMethod "http://127.0.0.1:$p/api/experimental/usage/limits" -Headers @{Authorization="Basic $b"}
```
Never dump `/api/credential` to a terminal (it contains the live key).

### Legacy notes (Electron era, <= 2.5 — kept for older installs)

- `Show Go usage` command opens the dialog. `Usage: err` despite being
  signed in → rescue script (§10).
- `TitlebarItem` was retired: never re-add it.
- The Electron GUI bundle's staleness banner is gone with the Electron
  build; the Psychoscript files are read directly, so there is nothing
  to rebuild.

### Nothing renders at all

The web app does NOT load Psychoscript desktop plugins. Use OpenCode
Desktop >= 2.6.0.

## 7. Behaviour contract (keep on future edits)

- Header text: `Usage: <rolling>%` only (pill in `session.header`).
- Fetch at most every 5 min + after each prompt end (`session.execution.succeeded`/`failed`, min 2 min gap) + manual Refresh.
- Bars: green <50%, orange 50–75%, red >75%.
- Never log/print the API key.
- Server SDK floor: `dependencies["@opencode/plugin"]=="^2.3.0"`; bare
  `latest` banned.
- GUI half is Psychoscript (`plugin.toml` + `init.js`, CommonJS only,
  no build step); do not reintroduce an Electron `.cjs` bundle.
- Contract fields are append-only in effect: keep `init.js` returning
  all dialog values on every path; HTTP errors surface in the dialog.
- No absolute user paths anywhere (`$HOME` in shell, `os.homedir()` /
  `USERPROFILE`+`HOME` env fallback in code) so the folder works
  copy-pasted onto another PC/account.
- Never re-add `TitlebarItem`. Never re-add server RPC. Never re-add
  `/usage` (superseded — see §11).

## 8. Desktop app auto-update (Task Scheduler, Windows only)

The app checks for updates itself every 10 min and stages the update, but
applying it needs a UI click. Staging layout changed in 2.6.3:
- **2.6.3+**: app unpacks a ready bundle beside the install root at
  `%LOCALAPPDATA%\Programs\.@opencode-aidesktop.ready-<sha256>-<pid>-<seq>\`
  and writes `.@opencode-aidesktop.stage-receipt.json` (`{dir, version,
  channel}`) beside it; the app DB also records `plugin.updater/rune.stagedBundle`.
  The app's native "install on quit" pref is default false.
- **<=2.6.2 (legacy)**: NSIS installer in
  `%LOCALAPPDATA%\@opencodedesktop-updater\pending\` + `update-info.json`;
  stale leftovers are normal.
These two scripts close that gap — same apply order as the official flow
(quit first, then install): `scripts/update-desktop.ps1` (gated applier) +
`scripts/register-update-task.ps1` (one-time dual-trigger registration:
ONIDLE trigger for instant firing at idle start PLUS a daily trigger
repeating every 15 min as backstop — idle triggers are single-shot per
idle episode, so without it a run consumed early by "retry later" would
never refire while continuously idle).
Verified from the app bundle: `quitAndInstall` means the APP quits
itself first, then it spawns the installer — the installer never closes
the app; quitting alone installs nothing on Windows. Our script mirrors
that order headlessly (`CloseMainWindow`, then last-resort force-close
on `opencode-desktop`, then apply).
- Ready bundle (2.6.3+): once the app is closed, copy root `install.json`
  into the ready dir, copy the staged `opencode-desktop.exe` +
  `opencode-desktop.dll` to
  `%LOCALAPPDATA%\rune-opencode.stable\Cache\Updates\opencode-update-helper-<pid>.{exe,dll}`
  and run the helper with `--apply-update --wait 0 --root <root>
  --staged <ready> --exe opencode-desktop.exe --version <ver>
  --sha256 <dir-hash> --updates <updates> --cwd <home> --relaunch --`
  and env `RUNE_UPDATE_COMPANION_DLL=opencode-desktop.dll`. The helper
  swaps dirs, verifies new process readiness, relaunches and exits 0
  (supervisor log: `<updates>\apply.log`). Version/sha come from the
  receipt and ready dir name; the script validates both before acting.
- Legacy pending installer: silent NSIS `/S` as before.
Uses `conhost --headless` and not plain hidden PowerShell: hidden still
flashes a console window on start; headless shows nothing at all and
adds ~4 MB. Caveats: conhost --headless does NOT propagate the child
exit code (upstream bug) — task "Last Run Result" is meaningless, the
log is the truth; and it is a known LOLBAS pattern, so strict enterprise
EDR may flag it (fallback action is in the register script header).
Rules, all load-bearing:
1. Quit order: graceful `CloseMainWindow` + up to 60 s wait. Tray
   apps ignore that, so as LAST resort: re-verify the backend is still
   quiet, then force-close (`opencode-desktop.exe` only; the sidecar
   dies with it). Opt out any time with `-AllowForceClose:$false`.
   Never force a backend that woke up; never force without the quiet
   gate. Residual risk: a run with >quiet-window gaps between DB writes
   could be caught mid-flight — sessions and drafts persist
   continuously, so resume is clean, but in-flight tool calls die.
2. Never interrupt work: skip when the backend is busy. Backend idle
   = live sidecar drains (`/api/session/active` via service.json Basic
   auth, port auto-discovered from the `opencode-cli` listener) falling
   back to `opencode.db*` mtimes within the quiet window (default 5 min,
   tunable `-QuietMinutes`) when the API is unreachable. ANY active
   session counts as busy — including a live chat. A manual
   `schtasks /Run` while you are active just queues (conditions still
   apply): it fires on the next 5-min idle window, it does not run
   immediately. Check the log, not "Last Run Result".
3. Staged version must be strictly newer than installed, and staged
   bytes must match `update-info.json`'s `sha512` (SHA-512, not
   SHA-256). Installed version on 2.6+ comes from
   `opencode-desktop.dll` (or `opencode-cli.version`), because the
   `opencode-desktop.exe` launcher reports a stub `1.1.1`. Stale
   `pending\` leftovers like an already-applied build are normal.
4. A running install is never killed: task `StopOnIdleEnd=false`, and
   a timed-out installer is left alone (killing NSIS mid-write corrupts
   the install). Relaunch if it was running: the script records
   `$wasRunning` at start; after an exit-0 install it reopens the app
   (the shim re-elevates it silently under the elevated task). If the
   user returned mid-run it leaves the relaunch to them. Next manual
   launch is otherwise fresh. The task principal runs with highest
   privileges (`/RL HIGHEST`), matching the operator's elevated app
   (RUNASADMIN shim — task and app tokens must match or force-close
   gets Access denied).
5. Log everything to `desktop-update.log` (same log dir as
   `opencode.log`); every path exits 0 on skip, 1 only on real abort.
6. Division of labor: scheduler owns WHEN (idle trigger + AC conditions);
   script owns WHAT (staged? closed? installed?). No CPU sampling.
7. Never touches sleep/hibernate: no `SetSuspendState` anywhere, no
   re-sleep path. The operator's policy is all-Never and an earlier
   revision that re-slept the PC every 15 min was removed 2026-11-23.
8. Verify shape any time (expected: action
   `conhost.exe --headless powershell.exe -NoProfile ...`, `IdleDuration`
   PT5M, `DisallowStartIfOnBatteries` true, `StopIfGoingOnBatteries`
   true, `StopOnIdleEnd` false; deviations mean the registration was
   edited or is stale — re-run `scripts\register-update-task.ps1`).
   A manual run (`powershell -ExecutionPolicy Bypass -File
   scripts\update-desktop.ps1`) must log `already current` on a fresh
   state; check the log, not "Last Run Result".
   To remove the task: `schtasks /Delete /TN "OpenCode Desktop auto-update" /F`.
   Rollback plan: installers live at versioned URLs
   `https://opencode.ai/files/bin/<version>/opencode-desktop-win-x64.exe`
   (pattern verified live; 2.3.0 HEAD-checks OK). Never drop foreign
   files into `pending\`.

## 9. Run OpenCode as admin (Windows only, operator requirement)

The operator runs the Desktop app elevated. Mechanism: a machine-level
compat shim, `~ RUNASADMIN` on
`HKLM:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers`
for `%LOCALAPPDATA%\Programs\@opencode-aidesktop\opencode-desktop.exe`.
Every launch then elevates (UAC consents once per launch). This is
intentional: do NOT remove the shim, do NOT "fix" elevation away.
Rules, all load-bearing:
1. Integrity must match end to end: elevated app <-> task principal
   `HighestAvailable` (set by `scripts\register-update-task.ps1`, which
   needs an elevated shell; `InteractiveToken` stays). Any medium task
   can never close or kill an elevated app (`Access is denied`). If
   force-close denies everything, run `scripts\check-admin.ps1` first.
2. Never launch the app from an elevated shell to "help": the child
   keeps whatever token it gets. Launch from Start/taskbar; verify with
   `scripts\check-admin.ps1` (MAIN must read High). CAVEAT (seen
   2026-12-17): the RUNASADMIN shim is honored by SHELL launches
   (Explorer / Start menu), NOT by `Start-Process` from a non-elevated
   process — that silently yields a Medium app with the shim still in
   place (restart-desktop.ps1 now relaunches with `-Verb RunAs` when
   not elevated, so expect one UAC consent). A HighestAvailable task
   can still close a Medium app, so the updater works either way, but
   the operator requirement is High.
3. Removing the shim (operator order only): delete that one `Layers`
   value, fully quit, relaunch normally, re-verify MAIN. A
   `HighestAvailable` task can manage a Medium app, never the reverse.
   `register-update-task.ps1` deletes stale `OpenCode.exe` shim entries
   from the Electron era automatically.

## 10. Fresh-PC / key-rescue recipe (self-contained redo)

Copy this whole folder to the new PC first. No admin needed for the
rescue itself. The app can stay open throughout; a Desktop restart is
never required for the rescue itself.

### 0. Prerequisites

- Node.js 18+ on PATH (`node --version`), Python 3 (`python3 --version`,
  stdlib only).
- OpenCode Desktop >= 2.6.0 installed and signed in to Go (models answer
  prompts).
- This project folder (with `plugins/`, `scripts/`, `install.ps1`).
  Public repo: `https://github.com/JonasGMorsch/OpenCodeGoUsageButton`
  (clone it, or copy the folder).

### 1. Confirm it really is OpenCode v2.6+

```powershell
opencode --version
# opencode v2.x.x (>= 2.6.0 for Psychoscript)
Get-Content "$env:LOCALAPPDATA\Programs\@opencode-aidesktop\opencode-desktop.dll" -TotalCount 1 -ErrorAction SilentlyContinue | Out-Null
(Get-Item "$env:LOCALAPPDATA\Programs\@opencode-aidesktop\opencode-desktop.dll").VersionInfo.FileVersion
# 2.6.x or newer; opencode-desktop.exe itself only reports a stub 1.1.1
Get-Content "$env:USERPROFILE\.config\opencode\cli.json"   # must reference https://opencode.ai/v2/...
```

### 2. Install the plugin

From this folder (fixed script, runs on Windows PowerShell 5.1):

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1
```

Copies the server half to `%USERPROFILE%\.config\opencode\plugins\go-usage`
(+ `npm install`), the Psychoscript half (`plugin.toml`, `init.js`) to
`%APPDATA%\rune-opencode.stable\plugins\go-usage`, and the scripts to
`%USERPROFILE%\.config\opencode\scripts`. `opencode.json` must NOT gain
a `plugins` entry. Confirm the installed
`node_modules\@opencode\plugin\package.json` version is >= 2.3.0.
Confirm the installed `plugin.toml` contains
`capabilities = ["network"]` (without it the Plugins row reads
`Installed - Failed: ... does not declare required capability
"network" in plugin.toml`).

### 3. Start / restart the app

Fully quit Desktop (tray → Quit) and reopen. On first run the app asks
*Enable plugin "OpenCode Go usage"?* — it lists the `network`
capability ("Send HTTP and WebSocket network requests"); click
**Enable**. The header shows `Usage: N%`; click it for the 3-bar
dialog. If the plugin was already installed/enabled, adding
`capabilities = ["network"]` changes the file hash, so use Settings ›
Extensions › Plugins → **Reload** and approve the new prompt.

### 4. Rescue the Go key into `auth.json` (for the server tool / TUI)

Desktop signs in via in-app OAuth and may NOT create
`~/.local/share/opencode/auth.json`. Promote the app's own active
credential into `auth.json` (same shape `/connect` writes, other entries
kept):

```powershell
python3 scripts\go-key-rescue.py
```

Expected output: `store: integration_id=opencode-go ...`, `endpoint OK
with key credential:` with rolling/weekly/monthly percentages,
`OK: auth.json written, providers=['opencode-go']`.
The GUI half reads the credential from the server (`/api/credential`),
so it usually works even without this step.

### 5. Verify (§5)

- Plugin row in Settings › Extensions › Plugins reads
  `Installed · On`, capabilities `network`, no error.
- Header shows `Usage: N%`; click → dialog with 3 bars.
- `~/.local/share/opencode/log/opencode.log` has no `failed to load plugin`
  and no `legacy Electron .cjs GUI bundle`.

### 6. Windows only: run as admin + hands-free auto-update

From an ELEVATED PowerShell in this folder (once per PC):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\register-update-task.ps1
powershell -ExecutionPolicy Bypass -File scripts\check-admin.ps1
```

`register-update-task.ps1` sets the `~ RUNASADMIN` shim on
`...\@opencode-aidesktop\opencode-desktop.exe` and registers the
`OpenCode Desktop auto-update` task with `HighestAvailable` +
`conhost --headless` + idle triggers. `check-admin.ps1` must report
MAIN `opencode-desktop.exe` IL=High(admin), shim `~ RUNASADMIN`, task
`RunLevel HighestAvailable`, and installed/staged versions from
`opencode-desktop.dll`. After that, fully quit + relaunch the app so
the shim elevates it. Test the updater once (any shell):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\update-desktop.ps1
Get-Content "$env:USERPROFILE\.local\share\opencode\log\desktop-update.log" -Tail 2
```

A fresh state logs `staged=<ver> installed=<ver>` then `already
current - nothing to do` (exit 0). Section 8 has the full updater
rules; it never touches sleep/hibernate.

### Fixes log (what broke during installs, and why)

1. **`install.ps1` died on PowerShell 5.1 with an em-dash** → keep
   scripts pure ASCII.
2. **`Usage: err` despite being signed in** (Electron era) → no
   `auth.json`; the rescue script merges the key in. Never prints it.
3. **Rescue script reported `DEAD_KEY` for a good key** →
   `opencode.ai` 403s non-browser User-Agents; send a browser UA on the
   test call. The Psychoscript plugin does the same.
4. **2026-11-24: reinstall pulled SDK 2.4.1 onto app 2.3.2 → pill gone**
   → resolved by SDK floor `"^2.3.0"` (see §4).
5. **2026-12-17: app auto-updated to 2.6.3 → pill and updater "gone"**
   → 2.6 dropped Electron/Rune-rewrite: exe/process renamed to
   `opencode-desktop`, GUI plugins must be Psychoscript
   (`plugin.toml` + `init.js` in `<data>\plugins\go-usage`), updater's
   version check read the stub launcher version. Fixed: new `init.js` +
   `plugin.toml`, `InstalledVer` reads `opencode-desktop.dll`, script
   paths/process names updated, shim + task re-registered.
6. **2026-12-17: Psychoscript plugin Failed on reload** → runtime error
   `Http: plugin "go-usage" does not declare required capability
   "network" in plugin.toml` (third-party plugins are default-deny).
   Fixed: added `capabilities = ["network"]` to `plugin.toml`, reloaded
   via Settings › Extensions › Plugins, re-approved the trust prompt.
   Pill then showed the live rolling percent (`Usage: 0%` at the time).
7. **2026-12-17: dialog render crashed `ReferenceError: Unknown
   identifier 'state'`** → top-level helpers (`monthProjected`,
   `paceText`) cannot see `state` declared inside `defineWindow`; pass
   `state` as an argument. Smoke-test `init.js` with stubbed
   `@opencode/plugin` + `@opencode/ui` before restarting (copy it to
   `.cjs` in a temp dir: the repo's `package.json` is `type: module`).
8. **2026-12-18: 2.6.4 update stayed unapplied ("already current")** →
   2.6.3+ stages an unpacked ready bundle beside the install root (see §8)
   instead of the legacy NSIS `pending` installer; the script only read
   `pending` and logged `staged=2.6.3 installed=2.6.3`. Fixed:
   `update-desktop.ps1` reads `.@opencode-aidesktop.stage-receipt.json` +
   `.ready-*`, applies via the staged `--apply-update` helper, verified live
   2.6.3 -> 2.6.4 with helper exit 0 and MAIN High.
9. **2026-12-18: startup pill briefly showed `Usage: err`** → sidecar still
   booting when the plugin's first refresh ran; clicking retried and
   succeeded. Fixed: transient failures retry at 1/2/3/5/8 s, keep
   `Usage: ...` until retries are exhausted, then surface `Error:` in the
   dialog as before.

## 11. Retired: `/usage` is gone on purpose

The `/usage` slash command + `scripts/go-usage.mjs` were removed
(2026-11-15): the pill dialog + `Show Go usage` palette command replaced
them, and the rescue script's printed percentages double as the
headless check. Do NOT re-add the command files; the installers no
longer ship them.

## 12. Known Issues (Manual Fix Needed)

### Go usage pill — manual error check (template)

If the dialog's red `Error:` line names anything not in §6 (verbatim),
paste it back to the session — it is the rejection reason. Do NOT
guess: the dialog surfaces the error unchanged.
