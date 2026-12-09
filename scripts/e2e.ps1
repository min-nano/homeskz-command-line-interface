<#
.SYNOPSIS
End-to-end check of hkz and the bridge without HomesKZ (used by CI on Windows).

.DESCRIPTION
Starts the bridge on a temporary spool in a child process, then drives it with
the hkz executable given in -Hkz and checks outputs and exit statuses.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Hkz
)
$ErrorActionPreference = 'Stop'
$Hkz = (Resolve-Path -LiteralPath $Hkz).ProviderPath
$root = Split-Path -Parent $PSScriptRoot
$spool = Join-Path ([System.IO.Path]::GetTempPath()) ("hkz-e2e-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $spool | Out-Null
$env:HKZ_SPOOL = $spool
$failures = 0

function Check([string]$What, [int]$WantExit, [string]$WantOut, [string[]]$HkzArgs, [string]$Stdin) {
    # Windows PowerShell 5.1 turns stderr of a native command into an error
    # record, which 'Stop' would make fatal. hkz writes errors to stderr.
    $ErrorActionPreference = 'Continue'
    if ($Stdin) {
        # Arguments with double quotes do not survive Windows PowerShell 5.1's
        # command line, so JSON goes through standard input ("-").
        $out = $Stdin | & $Hkz @HkzArgs 2>$null
    } else {
        $out = & $Hkz @HkzArgs 2>$null
    }
    $code = $LASTEXITCODE
    $text = ($out -join "`n")
    if ($code -ne $WantExit -or ($WantOut -and $text -notmatch $WantOut)) {
        Write-Host "FAIL $What : exit $code (want $WantExit), stdout: $text"
        $script:failures++
    } else {
        Write-Host "ok   $What"
    }
}

Check 'status while down' 5 '"running":false' @('status')
Check 'call while down' 5 '' @('call', 'ping')

$exe = (Get-Process -Id $PID).Path
$bridge = Start-Process -FilePath $exe -PassThru -WindowStyle Hidden -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
    ('"' + (Join-Path $root 'bridge\Start-HkzBridge.ps1') + '"'),
    '-Spool', ('"' + $spool + '"'), '-PollMilliseconds', '50')
try {
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 200
        $ErrorActionPreference = 'Continue'
        & $Hkz status *> $null
        $ErrorActionPreference = 'Stop'
    } while ($LASTEXITCODE -ne 0 -and (Get-Date) -lt $deadline)

    Check 'status' 0 '"running":true' @('status')
    Check 'ping' 0 '"protocol":0' @('call', 'ping')
    Check 'tools' 0 '"name":"calc.run"' @('tools')
    Check 'unknown tool' 23 '' @('call', 'nope')
    Check 'invalid args' 22 '' @('call', 'app.open', '{}')
    Check 'todo tool' 24 '' @('call', 'calc.run')
    Check 'ui invalid args' 22 '' @('call', 'ui.press_at', '-') '{"panel":"1,2","width":3}'
    Check 'hkz-ui.ps1 no window' 21 '' @('call', 'ui.tabs', '-') '{"window":"hkz-e2e-no-such-window"}'
} finally {
    Stop-Process -Id $bridge.Id -Force -ErrorAction SilentlyContinue
    $bridge.WaitForExit()
    Remove-Item -LiteralPath $spool -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { throw "$failures check(s) failed" }
Write-Host 'all checks passed'
# Do not leak the exit status of the last hkz call (21) to the caller.
exit 0
