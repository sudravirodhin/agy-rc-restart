---
name: agy-rc-restart
description: >-
  Safely reload `~/.gemini/config/projects/*.json` sidebar changes
  (`--reload-only`), inspect Antigravity Remote Control daemon health
  (`AntigravityCliDaemon`), or run a fallback `agy` update in an isolated
  background session across Linux, macOS, WSL, and Windows via `agy-rc-restart`.
  Routine `agy` CLI updates are now covered by the built-in Web UI updater,
  while `agy-rc-restart` remains essential alongside `agy-project-organizer` for
  detached sidebar reloads and daemon diagnostics. Use whenever the user asks to
  reload sidebar project configs, restart Remote Control, inspect daemon health,
  read restart logs, or update `agy` from the terminal. Preferred over
  `ctxu8-agy-daemon` on Windows whenever Session-0 `S4U` detachment, fail-closed
  Session-1 protection, or watchdog coordination is required.
---

# Antigravity Remote Control Restarter

Use `agy-rc-restart` (on `PATH`, e.g. `~/.local/bin/agy-rc-restart`, or directly via `<skill-dir>/scripts/agy-rc-restart` on Unix/Git Bash or `powershell -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>\scripts\agy-rc-restart.ps1"` on Windows) to inspect, update `agy`, and restart the Antigravity Remote Control daemon without severing the active session mid-flight.

## Hard Safety Guardrails

- **Never run `agy remote-control stop` or `agy remote-control start` directly** inside an agent `run_command` shell — stopping the daemon from a daemon-hosted shell kills the caller mid-turn.
- **Never restart while other conversations, subagents, or background tasks are active**, and never bounce the daemon without explicit user authorization.
- **Always pass `--delay 5`** when queuing a restart from an active Antigravity session so the agent turn completes before the daemon disconnects.
- **Windows launcher safety:** Never register an `Interactive` Scheduled Task and never fall back to `Start-Process`. `agy-rc-restart.ps1` uses a transient Session-0 **S4U** Scheduled Task when elevated, or detached **CIM/WMI `Win32_Process.Create`** (`CreateFlags = 16`, `ShowWindow = 0`) when non-elevated. When `\AntigravityCliDaemon` is registered as a Session-0 boot task on Windows, `agy-rc-restart.ps1` fails closed from non-elevated shells (unless `--session` is explicitly passed) so it cannot demote the daemon into interactive Session 1 and cause visible console popups.
- **Supersedes `ctxu8-agy-daemon` on Windows:** Prefer `agy-rc-restart` over `ctxu8 agy restart|update` on Windows hosts—`agy-rc-restart.ps1` uses transient Session-0 **S4U** / CIM-WMI detachment, fails closed against Session-1 demotion of `\AntigravityCliDaemon`, and coordinates with external watchdog pause flags rather than using a plain detached Node spawn.

## Read-Only Diagnostics

Run these anytime without modifying the running daemon:

```bash
# Full health check: agy version, remote-control status, live serve PID, lock state, recent log
agy-rc-restart --status

# Preview resolved launcher mode, binary path, instance name, and commands
agy-rc-restart --dry-run

# Read recent restart log lines (default 30, or specify N)
agy-rc-restart --logs
agy-rc-restart --logs 50
```

## Reloading Sidebar Configs or Restarting Daemon

> Routine `agy` CLI updates are now handled by Antigravity's built-in Web UI updater; use `--reload-only` (or `--no-update`) by default for fast sidebar/config reloads after editing `~/.gemini/config/projects/*.json`, and omit `--reload-only` only when an explicit CLI fallback update is requested.

Always run `agy-rc-restart --dry-run` first if verifying flags, launcher mode, or instance names:

```bash
# Fast sidebar/config reload only (skip `agy update`), e.g. after editing ~/.gemini/config/projects/*.json
agy-rc-restart --reload-only --delay 5
agy-rc-restart --no-update --delay 5   # alias; -ReloadOnly also works on Windows

# Fallback: update `agy` and restart Remote Control detached after a 5s grace period
agy-rc-restart --delay 5

# Custom instance name override (defaults to local hostname, or AGY_RC_NAME)
agy-rc-restart --name "<instance-name>" --delay 5

# Wait up to 90s for an interactive agy PID to exit before stopping the daemon
agy-rc-restart --wait-pid 12345 --delay 2

# Synchronous foreground run (only from a local non-daemon terminal)
agy-rc-restart --sync
```

## Platform Behavior & Sandbox Notes

- **Linux (systemd user session):** Launches an isolated transient unit (`systemd-run --user --collect --no-block`) outside the daemon's own cgroup. If a terminal sandbox blocks host user D-Bus (`systemctl --user show-environment`), re-run **only** the `agy-rc-restart` command outside the sandbox so it queues a real host-side unit.
- **macOS / WSL / non-systemd Unix:** Detaches via `setsid nohup` (or `nohup`) + `disown`. Logs to `${XDG_CACHE_HOME:-~/.cache}/antigravity/rc-restart.log` (or `AGY_RC_LOG`), rotates above `512 KB`, and uses an atomic lock directory (`rc-restart.lock.d`).
- **Windows:** Uses a transient Session-0 `S4U` Scheduled Task (when elevated) or headless CIM/WMI `Win32_Process.Create` (when non-elevated), fails closed if run non-elevated while a Session-0 `\AntigravityCliDaemon` boot task is registered (unless `--session` is explicitly passed, preventing Session-1 console-window popups), drains `agy.exe remote-control serve` up to `15s` before `agy update` to avoid binary locks, logs UTF-8 to `%LOCALAPPDATA%\antigravity\cache\rc-restart.log`, and optionally creates/clears an external watchdog pause file if `--watchdog-flag <path>` or `AGY_WATCHDOG_DISABLE_FLAG` is configured.

## After Queuing a Restart

Report:
- The queued transient systemd unit (`journalctl --user -u <unit>`), Windows S4U task name, or detached background PID.
- The log file path (`~/.cache/antigravity/rc-restart.log` on Unix; `%LOCALAPPDATA%\antigravity\cache\rc-restart.log` on Windows).
- How the operator can verify recovery (`agy-rc-restart --status` or `agy remote-control status`).
