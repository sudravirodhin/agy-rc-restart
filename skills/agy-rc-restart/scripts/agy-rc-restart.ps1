# Detached/service-safe restarter for the Antigravity Remote Control daemon (Windows).
# Runs `agy remote-control stop`, waits for daemon process exit, runs `agy update`,
# and runs `agy remote-control start --name ...` inside a transient Session-0 S4U Scheduled Task
# (when elevated) or a headless detached CIM/WMI Win32_Process (when non-elevated) so calling it
# from inside an active Remote Control session cannot kill the restart mid-flight.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-DefaultHostName {
    if (-not [string]::IsNullOrEmpty($env:COMPUTERNAME)) {
        return $env:COMPUTERNAME.ToLowerInvariant()
    }
    try {
        $dnsHost = [System.Net.Dns]::GetHostName()
        if (-not [string]::IsNullOrEmpty($dnsHost)) {
            return $dnsHost.Split('.')[0].ToLowerInvariant()
        }
    }
    catch {
    }
    return 'localhost'
}

$scriptArgs = @($args)

$Name = if (-not [string]::IsNullOrEmpty($env:AGY_RC_NAME)) { $env:AGY_RC_NAME } else { Get-DefaultHostName }
$AgyBinOverride = $null
$LogFileOverride = $null
$WatchdogFlagOverride = $null
$Session = $false
$DoUpdate = $true
$Sync = $false
$DryRun = $false
$ShowStatus = $false
$ShowLogs = $false
$TailLines = 30
$Worker = $false
$TaskName = $null
$WaitPid = 0
[Nullable[int]]$Delay = $null

function Get-UsageText {
    return @'
Usage: agy-rc-restart [options]

Detached restarter, sidebar/config reloader, diagnostics CLI, and optional updater for the Antigravity Remote Control daemon.

Options:
  --name <name>           Instance name for `agy remote-control start --name`
                          (default: local hostname, or $env:AGY_RC_NAME)
  --session               Pass --session to `agy remote-control start` (login-scoped)
  --no-update             Skip running `agy update` before starting the daemon
  --skip-update           Alias for --no-update
  --reload-only           Alias for --no-update (also -ReloadOnly; fast sidebar/config reload)
  --delay <secs>          Seconds to wait before stopping (default: 1 detached, 0 with --sync)
  --wait-pid <pid>        Wait up to 90s for an interactive agy.exe PID to exit before stopping
  --watchdog-flag <path>  Optional pause flag file created during restart (or $env:AGY_WATCHDOG_DISABLE_FLAG)
  --sync                  Run inline in the foreground instead of detaching
  --foreground            Alias for --sync
  --dry-run               Print resolved launcher, paths, and commands without executing
  --status                Show read-only daemon, lock, and recent restart log status
  --logs [N]              Print the last N lines of the restart log as UTF-8 (default: 30)
  --tail <N>              Same as --logs <N>
  -h, --help              Show this help message
'@
}

function Enable-Utf8Console {
    try {
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    }
    catch {
    }
}

function Write-StdErr {
    param([string]$Message)
    [Console]::Error.WriteLine($Message)
}

function Format-Win32Arg {
    param([AllowEmptyString()][string]$Value)
    if ($null -eq $Value -or $Value.Length -eq 0) {
        return '""'
    }
    if ($Value -notmatch '[\s"]') {
        return $Value
    }
    $escaped = [regex]::Replace($Value, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return '"' + $escaped + '"'
}

function Join-Win32Args {
    param([string[]]$Arguments)
    if ($null -eq $Arguments -or $Arguments.Count -eq 0) {
        return ''
    }
    return (@($Arguments | ForEach-Object { Format-Win32Arg -Value $_ }) -join ' ')
}

function Format-Timestamp {
    return (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
}

function Resolve-AgyBin {
    param([string]$ExplicitPath)

    $candidate = $null
    if (-not [string]::IsNullOrEmpty($ExplicitPath)) {
        $candidate = $ExplicitPath
    }
    elseif (-not [string]::IsNullOrEmpty($env:AGY_BIN)) {
        $candidate = $env:AGY_BIN
    }

    if (-not [string]::IsNullOrEmpty($candidate)) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Get-Item -LiteralPath $candidate).FullName
        }
        Write-StdErr "Error: AGY_BIN='$candidate' was not found."
        exit 1
    }

    $candidates = @()
    if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
        $candidates += (Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe')
    }
    if (-not [string]::IsNullOrEmpty($HOME)) {
        $candidates += (Join-Path $HOME '.local\bin\agy.exe')
    }

    foreach ($path in $candidates) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            return (Get-Item -LiteralPath $path).FullName
        }
    }

    foreach ($cmdName in @('agy.exe', 'agy')) {
        $cmd = Get-Command -Name $cmdName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $cmd -and -not [string]::IsNullOrEmpty($cmd.Source)) {
            return $cmd.Source
        }
    }

    Write-StdErr "Error: could not find executable 'agy' binary (checked AGY_BIN, $env:LOCALAPPDATA\agy\bin\agy.exe, $HOME\.local\bin\agy.exe, PATH)."
    exit 1
}

function Resolve-WatchdogDisableFlag {
    param([string]$ExplicitPath)

    if (-not [string]::IsNullOrEmpty($ExplicitPath)) {
        if ($ExplicitPath -eq 'NONE') {
            return $null
        }
        return $ExplicitPath
    }
    if (-not [string]::IsNullOrEmpty($env:AGY_WATCHDOG_DISABLE_FLAG)) {
        if ($env:AGY_WATCHDOG_DISABLE_FLAG -eq 'NONE') {
            return $null
        }
        return $env:AGY_WATCHDOG_DISABLE_FLAG
    }
    return $null
}

