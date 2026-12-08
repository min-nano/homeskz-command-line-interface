<#
.SYNOPSIS
UI Automation / MSAA operations on the HomesKZ2 windows. PLACEHOLDER.

.DESCRIPTION
This file is a stub that fixes the interface the bridge relies on. The working
implementation exists on the development machine and will replace this file
(docs/roadmap.md). Until then every subcommand answers not_implemented.

Interface (docs/tools.md "hkz-ui.ps1"):
  hkz-ui.ps1 read
  hkz-ui.ps1 tabs
  hkz-ui.ps1 tab      -Name <heading>
  hkz-ui.ps1 press    -Name <accessible name>
  hkz-ui.ps1 press-at -X <int> -Y <int>
  hkz-ui.ps1 menu     -Path <menu>[><item>...]

Output: exactly one line of JSON on standard output.
  success: the result, exit status 0
  failure: {"error":{"code":"...","message":"..."}}, exit status 1

The script must only touch windows of the HomesKZ2 process.
Keep this file UTF-8 with BOM (Windows PowerShell 5.1 reads BOM-less files as ANSI).
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, Mandatory = $true)]
    [ValidateSet('read', 'tabs', 'tab', 'press', 'press-at', 'menu')]
    [string]$Command,
    [string]$Name,
    [int]$X,
    [int]$Y,
    [string]$Path
)

function Write-Result($Object) {
    [Console]::Out.WriteLine((ConvertTo-Json -InputObject $Object -Compress -Depth 32))
}

function Write-Failure([string]$Code, [string]$Message) {
    Write-Result @{ error = @{ code = $Code; message = $Message } }
    exit 1
}

# TODO(hkz-ui): import the implementation from the development machine.
Write-Failure 'not_implemented' "hkz-ui.ps1 $Command is a placeholder in this repository."
