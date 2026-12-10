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
  5. closes HomesKZ2 without saving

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
    $null = Invoke-Step 'Import-HkzIfc' { Import-HkzIfc -Path (Join-Path $root 'HomesKZ\tests\fixtures\box.ifc') -DiscardChanges }
}
$null = Invoke-Step 'close HomesKZ2' {
    & (Get-Module HomesKZ) {
        $main = @(Get-HkzTopWindow | Where-Object { $_.Title.StartsWith('ホームズ君「構造EX」 Ver') })
        if ($main.Count -eq 0) { return 'not running' }
        $null = [HomesKZ.Native]::PostClose($main[0].Hwnd)
        for ($i = 0; $i -lt 30 -and (Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue); $i++) {
            Start-Sleep -Seconds 1
            foreach ($m in @(Get-HkzMessage)) {
                $w = Get-HkzTopWindow | Where-Object { $_.Hwnd -eq $m.Hwnd }
                if ($m.Text.EndsWith('を保存しますか？')) { $null = Invoke-HkzButton $w 'いいえ(&N)' }
                elseif ($m.Text.StartsWith('ホームズ君 構造EXを終了します')) { $null = Invoke-HkzButton $w 'はい(&Y)' }
                else { throw "unexpected message: $($m.Text)" }
            }
        }
        if (Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue) { throw 'HomesKZ2 did not exit' }
        'closed'
    }
}
if ($script:failed) { exit 1 }