function Initialize-LogFile {
    param([string]$RequestedPath)

    $candidates = @($RequestedPath)
    $fallbackName = "agy-rc-restart-$($env:USERNAME).log"
    if (-not [string]::IsNullOrEmpty($env:TEMP)) {
        $candidates += (Join-Path $env:TEMP $fallbackName)
    }

    foreach ($path in $candidates) {
        if ([string]::IsNullOrEmpty($path)) {
            continue
        }
        try {
            $dir = Split-Path -Path $path -Parent
            if (-not [string]::IsNullOrEmpty($dir) -and -not (Test-Path -LiteralPath $dir -PathType Container)) {
                New-Item -Path $dir -ItemType Directory -Force | Out-Null
            }
            $fs = [System.IO.File]::Open($path, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            $fs.Dispose()
            return $path
        }
        catch {
            continue
        }
    }

    throw "Unable to prepare log file at '$RequestedPath' or fallback under TEMP."
}

function Invoke-LogRotate {
    param(
        [string]$Path,
        [int]$MaxBytes = 524288,
        [int]$KeepLines = 500
    )

    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
            return
        }
        $fi = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
        if ($null -ne $fi -and $fi.Length -gt $MaxBytes) {
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            $allLines = [System.IO.File]::ReadAllLines($Path, $utf8NoBom)
            $startIdx = [Math]::Max(0, $allLines.Length - $KeepLines)
            $tail = @($allLines[$startIdx..($allLines.Length - 1)])
            [System.IO.File]::WriteAllLines($Path, $tail, $utf8NoBom)
        }
    }
    catch {
    }
}

function Write-LogLine {
    param(
        [string]$Path,
        [string]$Message,
        [bool]$MirrorStdout
    )
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::AppendAllText($Path, $Message + [Environment]::NewLine, $utf8NoBom)
    if ($MirrorStdout) {
        [Console]::Out.WriteLine($Message)
    }
}

function Invoke-NativeCapture {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [int]$TimeoutSeconds = 30
    )

    $joinedArgs = Join-Win32Args -Arguments $Arguments
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8NoBom
    $psi.StandardErrorEncoding = $utf8NoBom

    if ($FilePath -match '\.(cmd|bat)$') {
        $psi.FileName = if (-not [string]::IsNullOrEmpty($env:ComSpec)) { $env:ComSpec } else { 'cmd.exe' }
        if ([string]::IsNullOrEmpty($joinedArgs)) {
            $psi.Arguments = '/d /s /c ""' + $FilePath + '""'
        }
        else {
            $psi.Arguments = '/d /s /c ""' + $FilePath + '" ' + $joinedArgs + '"'
        }
    }
    else {
        $psi.FileName = $FilePath
        $psi.Arguments = $joinedArgs
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $timedOut = $false
    $exitCode = 1
    $outText = ''
    $errText = ''

    try {
        [void]$proc.Start()
        $proc.StandardInput.Close()

        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()

        $timeoutMs = [Math]::Max(1, $TimeoutSeconds) * 1000
        if ($proc.WaitForExit($timeoutMs)) {
            $proc.WaitForExit()
            $exitCode = [int]$proc.ExitCode
        }
        else {
            $timedOut = $true
            $exitCode = 124
            try {
                $proc.Kill()
            }
            catch {
            }
            try {
                [void]$proc.WaitForExit(2000)
            }
            catch {
            }
        }

        try {
            [void][System.Threading.Tasks.Task]::WaitAll(@([System.Threading.Tasks.Task]$outTask, [System.Threading.Tasks.Task]$errTask), 2000)
        }
        catch {
        }

        if ($outTask.IsCompleted -and -not $outTask.IsFaulted -and -not $outTask.IsCanceled) {
            $outText = $outTask.Result
        }
        if ($errTask.IsCompleted -and -not $errTask.IsFaulted -and -not $errTask.IsCanceled) {
            $errText = $errTask.Result
        }
    }
    finally {
        $proc.Dispose()
    }

    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($text in @($outText, $errText)) {
        if (-not [string]::IsNullOrEmpty($text)) {
            $trimmed = [regex]::Replace($text, '\r?\n\z', '')
            if ($trimmed.Length -gt 0) {
                foreach ($line in ($trimmed -split '\r?\n')) {
                    $lines.Add($line)
                }
            }
        }
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        TimedOut = $timedOut
        Lines    = @($lines.ToArray())
    }
}

function Invoke-NativeLogged {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [string]$LogPath,
        [bool]$MirrorStdout,
        [int]$TimeoutSeconds = 60
    )

    $res = Invoke-NativeCapture -FilePath $FilePath -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds
    foreach ($line in @($res.Lines)) {
        Write-LogLine -Path $LogPath -Message $line -MirrorStdout $MirrorStdout
    }
    if ($res.TimedOut) {
        Write-LogLine -Path $LogPath -Message "[$(Format-Timestamp)] Error: command timed out after ${TimeoutSeconds}s: $FilePath $($Arguments -join ' ')" -MirrorStdout $MirrorStdout
    }
    return [int]$res.ExitCode
}

function Get-DaemonServeProcesses {
    try {
        return @(
            Get-CimInstance Win32_Process -Filter "Name='agy.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.CommandLine -match 'remote-control\s+serve' }
        )
    }
    catch {
        return @()
    }
}

