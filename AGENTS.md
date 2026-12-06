# AGENTS.md — agy-rc-restart

Cross-platform (Bash + Windows PowerShell 5.1+) Antigravity skill/plugin and CLI for safe detached Remote Control sidebar reloads (`--reload-only`), daemon diagnostics (`--status`, `--logs`), and fallback CLI updates.

---

## 1. Token-Efficiency & Reuse Rules (PRIORITY #1)

1. **Read `.cache/` FIRST**: Open `.cache/codebase_index.md` and `.cache/runtime_limits.md` before modifying launcher or test scripts.
2. **Scope searches strictly**: Search inside `skills/`, `tools/`, `tests/`, and `.cache/`.
3. **Read targeted line ranges**: Use `sym:Line` slices from `.cache/codebase_index.md` instead of loading `agy-rc-restart.ps1` whole (`> 1,200` lines).
4. **Reuse Before Creating**: Keep CLI flags (`--reload-only` / `--no-update` / `-ReloadOnly`, `--status`, `--logs`, `--dry-run`) and validation invariants aligned across both `agy-rc-restart` (Bash) and `agy-rc-restart.ps1` (PowerShell).
5. **Batch parallel calls**: Group independent reads and edits cleanly.
6. **Refresh cache after source edits**: Run `node tools/refresh_cache.mjs` (or `npm run cache:refresh`). Update `.cache/runtime_limits.md` if detachment or log-rotation limits change.

## 2. Cache Index

| Cache File | Purpose | Open When |
|---|---|---|
| `.cache/codebase_index.md` | Module map and function/arg line pointers (`sym:Line`) | **Start of every code/audit task** |
| `.cache/runtime_limits.md` | Detachment rules (`S4U` / CIM-WMI / `systemd-run`), lock & log rotation caps | Before changing process detachment, locking, or Windows Task Scheduler logic |

## 3. Build, Verify & Constraints

- **Verify**: `./tests/test_unix.sh` (`powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\test_windows.ps1` on Windows)
- **Hard Constraints**:
  - Routine `agy` CLI updates are handled by the built-in Web UI updater; emphasize `--reload-only --delay 5` for sidebar JSON reloads alongside `agy-project-organizer`.
  - On Windows, use transient Session-0 `S4U` Scheduled Tasks (with `Test-IsElevated` short-circuit + `finally` cleanup) or detached CIM/WMI `Win32_Process.Create`; never use `Interactive` tasks or `Start-Process`.
  - Keep all automated tests mocked (`AGY_BIN`, `AGY_RC_LOG`) so live `AntigravityCliDaemon` instances are never touched.
  - Never commit AI watermarks, private paths, or company-specific strings.
