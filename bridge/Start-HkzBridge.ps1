<#
.SYNOPSIS
Starts the hkz bridge: answers requests from `hkz` until Ctrl+C.

.DESCRIPTION
Run this in the interactive Windows session where HomesKZ2 runs (UI Automation
cannot reach windows of another session). See README.md "Setup".

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\Start-HkzBridge.ps1
#>
[CmdletBinding()]
param(
    # Spool directory shared with hkz. Default: %LOCALAPPDATA%\hkz-cli\spool
    [string]$Spool = $env:HKZ_SPOOL,
    # HomesKZ2.exe used by app.open. Default: C:\HomesKZ\HomesKZ2.exe
    [string]$HomesKZExe = $env:HKZ_EXE,
    # UI automation script. Default: hkz-ui.ps1 next to this file.
    [string]$UiScript,
    [int]$PollMilliseconds = 200
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'HkzBridge.psm1') -Force
Start-HkzBridge -Spool $Spool -HomesKZExe $HomesKZExe -UiScript $UiScript -PollMilliseconds $PollMilliseconds
