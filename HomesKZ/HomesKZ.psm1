# HomesKZ.psm1 - operate HomesKZ2 (ホームズ君「構造EX」) from Windows PowerShell 5.1.
#
# The exported commands do one task each (docs/tools.md). The screen operations
# they are built from (Win32 / MSAA / UI Automation, Native.cs) are internal.
# Run in the logged-on desktop session where HomesKZ2 runs: UI Automation
# cannot reach the windows of another session, such as one of ssh.
#
# Acts ONLY on windows owned by a process named HomesKZ2 (CLAUDE.md).
# Keep this file UTF-8 with BOM: Windows PowerShell 5.1 reads BOM-less files as ANSI.

Set-StrictMode -Version 2.0

if (-not ('HomesKZ.Native' -as [type])) {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    Add-Type -Path (Join-Path $PSScriptRoot 'Native.cs') `
        -ReferencedAssemblies Accessibility, UIAutomationClient, UIAutomationTypes, WindowsBase
}

# How long a press, a menu command or a selection is waited for. One that opens
# a modal dialog does not return until the dialog closes; it is left running in
# HomesKZ2 and reported as not completed.
$script:ActionWaitMs = 2000
$script:DefaultExe = 'C:\HomesKZ\HomesKZ2.exe'

# ================================================================ internal

function New-HkzError([string]$Message) {
    return (New-Object System.InvalidOperationException $Message)
}

# The start information of HomesKZ2.exe opening one project file. The command
# line must be exactly "<exe>" "<path>": a trailing space breaks HomesKZ2, and
# Start-Process in Windows PowerShell 5.1 appends one.
function New-HkzStartInfo([string]$Exe, [string]$Path) {
    $si = New-Object System.Diagnostics.ProcessStartInfo
    $si.FileName = $Exe
    $si.Arguments = '"' + $Path + '"'
    $si.UseShellExecute = $false
    $si.WorkingDirectory = [System.IO.Path]::GetDirectoryName($Exe)
    return $si
}

# The visible top-level windows of HomesKZ2 that have a title, optionally only
# those of one process and with a title containing $Title.
function Get-HkzTopWindow([string]$Title, [int]$ProcessId) {
    $procs = @(Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue)
    if ($ProcessId) { $procs = @($procs | Where-Object { $_.Id -eq $ProcessId }) }
    foreach ($p in $procs) {
        foreach ($h in [HomesKZ.Native]::TopWindows([uint32]$p.Id)) {
            $t = [HomesKZ.Native]::Text($h)
            if ($t -and (-not $Title -or $t.Contains($Title))) {
                [pscustomobject]@{ Hwnd = $h; Title = $t; ProcessId = $p.Id }
            }
        }
    }
}

# The child windows of a window, with what the operations below look at.
function Get-HkzChild([IntPtr]$Hwnd) {
    foreach ($c in [HomesKZ.Native]::Children($Hwnd)) {
        [pscustomobject]@{
            Hwnd = $c; Class = [HomesKZ.Native]::Cls($c); Text = [HomesKZ.Native]::Text($c)
            Visible = [HomesKZ.Native]::IsWindowVisible($c); Enabled = [HomesKZ.Native]::IsWindowEnabled($c)
            Parent = [HomesKZ.Native]::GetParent($c); Rect = [HomesKZ.Native]::Rect($c)
        }
    }
}

function Test-HkzLabel($Child) { return ($Child.Visible -and $Child.Class -like '*STATIC*' -and $Child.Text) }
function Test-HkzButton($Child) { return ($Child.Visible -and $Child.Class -like '*BUTTON*') }

# Waits until a HomesKZ2 window appears whose title contains $Title and, if
# given, that shows a label starting with $Label (a message box puts its whole
# message in one label). Returns the window; throws after the timeout, naming
# the windows shown then.
function Wait-HkzWindow([string]$Title, [string]$Label, [int]$ProcessId, [int]$TimeoutSeconds = 60) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        foreach ($w in @(Get-HkzTopWindow -Title $Title -ProcessId $ProcessId)) {
            if (-not $Label) { return $w }
            if (@(Get-HkzChild $w.Hwnd | Where-Object { (Test-HkzLabel $_) -and $_.Text.StartsWith($Label, [StringComparison]::Ordinal) }).Count -gt 0) { return $w }
        }
        if ($ProcessId -and -not (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)) {
            throw (New-HkzError "HomesKZ2 (process $ProcessId) exited")
        }
        Start-Sleep -Milliseconds 500
    } while ([DateTime]::UtcNow -lt $deadline)
    $what = @()
    if ($Title) { $what += "title '$Title'" }
    if ($Label) { $what += "label '$Label'" }
    $shown = @(Get-HkzTopWindow -ProcessId $ProcessId | ForEach-Object {
            $first = @(Get-HkzChild $_.Hwnd | Where-Object { Test-HkzLabel $_ } | Select-Object -First 1 -ExpandProperty Text)
            if ($first.Count -gt 0) { "'{0}' ({1})" -f $_.Title, ($first[0] -replace '\s+', ' ').Trim() } else { "'{0}'" -f $_.Title }
        })
    throw (New-HkzError ("no HomesKZ2 window with {0} within {1} s; shown: {2}" -f ($what -join ' and '), $TimeoutSeconds, ($shown -join ', ')))
}

# What a window shows: its labels, buttons and status bar.
function Read-HkzWindow($Window) {
    $kids = @(Get-HkzChild $Window.Hwnd)
    $AE = [System.Windows.Automation.AutomationElement]
    # Children only: searching the descendants of a file dialog walks the shell view and can take minutes.
    $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::StatusBar)
    $sbar = $AE::FromHandle($Window.Hwnd).FindFirst('Children', $cond)
    $status = @()
    if ($sbar) {
        $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
        $c = $walker.GetFirstChild($sbar)
        while ($c) { if ($c.Current.Name) { $status += $c.Current.Name }; $c = $walker.GetNextSibling($c) }
    }
    [pscustomobject]@{
        Title   = $Window.Title
        Status  = $status
        Labels  = @($kids | Where-Object { Test-HkzLabel $_ } | ForEach-Object Text)
        Buttons = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text } | ForEach-Object { [pscustomobject]@{ Text = $_.Text; Enabled = $_.Enabled } })
    }
}

function Invoke-HkzPress([IntPtr]$Hwnd) {
    $method = ''
    $done = [HomesKZ.Native]::PressWithin($Hwnd, $script:ActionWaitMs, [ref]$method)
    return [pscustomobject]@{ Method = $method; Completed = $done }
}

# Presses the one visible button whose text is exactly $Name.
function Invoke-HkzButton($Window, [string]$Name) {
    $m = @(Get-HkzChild $Window.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq $Name })
    if ($m.Count -eq 0) { throw (New-HkzError "no visible button '$Name' in '$($Window.Title)'") }
    if ($m.Count -gt 1) { throw (New-HkzError "ambiguous: $($m.Count) visible buttons '$Name' in '$($Window.Title)'") }
    if (-not $m[0].Enabled) { throw (New-HkzError "button '$Name' is disabled") }
    return (Invoke-HkzPress $m[0].Hwnd)
}

# Presses a button without text: the one of width $Width in the panel of size
# $PanelWidth x $PanelHeight, at offset $Offset (x, y) in the panel if given.
function Invoke-HkzButtonAt($Window, [int]$PanelWidth, [int]$PanelHeight, [int]$Width, [int[]]$Offset) {
    $kids = @(Get-HkzChild $Window.Hwnd)
    $panels = @($kids | Where-Object { $_.Visible -and $_.Rect[2] -eq $PanelWidth -and $_.Rect[3] -eq $PanelHeight })
    if ($panels.Count -ne 1) { throw (New-HkzError "expected 1 panel ${PanelWidth}x${PanelHeight}, found $($panels.Count)") }
    $pr = $panels[0].Rect
    $m = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Parent -eq $panels[0].Hwnd -and $_.Rect[2] -eq $Width })
    if ($Offset) { $m = @($m | Where-Object { ($_.Rect[0] - $pr[0]) -eq $Offset[0] -and ($_.Rect[1] - $pr[1]) -eq $Offset[1] }) }
    if ($m.Count -ne 1) {
        $at = ($m | ForEach-Object { '{0},{1}' -f ($_.Rect[0] - $pr[0]), ($_.Rect[1] - $pr[1]) }) -join ' '
        throw (New-HkzError "expected 1 button of width $Width in the panel, found $($m.Count) (offsets: $at)")
    }
    return (Invoke-HkzPress $m[0].Hwnd)
}

# Chooses a menu item by its path, such as 'ファイル(F)', 'IFCファイル読込'.
# Returns whether the command finished within the wait.
function Invoke-HkzMenu($Window, [string[]]$Path) {
    $AE = [System.Windows.Automation.AutomationElement]
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuBar)
    $cur = $AE::FromHandle($Window.Hwnd).FindFirst('Children', $cond)
    if (-not $cur) { throw (New-HkzError "no menu bar in '$($Window.Title)'") }
    $opened = @()
    try {
        for ($i = 0; $i -lt $Path.Count; $i++) {
            $found = $null
            $c = $walker.GetFirstChild($cur)
            while ($c) { if ($c.Current.Name -ceq $Path[$i]) { $found = $c; break }; $c = $walker.GetNextSibling($c) }
            if (-not $found) { throw (New-HkzError "menu item '$($Path[$i])' not found") }
            if (-not $found.Current.IsEnabled) { throw (New-HkzError "menu item '$($Path[$i])' is disabled") }
            if ($i -lt $Path.Count - 1) {
                $e = $found.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
                $e.Expand(); $opened += $e
                Start-Sleep -Milliseconds 500
                $cur = $found
            } else {
                $p = $found.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
                $opened = @()   # the command closes the menus
                return [HomesKZ.Native]::InvokeWithin($p, $script:ActionWaitMs)
            }
        }
    } finally {
        foreach ($o in $opened) { try { $o.Collapse() } catch { Write-Verbose $_ } }
    }
}

# The one visible label whose text is exactly $Text.
function Get-HkzLabel($Window, [string]$Text) {
    $labels = @(Get-HkzChild $Window.Hwnd | Where-Object { (Test-HkzLabel $_) -and $_.Text -ceq $Text })
    if ($labels.Count -eq 0) { throw (New-HkzError "no visible label '$Text' in '$($Window.Title)'") }
    if ($labels.Count -gt 1) { throw (New-HkzError "ambiguous: $($labels.Count) labels '$Text'") }
    return $labels[0].Hwnd
}

# Sets the text of the edit box next to the label $Label.
function Set-HkzFieldText($Window, [string]$Label, [string]$Text) {
    $target = [HomesKZ.Native]::FieldNear((Get-HkzLabel $Window $Label), $false)
    if ($target -eq [IntPtr]::Zero) { throw (New-HkzError "no edit box next to the label '$Label'") }
    if (-not [HomesKZ.Native]::IsWindowEnabled($target)) { throw (New-HkzError "the edit box next to '$Label' is disabled") }
    [HomesKZ.Native]::SetText($target, $Text)
    $now = [HomesKZ.Native]::Text($target)
    if ($now -cne $Text) { throw (New-HkzError "the edit box next to '$Label' shows '$now', not '$Text'") }
}

# Chooses the item $Item of the combo box next to the label $Label.
# Returns whether the selection finished within the wait.
function Select-HkzFieldItem($Window, [string]$Label, [string]$Item) {
    $target = [HomesKZ.Native]::FieldNear((Get-HkzLabel $Window $Label), $true)
    if ($target -eq [IntPtr]::Zero) { throw (New-HkzError "no combo box next to the label '$Label'") }
    if (-not [HomesKZ.Native]::IsWindowEnabled($target)) { throw (New-HkzError "the combo box next to '$Label' is disabled") }
    $items = @([HomesKZ.Native]::ComboItems($target))
    $idx = [array]::IndexOf($items, $Item)
    if ($idx -lt 0) { throw (New-HkzError "item '$Item' not found next to '$Label'; items: $($items -join ', ')") }
    $done = [HomesKZ.Native]::ComboSelectWithin($target, $idx, $script:ActionWaitMs)
    $cur = [HomesKZ.Native]::ComboCur($target)
    if ($cur -ne $idx) { throw (New-HkzError "item '$Item' (index $idx) was not selected; current is $cur") }
    return $done
}

# Switches the tab control of a window to the tab headed $Name.
function Select-HkzTab($Window, [string]$Name) {
    $tabs = @(Get-HkzChild $Window.Hwnd | Where-Object { $_.Visible -and $_.Class -like '*SysTabControl32*' })
    if ($tabs.Count -eq 0) { throw (New-HkzError "no tabs in '$($Window.Title)'") }
    $tab = $tabs[0].Hwnd
    $labels = [HomesKZ.Native]::TabLabels($tab)
    $idx = [array]::IndexOf($labels, $Name)
    if ($idx -lt 0) { throw (New-HkzError "tab '$Name' not found; tabs: $($labels -join ', ')") }
    [HomesKZ.Native]::TabFocus($tab, $idx)
    Start-Sleep -Milliseconds 700
    if ([HomesKZ.Native]::TabCur($tab) -ne $idx) {
        [HomesKZ.Native]::TabSelNotify($tab, $idx)
        Start-Sleep -Milliseconds 700
    }
    $cur = [HomesKZ.Native]::TabCur($tab)
    if ($cur -ne $idx) { throw (New-HkzError "tab '$Name' (index $idx) was not selected; current is $cur") }
}

function New-HkzNotImplemented([string]$Command) {
    return (New-Object System.NotImplementedException "$Command is not implemented yet: the steps are not confirmed on HomesKZ2 (docs/roadmap.md).")
}

# ================================================================ commands

<#
.SYNOPSIS
Starts HomesKZ2 with a project file (.HK5) and waits until the project is open.

.DESCRIPTION
Starts HomesKZ2.exe with the file, presses ［起動］ on the start screen
(「ようこそ」) and closes the message 「データを開きました。」. Returns the
process id, the path and the title of the main window.

.PARAMETER Path
The absolute path of the .HK5 file.

.PARAMETER Exe
HomesKZ2.exe. Default: $env:HKZ_EXE, or C:\HomesKZ\HomesKZ2.exe.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Open-HkzProject {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,
        [string]$Exe,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    if (-not $Exe) { $Exe = if ($env:HKZ_EXE) { $env:HKZ_EXE } else { $script:DefaultExe } }
    # HomesKZ2 fails on an argument with surrounding white space.
    if ($Path -cne $Path.Trim()) { throw (New-Object System.ArgumentException 'Path must not start or end with white space.') }
    if (-not [System.IO.Path]::IsPathRooted($Path)) { throw (New-Object System.ArgumentException 'Path must be absolute.') }
    if ([System.IO.Path]::GetExtension($Path) -ine '.hk5') { throw (New-Object System.ArgumentException 'Path must be a .HK5 file.') }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (New-Object System.ArgumentException "No such file: $Path") }
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw (New-HkzError "HomesKZ2.exe not found: $Exe") }

    $p = [System.Diagnostics.Process]::Start((New-HkzStartInfo $Exe $Path))
    Write-Verbose "started HomesKZ2 (process $($p.Id))"

    # The start screen: ［起動］ is an image button without text (docs/tools.md).
    $welcome = Wait-HkzWindow -Title 'ようこそ' -ProcessId $p.Id -TimeoutSeconds $TimeoutSeconds
    $null = Invoke-HkzButtonAt $welcome -PanelWidth 974 -PanelHeight 83 -Width 190
    Write-Verbose 'pressed ［起動］'

    $done = Wait-HkzWindow -Label 'データを開きました。' -ProcessId $p.Id -TimeoutSeconds $TimeoutSeconds
    $null = Invoke-HkzButton $done 'OK'
    Write-Verbose 'closed 「データを開きました。」'

    $main = @(Get-HkzTopWindow -ProcessId $p.Id | Where-Object { $_.Hwnd -ne $done.Hwnd })
    [pscustomobject]@{
        ProcessId = $p.Id
        Path      = $Path
        Title     = if ($main.Count -gt 0) { $main[0].Title } else { $null }
    }
}

<#
.SYNOPSIS
TODO: reads an IFC2x3 file into the open project with 「IFCファイル読込」.

.DESCRIPTION
Not implemented yet: the IFC entity table of 「IFC読込設定」 cannot be operated
so far (docs/roadmap.md). Always throws NotImplementedException.
#>
function Import-HkzIfc {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true, Position = 0)][string]$Path)
    throw (New-HkzNotImplemented 'Import-HkzIfc')
}

<#
.SYNOPSIS
TODO: runs the structural calculation of the open project.

.DESCRIPTION
Not implemented yet (docs/roadmap.md). Always throws NotImplementedException.
#>
function Invoke-HkzCalc {
    [CmdletBinding()]
    param()
    throw (New-HkzNotImplemented 'Invoke-HkzCalc')
}

<#
.SYNOPSIS
TODO: writes the calculation report (帳票) of the open project as PDF.

.DESCRIPTION
Not implemented yet (docs/roadmap.md). Always throws NotImplementedException.
#>
function Export-HkzReport {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true, Position = 0)][string]$Path)
    throw (New-HkzNotImplemented 'Export-HkzReport')
}

Export-ModuleMember -Function Open-HkzProject, Import-HkzIfc, Invoke-HkzCalc, Export-HkzReport
