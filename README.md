# OpenCode Go Usage Button

Adds an **OpenCode Go usage pill** to [OpenCode Desktop](https://opencode.ai) and shows the 5-hour, weekly and monthly Go allowance windows in a detail dialog.

![OpenCode Go usage dialog](docs/usage-dialog.png)

## What it does

- **Session header pill**: `Usage: N%` (5-hour rolling window) with a tooltip and click-to-open dialog.
- **Detail dialog**: centered 3 bars (5h / Week / Month), clean 24-hour reset dates (`Resets on HH:MM` / `Resets on DD/MM at HH:MM`), monthly pace projection, Refresh and Close buttons; errors appear in red.
- **Palette command**: `Show Go usage`.
- **Model-picker meter**: publishes the same windows via `Models.SetGoUsage`.
- **Agent tool**: `go.usage` (`go_usage`) for server/TUI sessions.
- **TUI footer**: `Go N%|N%|N%` in terminal sessions.
- **Refresh policy**: every 5 minutes, after each prompt run (minimum 2-minute gap), and on manual Refresh. At app start, transient failures retry briefly (1/2/3/5/8 s) before showing `Usage: err`; persistent errors still appear in the dialog.

The Go API key is read from OpenCode's local credential store (`/api/credential` for the GUI half, `auth.json` / `OPENCODE_GO_API_KEY` for the server half) and is never logged or printed.

## Requirements

- OpenCode Desktop **>= 2.6.0** for the Psychoscript GUI half (Rune rewrite).
- Node.js 18+ on `PATH` (needed for `npm install` of the server half).
- An OpenCode Go subscription connected in OpenCode (`/connect` -> OpenCode Go).
- Python 3 (stdlib only) for the optional key-rescue script.
- Network access to `https://opencode.ai`.

## Install

### Track it in GitHub Desktop (optional)

GitHub Desktop -> File -> Add local repository -> pick this folder (or
clone `JonasGMorsch/OpenCodeGoUsageButton` from the app). The
`github open <path>` CLI command opens the app but does not reliably
register an already-cloned folder — add it from the menu if it is not
listed.

### Windows

From this folder in any shell:

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1
```

Then, from an **elevated** PowerShell, once per PC (sets the `RUNASADMIN` shim and registers the idle auto-update task):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\register-update-task.ps1
```

Fully quit OpenCode Desktop (tray -> Quit) and reopen it. Approve the trust prompt **Enable plugin "OpenCode Go usage"?** when it asks (it requests the `network` capability). If the server tool or TUI needs the Go key in `auth.json`, run:

```powershell
python scripts\go-key-rescue.py
```

Verify:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\check-admin.ps1
```

### macOS / Linux

```bash
bash install.sh
```

Restart OpenCode Desktop and approve the plugin trust prompt.

## Verify

- Settings -> Extensions -> Plugins lists `go-usage` / **OpenCode Go usage** as installed and on, with the `network` capability and no errors.
- The session header shows `Usage: N%`; click it to see the 3-bar dialog.
- `Show Go usage` in the command palette opens the same dialog.
- `go.usage` is available to agents.
- `~/.local/share/opencode/log/opencode.log` contains no `failed to load plugin` or legacy Electron `.cjs` warnings.

## Auto-update and admin helpers (Windows)

The `scripts/` folder also contains:

- `update-desktop.ps1` — applies staged Desktop updates when the app is idle and the backend is quiet (both the 2.6.3+ ready-bundle layout and the legacy pending installer). It never touches sleep/hibernate.
- `register-update-task.ps1` — sets the admin shim on `opencode-desktop.exe` and registers the idle + repeating update task with highest privileges.
- `check-admin.ps1` — verifies elevation, shim, task level, and installed/staged versions. The array `staged:` reads the legacy pending installer; after a 2.6.3+ ready-bundle update it may still show the old pending version while `installed:` is current — that is normal (`staged older/equal -> updater will no-op`).
- `restart-desktop.ps1` — instant full restart of the Desktop app and its sidecars. Add `-Detached` to arm it from a script or agent and keep running; it relaunches elevated via UAC when needed.
- `go-key-rescue.py` — copies the app's active Go credential into `auth.json` and prints the three usage windows without ever printing the key.

## Update an existing install

Run the updater script for your platform instead of the installer:

```powershell
powershell -ExecutionPolicy Bypass -File update.ps1
```

```bash
bash update.sh
```

The updater logs whether a full install ran (`Update needed`) or the installed plugin/script copies already match (`Up to date`). After a plugin update, restart OpenCode Desktop (`scripts\restart-desktop.ps1 -Detached` on Windows) and approve the trust prompt if it appears.

## Documentation

See [AGENTS.md](AGENTS.md) for the full manual: architecture, credential handling, troubleshooting, migration notes from the Electron era, and the fresh-PC setup recipe.
