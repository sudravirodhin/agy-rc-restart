# Codebase Index
Auto-generated map of `3` source files (2,034 LOC). Read target `sym:Line` slices instead of whole files; reuse **Shared Helpers** before adding new utilities.

## 1. Shared Helpers & Canonical Utilities
- *(none matched utils/helpers/shared/common/lib/core paths)*

## 2. Duplicate Symbol Radar (Consolidation Candidates)
- *(no non-lifecycle cross-module symbol duplicates detected)*

## 3. Module Map
- `skills/agy-rc-restart/scripts/agy-rc-restart` (641L): `default_host_name:21`, `iso_now:25`, `resolve_self:29`, `usage:81`, `resolve_agy_bin:108`, `ensure_systemd_env:139`, `prepare_log_file:150`, `rotate_log_file:159`, `log_line:179`, `run_logged:185`, `get_daemon_serve_pids:189`, `show_log_tail:197`, `show_status_report:227`, `cleanup_lock:260`, `acquire_worker_lock:268`, `has_user_systemd:315`, `run_worker:319`
- `skills/agy-rc-restart/scripts/agy-rc-restart.ps1` (1322L): `Get-DefaultHostName:10`, `Get-UsageText:43`, `Enable-Utf8Console:69`, `Write-StdErr:77`, `Format-Win32Arg:82`, `Join-Win32Args:95`, `Format-Timestamp:103`, `Resolve-AgyBin:107`, `Resolve-WatchdogDisableFlag:151`, `Initialize-LogFile:169`, `Invoke-LogRotate:199`, `Write-LogLine:223`, `Invoke-NativeCapture:236`, `Invoke-NativeLogged:339`, `Get-DaemonServeProcesses:358`, `Test-IsElevated:370`, `Test-TaskSchedulerAvailable:376`, `Get-ScheduledTaskState:389`, `Get-NonElevatedBootDaemonError:431`, `Wait-ProcessIdsExit:453` *(+5)*
- `tools/refresh_cache.mjs` (71L): `resolveGenerator:14`
