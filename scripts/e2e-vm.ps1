<#
.SYNOPSIS
Runs every command of the HomesKZ module once against a real HomesKZ2 (manual check on the VM).

.DESCRIPTION
For the Windows machine where HomesKZ2 is installed and licensed, run in the
logged-on desktop session with Windows PowerShell 5.1. CI cannot run it.

  1. Open-HkzProject  -Project (a copy of a project of yours; it is not saved)
  2. Invoke-HkzCalc
  3. Export-HkzReport into -OutDir
  4. Import-HkzIfc    HomesKZ/tests/fixtures/box.ifc (a self-made IFC2x3), discarding the open data
  5. Close-HkzProject without -DiscardChanges must refuse (the IFC data is not saved)
  6. Close-HkzProject -DiscardChanges

HomesKZ2 must not be running when it starts. Prints one line per step and
exits 1 if a step failed. Do not commit the PDF it writes (CONTRIBUTING.md).

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\e2e-vm.ps1 -Project C:\work\sample.HK5
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Project,
    [string]$OutDir = (Join-Path ([System.IO.Path]::GetTempPath()) 'hkz-e2e')
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'HomesKZ\HomesKZ.psd1') -Force
if (Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue) { throw 'HomesKZ2 is running: close it first.' }
$null = New-Item -ItemType Directory -Force -Path $OutDir

$script:failed = 0
function Invoke-Step([string]$Name, [scriptblock]$Body) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $r = & $Body
        Write-Information -InformationAction Continue ('ok    {0} ({1:N0} s) {2}' -f $Name, $sw.Elapsed.TotalSeconds, (($r | Out-String) -replace '\s+', ' ').Trim())
        return $true
    } catch {
        $script:failed++
        Write-Information -InformationAction Continue ('FAIL  {0} ({1:N0} s) {2}' -f $Name, $sw.Elapsed.TotalSeconds, $_.Exception.Message)
        return $false
    }
}

$opened = Invoke-Step 'Open-HkzProject' { Open-HkzProject -Path $Project }
if ($opened) {
    $null = Invoke-Step 'Invoke-HkzCalc' { Invoke-HkzCalc }
    $null = Invoke-Step 'Export-HkzReport' { Export-HkzReport -Path (Join-Path $OutDir 'report.pdf') -Force }
    $imported = Invoke-Step 'Import-HkzIfc' { Import-HkzIfc -Path (Join-Path $root 'HomesKZ\tests\fixtures\box.ifc') -DiscardChanges }
    if ($imported) {
        # The data read from the IFC is not saved: without -DiscardChanges, HomesKZ2 must stay open.
        $null = Invoke-Step 'Close-HkzProject keeps unsaved data' {
            try { $null = Close-HkzProject; throw 'HomesKZ2 was closed although the data was not saved' }
            catch { if ($_.Exception.Message -notlike '*を保存しますか？*') { throw } }
            Start-Sleep -Seconds 2
            if (-not (Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue)) { throw 'HomesKZ2 exited' }
            'still open'
        }
    }
}
# Closing is checked even when a step failed, so that HomesKZ2 is not left running.
if (Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue) {
    $null = Invoke-Step 'Close-HkzProject' { Close-HkzProject -DiscardChanges }
}
if ($script:failed) { exit 1 }
