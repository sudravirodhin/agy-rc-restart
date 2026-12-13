# agy-rc-restart

Cross-platform (**Linux, macOS, WSL, BSD, and Windows**) detached Remote Control restarter, sidebar/config reloader, diagnostic CLI, and fallback updater (`AntigravityCliDaemon`).

## Why `agy-rc-restart`?

> **Note on CLI updates:** Antigravity's built-in Web UI updater now handles routine `agy` updates cleanly on its own. Where `agy-rc-restart` remains essential—especially paired with **[`agy-project-organizer`](https://github.com/sudravirodhin/agy-project-organizer)**—is safely pushing edited `~/.gemini/config/projects/*.json` sidebar configurations live (`--reload-only --delay 5`), inspecting daemon health/logs (`--status`, `--logs`), and performing fallback CLI updates without severing an active Remote Control turn.

When running commands from inside an active Antigravity Remote Control session (`agy remote-control serve`), executing `agy remote-control stop` directly kills the daemon hosting your current shell mid-turn—severing the connection before `agy remote-control start` (or an optional `agy update`) can run.

`agy-rc-restart` detaches a lightweight worker into an OS-isolated background execution context so the calling turn can finish cleanly before the daemon bounces:

```text
[Wait optional --delay / --wait-pid] -> agy remote-control stop -> [agy update] -> agy remote-control start --name <host> -> status verify
```

## Platform Support & Detachment Matrix

| Platform | Detachment Mechanism | Log Location | Lock Mechanism |
|---|---|---|---|
| **Linux (systemd user session)** | Transient user unit (`systemd-run --user --collect --no-block`) | `~/.cache/antigravity/rc-restart.log` | Atomic dir `rc-restart.lock.d` |
| **macOS / WSL / BSD / non-systemd Unix** | `setsid nohup` / `nohup` + `disown` | `${XDG_CACHE_HOME:-~/.cache}/antigravity/rc-restart.log` | Atomic dir `rc-restart.lock.d` |
| **Windows 11 / PowerShell 5.1+ (elevated)** | Transient Session-0 **S4U** Scheduled Task (auto-unregisters in `finally`) | `%LOCALAPPDATA%\antigravity\cache\rc-restart.log` | Exclusive lock file `rc-restart.lock` |
| **Windows 11 / PowerShell 5.1+ (non-elevated)** | Headless `Win32_Process.Create` via CIM/WMI (`CreateFlags = 16`, `ShowWindow = 0`); fails closed if Session-0 `\AntigravityCliDaemon` boot task exists unless `--session` is passed | `%LOCALAPPDATA%\antigravity\cache\rc-restart.log` | Exclusive lock file `rc-restart.lock` |

> **Note:** On Windows, Git Bash / MSYS2 / Cygwin automatically delegates `skills/agy-rc-restart/scripts/agy-rc-restart` to `agy-rc-restart.ps1` so both shells share identical behavior and safety guarantees.
>
> **Windows Session-0 Boot Daemon Safety:** When `\AntigravityCliDaemon` is registered as a Session-0 boot task on Windows, running `agy-rc-restart` from a **non-elevated** shell refuses to run (unless `--session` is explicitly passed) rather than demoting the daemon into interactive Session 1—which would open visible Command Prompt / Windows Terminal popups and fight any watchdog. Re-run from an elevated (`Run as administrator`) terminal or trigger `/agy-rc-restart` from an Antigravity Web UI chat instead.

## Installation

### Option 1 — Antigravity Plugin (Skill bundled)

```bash
agy plugin install https://github.com/sudravirodhin/agy-rc-restart
```

> Note: `agy plugin install` installs the plugin and bundled skill scripts under `~/.gemini/config/plugins/agy-rc-restart/` (on older `agy` CLI builds, clone the repo and run `agy plugin install .` inside it). If you also want `agy-rc-restart` directly on your shell `PATH` (`~/.local/bin`), run `./install.sh` (Unix) or `.\install.ps1` (Windows) from Option 2.

### Option 2 — Install CLI on `PATH` (+ optional Skill / Plugin)

**Linux / macOS / WSL:**
```bash
git clone https://github.com/sudravirodhin/agy-rc-restart.git
cd agy-rc-restart
./install.sh --install-skill
```

**Windows (PowerShell):**
```powershell
git clone https://github.com/sudravirodhin/agy-rc-restart.git
cd agy-rc-restart
.\install.ps1 -InstallSkill
```

Both installers support `--install-plugin` / `-InstallPlugin` and `--dry-run` / `-DryRun`.

## CLI Usage & Flags

```bash
# Read-only health check: agy version, daemon status, running serve PID(s), lock state, log tail
agy-rc-restart --status

# Non-destructive preview of resolved launcher, binary, instance name, and commands
agy-rc-restart --dry-run

# Print last N lines of restart log (default: 30)
agy-rc-restart --logs
agy-rc-restart --logs 50

# Fast sidebar/config reload without updating `agy` (e.g., after editing ~/.gemini/config/projects/*.json)
agy-rc-restart --reload-only --delay 5
agy-rc-restart --no-update --delay 5    # equivalent; on Windows PowerShell -ReloadOnly is also accepted

# Fallback detached `agy update` + daemon restart with a 5s grace period
agy-rc-restart --delay 5

# Override Remote Control instance name or wait for an interactive agy PID to exit first
agy-rc-restart --name "workstation" --wait-pid 12345 --delay 2

# Synchronous foreground execution (only from a local non-daemon shell)
agy-rc-restart --sync
```

### Environment Variables

| Variable | Platform | Purpose | Default |
|---|---|---|---|
| `AGY_RC_NAME` | All | Default `--name` passed to `agy remote-control start` | Local hostname |
| `AGY_BIN` | All | Explicit path to `agy` / `agy.exe` | Auto-detected (`~/.local/bin`, `%LOCALAPPDATA%\agy\bin`, `PATH`, Homebrew) |
| `AGY_RC_LOG` | All | Custom restart log file path | `~/.cache/antigravity/rc-restart.log` / `%LOCALAPPDATA%\antigravity\cache\rc-restart.log` |
| `AGY_WATCHDOG_DISABLE_FLAG` | Windows | Optional pause flag file created during restart and cleaned up in `finally` (or pass `--watchdog-flag <path>`) | Unset |
| `AGY_WATCHDOG_TASK` | Windows | Optional Scheduled Task name inspected by `--status` | `AntigravityCliDaemonWatchdog` |
| `AGY_WATCHDOG_STATE_FILE` | Windows | Optional JSON state file printed by `--status` | Unset |

## Testing (Read-Only / Mocked)

Both test suites validate syntax, CLI flags, log reading, status output, and dry-run installers using temporary directories and a mock `AGY_BIN`—they never touch your running daemon:

```powershell
# Windows
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\test_windows.ps1
```

```bash
# Linux / macOS / WSL / Git Bash
./tests/test_unix.sh
```

## Related Projects

- **[`agy-project-organizer`](https://github.com/sudravirodhin/agy-project-organizer)** — Audits Antigravity workspaces, groups repositories into budget-safe Anchor-first projects, safely backs up/restores `~/.gemini/config/projects/*.json`, and relies on `agy-rc-restart` for safe Remote Control reloads.

---

## Development Methodology & AI Disclosure

> **Disclosure — AI-Assisted Development:**  
> AI / LLMs were used in the development of this tool. I'm a developer by trade and worked on this with an LLM in my free time alongside testing and polish. Included here for transparency — the full skill definition, launchers, installers, and tests are open to inspect.
