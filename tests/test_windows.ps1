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
    # 1. PowerShell AST syntax check
    foreach ($file in @($PsScript, $InstallPs)) {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
        Assert-True ($errors.Count -eq 0) "PowerShell parse errors in ${file}: $($errors | Out-String)"
    }
    Write-Host "[PASS] PowerShell AST parse"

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
    Assert-True ($helpOut -match '--wait-pid' -and $helpOut -match '--watchdog-flag' -and $helpOut -match '--status' -and $helpOut -match '--logs') "--help missing expected flags"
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
