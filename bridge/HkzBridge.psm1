# HkzBridge.psm1 - the bridge side of the spool protocol (docs/protocol.md).
#
# Runs in the interactive Windows session that also runs HomesKZ2, takes requests
# placed by `hkz` (cli/) in the spool directory, and answers them. UI operations
# are delegated to hkz-ui.ps1 (UI Automation / MSAA), one child process per call.
#
# Keep this file UTF-8 with BOM and compatible with Windows PowerShell 5.1
# (CONTRIBUTING.md "PowerShell").

Set-StrictMode -Version 2.0

$script:Protocol = 0
$script:BridgeVersion = '0.0.0-dev'
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding $false

# Settings used by the tools. Start-HkzBridge fills them in.
$script:Settings = @{
    HomesKZExe = 'C:\HomesKZ\HomesKZ2.exe'
    UiScript   = (Join-Path $PSScriptRoot 'hkz-ui.ps1')
}

function Get-HkzDefaultSpool {
    if (-not $env:LOCALAPPDATA) { throw 'LOCALAPPDATA is not set; pass -Spool.' }
    return (Join-Path $env:LOCALAPPDATA 'hkz-cli\spool')
}

# ---------------------------------------------------------------- responses

function New-HkzResult($Result) {
    return @{ ok = $true; result = $Result }
}

function New-HkzError([string]$Code, [string]$Message) {
    return @{ ok = $false; error = @{ code = $Code; message = $Message } }
}

# Raised by tool handlers to reject their arguments (exit status 22 in hkz).
function Assert-HkzArg([bool]$Condition, [string]$Message) {
    if (-not $Condition) {
        $ex = New-Object System.ArgumentException $Message
        $ex.Data['hkz_code'] = 'invalid_args'
        throw $ex
    }
}