function Test-IsElevated {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-TaskSchedulerAvailable {
    try {
        $svc = Get-Service -Name 'Schedule' -ErrorAction SilentlyContinue
        if ($null -eq $svc -or $svc.Status -ne 'Running') {
            return $false
        }
        return ($null -ne (Get-Module -ListAvailable -Name 'ScheduledTasks' | Select-Object -First 1))
    }
    catch {
        return $false
    }
}

function Get-ScheduledTaskState {
    <#
    .SYNOPSIS
        Queries a task's state string via Schedule.Service COM without loading the ScheduledTasks CDXML module.
    #>
    param([string]$TaskName)

    if ([string]::IsNullOrWhiteSpace($TaskName)) {
        return $null
    }

    $sched = $null
    try {
        $sched = New-Object -ComObject Schedule.Service
        $sched.Connect()
        $task = $sched.GetFolder('\').GetTask($TaskName)
        if ($null -eq $task) {
            return $null
        }
        switch ([int]$task.State) {
            0 { return 'Unknown' }
            1 { return 'Disabled' }
            2 { return 'Queued' }
            3 { return 'Ready' }
            4 { return 'Running' }
            default { return [string]$task.State }
        }
    }
    catch {
        return $null
    }
    finally {
        if ($null -ne $sched) {
            try {
                [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($sched)
            }
            catch {
            }
        }
    }
}

function Get-NonElevatedBootDaemonError {
    param(
        [bool]$IsElevated,
        [bool]$UseSession,
        [AllowNull()][string]$DaemonTaskState
    )

    if ($IsElevated -or $UseSession -or [string]::IsNullOrEmpty($DaemonTaskState)) {
        return $null
    }

    return @"
Error: Cannot restart Windows boot daemon '\AntigravityCliDaemon' (state: $DaemonTaskState) from a non-elevated shell.
Running non-elevated stops the Session-0 daemon and relaunches agy.exe in your interactive desktop (Session 1), causing visible Command Prompt / Windows Terminal popups and fighting the watchdog.

To restart safely:
  1. Re-run 'agy-rc-restart' from an elevated (Run as administrator) terminal, OR
  2. Run '/agy-rc-restart' (or 'agy-rc-restart --reload-only --delay 5') from an Antigravity Web UI chat (runs elevated in Session 0), OR
  3. Pass '--session' explicitly only if you intentionally want a non-elevated login-scoped daemon.
"@
}

function Wait-ProcessIdsExit {
    <#
    .SYNOPSIS
        Waits up to TimeoutSeconds for target PIDs via OS Process.WaitForExit, falling back to Get-Process polling if access is denied.
    #>
    param(
        [int[]]$ProcessIds,
        [int]$TimeoutSeconds
    )

    $remaining = New-Object 'System.Collections.Generic.List[int]'
    $usedFallback = $false
    $targetPids = @($ProcessIds | Where-Object { $_ -gt 0 } | Select-Object -Unique)
    if ($targetPids.Count -eq 0) {
        return [pscustomobject]@{
            RemainingPids = @()
            UsedFallback  = $false
        }
    }

    $deadline = [DateTime]::UtcNow.AddSeconds([Math]::Max(0, $TimeoutSeconds))
    foreach ($targetPid in $targetPids) {
        $proc = $null
        $exited = $false
        $needsFallback = $false
        $waitMs = [Math]::Max(0, [int][Math]::Ceiling(($deadline - [DateTime]::UtcNow).TotalMilliseconds))

        try {
            $proc = [System.Diagnostics.Process]::GetProcessById($targetPid)
            $exited = $proc.WaitForExit($waitMs)
        }
        catch [System.ArgumentException] {
            $exited = $true
        }
        catch {
            $needsFallback = $true
        }
        finally {
            if ($null -ne $proc) {
                $proc.Dispose()
            }
        }

        if ($needsFallback) {
            $usedFallback = $true
            while ($true) {
                $gp = Get-Process -Id $targetPid -ErrorAction SilentlyContinue
                $isRunning = ($null -ne $gp)
                if ($isRunning) {
                    $gp.Dispose()
                }
                if (-not $isRunning) {
                    $exited = $true
                    break
                }
                $remMs = [int][Math]::Ceiling(($deadline - [DateTime]::UtcNow).TotalMilliseconds)
                if ($remMs -le 0) {
                    $exited = $false
                    break
                }
                Start-Sleep -Milliseconds ([Math]::Min(250, $remMs))
            }
        }

        if (-not $exited) {
            $remaining.Add($targetPid)
        }
    }

    return [pscustomobject]@{
        RemainingPids = @($remaining.ToArray())
        UsedFallback  = $usedFallback
    }
}

function Test-CimProcessAvailable {
    return ($null -ne (Get-Command -Name 'Invoke-CimMethod' -ErrorAction SilentlyContinue))
}

function Show-LogTail {
    param(
        [string]$LogPath,
        [int]$LineCount
    )

    Enable-Utf8Console
    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
        [Console]::Out.WriteLine("Log file not found: $LogPath")
        return 0
    }

    $allLines = [System.IO.File]::ReadAllLines($LogPath, [System.Text.Encoding]::UTF8)
    if ($allLines.Length -eq 0) {
        [Console]::Out.WriteLine("Log file is empty: $LogPath")
        return 0
    }

    $count = [Math]::Max(1, $LineCount)
    $startIdx = [Math]::Max(0, $allLines.Length - $count)
    [Console]::Out.WriteLine("=== $LogPath (last $([Math]::Min($count, $allLines.Length)) of $($allLines.Length) lines) ===")
    for ($idx = $startIdx; $idx -lt $allLines.Length; $idx++) {
        [Console]::Out.WriteLine($allLines[$idx])
    }
    return 0
}

function Show-StatusReport {
    param(
        [string]$ResolvedAgyBin,
        [string]$ResolvedLogFile,
        [string]$WatchdogFlagPath
    )

    Enable-Utf8Console
    $verRes = Invoke-NativeCapture -FilePath $ResolvedAgyBin -Arguments @('--version') -TimeoutSeconds 10
    $agyVer = if (@($verRes.Lines).Count -gt 0) { ($verRes.Lines -join ' ').Trim() } else { 'unknown' }

    [Console]::Out.WriteLine('=== Antigravity Remote Control Status ===')
    [Console]::Out.WriteLine("agy binary:        $ResolvedAgyBin ($agyVer)")

    $rcRes = Invoke-NativeCapture -FilePath $ResolvedAgyBin -Arguments @('remote-control', 'status') -TimeoutSeconds 15
    foreach ($line in @($rcRes.Lines)) {
        [Console]::Out.WriteLine("  $line")
    }

    $daemonTaskState = Get-ScheduledTaskState -TaskName 'AntigravityCliDaemon'
    $serveProcs = @(Get-DaemonServeProcesses)
    if ($serveProcs.Count -gt 0) {
        $procSummary = @($serveProcs | ForEach-Object {
            $started = if ($_.CreationDate) { $_.CreationDate.ToString('yyyy-MM-dd HH:mm:ss') } else { 'unknown' }
            $sess = if ($null -ne $_.SessionId) { $_.SessionId } else { 'unknown' }
            $sessWarn = if ($null -ne $_.SessionId -and [int]$_.SessionId -ne 0 -and -not [string]::IsNullOrEmpty($daemonTaskState)) {
                ' [WARNING: interactive session - may open console popups]'
            }
            else {
                ''
            }
            "PID $($_.ProcessId) (session $sess$sessWarn, started $started)"
        }) -join ', '
        [Console]::Out.WriteLine("Daemon process:    $procSummary")
    }
    else {
        [Console]::Out.WriteLine('Daemon process:    not running')
    }

    $wdTaskName = if (-not [string]::IsNullOrEmpty($env:AGY_WATCHDOG_TASK)) { $env:AGY_WATCHDOG_TASK } else { 'AntigravityCliDaemonWatchdog' }
    $wdTaskState = Get-ScheduledTaskState -TaskName $wdTaskName
    if ($null -ne $wdTaskState) {
        [Console]::Out.WriteLine("Watchdog task:     $wdTaskName ($wdTaskState)")
    }
    elseif (-not [string]::IsNullOrEmpty($env:AGY_WATCHDOG_TASK)) {
        [Console]::Out.WriteLine("Watchdog task:     $wdTaskName (Not registered)")
    }

    $wdStateFile = $env:AGY_WATCHDOG_STATE_FILE
    if (-not [string]::IsNullOrEmpty($wdStateFile) -and (Test-Path -LiteralPath $wdStateFile -PathType Leaf)) {
        try {
            $wdRaw = [System.IO.File]::ReadAllText($wdStateFile, [System.Text.Encoding]::UTF8)
            $wdObj = $wdRaw | ConvertFrom-Json
            $wdStatus = if ($wdObj.PSObject.Properties['status']) { $wdObj.status } else { '' }
            $wdReason = if ($wdObj.PSObject.Properties['reason']) { $wdObj.reason } else { '' }
            $wdLastCheck = if ($wdObj.PSObject.Properties['last_check']) { $wdObj.last_check } else { '' }
            $wdDaemonPid = if ($wdObj.PSObject.Properties['daemon_pid']) { $wdObj.daemon_pid } else { '' }
            $wdRestarts = if ($wdObj.PSObject.Properties['recent_restarts']) { @($wdObj.recent_restarts).Count } else { 0 }
            [Console]::Out.WriteLine("Watchdog state:    status=$wdStatus reason=$wdReason pid=$wdDaemonPid recent_restarts=$wdRestarts last_check=$wdLastCheck")
        }
        catch {
            [Console]::Out.WriteLine("Watchdog state:    unreadable ($($_.Exception.Message))")
        }
    }

    if (-not [string]::IsNullOrEmpty($WatchdogFlagPath)) {
        $flagExists = Test-Path -LiteralPath $WatchdogFlagPath -PathType Leaf
        [Console]::Out.WriteLine("Watchdog flag:     $WatchdogFlagPath (present=$flagExists)")
    }

    $logDir = Split-Path -Path $ResolvedLogFile -Parent
    $lockPath = if (-not [string]::IsNullOrEmpty($logDir)) { Join-Path $logDir 'rc-restart.lock' } else { '' }
    if (-not [string]::IsNullOrEmpty($lockPath)) {
        $lockExists = Test-Path -LiteralPath $lockPath -PathType Leaf
        [Console]::Out.WriteLine("Restart lock:      $lockPath (present=$lockExists)")
    }

    [Console]::Out.WriteLine('')
    [void](Show-LogTail -LogPath $ResolvedLogFile -LineCount 8)
    return 0
}

function Acquire-WorkerLock {
    param(
        [string]$LockPath,
        [string]$LogPath,
        [bool]$MirrorStdout
    )

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        try {
            $fs = [System.IO.File]::Open($LockPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
            try {
                $payload = "$PID|$(Format-Timestamp)"
                $bytes = $utf8NoBom.GetBytes($payload)
                $fs.Write($bytes, 0, $bytes.Length)
            }
            finally {
                $fs.Dispose()
            }
            return $true
        }
        catch [System.IO.IOException] {
            if (-not (Test-Path -LiteralPath $LockPath -PathType Leaf)) {
                continue
            }

            $existing = ''
            try {
                $existing = ([System.IO.File]::ReadAllText($LockPath, $utf8NoBom)).Trim()
            }
            catch {
            }

            $ownerPid = 0
            $lockTime = [datetimeoffset]::MinValue
            $parts = $existing -split '\|', 2
            $hasPid = ($parts.Count -ge 1) -and ([int]::TryParse($parts[0], [ref]$ownerPid))
            $hasTime = ($parts.Count -ge 2) -and ([datetimeoffset]::TryParse($parts[1], [ref]$lockTime))

            $isFresh = $hasTime -and (([datetimeoffset]::Now - $lockTime).TotalMinutes -lt 15)
            $ownerAlive = $false
            if ($hasPid -and $ownerPid -gt 0 -and $ownerPid -ne $PID) {
                $ownerProc = Get-Process -Id $ownerPid -ErrorAction SilentlyContinue
                if ($null -ne $ownerProc -and ($ownerProc.ProcessName -like 'powershell*' -or $ownerProc.ProcessName -like 'pwsh*')) {
                    $ownerAlive = $true
                }
            }

            if ($ownerAlive -and $isFresh) {
                Write-LogLine -Path $LogPath -Message "[$(Format-Timestamp)] Skipping restart: another agy-rc-restart worker (PID $ownerPid) holds active lock '$LockPath'." -MirrorStdout $MirrorStdout
                return $false
            }

            try {
                Remove-Item -LiteralPath $LockPath -Force -ErrorAction SilentlyContinue
            }
            catch {
            }
        }
    }

    Write-LogLine -Path $LogPath -Message "[$(Format-Timestamp)] Skipping restart: unable to acquire lock '$LockPath'." -MirrorStdout $MirrorStdout
    return $false
}

function Invoke-Worker {
    param(
        [string]$ResolvedAgyBin,
        [string]$ResolvedLogFile,
        [string]$InstanceName,
        [bool]$UseSession,
        [bool]$RunUpdate,
        [int]$DelaySeconds,
        [int]$WaitForPid,
        [bool]$MirrorStdout,
        [string]$ScheduledTaskName,
        [string]$WatchdogFlagPath
    )

    $startRc = 0
    $logPath = Initialize-LogFile -RequestedPath $ResolvedLogFile
    Invoke-LogRotate -Path $logPath
    $lockPath = Join-Path (Split-Path -Path $logPath -Parent) 'rc-restart.lock'
    $createdLockFile = $false
    $createdWatchdogFlag = $false
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

    try {
        if (-not (Acquire-WorkerLock -LockPath $lockPath -LogPath $logPath -MirrorStdout $MirrorStdout)) {
            return 0
        }
        $createdLockFile = $true

        if (-not [string]::IsNullOrEmpty($WatchdogFlagPath) -and -not (Test-Path -LiteralPath $WatchdogFlagPath)) {
            try {
                $flagDir = Split-Path -Path $WatchdogFlagPath -Parent
                if (-not [string]::IsNullOrEmpty($flagDir) -and -not (Test-Path -LiteralPath $flagDir -PathType Container)) {
                    New-Item -Path $flagDir -ItemType Directory -Force | Out-Null
                }
                [System.IO.File]::WriteAllText($WatchdogFlagPath, "pid=$PID`ntimestamp=$(Format-Timestamp)`n", $utf8NoBom)
                $createdWatchdogFlag = $true
                Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Watchdog paused via '$WatchdogFlagPath'." -MirrorStdout $MirrorStdout
            }
            catch {
                Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Warning: could not create watchdog pause flag '$WatchdogFlagPath': $($_.Exception.Message)" -MirrorStdout $MirrorStdout
            }
        }

        $startArgs = @('remote-control', 'start', '--name', $InstanceName)
        if ($UseSession) {
            $startArgs += '--session'
        }

        $sessionInt = if ($UseSession) { 1 } else { 0 }
        $updateInt = if ($RunUpdate) { 1 } else { 0 }

        Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Starting Antigravity Remote Control restart (name='$InstanceName', session=$sessionInt, update=$updateInt, delay=${DelaySeconds}s, wait_pid=$WaitForPid, agy='$ResolvedAgyBin')" -MirrorStdout $MirrorStdout

        if ($DelaySeconds -gt 0) {
            Start-Sleep -Seconds $DelaySeconds
        }

        if ($WaitForPid -gt 0) {
            $waitProc = Get-Process -Id $WaitForPid -ErrorAction SilentlyContinue
            $waitAlive = ($null -ne $waitProc)
            if ($waitAlive) {
                $waitProc.Dispose()
            }
            if ($waitAlive) {
                Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Waiting up to 90s for PID $WaitForPid to exit..." -MirrorStdout $MirrorStdout
                $waitResult = Wait-ProcessIdsExit -ProcessIds @($WaitForPid) -TimeoutSeconds 90
                if (@($waitResult.RemainingPids).Count -eq 0) {
                    Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] PID $WaitForPid exited cleanly." -MirrorStdout $MirrorStdout
                }
                else {
                    Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Timed out after 90s waiting for PID $WaitForPid; proceeding." -MirrorStdout $MirrorStdout
                }
            }
            else {
                Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] PID $WaitForPid is already closed." -MirrorStdout $MirrorStdout
            }
        }

        Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Stopping daemon..." -MirrorStdout $MirrorStdout
        $stopRc = Invoke-NativeLogged -FilePath $ResolvedAgyBin -Arguments @('remote-control', 'stop') -LogPath $logPath -MirrorStdout $MirrorStdout -TimeoutSeconds 30
        if ($stopRc -ne 0) {
            Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Note: 'agy remote-control stop' returned non-zero (exit $stopRc, continuing)." -MirrorStdout $MirrorStdout
        }

        # Wait on OS process handles until any agy.exe remote-control serve process exits so `agy update` cannot hit a Windows binary file lock.
        $serveProcs = @(Get-DaemonServeProcesses)
        if ($serveProcs.Count -gt 0) {
            $servePids = @($serveProcs | ForEach-Object { [int]$_.ProcessId } | Where-Object { $_ -gt 0 })
            $drainResult = Wait-ProcessIdsExit -ProcessIds $servePids -TimeoutSeconds 15
            $remainingPids = @($drainResult.RemainingPids)
            if ($drainResult.UsedFallback) {
                $remainingServe = @(Get-DaemonServeProcesses)
                $remainingPids = @($remainingServe | ForEach-Object { [int]$_.ProcessId } | Where-Object { $_ -gt 0 })
            }
            if ($remainingPids.Count -gt 0) {
                $remPids = ($remainingPids -join ',')
                Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Warning: daemon agy.exe process(es) [$remPids] still present after 15s drain; proceeding." -MirrorStdout $MirrorStdout
            }
        }

        if ($RunUpdate) {
            Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Updating agy: $ResolvedAgyBin update" -MirrorStdout $MirrorStdout
            $updateRc = Invoke-NativeLogged -FilePath $ResolvedAgyBin -Arguments @('update') -LogPath $logPath -MirrorStdout $MirrorStdout -TimeoutSeconds 120
            if ($updateRc -ne 0) {
                Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Warning: 'agy update' failed (exit $updateRc, continuing to start daemon)." -MirrorStdout $MirrorStdout
            }
        }

        Start-Sleep -Seconds 1

        Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Starting daemon: $ResolvedAgyBin $($startArgs -join ' ')" -MirrorStdout $MirrorStdout
        $startRc = Invoke-NativeLogged -FilePath $ResolvedAgyBin -Arguments $startArgs -LogPath $logPath -MirrorStdout $MirrorStdout -TimeoutSeconds 30
        if ($startRc -ne 0) {
            Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Warning: 'agy remote-control start' failed (exit $startRc); retrying once after 3s..." -MirrorStdout $MirrorStdout
            Start-Sleep -Seconds 3
            $startRc = Invoke-NativeLogged -FilePath $ResolvedAgyBin -Arguments $startArgs -LogPath $logPath -MirrorStdout $MirrorStdout -TimeoutSeconds 30
            if ($startRc -ne 0) {
                Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Error: 'agy remote-control start' retry failed (exit $startRc)." -MirrorStdout $MirrorStdout
            }
        }

        Start-Sleep -Seconds 3

        Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Checking daemon status..." -MirrorStdout $MirrorStdout
        [void](Invoke-NativeLogged -FilePath $ResolvedAgyBin -Arguments @('remote-control', 'status') -LogPath $logPath -MirrorStdout $MirrorStdout -TimeoutSeconds 30)

        $daemonTaskState = Get-ScheduledTaskState -TaskName 'AntigravityCliDaemon'
        $taskStateStr = if ($null -ne $daemonTaskState) { $daemonTaskState } else { 'NotFound' }
        $newServe = @(Get-DaemonServeProcesses)
        $newPidsStr = if ($newServe.Count -gt 0) { (@($newServe | ForEach-Object { "$($_.ProcessId)(session=$($_.SessionId))" }) -join ',') } else { 'NONE' }
        Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Post-start verify: AntigravityCliDaemon=$taskStateStr, serve_pid(s)=$newPidsStr" -MirrorStdout $MirrorStdout

        Write-LogLine -Path $logPath -Message "[$(Format-Timestamp)] Restart sequence finished." -MirrorStdout $MirrorStdout
    }
    finally {
        if ($createdWatchdogFlag -and -not [string]::IsNullOrEmpty($WatchdogFlagPath)) {
            try {
                Remove-Item -LiteralPath $WatchdogFlagPath -Force -ErrorAction SilentlyContinue
            }
            catch {
            }
        }
        if ($createdLockFile) {
            try {
                Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
            }
            catch {
            }
        }
        if (-not [string]::IsNullOrEmpty($ScheduledTaskName)) {
            try {
                Unregister-ScheduledTask -TaskName $ScheduledTaskName -Confirm:$false -ErrorAction SilentlyContinue
            }
            catch {
            }
        }
    }

    return $startRc
}

