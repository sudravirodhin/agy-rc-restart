# Runtime Limits & Detachment Safety
Sources: `skills/agy-rc-restart/scripts/{agy-rc-restart,agy-rc-restart.ps1}`

## 1. Session & Detachment Rules
- **Never stop daemon synchronously inside an active session:** Running `agy remote-control stop` from a daemon-hosted shell terminates the active turn before `start` runs. Always detach via `agy-rc-restart --reload-only --delay 5` (or omit `--reload-only` when a fallback CLI update is needed).
- **POSIX detachment:** Uses `systemd-run --user --collect --no-block` when user systemd is reachable, otherwise `setsid nohup` / `nohup` + `disown`, serialized by atomic `rc-restart.lock.d` mkdir lock (`agy-rc-restart:268,315`).
- **Windows detachment (no console popup):** Uses a transient Session-0 **S4U** Scheduled Task (`Register-ScheduledTask`, auto-unregistered in `finally`) when elevated AND `Test-TaskSchedulerAvailable` short-circuits cleanly; falls back to headless CIM/WMI `Win32_Process.Create` (`CreateFlags = 16`, `ShowWindow = 0`) when non-elevated. `Get-NonElevatedBootDaemonError` fails closed when non-elevated and `\AntigravityCliDaemon` exists (unless `--session` is explicitly passed) so the daemon cannot be demoted into interactive Session 1. Never use `Interactive` tasks or `Start-Process`.

## 2. Logs & Locks
| Item | Limit / Behavior | Source Ref |
|---|---|---|
| Log rotation cap | `524,288` bytes (`512 KB`), retains last `500` lines | `agy-rc-restart:159-177` |
| Wait-for-PID timeout | Up to `90s` (`--wait-pid <pid>`) before stopping daemon | `agy-rc-restart:96` |
| Default delay | `1s` detached (`0s` with `--sync`); recommend `5s` inside agent turns | `agy-rc-restart:95` |

## 3. Test Safety
- Keep tests (`./tests/test_unix.sh`, `./tests/test_windows.ps1`) strictly isolated using temporary mock `AGY_BIN` and `AGY_RC_LOG` env overrides so the live `AntigravityCliDaemon` is never stopped during tests.