function Get-HkzArg($Arguments, [string]$Name) {
    if ($null -eq $Arguments) { return $null }
    $p = $Arguments.PSObject.Properties[$Name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

# ---------------------------------------------------------------- hkz-ui.ps1

# Runs hkz-ui.ps1 with the given arguments in a child process of the same
# PowerShell, and turns its one line of JSON into a response.
# Contract (docs/tools.md "hkz-ui.ps1"): exit 0 and print the result as one line
# of JSON, or exit non-zero and print {"error":{"code":...,"message":...}}.
function Invoke-HkzUi([string[]]$UiArgs) {
    $script = $script:Settings.UiScript
    if (-not (Test-Path -LiteralPath $script)) {
        return (New-HkzError 'tool_failed' "hkz-ui.ps1 not found: $script")
    }
    $exe = (Get-Process -Id $PID).Path
    $lines = & $exe -NoProfile -ExecutionPolicy Bypass -File $script @UiArgs 2>$null
    $code = $LASTEXITCODE
    $last = @($lines | Where-Object { "$_".Trim() -ne '' }) | Select-Object -Last 1
    if ($null -eq $last) {
        return (New-HkzError 'tool_failed' "hkz-ui.ps1 printed nothing (exit $code)")
    }
    try {
        $parsed = ConvertFrom-Json -InputObject "$last"
    } catch {
        return (New-HkzError 'tool_failed' "hkz-ui.ps1 printed something other than JSON: $last")
    }
    if ($code -eq 0) { return (New-HkzResult $parsed) }
    $err = Get-HkzArg $parsed 'error'
    $errCode = Get-HkzArg $err 'code'
    $errMessage = Get-HkzArg $err 'message'
    if (-not $errCode) { $errCode = 'tool_failed' }
    if (-not $errMessage) { $errMessage = "hkz-ui.ps1 exited with $code" }
    return (New-HkzError ([string]$errCode) ([string]$errMessage))
}

# ---------------------------------------------------------------- tools

function New-HkzTodo([string]$What) {
    return (New-HkzError 'not_implemented' "$What is not implemented yet (see docs/roadmap.md).")
}

# The tool table. status is "available" or "todo"; kind is "read" (does not
# change anything), "ui" (operates the HomesKZ window) or "app" (starts or
# stops HomesKZ). docs/tools.md describes each tool; keep both in sync.
$script:Tools = [ordered]@{
    'ping' = @{
        kind = 'read'; status = 'available'
        description = 'Report the bridge version and whether HomesKZ2 is running.'
        handler = {
            param($a)
            $running = @(Get-Process -Name 'HomesKZ2' -ErrorAction SilentlyContinue).Count -gt 0
            New-HkzResult ([ordered]@{
                bridge_version   = $script:BridgeVersion
                protocol         = $script:Protocol
                pid              = $PID
                powershell       = $PSVersionTable.PSVersion.ToString()
                homeskz_running  = $running
            })
        }
    }
    'tools' = @{
        kind = 'read'; status = 'available'
        description = 'List the tools of this bridge.'
        handler = {
            param($a)
            $list = @()
            foreach ($name in $script:Tools.Keys) {
                $t = $script:Tools[$name]
                $list += [ordered]@{
                    name = $name; kind = $t.kind; status = $t.status; description = $t.description
                }
            }
            New-HkzResult ([ordered]@{ protocol = $script:Protocol; tools = $list })
        }
    }
    'app.open' = @{
        kind = 'app'; status = 'available'
        description = 'Start HomesKZ2 with a project file (.HK5). Args: {"path": "<absolute path>"}.'
        handler = {
            param($a)
            $path = Get-HkzArg $a 'path'
            Assert-HkzArg ($path -is [string] -and $path -ne '') 'path is required'
            # HomesKZ2 throws on an argument with surrounding white space (docs/tools.md).
            Assert-HkzArg ($path -eq $path.Trim()) 'path must not start or end with white space'
            Assert-HkzArg ([System.IO.Path]::IsPathRooted($path)) 'path must be absolute'
            Assert-HkzArg ([System.IO.Path]::GetExtension($path) -ieq '.hk5') 'path must be a .HK5 file'
            Assert-HkzArg (Test-Path -LiteralPath $path -PathType Leaf) "no such file: $path"
            $exe = $script:Settings.HomesKZExe
            if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
                return (New-HkzError 'tool_failed' "HomesKZ2.exe not found: $exe")
            }
            $p = Start-Process -FilePath $exe -ArgumentList ('"' + $path + '"') -PassThru
            New-HkzResult ([ordered]@{ pid = $p.Id; path = $path })
        }
    }
    'ui.read' = @{
        kind = 'read'; status = 'available'
        description = 'Read the controls of the HomesKZ2 windows (hkz-ui.ps1 read).'
        handler = { param($a) Invoke-HkzUi @('read') }
    }
    'ui.tabs' = @{
        kind = 'read'; status = 'available'
        description = 'List the tab headings of the input screen (hkz-ui.ps1 tabs).'
        handler = { param($a) Invoke-HkzUi @('tabs') }
    }
    'ui.tab' = @{
        kind = 'ui'; status = 'available'
        description = 'Switch to a tab. Args: {"name": "<heading>"} (hkz-ui.ps1 tab).'
        handler = {
            param($a)
            $name = Get-HkzArg $a 'name'
            Assert-HkzArg ($name -is [string] -and $name -ne '') 'name is required'
            Invoke-HkzUi @('tab', '-Name', $name)
        }
    }
    'ui.press' = @{
        kind = 'ui'; status = 'available'
        description = 'Press a button by its accessible name. Args: {"name": "<name>"} (hkz-ui.ps1 press).'
        handler = {
            param($a)
            $name = Get-HkzArg $a 'name'
            Assert-HkzArg ($name -is [string] -and $name -ne '') 'name is required'
            Invoke-HkzUi @('press', '-Name', $name)
        }
    }
    'ui.press_at' = @{
        kind = 'ui'; status = 'available'
        description = 'Press the control at a point of the main window. Args: {"x": <int>, "y": <int>} (hkz-ui.ps1 press-at).'
        handler = {
            param($a)
            $x = Get-HkzArg $a 'x'
            $y = Get-HkzArg $a 'y'
            Assert-HkzArg (($x -is [int] -or $x -is [long]) -and ($y -is [int] -or $y -is [long])) 'x and y must be integers'
            Invoke-HkzUi @('press-at', '-X', [string]$x, '-Y', [string]$y)
        }
    }
    'ui.menu' = @{
        kind = 'ui'; status = 'available'
        description = 'Choose a menu item by its path. Args: {"path": ["<menu>", "<item>", ...]} (hkz-ui.ps1 menu).'
        handler = {
            param($a)
            $path = @(Get-HkzArg $a 'path')
            Assert-HkzArg ($path.Count -ge 1 -and @($path | Where-Object { $_ -isnot [string] -or $_ -eq '' }).Count -eq 0) 'path must be a non-empty array of strings'
            Invoke-HkzUi (@('menu', '-Path') + ($path -join '>'))
        }
    }
    'ifc.import' = @{
        kind = 'ui'; status = 'todo'
        description = 'TODO: import an IFC2x3 file with the IFC import command. Args: {"path": "<.ifc>"}.'
        handler = { param($a) New-HkzTodo 'ifc.import' }
    }
    'calc.run' = @{
        kind = 'ui'; status = 'todo'
        description = 'TODO: run the structural calculation of the open project.'
        handler = { param($a) New-HkzTodo 'calc.run' }
    }
    'report.export_pdf' = @{
        kind = 'ui'; status = 'todo'
        description = 'TODO: write the calculation report as PDF. Args: {"to": "<.pdf>"}.'
        handler = { param($a) New-HkzTodo 'report.export_pdf' }
    }
    'ifc.export' = @{
        kind = 'ui'; status = 'todo'
        description = 'TODO: export the open project as IFC. Args: {"to": "<.ifc>"}.'
        handler = { param($a) New-HkzTodo 'ifc.export' }
    }
}

# Runs one tool and always returns a response hashtable.
function Invoke-HkzTool([string]$Name, $Arguments) {
    if (-not $script:Tools.Contains($Name)) {
        return (New-HkzError 'unknown_tool' "no such tool: $Name")
    }
    if ($null -ne $Arguments -and $Arguments -isnot [System.Management.Automation.PSCustomObject]) {
        return (New-HkzError 'invalid_args' 'args must be a JSON object')
    }
    try {
        $resp = & $script:Tools[$Name].handler $Arguments
        # A handler returns exactly one response; take the last object in case
        # a command inside it wrote to the pipeline.
        return (@($resp) | Select-Object -Last 1)
    } catch {
        $code = 'tool_failed'
        if ($_.Exception.Data.Contains('hkz_code')) { $code = [string]$_.Exception.Data['hkz_code'] }
        return (New-HkzError $code $_.Exception.Message)
    }
}

# ---------------------------------------------------------------- spool

function Write-HkzFile([string]$Spool, [string]$Id, [string]$Kind, [string]$Text) {
    $tmp = Join-Path $Spool "$Id.$Kind.tmp"
    $final = Join-Path $Spool "$Id.$Kind.json"
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    $fs = New-Object System.IO.FileStream($tmp, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        $bytes = $script:Utf8NoBom.GetBytes($Text)
        $fs.Write($bytes, 0, $bytes.Length)
    } finally {
        $fs.Dispose()
    }
    [System.IO.File]::Move($tmp, $final)
}

function Write-HkzResponse([string]$Spool, [string]$Id, $Response) {
    $json = ConvertTo-Json -InputObject $Response -Compress -Depth 32
    Write-HkzFile $Spool $Id 'res' $json
}

# Claims and answers one request file. Returns $true if it was handled.
function Invoke-HkzRequestFile([string]$Spool, [string]$Path) {
    $name = [System.IO.Path]::GetFileName($Path)
    if ($name -notmatch '^([0-9A-Za-z_-]{1,64})\.req\.json$') { return $false }
    $id = $Matches[1]
    $run = Join-Path $Spool "$id.run"
    try {
        # Claim. A caller that timed out may have withdrawn the request already.
        [System.IO.File]::Move($Path, $run)
    } catch {
        return $false
    }
    try {
        $text = [System.IO.File]::ReadAllText($run, $script:Utf8NoBom).TrimStart([char]0xFEFF)
        try {
            $req = ConvertFrom-Json -InputObject $text
        } catch {
            $req = $null
        }
        if ($null -eq $req -or $req -isnot [System.Management.Automation.PSCustomObject] -or -not ((Get-HkzArg $req 'tool') -is [string])) {
            $resp = New-HkzError 'bad_request' 'the request is not a JSON object with a string "tool"'
        } elseif ((Get-HkzArg $req 'protocol') -ne $script:Protocol) {
            $resp = New-HkzError 'bad_request' ("protocol {0} is not supported (bridge speaks {1})" -f (Get-HkzArg $req 'protocol'), $script:Protocol)
        } else {
            $resp = Invoke-HkzTool $req.tool (Get-HkzArg $req 'args')
        }
        Write-HkzResponse $Spool $id $resp
    } finally {
        Remove-Item -LiteralPath $run -Force -ErrorAction SilentlyContinue
    }
    return $true
}

# Answers every pending request once, oldest first. Returns how many were handled.
function Invoke-HkzSpoolOnce([string]$Spool) {
    $n = 0
    $pending = @(Get-ChildItem -LiteralPath $Spool -Filter '*.req.json' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    foreach ($f in $pending) {
        if (Invoke-HkzRequestFile $Spool $f.FullName) { $n++ }
    }
    return $n
}

# Cleans what a previous bridge left behind (docs/protocol.md "Start-up").
function Clear-HkzSpool([string]$Spool) {
    foreach ($f in @(Get-ChildItem -LiteralPath $Spool -Filter '*.tmp' -File -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    }
    # A request that was being executed when the previous bridge stopped.
    foreach ($f in @(Get-ChildItem -LiteralPath $Spool -Filter '*.run' -File -ErrorAction SilentlyContinue)) {
        $id = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
        if ($id -match '^[0-9A-Za-z_-]{1,64}$') {
            Write-HkzResponse $Spool $id (New-HkzError 'interrupted' 'the bridge stopped while running this request; it may have been partly executed')
        }
        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    }
    # Responses nobody collected (the caller gave up waiting).
    $limit = (Get-Date).AddHours(-1)
    foreach ($f in @(Get-ChildItem -LiteralPath $Spool -Filter '*.res.json' -File -ErrorAction SilentlyContinue)) {
        if ($f.LastWriteTime -lt $limit) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    }
}

# Takes the lock. Returns the open FileStream; keep it open while serving.
function Lock-HkzSpool([string]$Spool) {
    $path = Join-Path $Spool 'bridge.lock'
    try {
        return (New-Object System.IO.FileStream($path, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None))
    } catch {
        throw "Another bridge is already serving $Spool."
    }
}

function Start-HkzBridge {
    [CmdletBinding()]
    param(
        [string]$Spool,
        [string]$HomesKZExe,
        [string]$UiScript,
        [ValidateRange(10, 60000)][int]$PollMilliseconds = 200
    )
    if (-not $Spool) { $Spool = Get-HkzDefaultSpool }
    if ($HomesKZExe) { $script:Settings.HomesKZExe = $HomesKZExe }
    if ($UiScript) { $script:Settings.UiScript = $UiScript }
    if (-not (Test-Path -LiteralPath $Spool)) { New-Item -ItemType Directory -Path $Spool -Force | Out-Null }
    $Spool = (Resolve-Path -LiteralPath $Spool).ProviderPath

    $lock = Lock-HkzSpool $Spool
    try {
        Clear-HkzSpool $Spool
        Write-Host "hkz bridge $script:BridgeVersion serving $Spool (Ctrl+C to stop)"
        $sweep = Get-Date
        while ($true) {
            [void](Invoke-HkzSpoolOnce $Spool)
            if (((Get-Date) - $sweep).TotalMinutes -ge 10) {
                Clear-HkzSpool $Spool
                $sweep = Get-Date
            }
            Start-Sleep -Milliseconds $PollMilliseconds
        }
    } finally {
        $lock.Dispose()
    }
}

Export-ModuleMember -Function Start-HkzBridge, Invoke-HkzTool, Invoke-HkzSpoolOnce, Invoke-HkzRequestFile, Clear-HkzSpool, Lock-HkzSpool, Get-HkzDefaultSpool