# Parse CLI flags from raw $scriptArgs
$i = 0
while ($i -lt $scriptArgs.Count) {
    $arg = [string]$scriptArgs[$i]
    switch -Regex ($arg) {
        '^--name$' {
            if (($i + 1) -ge $scriptArgs.Count -or [string]::IsNullOrEmpty([string]$scriptArgs[$i + 1])) {
                Write-StdErr 'Error: --name requires a non-empty value.'
                exit 2
            }
            $Name = [string]$scriptArgs[$i + 1]
            $i += 2
            continue
        }
        '^--name=(.*)$' {
            $val = $Matches[1]
            if ([string]::IsNullOrEmpty($val)) {
                Write-StdErr 'Error: --name requires a non-empty value.'
                exit 2
            }
            $Name = $val
            $i += 1
            continue
        }
        '^--session$' {
            $Session = $true
            $i += 1
            continue
        }
        '^(--(no|skip)-update|--reload-only|-ReloadOnly)$' {
            $DoUpdate = $false
            $i += 1
            continue
        }
        '^--delay$' {
            if (($i + 1) -ge $scriptArgs.Count -or ([string]$scriptArgs[$i + 1] -notmatch '^[0-9]+$')) {
                Write-StdErr 'Error: --delay requires a non-negative integer (seconds).'
                exit 2
            }
            $Delay = [int]$scriptArgs[$i + 1]
            $i += 2
            continue
        }
        '^--delay=(.*)$' {
            $val = $Matches[1]
            if ($val -notmatch '^[0-9]+$') {
                Write-StdErr 'Error: --delay requires a non-negative integer (seconds).'
                exit 2
            }
            $Delay = [int]$val
            $i += 1
            continue
        }
        '^--wait-pid$' {
            if (($i + 1) -ge $scriptArgs.Count -or ([string]$scriptArgs[$i + 1] -notmatch '^[0-9]+$')) {
                Write-StdErr 'Error: --wait-pid requires a non-negative integer PID.'
                exit 2
            }
            $WaitPid = [int]$scriptArgs[$i + 1]
            $i += 2
            continue
        }
        '^--wait-pid=(.*)$' {
            $val = $Matches[1]
            if ($val -notmatch '^[0-9]+$') {
                Write-StdErr 'Error: --wait-pid requires a non-negative integer PID.'
                exit 2
            }
            $WaitPid = [int]$val
            $i += 1
            continue
        }
        '^--watchdog-flag$' {
            if (($i + 1) -ge $scriptArgs.Count -or [string]::IsNullOrEmpty([string]$scriptArgs[$i + 1])) {
                Write-StdErr 'Error: --watchdog-flag requires a non-empty path.'
                exit 2
            }
            $WatchdogFlagOverride = [string]$scriptArgs[$i + 1]
            $i += 2
            continue
        }
        '^--watchdog-flag=(.*)$' {
            $val = $Matches[1]
            if ([string]::IsNullOrEmpty($val)) {
                Write-StdErr 'Error: --watchdog-flag requires a non-empty path.'
                exit 2
            }
            $WatchdogFlagOverride = $val
            $i += 1
            continue
        }
        '^--(sync|foreground)$' {
            $Sync = $true
            $i += 1
            continue
        }
        '^--dry-run$' {
            $DryRun = $true
            $i += 1
            continue
        }
        '^--status$' {
            $ShowStatus = $true
            $i += 1
            continue
        }
        '^--logs$' {
            $ShowLogs = $true
            if (($i + 1) -lt $scriptArgs.Count -and ([string]$scriptArgs[$i + 1] -match '^[1-9][0-9]*$')) {
                $TailLines = [int]$scriptArgs[$i + 1]
                $i += 2
            }
            else {
                $i += 1
            }
            continue
        }
        '^--logs=(.*)$' {
            $val = $Matches[1]
            if ($val -notmatch '^[1-9][0-9]*$') {
                Write-StdErr 'Error: --logs=<N> requires a positive integer line count.'
                exit 2
            }
            $ShowLogs = $true
            $TailLines = [int]$val
            $i += 1
            continue
        }
        '^--tail$' {
            if (($i + 1) -ge $scriptArgs.Count -or ([string]$scriptArgs[$i + 1] -notmatch '^[1-9][0-9]*$')) {
                Write-StdErr 'Error: --tail requires a positive integer line count.'
                exit 2
            }
            $ShowLogs = $true
            $TailLines = [int]$scriptArgs[$i + 1]
            $i += 2
            continue
        }
        '^--tail=(.*)$' {
            $val = $Matches[1]
            if ($val -notmatch '^[1-9][0-9]*$') {
                Write-StdErr 'Error: --tail=<N> requires a positive integer line count.'
                exit 2
            }
            $ShowLogs = $true
            $TailLines = [int]$val
            $i += 1
            continue
        }
        '^--_worker$' {
            $Worker = $true
            $i += 1
            continue
        }
        '^--_task-name$' {
            if (($i + 1) -ge $scriptArgs.Count -or [string]::IsNullOrEmpty([string]$scriptArgs[$i + 1])) {
                Write-StdErr 'Error: --_task-name requires a value.'
                exit 2
            }
            $TaskName = [string]$scriptArgs[$i + 1]
            $i += 2
            continue
        }
        '^--_agy-bin$' {
            if (($i + 1) -ge $scriptArgs.Count -or [string]::IsNullOrEmpty([string]$scriptArgs[$i + 1])) {
                Write-StdErr 'Error: --_agy-bin requires a value.'
                exit 2
            }
            $AgyBinOverride = [string]$scriptArgs[$i + 1]
            $i += 2
            continue
        }
        '^--_log-file$' {
            if (($i + 1) -ge $scriptArgs.Count -or [string]::IsNullOrEmpty([string]$scriptArgs[$i + 1])) {
                Write-StdErr 'Error: --_log-file requires a value.'
                exit 2
            }
            $LogFileOverride = [string]$scriptArgs[$i + 1]
            $i += 2
            continue
        }
        '^--_watchdog-flag$' {
            if (($i + 1) -ge $scriptArgs.Count -or [string]::IsNullOrEmpty([string]$scriptArgs[$i + 1])) {
                Write-StdErr 'Error: --_watchdog-flag requires a value.'
                exit 2
            }
            $WatchdogFlagOverride = [string]$scriptArgs[$i + 1]
            $i += 2
            continue
        }
        '^(-h|--help)$' {
            [Console]::Out.WriteLine((Get-UsageText))
            exit 0
        }
        default {
            Write-StdErr "Error: unknown option '$arg'."
            Write-StdErr (Get-UsageText)
            exit 2
        }
    }
}

