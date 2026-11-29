[CmdletBinding()]
param(
    [string]$Prefix = (Join-Path $HOME '.local'),
    [switch]$InstallSkill,
    [switch]$InstallPlugin,
    [switch]$DryRun,
    [switch]$Help
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Help) {
    Write-Output @'
Usage: install.ps1 [-Prefix <dir>] [-InstallSkill] [-InstallPlugin] [-DryRun] [-Help]

Install `agy-rc-restart` on Windows and optionally install the Antigravity skill or plugin.

Parameters:
  -Prefix <dir>    Installation prefix for bin\ and libexec\ (default: ~\.local)
  -InstallSkill    Also install to ~\.gemini\config\skills\agy-rc-restart
  -InstallPlugin   Also install plugin bundle to ~\.gemini\config\plugins\agy-rc-restart
  -DryRun          Print planned actions without writing files
  -Help            Show this help message
'@
    exit 0
}

$RepoRoot = $PSScriptRoot
$SkillSrc = Join-Path $RepoRoot 'skills\agy-rc-restart'
$PsSrc = Join-Path $SkillSrc 'scripts\agy-rc-restart.ps1'

$BinDir = Join-Path $Prefix 'bin'
$LibexecDir = Join-Path $Prefix 'libexec'
$PsDest = Join-Path $LibexecDir 'agy-rc-restart.ps1'
$CmdDest = Join-Path $BinDir 'agy-rc-restart.cmd'
$ShDest = Join-Path $BinDir 'agy-rc-restart'

$GeminiDir = if (-not [string]::IsNullOrEmpty($env:AGY_GEMINI_DIR)) { $env:AGY_GEMINI_DIR } else { Join-Path $HOME '.gemini' }
$SkillDest = Join-Path $GeminiDir 'config\skills\agy-rc-restart'
$PluginDest = Join-Path $GeminiDir 'config\plugins\agy-rc-restart'

if ($DryRun) {
    Write-Output "Dry run - no files modified:"
    Write-Output "  Install script: $PsSrc -> $PsDest"
    Write-Output "  Write cmd shim: $CmdDest"
    Write-Output "  Write sh shim:  $ShDest"
    if ($InstallSkill) {
        Write-Output "  Install skill:  $SkillSrc -> $SkillDest"
    }
    if ($InstallPlugin) {
        Write-Output "  Install plugin: $RepoRoot -> $PluginDest"
    }
    exit 0
}

New-Item -Path $BinDir -ItemType Directory -Force | Out-Null
New-Item -Path $LibexecDir -ItemType Directory -Force | Out-Null

Copy-Item -LiteralPath $PsSrc -Destination $PsDest -Force

$cmdContent = "@echo off`r`nsetlocal`r`n`"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -ExecutionPolicy Bypass -File `"%~dp0..\libexec\agy-rc-restart.ps1`" %*`r`nexit /b %ERRORLEVEL%`r`n"
[System.IO.File]::WriteAllText($CmdDest, $cmdContent, [System.Text.Encoding]::ASCII)

$shContent = "#!/usr/bin/env sh`nset -eu`nSCRIPT_DIR=`"`$(CDPATH= cd -- `"`$(dirname -- `"`$0`")`" && pwd)`"`nPS_SCRIPT=`"`$(cygpath -w `"`${SCRIPT_DIR}/../libexec/agy-rc-restart.ps1`" 2>/dev/null || printf '%s\n' `"`${SCRIPT_DIR}/../libexec/agy-rc-restart.ps1`")`" `nexec powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"`$PS_SCRIPT`" `"`$@`"`n"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($ShDest, $shContent, $utf8NoBom)

Write-Output "Installed CLI shims: $CmdDest, $ShDest"
Write-Output "Installed worker:    $PsDest"

if ($InstallSkill) {
    if (Test-Path -LiteralPath $SkillDest) {
        Remove-Item -LiteralPath $SkillDest -Recurse -Force
    }
    New-Item -Path (Split-Path -Path $SkillDest -Parent) -ItemType Directory -Force | Out-Null
    Copy-Item -LiteralPath $SkillSrc -Destination $SkillDest -Recurse -Force
    Write-Output "Installed skill:     $SkillDest"
}

if ($InstallPlugin) {
    if (Test-Path -LiteralPath $PluginDest) {
        Remove-Item -LiteralPath $PluginDest -Recurse -Force
    }
    New-Item -Path (Join-Path $PluginDest 'skills') -ItemType Directory -Force | Out-Null
    foreach ($fn in @('plugin.json', 'README.md', 'LICENSE')) {
        Copy-Item -LiteralPath (Join-Path $RepoRoot $fn) -Destination (Join-Path $PluginDest $fn) -Force
    }
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'assets') -Destination (Join-Path $PluginDest 'assets') -Recurse -Force
    Copy-Item -LiteralPath $SkillSrc -Destination (Join-Path $PluginDest 'skills\agy-rc-restart') -Recurse -Force
    Write-Output "Installed plugin:    $PluginDest"
}

$pathParts = ($env:PATH -split ';') | ForEach-Object { $_.TrimEnd('\') }
if ($pathParts -notcontains $BinDir.TrimEnd('\')) {
    Write-Output ""
    Write-Output "Note: add '$BinDir' to your User PATH so 'agy-rc-restart' is directly runnable."
}
