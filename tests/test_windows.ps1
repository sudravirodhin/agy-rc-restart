Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Path $PSScriptRoot -Parent
$PsScript = Join-Path $RepoRoot 'skills\agy-rc-restart\scripts\agy-rc-restart.ps1'
$InstallPs = Join-Path $RepoRoot 'install.ps1'
$PsExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("agy-rc-restart-wintest-" + [guid]::NewGuid().ToString('N'))
New-Item -Path $tmpDir -ItemType Directory -Force | Out-Null

$savedEnv = @{
    AGY_BIN                   = $env:AGY_BIN
    AGY_RC_LOG                = $env:AGY_RC_LOG
    AGY_RC_NAME               = $env:AGY_RC_NAME
    AGY_WATCHDOG_DISABLE_FLAG = $env:AGY_WATCHDOG_DISABLE_FLAG
    AGY_WATCHDOG_STATE_FILE   = $env:AGY_WATCHDOG_STATE_FILE
    AGY_WATCHDOG_TASK         = $env:AGY_WATCHDOG_TASK
}

try {
    # 1. PowerShell AST syntax check and safety invariants
    $psAst = $null
    foreach ($file in @($PsScript, $InstallPs)) {
        $tokens = $null
        $errors = $null
        $parsed = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
        Assert-True ($errors.Count -eq 0) "PowerShell parse errors in ${file}: $($errors | Out-String)"
        if ($file -eq $PsScript) {
            $psAst = $parsed
        }
    }
    $cmdNames = @($psAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
    Assert-True ($cmdNames -notcontains 'Get-ScheduledTask') "agy-rc-restart.ps1 should not invoke Get-ScheduledTask directly (use Schedule.Service COM)"
    Assert-True ($cmdNames -contains 'Register-ScheduledTask' -and $cmdNames -contains 'Start-ScheduledTask' -and $cmdNames -contains 'Unregister-ScheduledTask') "S4U task management cmdlets missing"
    Write-Host "[PASS] PowerShell AST parse & invariants"

    # Prepare mock agy.cmd and sample log
    $fakeAgy = Join-Path $tmpDir 'agy.cmd'
    $fakeAgyBody = @'
@echo off
if "%~1"=="--version" echo agy 9.9.9-test
if "%~1"=="remote-control" if "%~2"=="status" echo Remote Control: stopped (mock)
exit /b 0
'@
    $fakeAgyBody = ($fakeAgyBody -replace "`r?`n", "`r`n")
    [System.IO.File]::WriteAllText($fakeAgy, $fakeAgyBody, [System.Text.Encoding]::ASCII)

    $tempLog = Join-Path $tmpDir 'rc-restart.log'
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tempLog, "line1`nline2`nline3`nline4`nline5`n", $utf8NoBom)

    $env:AGY_BIN = $fakeAgy
    $env:AGY_RC_LOG = $tempLog
    $env:AGY_RC_NAME = $null
    $env:AGY_WATCHDOG_DISABLE_FLAG = $null
    $env:AGY_WATCHDOG_STATE_FILE = $null
    $env:AGY_WATCHDOG_TASK = $null

    # 2. --help
    $helpOut = (& $PsExe -NoProfile -ExecutionPolicy Bypass -File $PsScript --help 2>&1) | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "--help exit code was $LASTEXITCODE"
    Assert-True ($helpOut -match '--wait-pid' -and $helpOut -match '--reload-only' -and $helpOut -match '--watchdog-flag' -and $helpOut -match '--status' -and $helpOut -match '--logs') "--help missing expected flags"
    Write-Host "[PASS] --help"

    # 3. --dry-run with defaults and custom flags
    $flagPath = Join-Path $tmpDir 'wd.disabled'
    $dryOut = (& $PsExe -NoProfile -ExecutionPolicy Bypass -File $PsScript --dry-run --name custom-box --no-update --delay 5 --wait-pid 99999 --session --watchdog-flag $flagPath 2>&1) | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "--dry-run exit code was $LASTEXITCODE"
    Assert-True ($dryOut -match 'Name:\s+custom-box') "--dry-run missing custom name"
    Assert-True ($dryOut -match 'Session:\s+1') "--dry-run missing Session: 1"
    Assert-True ($dryOut -match 'Update:\s+0') "--dry-run missing Update: 0"
    Assert-True ($dryOut -match 'Delay:\s+5s') "--dry-run missing Delay: 5s"
    Assert-True ($dryOut -match 'Wait PID:\s+99999') "--dry-run missing Wait PID: 99999"
    Assert-True ($dryOut -match [regex]::Escape($flagPath)) "--dry-run missing custom watchdog flag"

    foreach ($reloadFlag in @('--reload-only', '-ReloadOnly')) {
        $reloadDry = (& $PsExe -NoProfile -ExecutionPolicy Bypass -File $PsScript --dry-run $reloadFlag --delay 5 2>&1) | Out-String
        Assert-True ($LASTEXITCODE -eq 0) "$reloadFlag --dry-run exit code was $LASTEXITCODE"
        Assert-True ($reloadDry -match 'Update:\s+0' -and $reloadDry -match 'Delay:\s+5s') "$reloadFlag --dry-run missing Update: 0 / Delay: 5s"
    }

    $expectedHost = if (-not [string]::IsNullOrEmpty($env:COMPUTERNAME)) { $env:COMPUTERNAME.ToLowerInvariant() } else { [System.Net.Dns]::GetHostName().Split('.')[0].ToLowerInvariant() }
    $dryDefault = (& $PsExe -NoProfile -ExecutionPolicy Bypass -File $PsScript --dry-run 2>&1) | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "default --dry-run exit code was $LASTEXITCODE"
    Assert-True ($dryDefault -match 'Watchdog flag:\s+\(none\)') "default --dry-run should have no watchdog flag"
    Assert-True ($dryDefault -match ('Name:\s+' + [regex]::Escape($expectedHost))) "default --dry-run should default to local hostname '$expectedHost'"
    Write-Host "[PASS] --dry-run"

    # 4. --logs
    $logsOut = (& $PsExe -NoProfile -ExecutionPolicy Bypass -File $PsScript --logs 2 2>&1) | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "--logs 2 exit code was $LASTEXITCODE"
    Assert-True ($logsOut -match 'last 2 of 5 lines' -and $logsOut -match 'line4' -and $logsOut -match 'line5' -and $logsOut -notmatch 'line3') "--logs 2 output mismatch: $logsOut"

    $env:AGY_RC_LOG = Join-Path $tmpDir 'missing.log'
    $missingLogOut = (& $PsExe -NoProfile -ExecutionPolicy Bypass -File $PsScript --logs 2>&1) | Out-String
    Assert-True ($LASTEXITCODE -eq 0 -and $missingLogOut -match 'Log file not found') "missing --logs check failed"
    $env:AGY_RC_LOG = $tempLog
    Write-Host "[PASS] --logs"

    # 5. --status
    $statusOut = (& $PsExe -NoProfile -ExecutionPolicy Bypass -File $PsScript --status 2>&1) | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "--status exit code was $LASTEXITCODE"
    Assert-True ($statusOut -match 'agy 9\.9\.9-test') "--status missing fake agy version"
    Assert-True ($statusOut -match 'Remote Control: stopped \(mock\)') "--status missing mock status"
    Assert-True ($statusOut -match 'Restart lock:') "--status missing lock info"

    $missingTask = 'AgyNonExistentTask-' + [guid]::NewGuid().ToString('N')
    $env:AGY_WATCHDOG_TASK = $missingTask
    try {
        $statusMissingOut = (& $PsExe -NoProfile -ExecutionPolicy Bypass -File $PsScript --status 2>&1) | Out-String
        Assert-True ($LASTEXITCODE -eq 0) "--status (missing task) exit code was $LASTEXITCODE"
        Assert-True ($statusMissingOut -match ([regex]::Escape($missingTask) + '\s+\(Not registered\)')) "--status missing Not registered for unknown task"
    }
    finally {
        $env:AGY_WATCHDOG_TASK = $null
    }
    Write-Host "[PASS] --status"

    # 6. Invalid argument -> exit 2
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $null = & $PsExe -NoProfile -ExecutionPolicy Bypass -File $PsScript --definitely-invalid 2>&1
        $invalidRc = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
    Assert-True ($invalidRc -eq 2) "invalid option expected exit 2, got $invalidRc"
    Write-Host "[PASS] invalid-arg exit 2"

    # 7. install.ps1 -DryRun
    $installOut = (& $PsExe -NoProfile -ExecutionPolicy Bypass -File $InstallPs -Prefix (Join-Path $tmpDir 'prefix') -InstallSkill -InstallPlugin -DryRun 2>&1) | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "install.ps1 -DryRun failed with $LASTEXITCODE"
    Assert-True ($installOut -match 'Dry run' -and $installOut -match 'Install skill' -and $installOut -match 'Install plugin') "install.ps1 -DryRun output mismatch"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $tmpDir 'prefix'))) "install.ps1 -DryRun created directory"
    Write-Host "[PASS] install.ps1 -DryRun"

    # 8. Unit checks for PERF-01 / PERF-02 / PERF-03 (extracted safely from AST)
    foreach ($fnName in @('Get-ScheduledTaskState', 'Wait-ProcessIdsExit', 'Test-IsElevated', 'Test-TaskSchedulerAvailable')) {
        $fnAst = $psAst.Find({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $fnName
        }, $false)
        Assert-True ($null -ne $fnAst) "Function $fnName not found in AST"
        . ([scriptblock]::Create($fnAst.Extent.Text))
    }

    $elevChecks = @($psAst.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.BinaryExpressionAst] -and
        $node.Operator -eq [System.Management.Automation.Language.TokenKind]::And -and
        $node.Extent.Text -match 'Test-IsElevated.*Test-TaskSchedulerAvailable'
    }, $true))
    Assert-True ($elevChecks.Count -ge 2) "Test-IsElevated should short-circuit before Test-TaskSchedulerAvailable"
    Assert-True ((Test-IsElevated) -is [bool] -and (Test-TaskSchedulerAvailable) -is [bool]) "Elevation/TaskScheduler checks must return bool"

    Assert-True ($null -eq (Get-ScheduledTaskState -TaskName '')) "Get-ScheduledTaskState empty name should return null"
    Assert-True ($null -eq (Get-ScheduledTaskState -TaskName ('AgyMissing-' + [guid]::NewGuid().ToString('N')))) "Get-ScheduledTaskState unknown task should return null"
    $syncState = Get-ScheduledTaskState -TaskName 'Microsoft\Windows\Time Synchronization\SynchronizeTime'
    if ($null -ne $syncState) {
        Assert-True (@('Unknown', 'Disabled', 'Queued', 'Ready', 'Running') -contains $syncState) "Unexpected task state '$syncState'"
    }

    $emptyWait = Wait-ProcessIdsExit -ProcessIds @() -TimeoutSeconds 5
    Assert-True (@($emptyWait.RemainingPids).Count -eq 0 -and -not $emptyWait.UsedFallback) "Empty Wait-ProcessIdsExit failed"

    function Start-DummySleepProc {
        param([int]$SleepMs)
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $PsExe
        $psi.Arguments = "-NoProfile -NonInteractive -InputFormat None -WindowStyle Hidden -Command `"Start-Sleep -Milliseconds $SleepMs`""
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $p.StandardInput.Close()
        return $p
    }

    $fastProc = Start-DummySleepProc -SleepMs 250
    try {
        $fastPid = $fastProc.Id
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $fastRes = Wait-ProcessIdsExit -ProcessIds @($fastPid) -TimeoutSeconds 10
        $sw.Stop()
        Assert-True (@($fastRes.RemainingPids).Count -eq 0) "Short-lived dummy PID $fastPid did not exit cleanly"
        Assert-True ($sw.ElapsedMilliseconds -lt 5000) "Wait-ProcessIdsExit took $($sw.ElapsedMilliseconds)ms for 250ms process"

        $fastProc.Dispose()
        $fastProc = $null
        $deadRes = Wait-ProcessIdsExit -ProcessIds @($fastPid) -TimeoutSeconds 5
        Assert-True (@($deadRes.RemainingPids).Count -eq 0) "Already-exited PID $fastPid should return no remaining PIDs"
    }
    finally {
        if ($null -ne $fastProc) {
            if (-not $fastProc.HasExited) {
                try { $fastProc.Kill() } catch {}
            }
            $fastProc.Dispose()
        }
    }

    $slowProc = Start-DummySleepProc -SleepMs 10000
    try {
        $slowPid = $slowProc.Id
        $slowRes = Wait-ProcessIdsExit -ProcessIds @($slowPid) -TimeoutSeconds 1
        Assert-True (@($slowRes.RemainingPids) -contains $slowPid) "Timed-out PID $slowPid should be returned in RemainingPids"
    }
    finally {
        if (-not $slowProc.HasExited) {
            try { $slowProc.Kill() } catch {}
        }
        $slowProc.Dispose()
    }
    Write-Host "[PASS] PERF-01/02/03 unit & invariant checks"

    # 9. Non-elevated boot daemon guard checks
    $guardAst = $psAst.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-NonElevatedBootDaemonError'
    }, $false)
    Assert-True ($null -ne $guardAst) "Function Get-NonElevatedBootDaemonError not found in AST"
    . ([scriptblock]::Create($guardAst.Extent.Text))

    $guardRunning = Get-NonElevatedBootDaemonError -IsElevated $false -UseSession $false -DaemonTaskState 'Running'
    Assert-True (-not [string]::IsNullOrEmpty($guardRunning) -and $guardRunning -match '\\AntigravityCliDaemon' -and $guardRunning -match 'Session 1') "Non-elevated Running boot task should return error"
    $guardReady = Get-NonElevatedBootDaemonError -IsElevated $false -UseSession $false -DaemonTaskState 'Ready'
    Assert-True (-not [string]::IsNullOrEmpty($guardReady)) "Non-elevated Ready boot task should return error"
    Assert-True ($null -eq (Get-NonElevatedBootDaemonError -IsElevated $true -UseSession $false -DaemonTaskState 'Running')) "Elevated caller should not be blocked"
    Assert-True ($null -eq (Get-NonElevatedBootDaemonError -IsElevated $false -UseSession $true -DaemonTaskState 'Running')) "--session caller should not be blocked"
    Assert-True ($null -eq (Get-NonElevatedBootDaemonError -IsElevated $false -UseSession $false -DaemonTaskState $null)) "Missing boot task (null) should not be blocked"
    Assert-True ($null -eq (Get-NonElevatedBootDaemonError -IsElevated $false -UseSession $false -DaemonTaskState '')) "Missing boot task (empty) should not be blocked"

    $psSrcText = [System.IO.File]::ReadAllText($PsScript, $utf8NoBom)
    $elevFnAst = $psAst.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Test-IsElevated'
    }, $false)
    $taskStateFnAst = $psAst.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-ScheduledTaskState'
    }, $false)
    Assert-True ($null -ne $elevFnAst -and $null -ne $taskStateFnAst) "Required functions missing for stubbed non-elevated test"

    $stubSrc = $psSrcText.Replace($elevFnAst.Extent.Text, "function Test-IsElevated {`n    return `$false`n}")
    $stubSrc = $stubSrc.Replace($taskStateFnAst.Extent.Text, "function Get-ScheduledTaskState {`n    param([string]`$TaskName)`n    if (`$TaskName -eq 'AntigravityCliDaemon') { return 'Running' }`n    return `$null`n}")
    Assert-True ($stubSrc -ne $psSrcText -and $stubSrc -match "return 'Running'") "Failed to stub Test-IsElevated and Get-ScheduledTaskState"

    $stubPsScript = Join-Path $tmpDir 'agy-rc-restart-nonelev.ps1'
    [System.IO.File]::WriteAllText($stubPsScript, $stubSrc, $utf8NoBom)

    function Invoke-StubbedCli {
        param([string[]]$CliArgs)
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $PsExe
        $argStr = '-NoProfile -ExecutionPolicy Bypass -File "' + $stubPsScript + '"'
        if ($CliArgs.Count -gt 0) {
            $argStr += ' ' + ($CliArgs -join ' ')
        }
        $psi.Arguments = $argStr
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        try {
            $outTask = $proc.StandardOutput.ReadToEndAsync()
            $errTask = $proc.StandardError.ReadToEndAsync()
            $proc.WaitForExit()
            [void][System.Threading.Tasks.Task]::WaitAll(@([System.Threading.Tasks.Task]$outTask, [System.Threading.Tasks.Task]$errTask))
            return [pscustomobject]@{
                ExitCode = $proc.ExitCode
                StdOut   = $outTask.Result
                StdErr   = $errTask.Result
            }
        }
        finally {
            $proc.Dispose()
        }
    }

    $stubDry = Invoke-StubbedCli -CliArgs @('--dry-run')
    Assert-True ($stubDry.ExitCode -eq 0 -and ($stubDry.StdOut + "`n" + $stubDry.StdErr) -match 'blocked \(non-elevated shell cannot restart Session-0 \\AntigravityCliDaemon \[Running\]\)') "Stubbed non-elevated --dry-run should report blocked"

    $stubDefault = Invoke-StubbedCli -CliArgs @()
    Assert-True ($stubDefault.ExitCode -eq 1 -and $stubDefault.StdErr -match "Cannot restart Windows boot daemon '\\AntigravityCliDaemon'") "Stubbed non-elevated default run should fail closed with exit 1"

    $stubSync = Invoke-StubbedCli -CliArgs @('--sync')
    Assert-True ($stubSync.ExitCode -eq 1 -and $stubSync.StdErr -match "Cannot restart Windows boot daemon '\\AntigravityCliDaemon'") "Stubbed non-elevated --sync should fail closed with exit 1"

    $stubSessionDry = Invoke-StubbedCli -CliArgs @('--session', '--dry-run')
    Assert-True ($stubSessionDry.ExitCode -eq 0 -and $stubSessionDry.StdOut -match 'CIM Win32_Process\.Create, headless' -and $stubSessionDry.StdOut -notmatch 'blocked') "Stubbed non-elevated --session --dry-run should allow CIM fallback"

    $stubStatus = Invoke-StubbedCli -CliArgs @('--status')
    Assert-True ($stubStatus.ExitCode -eq 0 -and $stubStatus.StdOut -match 'agy 9\.9\.9-test') "Stubbed non-elevated --status should succeed"

    Write-Host "[PASS] Non-elevated boot daemon guard checks"

    Write-Host "All agy-rc-restart Windows tests passed."
}
finally {
    foreach ($k in $savedEnv.Keys) {
        if ($null -eq $savedEnv[$k]) {
            Remove-Item "Env:$k" -ErrorAction SilentlyContinue
        }
        else {
            Set-Item "Env:$k" $savedEnv[$k]
        }
    }
    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
}