if ($null -eq $Delay) {
    $Delay = if ($Sync) { 0 } else { 1 }
}

$DefaultLogFile = if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
    Join-Path $env:LOCALAPPDATA 'antigravity\cache\rc-restart.log'
}
else {
    Join-Path $env:TEMP 'agy-rc-restart.log'
}
$LogFile = if (-not [string]::IsNullOrEmpty($LogFileOverride)) {
    $LogFileOverride
}
elseif (-not [string]::IsNullOrEmpty($env:AGY_RC_LOG)) {
    $env:AGY_RC_LOG
}
else {
    $DefaultLogFile
}

$WatchdogFlag = Resolve-WatchdogDisableFlag -ExplicitPath $WatchdogFlagOverride

if ($ShowLogs -and -not $ShowStatus) {
    $rc = Show-LogTail -LogPath $LogFile -LineCount $TailLines
    exit $rc
}

$AgyBin = Resolve-AgyBin -ExplicitPath $AgyBinOverride

if ($ShowStatus) {
    $rc = Show-StatusReport -ResolvedAgyBin $AgyBin -ResolvedLogFile $LogFile -WatchdogFlagPath $WatchdogFlag
    exit $rc
}

if ($DryRun) {
    $sessionInt = if ($Session) { 1 } else { 0 }
    $updateInt = if ($DoUpdate) { 1 } else { 0 }

    $startCmd = "`"$AgyBin`" remote-control start --name `"$Name`""
    if ($Session) {
        $startCmd += ' --session'
    }

    $isElevated = Test-IsElevated
    $existingDaemonTaskState = Get-ScheduledTaskState -TaskName 'AntigravityCliDaemon'
    $elevationBlockMsg = Get-NonElevatedBootDaemonError -IsElevated $isElevated -UseSession $Session -DaemonTaskState $existingDaemonTaskState

    if ($null -ne $elevationBlockMsg) {
        $mode = "blocked (non-elevated shell cannot restart Session-0 \AntigravityCliDaemon [$existingDaemonTaskState])"
        $launcher = 'none (re-run elevated, via Antigravity chat, or with --session)'
    }
    elseif ($Sync) {
        $mode = 'foreground (--sync)'
        $launcher = 'inline'
    }
    elseif ((Test-IsElevated) -and (Test-TaskSchedulerAvailable)) {
        $mode = 'detached (transient Windows Scheduled Task, S4U)'
        $launcher = 'Register-ScheduledTask + Start-ScheduledTask'
    }
    elseif (Test-CimProcessAvailable) {
        $mode = 'detached (CIM Win32_Process.Create, headless)'
        $launcher = 'Invoke-CimMethod Win32_Process.Create'
    }
    else {
        $mode = 'detached (WMI Win32_Process.Create, headless)'
        $launcher = '[wmiclass]"Win32_Process".Create'
    }

    $watchdogDisplay = if (-not [string]::IsNullOrEmpty($WatchdogFlag)) {
        "$WatchdogFlag (auto-pause during restart)"
    }
    else {
        '(none)'
    }
    $waitLine = if ($WaitPid -gt 0) { "`n    Wait up to 90s for PID $WaitPid exit" } else { '' }
    $updateLine = if ($DoUpdate) { "`n    `"$AgyBin`" update || true" } else { '' }

    $dryOutput = @"
Dry run - no changes made:
  Mode:          $mode
  Launcher:      $launcher
  Binary:        $AgyBin
  Name:          $Name
  Session:       $sessionInt
  Update:        $updateInt
  Delay:         $($Delay)s
  Wait PID:      $WaitPid
  Watchdog flag: $watchdogDisplay
  Log file:      $LogFile
  Commands:$waitLine
    "$AgyBin" remote-control stop || true
    Wait for agy.exe daemon exit (up to 15s)$updateLine
    Start-Sleep -Seconds 1
    $startCmd (retry once on failure)
    Start-Sleep -Seconds 3
    "$AgyBin" remote-control status || true
"@
    if ($null -ne $elevationBlockMsg) {
        $dryOutput += "`n`n$elevationBlockMsg"
    }
    [Console]::Out.WriteLine($dryOutput)
    exit 0
}

$isElevated = Test-IsElevated
$existingDaemonTaskState = Get-ScheduledTaskState -TaskName 'AntigravityCliDaemon'
$elevationBlockMsg = Get-NonElevatedBootDaemonError -IsElevated $isElevated -UseSession $Session -DaemonTaskState $existingDaemonTaskState
if ($null -ne $elevationBlockMsg) {
    Write-StdErr $elevationBlockMsg
    exit 1
}

if ($Worker -or $Sync) {
    $rc = Invoke-Worker `
        -ResolvedAgyBin $AgyBin `
        -ResolvedLogFile $LogFile `
        -InstanceName $Name `
        -UseSession $Session `
        -RunUpdate $DoUpdate `
        -DelaySeconds ([int]$Delay) `
        -WaitForPid $WaitPid `
        -MirrorStdout $Sync `
        -ScheduledTaskName $TaskName `
        -WatchdogFlagPath $WatchdogFlag
    exit $rc
}

# Detached launcher (never register Interactive Scheduled Task, never use Start-Process)
$LogFile = Initialize-LogFile -RequestedPath $LogFile
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$scriptPath = $MyInvocation.MyCommand.Path
$watchdogArgVal = if (-not [string]::IsNullOrEmpty($WatchdogFlag)) { $WatchdogFlag } else { 'NONE' }

$baseWorkerArgs = @(
    '--_worker',
    '--name', $Name,
    '--delay', ([string]$Delay),
    '--wait-pid', ([string]$WaitPid),
    '--_agy-bin', $AgyBin,
    '--_log-file', $LogFile,
    '--_watchdog-flag', $watchdogArgVal
)
if ($Session) {
    $baseWorkerArgs += '--session'
}
if (-not $DoUpdate) {
    $baseWorkerArgs += '--no-update'
}

$launched = $false

if ((Test-IsElevated) -and (Test-TaskSchedulerAvailable)) {
    $epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $candidateTaskName = "AgyRcRestart-$epoch-$PID"
    $taskWorkerArgs = $baseWorkerArgs + @('--_task-name', $candidateTaskName)
    $psArgList = @('-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath) + $taskWorkerArgs

    try {
        $userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $principal = New-ScheduledTaskPrincipal -UserId $userSid -LogonType S4U -RunLevel Highest
        $action = New-ScheduledTaskAction -Execute $psExe -Argument (Join-Win32Args -Arguments $psArgList)
        $settings = New-ScheduledTaskSettingsSet `
            -AllowStartIfOnBatteries `
            -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit (New-TimeSpan -Minutes 15) `
            -MultipleInstances IgnoreNew `
            -Hidden

        Register-ScheduledTask `
            -TaskName $candidateTaskName `
            -Action $action `
            -Principal $principal `
            -Settings $settings `
            -Description 'Restart Antigravity Remote Control daemon' `
            -Force | Out-Null

        try {
            Start-ScheduledTask -TaskName $candidateTaskName
        }
        catch {
            Unregister-ScheduledTask -TaskName $candidateTaskName -Confirm:$false -ErrorAction SilentlyContinue
            throw
        }

        [Console]::Out.WriteLine(@"
Queued Antigravity Remote Control restart in transient S4U scheduled task: $candidateTaskName
  Instance name: $Name
  Delay:         $($Delay)s
  Log file:      $LogFile
  Task status:   Get-ScheduledTask -TaskName "$candidateTaskName"
  Daemon status: agy-rc-restart --status
"@)
        $launched = $true
    }
    catch {
        Write-StdErr "Warning: S4U Scheduled Task launch failed ($($_.Exception.Message)); trying CIM Win32_Process.Create."
    }
}

if (-not $launched -and (Test-CimProcessAvailable)) {
    $psArgList = @('-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath) + $baseWorkerArgs
    $fullCmdLine = (Format-Win32Arg -Value $psExe) + ' ' + (Join-Win32Args -Arguments $psArgList)

    try {
        $startupInfo = New-CimInstance -ClassName Win32_ProcessStartup -Property @{ ShowWindow = [uint16]0; CreateFlags = [uint32]16 } -ClientOnly
        $res = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $fullCmdLine; ProcessStartupInformation = $startupInfo }
        if ($res.ReturnValue -eq 0) {
            [Console]::Out.WriteLine(@"
Started Antigravity Remote Control restart in detached CIM process (PID: $($res.ProcessId))
  Instance name: $Name
  Delay:         $($Delay)s
  Log file:      $LogFile
  Daemon status: agy-rc-restart --status
"@)
            $launched = $true
        }
        else {
            Write-StdErr "Warning: CIM Win32_Process.Create returned $($res.ReturnValue); trying WMI Win32_Process.Create."
        }
    }
    catch {
        Write-StdErr "Warning: CIM launch failed ($($_.Exception.Message)); trying WMI Win32_Process.Create."
    }
}

if (-not $launched) {
    $psArgList = @('-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath) + $baseWorkerArgs
    $fullCmdLine = (Format-Win32Arg -Value $psExe) + ' ' + (Join-Win32Args -Arguments $psArgList)

    try {
        $startupInfo = ([wmiclass]'Win32_ProcessStartup').CreateInstance()
        $startupInfo.ShowWindow = [uint16]0
        $startupInfo.CreateFlags = [uint32]16
        $res = Invoke-WmiMethod -Class 'Win32_Process' -Name 'Create' -ArgumentList @($fullCmdLine, $null, $startupInfo)
        if ($res.ReturnValue -eq 0) {
            [Console]::Out.WriteLine(@"
Started Antigravity Remote Control restart in detached WMI process (PID: $($res.ProcessId))
  Instance name: $Name
  Delay:         $($Delay)s
  Log file:      $LogFile
  Daemon status: agy-rc-restart --status
"@)
            $launched = $true
        }
        else {
            Write-StdErr "Error: WMI Win32_Process.Create returned $($res.ReturnValue). Re-run with --sync from a local shell."
            exit 1
        }
    }
    catch {
        Write-StdErr "Error: detached launch failed ($($_.Exception.Message)). Re-run with --sync from a local shell."
        exit 1
    }
}
