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
# Before UI Automation is used: the sizes and places are those of 100 % at every
# scaling of the display (#6). Too late if this PowerShell used it before.
if (-not [HomesKZ.Native]::KeepDpiUnaware() -and [HomesKZ.Native]::SystemDpi() -ne 96) {
    Write-Warning 'the display is not at 100 %, and this PowerShell is DPI-aware already: the commands will not find the buttons of HomesKZ2. Start a new PowerShell and import HomesKZ first'
}

# How long a press, a menu command or a selection is waited for. One that opens
# a modal dialog does not return until the dialog closes; it is left running in
# HomesKZ2 and reported as not completed.
$script:ActionWaitMs = 2000
# How long to look again for a button or panel of a window that was just shown.
$script:FindWaitMs = 5000
$script:DefaultExe = 'C:\HomesKZ\HomesKZ2.exe'
$script:CellCopied = $false   # a cell was copied through the clipboard (Read-HkzGridCell)
$script:CellForeign = $false  # another app copied while the cells were read
$script:CellSeq = 0           # the clipboard's number when this module last touched it
$script:CellPid = 0           # the process of HomesKZ2 whose cells are copied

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

# Whether the window $Hwnd is a dialog box of Windows (class #32770), such as
# a message box.
function Test-HkzDialogClass([IntPtr]$Hwnd) { return ([HomesKZ.Native]::Cls($Hwnd) -ceq '#32770') }

# The main window of HomesKZ2 (title 「ホームズ君「構造EX」 Ver…」), of process
# $ProcessId if given. Throws if there is none or, without $ProcessId, more than one.
# Why this PowerShell cannot show HomesKZ2 to operate it, or $null: HomesKZ2
# needs the desktop of a signed-in user. Started by a scheduled task that runs
# whether the user is signed in or not (session 0, not interactive), it exits
# at once (Ver.5.20, docs/survey-results.md 32). The values are those of this
# process unless given (for the tests).
function Test-HkzDesktop([object]$Interactive = $null, [object]$Session = $null) {
    if ($null -eq $Interactive) { $Interactive = [Environment]::UserInteractive }
    if ($null -eq $Session) { $Session = [System.Diagnostics.Process]::GetCurrentProcess().SessionId }
    if (-not $Interactive) { return 'this PowerShell is not interactive (a service, or a scheduled task that runs whether the user is signed in or not)' }
    if ([int]$Session -eq 0) { return 'this PowerShell runs in session 0 (of the services), which has no desktop' }
    return $null
}

function Get-HkzMainWindow([int]$ProcessId) {
    # Not a message box (#32770) with the same title (Ver.5.20: 「壁量計算や柱の
    # 小径判定のための条件が未設定です。…」 is titled 「ホームズ君「構造EX」 Ver5.20」).
    $find = { @(Get-HkzTopWindow -ProcessId $ProcessId | Where-Object { $_.Title.StartsWith('ホームズ君「構造EX」 Ver', [StringComparison]::Ordinal) -and -not (Test-HkzDialogClass $_.Hwnd) }) }
    $m = @(& $find)
    # HomesKZ2 makes its main window anew on some changes of screen: for a moment
    # one process has two (docs/survey-results.md 44). Counted again, up to 5 s;
    # those of two processes stay and are an error.
    for ($i = 0; $i -lt 20 -and $m.Count -gt 1 -and @($m | ForEach-Object ProcessId | Sort-Object -Unique).Count -eq 1; $i++) {
        Start-Sleep -Milliseconds 250
        $m = @(& $find)
    }
    if ($m.Count -eq 0) {
        $why = Test-HkzDesktop
        $more = if ($why) { "; $why, so it cannot see the windows of HomesKZ2: run it on the desktop of the signed-in user" } else { '' }
        throw (New-HkzError "HomesKZ2 is not running (no main window); open a project first (Open-HkzProject)$more")
    }
    if ($m.Count -gt 1) { throw (New-HkzError "$($m.Count) HomesKZ2 main windows; give -ProcessId") }
    return $m[0]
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

# Whether the text $Text of a message contains $Key, white space ignored on
# both (HomesKZ2 breaks lines of a message anywhere, such as 「…必要壁量の
# 1/2を下回っています。」 of Ver.5.20).
function Test-HkzTextHas([string]$Text, [string]$Key) { return ($Text -replace '\s', '').Contains(($Key -replace '\s', '')) }

# Waits until a HomesKZ2 window appears whose title contains $Title and, if
# given, that shows a label starting with $Label (a message box puts its whole
# message in one label). Returns the window; throws after the timeout, naming
# the windows shown then. A message box of HomesKZ2 (Get-HkzMessage) that is
# not one of $Answer or $Decline and stays for 2 s is closed (Close-HkzMessage)
# and thrown at once (#12), unless -AllowMessage: left open, it blocks the
# window waited for until the time is up, and the next command's press can
# make HomesKZ2 fail (「既にモーダルに表示されているフォームは…」). A message
# closed with OK may let HomesKZ2 go on to the window waited for after all:
# with $Title, one that comes within 3 s is closed too (Close-HkzLateWindow),
# so that it is not left for the next command; -LeaveLate leaves it (the
# start screen, whose close box can end HomesKZ2).
function Wait-HkzWindow([string]$Title, [string]$Label, [int]$ProcessId, [int]$TimeoutSeconds = 60, [string[]]$StopOn = @(), [hashtable]$Answer = @{}, [hashtable]$Decline = @{}, [switch]$AllowMessage, [switch]$LeaveLate) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $seen = @{}   # message window -> turns seen in a row (unless -AllowMessage)
    # The texts answered by $Answer, one per window, for the caller.
    $script:WaitAnswered = @()
    $answeredBy = @{}
    do {
        # A window of HomesKZ2 with a label that contains one of $StopOn: throw
        # with its text at once, leaving it for the user to answer. Looked at
        # before the window waited for: that can be there behind it (「ようこそ」
        # behind the question of restoring, Ver.5.20).
        if ($StopOn.Count -gt 0) {
            foreach ($w in @(Get-HkzTopWindow -ProcessId $ProcessId)) {
                $text = (@(Get-HkzChild $w.Hwnd | Where-Object { Test-HkzLabel $_ } | ForEach-Object Text) -join ' ') -replace '\s+', ' '
                foreach ($t in $StopOn) {
                    if (Test-HkzTextHas $text $t) { throw (New-HkzError "HomesKZ2 asks '$($text.Trim())' ('$($w.Title)'); answer it on the screen, then run the command again") }
                }
            }
        }
        foreach ($w in @(Get-HkzTopWindow -Title $Title -ProcessId $ProcessId)) {
            if (-not $Label) { return $w }
            if (@(Get-HkzChild $w.Hwnd | Where-Object { (Test-HkzLabel $_) -and $_.Text.StartsWith($Label, [StringComparison]::Ordinal) }).Count -gt 0) { return $w }
        }
        # A message whose labels contain a key of $Answer: press the button
        # given for it, and go on waiting. One of $Decline: press its button
        # (one that stops the work), then throw with its text. Only a window
        # that has that button enabled (not the main window, nor one that is
        # closing); a press that fails is tried again on the next turn.
        if ($Answer.Count -gt 0 -or $Decline.Count -gt 0) {
            foreach ($w in @(Get-HkzTopWindow -ProcessId $ProcessId)) {
                $kids = @(Get-HkzChild $w.Hwnd)
                $text = (@($kids | Where-Object { Test-HkzLabel $_ } | ForEach-Object Text) -join ' ') -replace '\s+', ' '
                $buttons = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
                foreach ($t in $Answer.Keys) {
                    if ((Test-HkzTextHas $text $t) -and $buttons -ccontains $Answer[$t]) {
                        Write-Verbose "$($text.Trim()) -> $($Answer[$t])"
                        try {
                            $null = Invoke-HkzButton $w $Answer[$t]
                            if (-not $answeredBy.ContainsKey([string]$w.Hwnd)) { $answeredBy[[string]$w.Hwnd] = $true; $script:WaitAnswered += $text.Trim() }
                        } catch { Write-Verbose "could not answer: $_" }
                        break
                    }
                }
                foreach ($t in $Decline.Keys) {
                    if ((Test-HkzTextHas $text $t) -and $buttons -ccontains $Decline[$t]) {
                        Write-Verbose "$($text.Trim()) -> $($Decline[$t])"
                        $pressed = $true
                        try { $null = Invoke-HkzButton $w $Decline[$t] } catch { Write-Verbose "could not answer: $_"; $pressed = $false }
                        if ($pressed) { throw (New-HkzError "HomesKZ2 asked '$($text.Trim())' ('$($w.Title)'); answered $($Decline[$t])") }
                    }
                }
            }
        }
        if (-not $AllowMessage) {
            $now = @{}
            foreach ($m in @(Get-HkzMessage $ProcessId)) {
                $flat = $m.Text -replace '\s+', ' '
                $buttons = @(Get-HkzChild $m.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
                # Not one that can be closed (a notice without buttons, such as one
                # of progress), nor one with ［キャンセル］ alone (a box of progress
                # that stops HomesKZ2's work: not a question, left to the time).
                if (@($buttons | Where-Object { @('OK', 'いいえ(&N)', 'いいえ') -ccontains $_ }).Count -eq 0) { continue }
                # One that the loop above answers (its button is there).
                $all = $Answer.Clone(); foreach ($k in $Decline.Keys) { $all[$k] = $Decline[$k] }
                if (@($all.Keys | Where-Object { (Test-HkzTextHas $flat $_) -and $buttons -ccontains $all[$_] }).Count -gt 0) { continue }
                $key = [string]$m.Hwnd
                $now[$key] = 1 + $(if ($seen.ContainsKey($key)) { $seen[$key] } else { 0 })
                if ($now[$key] -ge 4) {   # 4 turns of 0.5 s: its text is whole
                    Close-HkzMessage $m
                    # Close-HkzMessage presses OK only without キャンセル: only then
                    # may HomesKZ2 go on to the window waited for.
                    $byOk = ($buttons -ccontains 'OK') -and -not ($buttons -ccontains 'キャンセル')
                    if ($byOk -and $Title -and -not $LeaveLate) { Close-HkzLateWindow $Title $ProcessId }
                    throw (New-HkzError "HomesKZ2 says: $($m.Text)")
                }
            }
            $seen = $now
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

# Closes a window whose title contains $Title that comes within 3 s, after
# Wait-HkzWindow closed a message that blocked it with OK: with its own
# ［キャンセル］ when it has one, else as its close box does (WM_CLOSE). Best
# effort: never throws, so that the caller throws the message's text.
function Close-HkzLateWindow([string]$Title, [int]$ProcessId) {
    $deadline = [DateTime]::UtcNow.AddSeconds(3)
    do {
        $late = @(Get-HkzTopWindow -Title $Title -ProcessId $ProcessId)
        if ($late.Count -gt 0) {
            foreach ($w in $late) {
                Write-Verbose "closing '$($w.Title)', which came after the message"
                try {
                    $cancel = @(Get-HkzChild $w.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -ceq 'キャンセル' })
                    if ($cancel.Count -gt 0) { $null = Invoke-HkzButton $w 'キャンセル' } else { Close-HkzWindow $w }
                } catch { Write-Verbose "could not close '$($w.Title)': $_" }
            }
            return
        }
        Start-Sleep -Milliseconds 500
    } while ([DateTime]::UtcNow -lt $deadline)
}

# What a window shows: its labels, buttons and status bar.
function Read-HkzWindow($Window) {
    $kids = @(Get-HkzChild $Window.Hwnd)
    # $null when UI Automation did not answer in time (the window is busy).
    $status = [HomesKZ.Native]::StatusTexts($Window.Hwnd, 3000)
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

# Runs $Find until it returns without an error, for up to $script:FindWaitMs: a
# window can be shown before its buttons and panels are made. Throws its last error.
function Find-HkzRetry([scriptblock]$Find) {
    $deadline = [DateTime]::UtcNow.AddMilliseconds($script:FindWaitMs)
    while ($true) {
        try { return (& $Find) }
        catch { if ([DateTime]::UtcNow -gt $deadline) { throw } }
        Start-Sleep -Milliseconds 250
    }
}

# Presses the one visible button whose text is exactly $Name.
function Invoke-HkzButton($Window, [string]$Name) {
    # No window would list the buttons of every top-level window (EnumChildWindows of NULL).
    if (-not $Window -or $Window.Hwnd -eq [IntPtr]::Zero) { throw (New-HkzError "no window to press '$Name' in") }
    $hwnd = Find-HkzRetry {
        $m = @(Get-HkzChild $Window.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq $Name })
        if ($m.Count -eq 0) { throw (New-HkzError "no visible button '$Name' in '$($Window.Title)'") }
        # A push button and a radio button of the same text (「判定」 of the
        # screens of 住宅性能表示 壁量計算 and 床倍率, Ver.5.20): the push button
        # (MSAA role 43, ROLE_SYSTEM_PUSHBUTTON).
        if ($m.Count -gt 1) { $m = @($m | Where-Object { [HomesKZ.Native]::AccRole($_.Hwnd) -eq 43 }) }
        if ($m.Count -ne 1) { throw (New-HkzError "ambiguous: more than one visible button '$Name' in '$($Window.Title)'") }
        if (-not $m[0].Enabled) { throw (New-HkzError "button '$Name' is disabled") }
        $m[0].Hwnd
    }
    return (Invoke-HkzPress $hwnd)
}

# Presses a button without text: the one of width $Width (and height $Height,
# if given) in the panel of size $PanelWidth x $PanelHeight, at offset $Offset
# (x, y) in the panel if given. Without a panel size, the buttons of any panel
# count and $Offset is taken from each button's own panel.
function Invoke-HkzButtonAt($Window, [int]$PanelWidth, [int]$PanelHeight, [int]$Width, [int]$Height, [int[]]$Offset) {
    $hwnd = Find-HkzRetry { Find-HkzButtonAt $Window $PanelWidth $PanelHeight $Width $Height $Offset }
    return (Invoke-HkzPress $hwnd)
}

function Find-HkzButtonAt($Window, [int]$PanelWidth, [int]$PanelHeight, [int]$Width, [int]$Height, [int[]]$Offset) {
    $kids = @(Get-HkzChild $Window.Hwnd)
    $m = @($kids | Where-Object { (Test-HkzButton $_) -and -not $_.Text -and $_.Rect[2] -eq $Width -and (-not $Height -or $_.Rect[3] -eq $Height) })
    if ($PanelWidth) {
        $panels = @($kids | Where-Object { $_.Visible -and $_.Rect[2] -eq $PanelWidth -and $_.Rect[3] -eq $PanelHeight })
        if ($panels.Count -ne 1) { throw (New-HkzError "expected 1 panel ${PanelWidth}x${PanelHeight}, found $($panels.Count)") }
        $m = @($m | Where-Object { $_.Parent -eq $panels[0].Hwnd })
    }
    $off = { param($b) $pr = [HomesKZ.Native]::Rect($b.Parent); @(($b.Rect[0] - $pr[0]), ($b.Rect[1] - $pr[1])) }
    if ($Offset) { $m = @($m | Where-Object { $o = & $off $_; $o[0] -eq $Offset[0] -and $o[1] -eq $Offset[1] }) }
    if ($m.Count -ne 1) {
        $at = ($m | ForEach-Object { (& $off $_) -join ',' }) -join ' '
        throw (New-HkzError "expected 1 button of width $Width, found $($m.Count) (offsets: $at)")
    }
    return $m[0].Hwnd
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
            # The items of a menu that was just opened can appear late: look again for up to 3 s.
            $found = $null
            $deadline = [DateTime]::UtcNow.AddSeconds(3)
            while ($true) {
                $c = $walker.GetFirstChild($cur)
                while ($c) { if ($c.Current.Name -ceq $Path[$i]) { $found = $c; break }; $c = $walker.GetNextSibling($c) }
                if ($found -or [DateTime]::UtcNow -gt $deadline) { break }
                Start-Sleep -Milliseconds 250
            }
            if (-not $found) { throw (New-HkzError "menu item '$($Path[$i])' not found") }
            if (-not $found.Current.IsEnabled) { throw (New-HkzError "menu item '$($Path[$i])' is disabled") }
            if ($i -lt $Path.Count - 1) {
                $e = $found.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
                $e.Expand(); $opened += $e
                Start-Sleep -Milliseconds 500
                $cur = $found
            } else {
                $p = $found.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
                $done = [HomesKZ.Native]::InvokeWithin($p, $script:ActionWaitMs)
                $opened = @()   # the command closed the menus
                return $done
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

# The list box of a drop-down list that is open in process $ProcessId, or $null.
function Get-HkzDropDownList([int]$ProcessId) {
    foreach ($h in [HomesKZ.Native]::TopWindows([uint32]$ProcessId)) {
        if ([HomesKZ.Native]::Text($h)) { continue }
        foreach ($c in [HomesKZ.Native]::Children($h)) {
            if ([HomesKZ.Native]::IsWindowVisible($c) -and [HomesKZ.Native]::Cls($c) -like '*LISTBOX*') { return $c }
        }
    }
    return $null
}

# In the self-drawn table of the group $Group (「エンティティごとの読込先設定」 of
# 「IFC読込設定」), chooses $Item in the last column of every row that offers it.
# The table exposes nothing to UI Automation or MSAA, so it is operated with
# messages posted to its own windows: a click on a cell of the last column
# (Native.PostClick) opens the cell's editor, an edit box, and usually its
# drop-down list (F4 on the edit box opens it otherwise). The list tells the
# values the row offers; the value is chosen as a user would (LB_SETCURSEL with
# LBN_SELCHANGE, then Enter; Native.ListSelect), else the list is closed with
# Esc. Clicking an item of the list, or Down on the edit box, shows the value
# but HomesKZ2 does not take it. The rows are found by going down the column:
# the editor shows where the clicked row is and how high it is.
#
# A table with more rows than it shows (one row per element, so 2 storeys or
# more) is scrolled with the mouse wheel (WM_MOUSEWHEEL posted to the table;
# WM_VSCROLL does nothing, docs/survey-results.md): first to the top, then down
# a few notches at a time, going over the rows shown after each turn. A notch
# moves 1 or 2 rows, so a turn moves fewer rows than are shown and no row is
# skipped; the rows seen twice are set again (no change). The end is where the
# rows shown stop changing for two turns (what they show is the same, none was
# changed, and the image of the table did not move: a long run of equal rows
# looks the same after a turn), or after $MaxRows notches (an upper
# bound of the number of rows, which the caller knows from the file). Returns
# the number of rows that show $Item: those shown at first, and those changed
# to it after scrolling (of rows that already showed it below the first view,
# at least those shown at once are counted).
#
# With $Unread, also chooses it in the rows that offer it and are 「読み込まない」
# (never a row that offers $Item), and adds the number of those rows to
# $Count.Unread: a row changed is no longer 「読み込まない」, so each counts once.
function Set-HkzTableChoice($Window, [string]$Group, [string]$Item, [int]$MaxRows = 0, [string]$Unread = '', [hashtable]$Count = @{}) {
    $ErrorActionPreference = 'Stop'
    $kids = @(Get-HkzChild $Window.Hwnd)
    $box = @($kids | Where-Object { $_.Visible -and $_.Text -ceq $Group })
    if ($box.Count -ne 1) { throw (New-HkzError "expected 1 group '$Group', found $($box.Count)") }
    $tables = @($kids | Where-Object { $_.Visible -and $_.Parent -eq $box[0].Hwnd -and $_.Class -like '*.Window.*' } |
            Sort-Object { $_.Rect[2] * $_.Rect[3] } -Descending)
    if ($tables.Count -eq 0) { throw (New-HkzError "no table in '$Group'") }
    $table = $tables[0]
    $bars = @($kids | Where-Object { $_.Visible -and $_.Parent -eq $table.Hwnd -and $_.Rect[2] -gt 0 -and $_.Rect[2] -lt 30 -and $_.Rect[3] -gt $table.Rect[3] / 2 })
    # A scroll bar is either a child window or drawn in the table's frame (WS_VSCROLL).
    $barWidth = if ($bars.Count -gt 0) { $bars[0].Rect[2] } else { [HomesKZ.Native]::FrameVScrollWidth($table.Hwnd) }
    $ctx = [pscustomobject]@{ Window = $Window; Group = $Group; Item = $Item; Unread = $Unread; Table = $table; BarWidth = $barWidth; X = $table.Rect[2] - $barWidth - 55 }   # X: inside the last column

    $first = Read-HkzTableRow $ctx
    $Count.Unread = $first.Unread
    if (-not $first.MayScroll) { return $first.Set }
    if ($MaxRows -le 0) { throw (New-HkzError "the table '$Group' has more rows than it shows; give the number of rows (MaxRows) to scroll it") }

    # Scroll: to the top, then down $step notches at a time.
    $wheel = {
        param([int]$Notches, [int]$Delta)
        Close-HkzTableList $ctx
        $r = [HomesKZ.Native]::Rect($table.Hwnd)
        for ($n = 0; $n -lt $Notches; $n++) { [HomesKZ.Native]::PostWheel($table.Hwnd, $Delta, $r[0] + [int]($r[2] / 2), $r[1] + [int]($r[3] / 2)) }
        Start-Sleep -Milliseconds (300 + 20 * $Notches)
    }
    & $wheel $MaxRows 120
    $step = [Math]::Max(1, [int][Math]::Floor(($first.Rows - 1) / 2))
    # Count each row once: those that showed the item at first, then those changed
    # to it (a row seen again already shows it).
    $set = $first.Set; $seen = $first.Set; $last = $null; $same = 0; $moved = 0; $shifted = $false
    while ($true) {
        $r = Read-HkzTableRow $ctx
        $set += $r.Changed
        $Count.Unread += $r.Unread
        $seen = [Math]::Max($seen, $r.Set)
        if ($null -ne $last -and $r.Print -ceq $last -and $r.Changed + $r.Unread -eq 0 -and -not $shifted) { $same++ } else { $same = 0 }
        $last = $r.Print
        if ($same -ge 2 -or $moved -ge $MaxRows) { break }
        Close-HkzTableList $ctx
        $before = Get-HkzStableImage $table.Hwnd
        & $wheel $step -120
        $after = Get-HkzStableImage $table.Hwnd
        # Left of the last column (117 px wide): the cell of the editor there
        # differs also when the table does not move (444 px at its end, survey 47).
        $diff = [HomesKZ.Native]::ImageDiffLeft($before, $after, [HomesKZ.Native]::ClientWidth($table.Hwnd), $ctx.X - 75)
        Write-Verbose "pixels changed by the turn (without the last column): $diff"
        # -1: an image could not be read; taken as moved (the turns end at $MaxRows).
        $shifted = $diff -lt 0 -or $diff -gt 20
        $moved += $step
    }
    Write-Verbose "scrolled $moved notches over '$Group'"
    # Rows below the first view that showed the item already are not among those changed.
    return [Math]::Max($set, $seen)
}

# Closes the drop-down list of a cell of a table, if one is open.
function Close-HkzTableList($Ctx) {
    $l = Get-HkzDropDownList $Ctx.Window.ProcessId
    if ($l) { [HomesKZ.Native]::PostKey($l, 0x1B); Start-Sleep -Milliseconds 300 }   # Esc
}

# Goes down the rows of Set-HkzTableChoice's table that are shown now. Returns
# Set (rows that show the item), Changed (rows changed to it), Unread (rows
# changed from 「読み込まない」 to $Ctx.Unread), Rows (rows found), Print (what the rows show,
# to tell whether a scroll moved them) and MayScroll (the rows reach the bottom
# of the table, so there may be more below).
function Read-HkzTableRow($Ctx) {
    $table = $Ctx.Table; $Group = $Ctx.Group; $Item = $Ctx.Item; $x = $Ctx.X
    $getEditor = { @(Get-HkzChild $table.Hwnd | Where-Object { $_.Visible -and $_.Class -like '*EDIT*' }) }
    $set = 0; $changed = 0; $unread = 0; $rows = 0; $print = @(); $y = 2; $lastTop = -1; $lastBottom = 0; $rowHeight = 0; $stepY = 4
    while ($y -lt $table.Rect[3] - 2) {
        if ($y -gt 2) { Close-HkzTableList $Ctx }
        [HomesKZ.Native]::PostClick($table.Hwnd, $x, $y)
        Start-Sleep -Milliseconds 300
        $editor = @(& $getEditor)
        if ($editor.Count -eq 0 -or $editor[0].Rect[1] -eq $lastTop) { $y += $stepY; continue }

        # A new row. The row height is the height of the editor's frame.
        $lastTop = $editor[0].Rect[1]
        $frame = [HomesKZ.Native]::Rect([HomesKZ.Native]::GetParent($editor[0].Hwnd))
        $rowHeight = $frame[3]
        $lastBottom = $frame[1] + $frame[3]
        $rows++
        # The editor must be in the last column, where the click was: else the
        # columns are not as expected (another version or layout) and nothing is changed.
        $clickX = $table.Rect[0] + $x
        $lastColumnRight = $table.Rect[0] + $table.Rect[2] - $Ctx.BarWidth
        if ($clickX -lt $frame[0] -or $clickX -gt $frame[0] + $frame[2] -or [Math]::Abs(($frame[0] + $frame[2]) - $lastColumnRight) -gt 30) {
            Close-HkzTableList $Ctx
            throw (New-HkzError ("the cell editor of '{0}' is at x {1}..{2}, not in the last column (to x {3}); the table is not laid out as expected" -f $Group, $frame[0], ($frame[0] + $frame[2]), $lastColumnRight))
        }
        $edit = $editor[0].Hwnd
        $list = $null
        for ($t = 0; $t -lt 2 -and -not $list; $t++) {
            if ($t -eq 1) { [HomesKZ.Native]::PostKey($edit, 0x73) }   # F4: open the list
            for ($w = 0; $w -lt 10 -and -not $list; $w++) { Start-Sleep -Milliseconds 100; $list = Get-HkzDropDownList $Ctx.Window.ProcessId }
        }
        if (-not $list) { throw (New-HkzError "the drop-down list of a row of '$Group' did not open") }
        $items = @([HomesKZ.Native]::ListItems($list))
        $value = [HomesKZ.Native]::Text($edit)
        $print += ('{0}|{1}' -f $value, ($items -join ','))
        $choice = $Item
        $to = [array]::IndexOf($items, $Item)
        if ($to -lt 0 -and $Ctx.Unread -and $value -ceq '読み込まない') { $choice = $Ctx.Unread; $to = [array]::IndexOf($items, $choice) }
        Write-Verbose ("row at {0}: '{1}' of {2}" -f $lastTop, $value, ($items -join '|'))
        if ($to -ge 0) {
            [HomesKZ.Native]::ListSelect($list, $to)
            Start-Sleep -Milliseconds 200
            [HomesKZ.Native]::PostKey($list, 0x0D)   # Enter
            $now = ''
            for ($w = 0; $w -lt 10 -and $now -cne $choice; $w++) { Start-Sleep -Milliseconds 100; $now = [HomesKZ.Native]::Text($edit) }
            if ($now -cne $choice) { throw (New-HkzError "a row of '$Group' did not take '$choice' (it shows '$now')") }
            if ($choice -cne $Item) { $unread++ }
        } else {
            Close-HkzTableList $Ctx
            $now = [HomesKZ.Native]::Text($edit)
            if ($now -cne $value) { throw (New-HkzError "a row of '$Group' changed from '$value' to '$now' while only looked at") }
        }
        if ([HomesKZ.Native]::Text($edit) -ceq $Item) { $set++; if ($value -cne $Item) { $changed++ } }
        # Go on from the middle of the next row.
        $y = ($lastTop - $table.Rect[1]) + $rowHeight + [int]($rowHeight / 2)
        $stepY = $rowHeight
    }
    Close-HkzTableList $Ctx
    # Rows that end near the bottom may go on below (whether the table scrolls
    # cannot be told for sure: its scroll bar is drawn by HomesKZ2). The last
    # rows shown can be headings of storeys, which have no editor: up to 7
    # (the storeys of a 3-storey building) are allowed for.
    [pscustomobject]@{
        Set       = $set
        Changed   = $changed
        Unread    = $unread
        Rows      = $rows
        Print     = ($print -join "`n")
        MayScroll = ($lastTop -ge 0 -and ($table.Rect[1] + $table.Rect[3]) - $lastBottom -lt 8 * $rowHeight)
    }
}

# The notices that HomesKZ2 shows again later, after they were closed with OK
# (Ver.5.16A: 「一括印刷を完了しました。」 of 梁せい計算書 comes again in later
# steps). Only Save-HkzPdf waits for one; Get-HkzMessage closes the others.
$script:RepeatedNotices = @('一括印刷を完了しました。')

# Notices (only OK) that Get-HkzMessage always closes and leaves out, matched
# without white space: on data of Ver.5.10x or older, right after 「データを開きました。」
# HomesKZ2 shows once that it now follows グレー本2025年版 and results can change
# (title 「ホームズ君「構造EX」」, Ver.5.20, #32). Open-HkzProject closes it; this
# is for data opened otherwise.
# Shown after 梁せい計算 when a beam depth entered by hand is under the computed one
# (only OK; broken into lines, so compared without white space. Ver.5.20, #32).
$script:ManualDepthNotice = '手入力した梁せいが算定で求めた梁せいに満たない梁があります。'

# On going to another plan after 梁せい計算, the plans whose computed depths changed (docs/survey-results.md 52).
$script:AutoDepthNotice = '以下の伏図の横架材で梁せい自動算定結果が変わりました。'

# While an IFC is read, and in 許容応力度計算: the wind areas cannot be computed, such
# as with a flat roof in the storey below it (docs/survey-results.md 52, #84).
$script:RoofAreaNotice = '見付面積の計算が行えませんでした'

$script:PassingNotices = @('構造EXVer.5.11より、『グレー本2025年版』に準拠しました。')

# The message boxes of HomesKZ2 shown now (title 「ホームズ君「構造EX」」 or
# 「ホームズ君」), with their whole text. A notice of $script:RepeatedNotices with
# the button OK only is closed and left out, so that a command does not take
# one left from an earlier command for its own message, unless -IncludeRepeated.
function Get-HkzMessage([int]$ProcessId, [switch]$IncludeRepeated) {
    $boxes = @(Get-HkzTopWindow -ProcessId $ProcessId | Where-Object {
            $_.Title -ceq 'ホームズ君「構造EX」' -or $_.Title -ceq 'ホームズ君' -or
            ($_.Title.StartsWith('ホームズ君「構造EX」 Ver', [StringComparison]::Ordinal) -and (Test-HkzDialogClass $_.Hwnd))
        })
    foreach ($w in $boxes) {
        $text = (@(Get-HkzChild $w.Hwnd | Where-Object { Test-HkzLabel $_ } | ForEach-Object Text) -join ' ').Trim()
        $flatText = $text -replace '\s', ''   # line breaks ignored
        $passing = @($script:PassingNotices | Where-Object { $flatText.Contains($_) }).Count -gt 0
        $manual = $flatText.StartsWith($script:ManualDepthNotice, [StringComparison]::Ordinal) -or $flatText.StartsWith($script:AutoDepthNotice, [StringComparison]::Ordinal)
        if ($manual) {
            $buttons = @(Get-HkzChild $w.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
            if ($buttons.Count -eq 1 -and $buttons[0] -ceq 'OK') {
                Write-Warning ($text -replace '\s+', ' ')
                try { $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $w.Hwnd; Title = $w.Title }) 'OK' } catch { Write-Verbose "could not close the notice: $_" }
                continue
            }
        }
        if ($passing -or (-not $IncludeRepeated -and @($script:RepeatedNotices | Where-Object { $text.StartsWith($_, [StringComparison]::Ordinal) }).Count -gt 0)) {
            $buttons = @(Get-HkzChild $w.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
            if ($buttons.Count -eq 1 -and $buttons[0] -ceq 'OK') {
                Write-Verbose "closing a notice left from before: $text"
                try { $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $w.Hwnd; Title = $w.Title }) 'OK' } catch { Write-Verbose "could not close the notice: $_" }
                continue
            }
        }
        [pscustomobject]@{ Hwnd = $w.Hwnd; Title = $w.Title; ProcessId = $w.ProcessId; Text = $text }
    }
}

# Closes a message of Get-HkzMessage with the button that changes the least:
# キャンセル, else OK, else いいえ(&N). Best effort: never throws, so that the
# caller can throw the message's own text.
# HomesKZ2 can show the same OK-only message again in a new window right after
# it was closed (Ver.5.16A: 「一括印刷を完了しました。」 of 梁せい計算書, also
# others). So after OK, a message with the same title and text that comes within
# $script:RepeatWaitMs is closed too (Close-HkzRepeatedMessage), so that the next
# command does not take it for its own message.
function Close-HkzMessage($Message) {
    $buttons = @(Get-HkzChild $Message.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
    # キャンセル before OK: on a question such as 「このまま帳票を出力してよろしいですか？」
    # (OK, キャンセル), OK would go on.
    foreach ($name in @('キャンセル', 'OK', 'いいえ(&N)', 'いいえ')) {
        if ($buttons -ccontains $name) {
            try { $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $Message.Hwnd; Title = $Message.Title }) $name } catch { Write-Verbose "could not close the message: $_"; return }
            # Callers also pass @{ Hwnd; Title } only (Set-StrictMode: no Text then).
            if ($name -ceq 'OK' -and $Message.PSObject.Properties['Text'] -and $Message.PSObject.Properties['ProcessId']) {
                Close-HkzRepeatedMessage $Message
            }
            return
        }
    }
    Write-Verbose "the message has none of OK, キャンセル, いいえ: $($buttons -join ', ')"
}

# How long to watch for the same message again after it was closed with OK.
$script:RepeatWaitMs = 3000
# The most repeats of one message that are closed: HomesKZ2 has not shown more than one.
$script:RepeatMax = 5

# Closes the messages with the same title and text as $Message (just closed with
# OK) that HomesKZ2 shows again within $script:RepeatWaitMs of the last close,
# with OK only. Best effort: never throws.
function Close-HkzRepeatedMessage($Message) {
    if (-not $Message.Text) { return }
    $closed = 0
    $deadline = [DateTime]::UtcNow.AddMilliseconds($script:RepeatWaitMs)
    while ([DateTime]::UtcNow -lt $deadline -and $closed -lt $script:RepeatMax) {
        Start-Sleep -Milliseconds 250
        $again = @(Get-HkzMessage $Message.ProcessId -IncludeRepeated | Where-Object { $_.Title -ceq $Message.Title -and $_.Text -ceq $Message.Text })
        if ($again.Count -eq 0) { continue }
        $buttons = @(Get-HkzChild $again[0].Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
        if (-not ($buttons -ccontains 'OK')) { Write-Verbose "the same message again, without OK: $($buttons -join ', ')"; return }
        try { $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $again[0].Hwnd; Title = $again[0].Title }) 'OK' } catch { Write-Verbose "could not close the repeated message: $_"; return }
        $closed++
        Write-Verbose "closed the same message again ($closed): $($Message.Text)"
        $deadline = [DateTime]::UtcNow.AddMilliseconds($script:RepeatWaitMs)
    }
}

# The starts of the notices of HomesKZ2 that only tell that an output is done
# (OK only). One left from an earlier command (Close-HkzRepeatedMessage did not
# wait long enough) is closed before a command starts (Clear-HkzStaleMessage).
$script:CompletionNotices = @('一括印刷を完了しました。', 'PDFファイルを出力しました。', 'IFCファイルの出力が完了しました。')

# Closes the completion notices ($script:CompletionNotices) that HomesKZ2 shows
# now with the button OK only, so that a command does not take them for an error
# of its own. Other messages are left: the command throws with their text.
function Clear-HkzStaleMessage([int]$ProcessId) {
    foreach ($m in @(Get-HkzMessage $ProcessId -IncludeRepeated)) {
        $notice = @($script:CompletionNotices | Where-Object { $m.Text.StartsWith($_, [StringComparison]::Ordinal) })
        if ($notice.Count -eq 0) { continue }
        $buttons = @(Get-HkzChild $m.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
        if ($buttons.Count -ne 1 -or $buttons[0] -cne 'OK') { continue }
        Write-Verbose "closing a notice left from before: $($m.Text)"
        Close-HkzMessage $m
    }
}

# Sets the file name of a common file dialog (open or save) to $Path: the edit
# box inside the file name combo box, typed with WM_CHAR. WM_SETTEXT shows the
# text, but the newer save dialog does not use it.
function Set-HkzFileName($Window, [string]$Path) {
    $Path = $Path.Replace('/', '\')   # the file dialogs do not take 「/」 (they stay open)
    $edits = @(Get-HkzChild $Window.Hwnd | Where-Object { $_.Visible -and $_.Class -ceq 'Edit' -and [HomesKZ.Native]::Cls($_.Parent) -like 'ComboBox*' })
    if ($edits.Count -eq 0) { throw (New-HkzError "no file name box in '$($Window.Title)'") }
    [HomesKZ.Native]::SetText($edits[0].Hwnd, '')
    [HomesKZ.Native]::SendChars($edits[0].Hwnd, $Path)
    $now = [HomesKZ.Native]::Text($edits[0].Hwnd)
    if ($now -cne $Path) { throw (New-HkzError "the file name box shows '$now', not '$Path'") }
}

# Shows the menu screen of the main window (the first screen after a project is
# opened): from an input screen with ［メニュー］. Returns the main window.
# 「基礎の構造計算について、入力不備または注意事項があります。表示しますか？」
# (Ver.5.20, entering 耐震等級 after 許容応力度計算, and leaving it): only whether
# to show them. Answers いいえ on message $Message, the text told; returns
# whether it was that question.
function Resolve-HkzFoundationQuestion($Message) {
    $flat = $Message.Text -replace '\s+', ''
    if (-not $flat.Contains('基礎の構造計算について、入力不備または注意事項があります。表示しますか')) { return $false }
    $no = @(Get-HkzChild $Message.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -in @('いいえ(&N)', 'いいえ') })
    if ($no.Count -eq 0) { return $false }
    Write-Warning "HomesKZ2 says: $($Message.Text) -> $($no[0].Text)"
    try { $null = Invoke-HkzPress $no[0].Hwnd } catch { Write-Verbose "could not answer: $_" }
    return $true
}

function Enter-HkzMenuScreen($Main, [int]$TimeoutSeconds) {
    Clear-HkzStaleMessage $Main.ProcessId
    $hasMenuButton = { param($w) @(Get-HkzChild $w.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq 'メニュー' }).Count -gt 0 }
    if (-not (& $hasMenuButton $Main)) { return $Main }
    $null = Invoke-HkzButton $Main 'メニュー'
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 500
        foreach ($m in @(Get-HkzMessage $Main.ProcessId)) { $null = Resolve-HkzFoundationQuestion $m }   # leaving 耐震等級
        $main = Get-HkzMainWindow $Main.ProcessId
        if (-not (& $hasMenuButton $main)) { return $main }
    }
    throw (New-HkzError "the menu screen did not open within $TimeoutSeconds s")
}

# The calculations of Invoke-HkzCalc and Export-HkzReport (Ver.5.16A, 100 %;
# docs/screens.md): the screen and how to show it (a text button of the input
# screens, else an image button of the menu screen: width, height, offset in its
# panel), the buttons that tell the screen (Has: buttons whose text starts so,
# HasNot: buttons that are not there), the radio button to choose on it (by the
# start of its text: 「判定方法」 of 壁の配置, 「検討方法」 of 柱の小径), and the
# window of the judgement that ［判定］ opens.
# Messages HomesKZ2 may show before 「印刷選択」, and the button that goes on printing
# (the keys are parts of their text, white space ignored: Test-HkzTextHas).
$script:ReportNotices = @{
    '設計者情報が未設定です。' = 'いいえ(&N)'
    '認定番号は表記されません。' = 'OK'
    # 「いずれかの階・方向で耐力壁の壁量が必要壁量の1/2を下回っています。…」 (OK only):
    # 壁量 NG data, before 「印刷選択」 and with the save dialog of the permit
    # reports (Ver.5.20, docs/survey-results.md 27). The report shows the NG.
    '必要壁量の1/2を下回っています' = 'OK'
}
# The same notice with the judgement table of 壁量計算 (Invoke-HkzCalc).
$script:WallNotice = '必要壁量の1/2を下回っています'

# If the message $Message (of Get-HkzMessage) contains a key of $Answer (white
# space ignored, Test-HkzTextHas) and has its button, presses it and returns
# the text; else $null.
function Resolve-HkzNotice($Message, [hashtable]$Answer) {
    $flat = $Message.Text -replace '\s+', ' '
    $buttons = @(Get-HkzChild $Message.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
    foreach ($k in $Answer.Keys) {
        if ((Test-HkzTextHas $flat $k) -and $buttons -ccontains $Answer[$k]) {
            Write-Verbose "$($Message.Text) -> $($Answer[$k])"
            try { $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $Message.Hwnd; Title = $Message.Title }) $Answer[$k] }
            catch { Write-Verbose "could not answer: $_"; return $null }
            return $Message.Text
        }
    }
    return $null
}

# Answers the messages of $Answer (Resolve-HkzNotice) that come within $Ms ms
# (counted again after each one). Other messages are left as they are. Returns
# the texts of those answered.
function Close-HkzNotice([int]$ProcId, [hashtable]$Answer, [int]$Ms) {
    $texts = @()
    $until = [DateTime]::UtcNow.AddMilliseconds($Ms)
    $answered = @{}   # window -> when it was answered (one being closed is still listed)
    $count = @{}      # window -> times answered (one that stays after 3 is thrown)
    while ([DateTime]::UtcNow -lt $until) {
        foreach ($m in @(Get-HkzMessage $ProcId)) {
            if ($answered.ContainsKey($m.Hwnd) -and ([DateTime]::UtcNow - $answered[$m.Hwnd]).TotalSeconds -lt 2) { continue }
            $t = Resolve-HkzNotice $m $Answer
            if ($null -eq $t) { continue }
            $count[$m.Hwnd] = 1 + $(if ($count.ContainsKey($m.Hwnd)) { $count[$m.Hwnd] } else { 0 })
            if ($count[$m.Hwnd] -gt 3) { throw (New-HkzError "a notice of HomesKZ2 does not close: $t") }
            if ($count[$m.Hwnd] -eq 1) { $texts += $t }
            $answered[$m.Hwnd] = [DateTime]::UtcNow
            $until = [DateTime]::UtcNow.AddMilliseconds($Ms)
        }
        Start-Sleep -Milliseconds 250
    }
    return $texts
}
# The question of Export-HkzPermitReport when an input is not set (part of its text).
$script:UnsetNotice = 'このまま帳票を出力してよろしいですか'

$script:Calculations = @{
    '壁量計算' = @{ Name = '建築基準法 壁量計算'; Tab = '建築基準法'; Button = '壁量'; Image = @(110, 55, 14, 198); Has = @('判定'); HasNot = @('四分割法', '① 座屈の検定式', '柱出隅設定', '耐震等級チェック'); Radio = $null; Table = '判定表' }
    '偏心率'   = @{ Name = '建築基準法 偏心率'; Tab = '建築基準法'; Button = '配置'; Image = @(110, 55, 14, 253); Has = @('判定', '四分割法'); HasNot = @(); Radio = '偏心率'; Table = '壁の配置判定表' }
    # 「判定方法」 ［四分割法］ / ［両方］ of the same screen (Ver.5.20, docs/survey-results.md 27).
    '四分割法' = @{ Name = '建築基準法 四分割法'; Tab = '建築基準法'; Button = '配置'; Image = @(110, 55, 14, 253); Has = @('判定', '四分割法'); HasNot = @(); Radio = '四分割法'; Table = '壁の配置判定表' }
    '偏心率・四分割法' = @{ Name = '建築基準法 偏心率・四分割法'; Tab = '建築基準法'; Button = '配置'; Image = @(110, 55, 14, 253); Has = @('判定', '四分割法'); HasNot = @(); Radio = '両方'; Table = '壁の配置判定表' }
    '柱小径'   = @{ Name = '建築基準法 柱の小径（柱の負担面積）'; Tab = '建築基準法'; Button = '柱の小径'; Image = @(110, 55, 14, 362); Has = @('判定', '① 座屈の検定式'); HasNot = @(); Radio = '③ 柱の負担面積'; Table = '柱の小径判定表' }
    # 柱頭柱脚 (N値計算): ［柱頭柱脚］ of the tab 「建築基準法」; its image button
    # on the menu screen is not known, so it is reached from the screen of
    # 壁量計算 (Via), which shows that tab (Ver.5.20, docs/survey-results.md 29).
    '接合部'   = @{ Name = '建築基準法 接合部（N値計算）'; Tab = '建築基準法'; Button = '柱頭柱脚'; Image = $null; Via = '壁量計算'; Has = @('判定', '柱出隅設定'); HasNot = @(); Radio = $null; Table = '接合部判定表' }
    # 住宅性能表示 耐震等級: ［耐震等級］ of the tab 「住宅性能表示」, or the image
    # button 111 x 55 at 154,537. ［耐震等級チェック］ opens 「耐震等級チェック」;
    # the report is ［耐震等級　耐風等級 計算書］ (docs/survey-results.md 29).
    '耐震等級' = @{ Name = '住宅性能表示 耐震等級'; Tab = '住宅性能表示'; Button = '耐震等級'; Image = @(111, 55, 154, 537); Has = @('耐震等級チェック'); HasNot = @(); Radio = $null; Table = '耐震等級チェック'; Judge = '耐震等級チェック'; Print = '耐震等級　耐風等級 計算書' }
}

# 住宅性能表示 ①壁量計算 ②壁の配置 ③床倍率 ④接合部: the text buttons ［壁量］
# ［配置］［床倍率］［接合部］ of the tab 「住宅性能表示」, or the image buttons
# 110 x 49 of the menu screen (Ver.5.20, docs/survey-results.md 29 and 37). 壁の
# 配置 and 接合部 have the status bar and buttons of 建築基準法 (接合部 also
# ［接合部仕様設定］), so the screens are told by the tab chosen (Tab). ⑤横架材
# and ⑥基礎 have no screen of their own (they go to 伏図).
$script:Calculations['性能表示壁量計算'] = @{ Name = '住宅性能表示 壁量計算'; Tab = '住宅性能表示'; Button = '壁量'; Image = @(110, 49, 155, 199); Has = @('判定', '地震被害想定'); HasNot = @(); Radio = $null; Table = '性能表示 壁量計算' }
$script:Calculations['性能表示偏心率'] = @{ Name = '住宅性能表示 偏心率'; Tab = '住宅性能表示'; Button = '配置'; Image = @(110, 49, 155, 257); Has = @('判定', '四分割法'); HasNot = @(); Radio = '偏心率'; Table = '壁の配置判定表' }
$script:Calculations['性能表示四分割法'] = @{ Name = '住宅性能表示 四分割法'; Tab = '住宅性能表示'; Button = '配置'; Image = @(110, 49, 155, 257); Has = @('判定', '四分割法'); HasNot = @(); Radio = '四分割法'; Table = '壁の配置判定表' }
$script:Calculations['性能表示偏心率・四分割法'] = @{ Name = '住宅性能表示 偏心率・四分割法'; Tab = '住宅性能表示'; Button = '配置'; Image = @(110, 49, 155, 257); Has = @('判定', '四分割法'); HasNot = @(); Radio = '両方'; Table = '壁の配置判定表' }
$script:Calculations['床倍率'] = @{ Name = '住宅性能表示 床倍率'; Tab = '住宅性能表示'; Button = '床倍率'; Image = @(110, 49, 155, 313); Has = @('判定', '床倍率アドバイス'); HasNot = @(); Radio = $null; Table = '床倍率判定表' }
$script:Calculations['性能表示接合部'] = @{ Name = '住宅性能表示 接合部'; Tab = '住宅性能表示'; Button = '接合部'; Image = @(110, 49, 155, 369); Has = @('判定', '接合部仕様設定'); HasNot = @(); Radio = $null; Table = '接合部判定表' }

# The label of the tab chosen in the tabs of the input screens of the main
# window $W (「建築基準法」「住宅性能表示」「伏図」…), or $null (the menu screen,
# or no such tabs).
function Get-HkzMainTab($W) {
    foreach ($t in @(Get-HkzChild $W.Hwnd | Where-Object { $_.Visible -and $_.Class -like '*SysTabControl32*' })) {
        # Not readable while the screen is rebuilt (the tabs are destroyed) or
        # while HomesKZ2 is busy (2 s at most): $null.
        try { $labels = @([HomesKZ.Native]::TabLabels($t.Hwnd)); $cur = [HomesKZ.Native]::TabCur($t.Hwnd) }
        catch { Write-Verbose "cannot read the tabs: $_"; return $null }
        if ($labels -ccontains '建築基準法') {
            if ($cur -ge 0 -and $cur -lt $labels.Count) { return $labels[$cur] }
            return $null
        }
    }
    return $null
}

# The screen 「確認申請」 (Export-HkzPermitReport): 「建築基準法」 tab ［確認申請］,
# or the image button 110 x 70 at 14,527 of the menu screen; it shows the label 「▼計算書」.
$script:PermitScreen = @{ Name = '確認申請'; Button = '確認申請'; Image = @(110, 70, 14, 527); Has = @(); HasNot = @(); HasLabel = @('▼計算書'); Radio = $null }

# Part of what HomesKZ2 says to the screens it does not have for 3 storeys.
$script:ThreeStoreyNotice = '3階建て建物では'
# The caution of a storey without stairs (part of its text; Enter-HkzCalcScreen).
$script:StairNotice = '階に階段が入力されていません'

# The visible buttons of window $W whose text starts with $Start.
function Get-HkzButtonStarting($W, [string]$Start) {
    @(Get-HkzChild $W.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -and $_.Text.StartsWith($Start, [StringComparison]::Ordinal) })
}

# Shows the screen of the calculation $Calc (a value of $script:Calculations) in
# the main window, from an input screen with its text button, else from the
# menu screen with its image button. Then chooses the radio button of the
# calculation, and checks it is on where MSAA tells (STATE_SYSTEM_CHECKED).
# Throws with the text of a message HomesKZ2 shows instead (such as conditions
# that are not set yet). Returns the main window.
function Enter-HkzCalcScreen($Main, [int]$TimeoutSeconds, $Calc) {
    Clear-HkzStaleMessage $Main.ProcessId
    # Set-StrictMode: the keys HasLabel and Radio are optional.
    $labels = @(if ($Calc.ContainsKey('HasLabel')) { $Calc.HasLabel | Where-Object { $_ } })
    $radioText = if ($Calc.ContainsKey('Radio')) { $Calc.Radio } else { $null }
    # The tab that the screen is on (Set-StrictMode: optional): screens of the
    # two tabs can have the same buttons (docs/survey-results.md 37).
    $tabName = if ($Calc.ContainsKey('Tab')) { $Calc.Tab } else { $null }
    $statusText = if ($Calc.ContainsKey('Status')) { $Calc.Status } else { $null }
    # Tabs that cannot be read (such as while the screen is shown) are not
    # the screen yet: the buttons alone would take one tab for the other.
    $onTab = { param($w) (-not $tabName) -or ((Get-HkzMainTab $w) -ceq $tabName) }
    $isScreen = {
        param($w, [switch]$Pressed)
        if (-not (& $onTab $w)) { return $false }
        # Screens with the same buttons (the framing plans) are told by the
        # status bar. The name can be missing there (docs/survey-results.md 21):
        # then the screen is taken only after its own button was pressed ($Pressed).
        # Not readable while the screen is rebuilt: not the screen yet.
        if ($statusText) {
            try { $plans = @([HomesKZ.Native]::StatusTexts($w.Hwnd, 3000) | Where-Object { $_ -match '^【.+伏図】$' }) }
            catch { Write-Verbose "cannot read the status bar: $_"; return $false }
            if ($plans.Count -gt 0) { if ($plans -cnotcontains $statusText) { return $false } }
            elseif (-not $Pressed) { return $false }
        }
        foreach ($t in $Calc.Has) { if (@(Get-HkzButtonStarting $w $t).Count -eq 0) { return $false } }
        foreach ($t in $Calc.HasNot) { if (@(Get-HkzButtonStarting $w $t).Count -gt 0) { return $false } }
        foreach ($t in $labels) { if (@(Get-HkzChild $w.Hwnd | Where-Object { (Test-HkzLabel $_) -and $_.Text -ceq $t }).Count -eq 0) { return $false } }
        return $true
    }
    if (-not (& $isScreen $Main)) {
        $viaStarted = $null
        # The text button only on the screens of the same tab: the other tab has
        # buttons of the same names (［壁量］［配置］, docs/survey-results.md 37).
        # From another tab, through the menu screen: choosing the tab itself can
        # ask a question that Select-HkzTab cannot answer (after 耐震等級, 37).
        $buttons = @(if (& $onTab $Main) { Get-HkzChild $Main.Hwnd | Where-Object { $Calc.Button -and (Test-HkzButton $_) -and $_.Enabled -and $_.Text -ceq $Calc.Button } })
        # No image button (Image $null): show the screen Via first, which has the text button.
        if ($buttons.Count -eq 0 -and $null -eq $Calc.Image -and $Calc.ContainsKey('Via')) {
            $viaStarted = [DateTime]::UtcNow
            try { $Main = Enter-HkzCalcScreen $Main $TimeoutSeconds $script:Calculations[$Calc.Via] }
            catch { throw (New-HkzError "cannot show the screen of $($script:Calculations[$Calc.Via].Name), the way to $($Calc.Name): $($_.Exception.Message)") }
            $buttons = @(Get-HkzChild $Main.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -ceq $Calc.Button })
            if ($buttons.Count -eq 0) { throw (New-HkzError "no button '$($Calc.Button)' on the screen of $($script:Calculations[$Calc.Via].Name)") }
        }
        # Entering 耐震等級 resets 許容応力度計算 (docs/survey-results.md 29): told.
        if ($Calc.Name -ceq '住宅性能表示 耐震等級' -and (@([HomesKZ.Native]::StatusTexts($Main.Hwnd, 3000)) -join ' ').Contains('許容-済')) {
            Write-Warning 'entering 耐震等級 resets the result of 許容応力度計算 (許容-済 becomes 許容-未)'
        }
        if ($buttons.Count -gt 0) { $null = Invoke-HkzPress $buttons[0].Hwnd }
        else {
            $Main = Enter-HkzMenuScreen $Main $TimeoutSeconds
            $null = Invoke-HkzButtonAt $Main -Width $Calc.Image[0] -Height $Calc.Image[1] -Offset $Calc.Image[2], $Calc.Image[3]   # height 0: any
        }
        # From the press (less the time the screen Via took: one timeout in all).
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        if ($null -ne $viaStarted) { $deadline = $deadline - ([DateTime]::UtcNow - $viaStarted) }
        if ($deadline -lt [DateTime]::UtcNow.AddSeconds(5)) { $deadline = [DateTime]::UtcNow.AddSeconds(5) }   # 5 s at least
        while ($true) {
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "the screen of $($Calc.Name) did not open within $TimeoutSeconds s") }
            Start-Sleep -Milliseconds 500
            # The notes shown on entering a screen of an option (「許容応力度計算について」,
            # 「伏図・梁せい算定について」) come in a window titled 「ホームズ君構造EX」: OK.
            foreach ($n in @(Get-HkzTopWindow -ProcessId $Main.ProcessId | Where-Object { $_.Title -ceq 'ホームズ君構造EX' })) {
                $null = Invoke-HkzButton $n 'OK'
                Write-Verbose 'closed a note (ホームズ君構造EX)'
            }
            $msg = @(Get-HkzMessage $Main.ProcessId)
            if ($msg.Count -gt 0) {
                # 「[許容：基礎]モードへ切り替わったため、構造計算(の一部)の結果がリセットされ、
                # 「未計算」の状態になりました。」 (Ver.5.20, after 梁せい計算): a notice, OK.
                $buttons = @(Get-HkzChild $msg[0].Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
                if ($msg[0].Text.Contains('モードへ切り替わったため') -and $buttons -ccontains 'OK') {
                    Write-Verbose "$($msg[0].Text) -> OK"
                    try { $null = Invoke-HkzButton $msg[0] 'OK' } catch { Write-Verbose "could not answer: $_" }
                    continue
                }
                if (Resolve-HkzFoundationQuestion $msg[0]) { continue }
                # 「3階に階段が入力されていません。入力が適切であるかご確認ください。」 on
                # entering 荷重外力 with 2 or 3 storeys (docs/survey-results.md 39, 43): a
                # caution (OK only), told as a warning.
                if ((Test-HkzTextHas $msg[0].Text $script:StairNotice) -and $buttons.Count -eq 1 -and $buttons[0] -ceq 'OK') {
                    Write-Warning ($msg[0].Text -replace '\s+', ' ')
                    try { $null = Invoke-HkzButton $msg[0] 'OK' } catch { Write-Verbose "could not answer: $_" }
                    continue
                }
                Close-HkzMessage $msg[0]
                throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)")
            }
            $Main = Get-HkzMainWindow $Main.ProcessId
            if (& $isScreen $Main -Pressed) { break }
        }
    }
    if ($radioText) {
        $radio = @(Find-HkzRetry {
                $r = @(Get-HkzButtonStarting $Main $radioText | Where-Object { $_.Enabled })
                if ($r.Count -ne 1) { throw (New-HkzError "expected 1 button '$radioText…' in '$($Main.Title)', found $($r.Count)") }
                $r
            })
        $null = Invoke-HkzPress $radio[0].Hwnd
        Start-Sleep -Milliseconds 300
        $state = [HomesKZ.Native]::AccState($radio[0].Hwnd)
        if ($state -ge 0 -and ($state -band 0x10) -eq 0) { throw (New-HkzError "'$radioText…' is not on after it was pressed (MSAA state 0x$('{0:x}' -f $state))") }
    }
    return $Main
}


# ---------------------------------------------------------------- input of 許容応力度計算 (#21)

# The input screens of 許容応力度計算 (Ver.5.16A, 100 %; docs/survey-results.md 10),
# always shown from the menu screen with the image buttons of the column
# 「許容応力度計算（オプション）」 (width, height or 0 for any, offset in the panel):
# the text button ［基礎］ of the input screens is also on the tab 「建築基準法」,
# where it switches to 基準法【基礎】 and resets the results of 許容応力度計算.
$script:InputScreens = @{
    '荷重外力' = @{ Name = '荷重外力'; Button = $null; Image = @(110, 61, 567, 199); Has = @('荷重設定', '外力設定'); HasNot = @() }
    '構造区画' = @{ Name = '構造区画設定'; Button = $null; Image = @(110, 61, 567, 267); Has = @('全自動', '構造区画 '); HasNot = @() }   # 「構造区画      BOX」, not the tab ［構造区画］
    '基礎伏図' = @{ Name = '基礎伏図'; Button = $null; Image = @(110, 0, 686, 199); Has = @('全自動', '基礎 仕様設定'); HasNot = @() }
    '計算'     = @{ Name = '許容応力度計算'; Button = $null; Image = @(110, 0, 686, 398); Has = @('屋根関連設定', '計算実行'); HasNot = @() }
}
# The framing plans of 許容応力度計算 (Invoke-HkzAutoInput 梁伏図): the same buttons
# (［梁・桁　自動入力］), told by the plan in the status bar; the tab ［3階小屋］
# tells them from 伏図 梁せい算定.
foreach ($p in @(@('3階小屋', 333), @('3階床', 399), @('2階床', 465))) {
    $script:InputScreens["$($p[0])伏図"] = @{ Name = "$($p[0])伏図"; Button = $null; Image = @(110, 61, 567, $p[1]); Has = @('全自動', '梁・桁', '3階小屋'); HasNot = @(); Status = "【$($p[0])伏図】" }
}

# Opens the dialog $Title of the input screen $Screen ($script:InputScreens) with
# its button whose text starts with $Button. Returns the dialog and the main window.
function Open-HkzInputDialog([int]$ProcessId, [string]$Screen, [string]$Button, [string]$Title, [int]$TimeoutSeconds) {
    $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds $script:InputScreens[$Screen]
    Assert-HkzNotOpen $main.ProcessId $Title
    $b = @(Get-HkzButtonStarting $main $Button | Where-Object { $_.Enabled })
    if ($b.Count -ne 1) { throw (New-HkzError "expected 1 button '$Button' in '$($main.Title)', found $($b.Count)") }
    $null = Invoke-HkzPress $b[0].Hwnd
    $dialog = Wait-HkzWindow -Title $Title -ProcessId $main.ProcessId -TimeoutSeconds $TimeoutSeconds
    return @($dialog, $main)
}

# Throws if a window whose title contains $Title is shown: pressing the button
# of a dialog while it is open makes HomesKZ2 fail and quit (「既に表示されている
# フォームをモーダル ダイアログ ボックスとして表示できません。」, Ver.5.20,
# docs/survey-results.md 39).
function Assert-HkzNotOpen([int]$ProcId, [string]$Title) {
    # The main window's title has the name of the data, which may contain $Title.
    $main = (Get-HkzMainWindow $ProcId).Hwnd
    $open = @(Get-HkzTopWindow -Title $Title -ProcessId $ProcId | Where-Object { $_.Hwnd -ne $main -and [HomesKZ.Native]::IsWindowVisible($_.Hwnd) })
    if ($open.Count -gt 0) { throw (New-HkzError "'$($open[0].Title)' is already open: close it first") }
}

# The notices that only tell that a change reset results (parts of their
# text): closed with OK after an input dialog (Close-HkzInputDialog).
$script:ResetNotices = @('梁せい計算の結果がリセットされました。', '構造計算結果がリセットされました。', '許容応力度計算の結果がリセットされました。')

# Presses OK of an input dialog and waits until it has closed and the main
# window takes input again. A message whose text contains one of $Notes is
# closed with OK and the wait goes on; any other message is closed and thrown
# (the dialog, if still shown, is then cancelled with the button $Cancel).
# The dialog hides before HomesKZ2 has finished with it: a notice such as
# 「構造計算結果がリセットされました。」 can come after, while the main window
# is still disabled, and a press on the main window then makes HomesKZ2 fail
# (「既にモーダルに表示されているフォームは…」, Ver.5.20 with 「建物概要」).
function Close-HkzInputDialog($Dialog, [string[]]$Notes, [int]$TimeoutSeconds, [string]$Cancel = 'キャンセル') {
    $main = Get-HkzMainWindow $Dialog.ProcessId
    # Windows open before OK are not its answer.
    $before = @(Get-HkzTopWindow -ProcessId $Dialog.ProcessId | ForEach-Object { $_.Hwnd })
    $null = Invoke-HkzButton $Dialog 'OK'
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $notes = @($Notes | Where-Object { $_ })
    $answered = @{}   # notice window -> when OK was pressed (one closing is still listed: 2 s)
    $presses = @{}    # notice window -> OK presses (it should close after one)
    $turns = @{}      # message window -> turns seen (its text can come a moment after it)
    $quiet = $null    # since when the main window takes input with nothing else shown
    $shown = $true
    $grace = $false   # once: 3 s more at the deadline when the dialog took OK
    # Cancels the dialog while it is shown, once it takes input again (a message just
    # closed above it; up to 2 s, never under another modal window), then throws
    # (after it hid, OK was taken).
    $fail = {
        param([string]$Message)
        $hid = -not $shown
        if ($shown) {
            $until = [DateTime]::UtcNow.AddSeconds(2)
            while ([HomesKZ.Native]::IsWindow($Dialog.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Dialog.Hwnd) -and
                -not [HomesKZ.Native]::IsWindowEnabled($Dialog.Hwnd) -and [DateTime]::UtcNow -lt $until) { Start-Sleep -Milliseconds 100 }
            if ([HomesKZ.Native]::IsWindow($Dialog.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Dialog.Hwnd) -and [HomesKZ.Native]::IsWindowEnabled($Dialog.Hwnd)) {
                try { $null = Invoke-HkzButton $Dialog $Cancel } catch { Write-Verbose "could not cancel: $_" }
            } elseif ([HomesKZ.Native]::IsWindow($Dialog.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Dialog.Hwnd)) {
                $Message += " ('$($Dialog.Title)' is left open under another window)"
            } else { $hid = $true }   # it hid meanwhile (a message closed with OK let it go on)
        }
        $after = if (-not $hid) { '' } else { " (after '$($Dialog.Title)' took OK: the change may have been made)" }
        throw (New-HkzError "$Message$after")
    }
    while ($true) {
        $late = [DateTime]::UtcNow -gt $deadline
        if (-not $late) { Start-Sleep -Milliseconds 300 }
        if (-not [HomesKZ.Native]::IsWindow($main.Hwnd)) { throw (New-HkzError "the main window of HomesKZ2 is gone after OK of '$($Dialog.Title)' (HomesKZ2 may have failed)") }
        $shown = [HomesKZ.Native]::IsWindow($Dialog.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Dialog.Hwnd)
        $enabled = [HomesKZ.Native]::IsWindowEnabled($main.Hwnd)
        $busy = $false    # a notice or a message of HomesKZ2 is shown
        $seen = @()       # the other windows, for errors
        foreach ($w in @(Get-HkzTopWindow -ProcessId $Dialog.ProcessId | Where-Object { $_.Hwnd -ne $main.Hwnd -and $_.Hwnd -ne $Dialog.Hwnd })) {
            $children = @(Get-HkzChild $w.Hwnd)
            $text = (@($children | Where-Object { Test-HkzLabel $_ } | ForEach-Object Text) -join ' ').Trim()
            $seen += "'$($w.Title)' $text".Trim()
            $buttons = @($children | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
            $old = $before -contains $w.Hwnd
            # A notice is closed with OK, under any title: a pure one (a result reset or a
            # repeat, with only OK; also one from before OK), or a new one with one of $Notes.
            $pure = $buttons.Count -eq 1 -and $buttons[0] -ceq 'OK' -and
                (@($script:RepeatedNotices | Where-Object { $text.StartsWith($_, [StringComparison]::Ordinal) }).Count -gt 0 -or
                @($script:ResetNotices | Where-Object { $text.Contains($_) }).Count -gt 0)
            # One of $Notes: a new message with OK, or one from before OK with only OK (the
            # caution of 基礎梁 緊結 can come before OK, Ver.5.20).
            $noted = @($notes | Where-Object { $text.Contains($_) }).Count -gt 0
            $okOnly = $buttons.Count -eq 1 -and $buttons[0] -ceq 'OK'
            if ($pure -or ($noted -and $(if ($old) { $okOnly } else { $buttons -ccontains 'OK' }))) {
                $busy = $true
                if ($answered.ContainsKey($w.Hwnd) -and ([DateTime]::UtcNow - $answered[$w.Hwnd]).TotalSeconds -lt 2) { continue }
                $presses[$w.Hwnd] = 1 + $(if ($presses.ContainsKey($w.Hwnd)) { $presses[$w.Hwnd] } else { 0 })
                if ($presses[$w.Hwnd] -gt 3) { & $fail "a notice of HomesKZ2 does not close with OK: $text" }
                $answered[$w.Hwnd] = [DateTime]::UtcNow
                try { $null = Invoke-HkzButton $w 'OK' } catch { Write-Verbose "could not press OK: $_" }
                continue
            }
            # A message: a window with a button Close-HkzMessage presses, under a message
            # title, or a message box (#32770 with a text, no progress bar and only the
            # buttons of a message box; one can come under the main window's title).
            $answer = @($buttons | Where-Object { @('OK', 'キャンセル', 'いいえ', 'いいえ(&N)') -ccontains $_ }).Count -gt 0
            $box = [HomesKZ.Native]::Cls($w.Hwnd) -ceq '#32770' -and $text -and
                @($children | Where-Object { $_.Class -like '*msctls_progress32*' }).Count -eq 0 -and
                @($buttons | Where-Object { @('OK', 'キャンセル', 'いいえ', 'いいえ(&N)', 'はい', 'はい(&Y)') -cnotcontains $_ }).Count -eq 0
            if (-not $answer -or -not ($box -or @('ホームズ君「構造EX」', 'ホームズ君', 'ホームズ君構造EX') -ccontains $w.Title)) { continue }
            $message = [pscustomobject]@{ Hwnd = $w.Hwnd; Title = $w.Title; ProcessId = $Dialog.ProcessId; Text = $text }
            if ($old) {
                # A message from before OK: if it keeps the dialog from taking OK (the dialog
                # stays shown and disabled 2 s), or keeps HomesKZ2 waiting at the deadline
                # after the dialog hid, it is the reason (closed as well as it can be).
                $stuck = $shown -and -not [HomesKZ.Native]::IsWindowEnabled($Dialog.Hwnd)
                if (-not $stuck -and ($shown -or $enabled -or -not $late)) { continue }
                $turns[$w.Hwnd] = 1 + $(if ($turns.ContainsKey($w.Hwnd)) { $turns[$w.Hwnd] } else { 0 })
                if ($stuck -and $turns[$w.Hwnd] -lt 7 -and -not $late) { continue }
                Close-HkzMessage $message
                & $fail "a message of HomesKZ2 from before OK keeps it waiting: $text"
            }
            # A new message that stays 2 s (or is shown at the deadline): HomesKZ2's answer.
            $busy = $true
            $turns[$w.Hwnd] = 1 + $(if ($turns.ContainsKey($w.Hwnd)) { $turns[$w.Hwnd] } else { 0 })
            if ($turns[$w.Hwnd] -lt 7 -and -not $late) { continue }
            Close-HkzMessage $message
            & $fail "HomesKZ2 says: $text"
        }
        if ($late) {
            # Taken and quiet at the deadline (the 1 s of quiet did not fit): done.
            if (-not $shown -and $enabled -and -not $busy) { return }
            # Taken, or a notice was just answered (the main window may be enabled late):
            # once, 3 s more.
            if ((-not $shown -or $busy) -and -not $grace) { $grace = $true; $deadline = [DateTime]::UtcNow.AddSeconds(3); continue }
            $open = $seen -join '; '
            $was = if ($shown) { "'$($Dialog.Title)' did not close" } else { 'the main window of HomesKZ2 did not take input again' }
            & $fail "$was within $TimeoutSeconds s after OK$(if ($open) { " (open: $open)" })"
        }
        # Done once the main window has taken input for 1 s with no notice or message
        # (a notice can come a moment after the main window is enabled again).
        if ($shown -or $busy -or -not $enabled) { $quiet = $null; continue }
        if ($null -eq $quiet) { $quiet = [DateTime]::UtcNow; continue }
        if (([DateTime]::UtcNow - $quiet).TotalMilliseconds -ge 1000) { return }
    }
}

# Cancels an input dialog, best effort (used before throwing).
function Stop-HkzInputDialog($Dialog, [string]$Cancel = 'キャンセル') {
    # Some dialogs have it in half-width kana (「建物概要」: ｷｬﾝｾﾙ): the other is tried too.
    $other = if ($Cancel -ceq 'キャンセル') { 'ｷｬﾝｾﾙ' } elseif ($Cancel -ceq 'ｷｬﾝｾﾙ') { 'キャンセル' } else { $null }
    try { $null = Invoke-HkzButton $Dialog $Cancel }
    catch {
        if ($other) { try { $null = Invoke-HkzButton $Dialog $other } catch { Write-Verbose "could not cancel '$($Dialog.Title)': $_" } }
        else { Write-Verbose "could not cancel '$($Dialog.Title)': $_" }
    }
    # Wait (at most 5 s) until it is gone: a press on its owner meanwhile is lost.
    $until = [DateTime]::UtcNow.AddSeconds(5)
    while ([DateTime]::UtcNow -lt $until -and [HomesKZ.Native]::IsWindow($Dialog.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Dialog.Hwnd)) { Start-Sleep -Milliseconds 100 }
}

# The one visible label of $Window whose text, without white space, is $Text
# without white space (HomesKZ2 breaks some headings with line feeds).
function Get-HkzLabelLoose($Window, [string]$Text) {
    $want = $Text -replace '\s', ''
    $l = @(Get-HkzChild $Window.Hwnd | Where-Object { (Test-HkzLabel $_) -and ($_.Text -replace '\s', '') -ceq $want })
    if ($l.Count -ne 1) { throw (New-Object System.ArgumentException "expected 1 heading '$Text' in '$($Window.Title)', found $($l.Count)") }
    return $l[0]
}

# The edit box on the line of the label $Label of $Window: its middle within the
# label's height, starting at or right of the label's left (the label may
# cover it, as 「短期許容引き上げ荷重：」 in 「屋根関連設定」); the leftmost one.
function Get-HkzEditOnLine($Window, $Label) {
    $lr = $Label.Rect
    $e = @(Get-HkzChild $Window.Hwnd | Where-Object {
            $_.Visible -and $_.Parent -eq $Label.Parent -and ($_.Class -ceq 'Edit' -or $_.Class -like '*.EDIT.*') -and
            [Math]::Abs(($_.Rect[1] + $_.Rect[3] / 2) - ($lr[1] + $lr[3] / 2)) -le [Math]::Max($lr[3], $_.Rect[3]) / 2 -and $_.Rect[0] -ge $lr[0]
        } | Sort-Object { $_.Rect[0] })
    if ($e.Count -eq 0) { throw (New-HkzError "no edit box on the line of '$($Label.Text)' in '$($Window.Title)'") }
    return $e[0].Hwnd
}

# Turns on the radio button $Name of $Window and checks it with MSAA.
function Set-HkzRadio($Window, [string]$Name) {
    $null = Invoke-HkzButton $Window $Name
    Start-Sleep -Milliseconds 200
    $r = @(Get-HkzChild $Window.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq $Name })
    $state = [HomesKZ.Native]::AccState($r[0].Hwnd)
    if ($state -lt 0 -or ($state -band 0x10) -eq 0) { throw (New-HkzError "'$Name' is not on after it was pressed (MSAA state $state)") }
}

# Whether the check box or radio button $Name of $Window is on (MSAA).
function Test-HkzOn($Window, [string]$Name) {
    $r = @(Get-HkzChild $Window.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq $Name })
    if ($r.Count -ne 1) { throw (New-HkzError "expected 1 button '$Name' in '$($Window.Title)', found $($r.Count)") }
    $state = [HomesKZ.Native]::AccState($r[0].Hwnd)
    if ($state -lt 0) { throw (New-HkzError "cannot read whether '$Name' is on (MSAA)") }
    return (($state -band 0x10) -ne 0)
}

# ---------------------------------------------------------------- 梁せい計算 (#16), 許容応力度計算 (#17)

# The screen 2階床伏図 of 伏図 梁せい算定 (Ver.5.16A, 100 %; docs/survey-results.md 11):
# the image button 110 x 49 at 429,365 of the menu screen; it has ［梁せい計算］ and
# ［伏図・計算書 印刷］. (The image button 「梁せい計算」 of the menu screen also starts
# the calculation, so it is not used.)
# The framing plans of 許容応力度計算 have the same buttons, and the tab ［3階小屋］
# that these have not (docs/survey-results.md 44).
$script:BeamScreen = @{ Name = '伏図 梁せい算定'; Button = $null; Image = @(110, 49, 429, 365); Has = @('梁せい計算', '伏図・計算書'); HasNot = @('3階小屋') }

# Shows a screen with ［梁せい計算］ and ［伏図・計算書 印刷］: 2階床伏図 of 伏図 梁せい算定,
# or for a 3-storey building, which has none (「3階建て建物では…」), 2階床伏図 of
# 許容応力度計算 (docs/survey-results.md 52). Returns the main window.
function Enter-HkzBeamCalcScreen($Main, [int]$TimeoutSeconds) {
    try { return Enter-HkzCalcScreen $Main $TimeoutSeconds $script:BeamScreen }
    catch { if (-not (Test-HkzTextHas $_.Exception.Message $script:ThreeStoreyNotice)) { throw } }
    return Enter-HkzCalcScreen (Get-HkzMainWindow $Main.ProcessId) $TimeoutSeconds $script:InputScreens['2階床伏図']
}

# The text of a window: its labels, joined, with white space (line feeds too) as one blank.
function Get-HkzWindowText($Window) {
    return ((@(Get-HkzChild $Window.Hwnd | Where-Object { Test-HkzLabel $_ } | ForEach-Object Text) -join ' ') -replace '\s+', ' ').Trim()
}

# The windows of HomesKZ2 whose text (Get-HkzWindowText) contains $Text: the
# messages whose title is not known (they are not all 「ホームズ君「構造EX」」).
function Find-HkzWindowWithText([int]$ProcId, [string]$Text) {
    return @(Get-HkzTopWindow -ProcessId $ProcId | Where-Object { (Get-HkzWindowText $_).Contains($Text) })
}

# The visible button of $Window whose text without white space (half-width,
# full-width, line feeds) is $Text without white space.
function Get-HkzButtonLoose($Window, [string]$Text) {
    $want = $Text -replace '\s', ''
    $b = @(Get-HkzChild $Window.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -and ($_.Text -replace '\s', '') -ceq $want })
    if ($b.Count -ne 1) { throw (New-HkzError "expected 1 button '$Text' in '$($Window.Title)', found $($b.Count)") }
    return $b[0]
}

# Waits for the window titled exactly $Title. A window whose text contains one
# of $Notes is closed with OK and the wait goes on; a message of HomesKZ2
# (Get-HkzMessage) that stays 2 s is closed and thrown.
function Wait-HkzExactWindow([string]$Title, [int]$ProcId, [int]$TimeoutSeconds, [string[]]$Notes = @()) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $unread = 0   # turns with another message: its text can come a moment after its window
    while ($true) {
        foreach ($n in $Notes) {
            foreach ($w in @(Find-HkzWindowWithText $ProcId $n)) { $null = Invoke-HkzButton $w 'OK'; Write-Verbose "closed '$n'" }
        }
        $w = @(Get-HkzTopWindow -Title $Title -ProcessId $ProcId | Where-Object { $_.Title -ceq $Title })
        if ($w.Count -gt 0) { return $w[0] }
        $msg = @(Get-HkzMessage $ProcId | Where-Object { $t = $_.Text; @($Notes | Where-Object { $t.Contains($_) }).Count -eq 0 })
        if ($msg.Count -eq 0) { $unread = 0 }
        elseif (++$unread -ge 7) { Close-HkzMessage $msg[0]; throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)") }   # 2 s
        if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "no window '$Title' within $TimeoutSeconds s") }
        Start-Sleep -Milliseconds 300
    }
}

# Closes a window as its close box does (WM_CLOSE) and waits up to 10 s until it is gone.
function Close-HkzWindow($Window) {
    $null = [HomesKZ.Native]::PostClose($Window.Hwnd)
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while ([HomesKZ.Native]::IsWindow($Window.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Window.Hwnd)) {
        if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "'$($Window.Title)' did not close") }
        Start-Sleep -Milliseconds 200
    }
}

# The counts of 「検定結果一覧」 (梁せい計算 and 許容応力度計算): the labels under the
# radio buttons 「全検定項目」 (all), 「NG項目のみ」 (NG) and 「検定比」 (over the ratio
# of its list). The table itself is drawn and cannot be read.
function Read-HkzResultCount($List) {
    $kids = @(Get-HkzChild $List.Hwnd)
    $n = @{}
    foreach ($name in @('全検定項目', 'NG項目のみ', '検定比')) {
        $radio = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq $name })
        if ($radio.Count -ne 1) { throw (New-HkzError "expected 1 button '$name' in '$($List.Title)', found $($radio.Count)") }
        $rr = $radio[0].Rect
        $label = @($kids | Where-Object { (Test-HkzLabel $_) -and $_.Text -match '^\s*\d+' -and $_.Rect[1] -ge $rr[1] + $rr[3] - 2 -and [Math]::Abs($_.Rect[0] - $rr[0]) -le 40 } | Sort-Object { $_.Rect[1] })
        if ($label.Count -eq 0) { throw (New-HkzError "no count under '$name' in '$($List.Title)'") }
        $n[$name] = [int]([regex]::Match($label[0].Text, '\d+').Value)
    }
    return [pscustomobject]@{ Total = $n['全検定項目']; NG = $n['NG項目のみ']; OverRatio = $n['検定比'] }
}

# Presses the button $Hwnd that opens 「検定結果一覧」, reads its counts and closes it.
# With no NG, HomesKZ2 first says 「NG項目はありません。」 (OK).
function Read-HkzResultList([IntPtr]$Hwnd, [int]$ProcId, [int]$TimeoutSeconds) {
    $null = Invoke-HkzPress $Hwnd
    $list = Wait-HkzExactWindow '検定結果一覧' $ProcId $TimeoutSeconds @('NG項目はありません。')
    Start-Sleep -Milliseconds 700
    foreach ($w in @(Find-HkzWindowWithText $ProcId 'NG項目はありません。')) { $null = Invoke-HkzButton $w 'OK' }
    $counts = Find-HkzRetry { Read-HkzResultCount $list }
    Close-HkzWindow $list
    return $counts
}

# The number in the label to the right of the label $Head on its line, such as
# 「0項目」 right of 「【不備】」 in 「入力不備チェック」.
function Read-HkzCountRightOf($Window, [string]$Head) {
    $kids = @(Get-HkzChild $Window.Hwnd | Where-Object { Test-HkzLabel $_ })
    $h = @($kids | Where-Object { $_.Text.Trim() -ceq $Head })
    if ($h.Count -ne 1) { throw (New-HkzError "expected 1 label '$Head' in '$($Window.Title)', found $($h.Count)") }
    $hr = $h[0].Rect
    $c = @($kids | Where-Object { $_.Text -match '^\s*\d+\s*項目' -and $_.Rect[0] -gt $hr[0] -and [Math]::Abs(($_.Rect[1] + $_.Rect[3] / 2) - ($hr[1] + $hr[3] / 2)) -le [Math]::Max($hr[3], $_.Rect[3]) } | Sort-Object { $_.Rect[0] })
    if ($c.Count -eq 0) { throw (New-HkzError "no count right of '$Head' in '$($Window.Title)'") }
    return [int]([regex]::Match($c[0].Text, '\d+').Value)
}


# The text of one cell copied with Ctrl+C from a table of HomesKZ2: a cell with
# a line feed comes in "…" (quotes doubled inside), and a line feed ends it
# (the form for a spreadsheet; docs/survey-results.md 26).
function ConvertFrom-HkzCellText([string]$Text) {
    $t = $Text -replace '(\r?\n)+$', ''
    # Quoted only when it has a line feed (a text that only starts and ends with " is as it is).
    if ($t.Length -ge 2 -and $t.StartsWith('"') -and $t.EndsWith('"') -and $t.Contains("`n")) { $t = $t.Substring(1, $t.Length - 2).Replace('""', '"') }
    return $t
}

# The text of the selected cell of the table window $Grid: empties the
# clipboard, sends Ctrl+C (Native.SendCopy) and reads the clipboard ("" if
# nothing came within 1.5 s, after 2 tries).
function Read-HkzGridCell([IntPtr]$Grid) {
    # Changed since this module last touched it by another app's window (not
    # HomesKZ2's, nor one with no owner: a copy of the cell before that came
    # late): copied in another app between cells.
    $script:CellPid = [HomesKZ.Native]::Pid($Grid)
    $owner = [HomesKZ.Native]::ClipOwnerPid()
    if ([HomesKZ.Native]::ClipSeq() -ne $script:CellSeq -and $owner -ne 0 -and $owner -ne $script:CellPid) { $script:CellForeign = $true; throw (New-HkzError 'something was copied in another app while the table was read') }
    try { Read-HkzGridCellCopy $Grid } finally { $script:CellSeq = [HomesKZ.Native]::ClipSeq() }
}
function Read-HkzGridCellCopy([IntPtr]$Grid) {
    $script:CellCopied = $true   # the clipboard is this module's from here
    $hkz = [HomesKZ.Native]::Pid($Grid)
    $unowned = $null   # a text with no owner on the clipboard: taken when a second copy gives it again
    for ($try = 0; $try -lt 2; $try++) {
        $null = [HomesKZ.Native]::SetClipboardText('')
        # Only what is put there after the copy (not left from the cell before);
        # an empty cell may put nothing, or empty text.
        $seq = [HomesKZ.Native]::ClipSeq()
        if (-not [HomesKZ.Native]::SendCopy($Grid, 2000)) { throw (New-HkzError 'could not copy a cell of the table (joining its input, the keys, or waiting for them failed)') }
        $deadline = [DateTime]::UtcNow.AddMilliseconds(1500)
        $got = $null
        while ([DateTime]::UtcNow -lt $deadline) {
            if ([HomesKZ.Native]::ClipSeq() -ne $seq) {
                # Put there by HomesKZ2 (not copied in another app meanwhile).
                $owner = [HomesKZ.Native]::ClipOwnerPid()
                if ($owner -ne 0 -and $owner -ne $hkz) { $script:CellForeign = $true; throw (New-HkzError 'something was copied in another app while the table was read') }
                $t = [HomesKZ.Native]::ClipboardText()
                if ($null -eq $t) { Start-Sleep -Milliseconds 100; continue }   # not opened (held by another app): again
                $got = @{ Text = $t; Owned = ($owner -eq $hkz) }
                break
            }
            Start-Sleep -Milliseconds 100
        }
        if ($got) {
            # No owner (whose copy cannot be told): the same text from a second copy.
            if (-not $got.Owned -and $null -eq $unowned) { $unowned = $got.Text; continue }
            if (-not $got.Owned -and $got.Text -cne $unowned) { $script:CellForeign = $true; throw (New-HkzError 'the clipboard gave two texts for one cell (something copied in another app?)') }
            return $(if ($got.Text) { ConvertFrom-HkzCellText $got.Text } else { '' })
        }
        # A copy that may still come: taken in (HomesKZ2 idle) before the next.
        $null = [HomesKZ.Native]::Idle($Grid, 5000)
        Start-Sleep -Milliseconds 300
    }
    # Only one copy with no owner came (the others did not come in time): taken.
    if ($null -ne $unowned) {
        return $(if ($unowned) { ConvertFrom-HkzCellText $unowned } else { '' })
    }
    return ''
}

# A key posted to the table window $Grid (keys sent with SendMessage do not
# move its selection), then waits until it is handled: idle, and 50 ms more
# (without them, a copy right after an arrow key could still read the cell
# before; docs/survey-results.md 実機確認 PR 47).
function Send-HkzGridKey([IntPtr]$Grid, [int]$Key, [int]$Times = 1) {
    for ($i = 0; $i -lt $Times; $i++) {
        # Idle twice: the first answer can come before the posted key is taken
        # (a sent message is handled first); the second comes after it.
        [HomesKZ.Native]::PostKey($Grid, $Key)
        if (-not ([HomesKZ.Native]::Idle($Grid, 2000) -and [HomesKZ.Native]::Idle($Grid, 2000))) { throw (New-HkzError 'the table does not answer after an arrow key') }
        Start-Sleep -Milliseconds 50
    }
}

# One cell's text with its line feeds as one space.
function Format-HkzCellLine([string]$Text) { return ($Text -replace '\s*\r?\n\s*', ' ').Trim() }

# The rows of a table of 「許容応力度計算　入力不備チェック」 (番号, 内容, 問題箇所 in
# two columns), read cell by cell: clicks the first cell of the first row, then
# copies each cell (Read-HkzGridCell) and moves with the arrow keys, $Count
# rows. After VK_DOWN, a 番号 that did not change is read again (the move may
# not be done yet), up to 3 times. Stops early when a 番号 is not a number or
# still does not change. Returns Number, Text, Place.
function Read-HkzCheckTable([IntPtr]$Grid, [int]$Count) {
    $rows = @()
    if ($Count -le 0) { return $rows }
    # A row is about 24 px high (28 with two lines) under a heading of about
    # the same height: 36 px down is in the first row.
    [HomesKZ.Native]::PostClick($Grid, 8, 36)
    $null = [HomesKZ.Native]::Idle($Grid, 2000)
    # Up to the first row (a table read before may be scrolled down).
    Send-HkzGridKey $Grid 0x26 ($Count + 2)                              # VK_UP
    $last = $null   # the cells of the row before (a new row is told by all its cells, not by 番号 alone)
    $readRow = {
        $cells = @(Read-HkzGridCell $Grid)
        for ($c = 1; $c -le 3; $c++) { Send-HkzGridKey $Grid 0x27; $cells += Read-HkzGridCell $Grid }   # VK_RIGHT
        Send-HkzGridKey $Grid 0x25 3                                       # VK_LEFT: back to 番号
        , $cells
    }
    for ($r = 0; $r -lt $Count; $r++) {
        if ($r -gt 0) { Send-HkzGridKey $Grid 0x28 }                     # VK_DOWN
        if ($r -eq 0) {
            # The heading: a text that is not a number (an empty read is read again).
            $first = Read-HkzGridCell $Grid
            for ($again = 0; $again -lt 2 -and -not $first; $again++) { Start-Sleep -Milliseconds 200; $first = Read-HkzGridCell $Grid }
            if ($first -and $first -notmatch '^[0-9]+$') { Send-HkzGridKey $Grid 0x28 }
        }
        $cells = & $readRow
        for ($again = 0; $again -lt 3 -and $null -ne $last -and ($cells -join "`t") -ceq ($last -join "`t"); $again++) {
            Start-Sleep -Milliseconds 200
            $cells = & $readRow
        }
        if ($cells[0] -notmatch '^[0-9]+$' -or ($null -ne $last -and ($cells -join "`t") -ceq ($last -join "`t"))) { Write-Verbose "row $($r + 1): '$($cells[0])' is not a new row; stopped"; break }
        $last = $cells
        # 問題箇所 is two columns (the second may repeat the first or be empty).
        $place = @($cells[2], $cells[3] | ForEach-Object { Format-HkzCellLine $_ } | Where-Object { $_ } | Select-Object -Unique)
        $rows += [pscustomobject]@{ Number = [int]$cells[0]; Text = $cells[1]; Place = ($place -join '／') }
    }
    return $rows
}

# The two tables of 「許容応力度計算　入力不備チェック」 among the children $Kids
# (Get-HkzChild) of its window: visible, at least 600 x 40 (with no error, the
# table of 【不備】 is 712 x 52, one row 「入力不備はありません。」), and not the
# parent of another such window (the table of 【注意】 is inside a frame of about
# the same size), from the top.
function Select-HkzCheckGrid($Kids) {
    $big = @($Kids | Where-Object { $_.Visible -and $_.Rect[2] -ge 600 -and $_.Rect[3] -ge 40 })
    $parents = @($big | ForEach-Object { [int64]$_.Parent })
    return @($big | Where-Object { $parents -notcontains [int64]$_.Hwnd } | Sort-Object { $_.Rect[1] })
}

# The items of 【不備】 and 【注意】 of 「許容応力度計算　入力不備チェック」 $Check:
# its two tables (Select-HkzCheckGrid), read with Read-HkzCheckTable; a table
# that gives fewer rows than its count is read once more. The text of the
# clipboard is put back after. A failure to read, or fewer rows than the count,
# is a warning, not an error (the counts are read apart): the items read are
# returned.
function Read-HkzCheckItemList($Check, [int]$Errors, [int]$Cautions) {
    $r = [pscustomobject]@{ Errors = @(); Cautions = @() }
    if ($Errors -le 0 -and $Cautions -le 0) { return $r }
    # The cells are read through the clipboard: only when what is there now
    # (text, or nothing) can be put back.
    $only = [HomesKZ.Native]::ClipOnlyText()
    $saved = if ($only -eq 1) { [HomesKZ.Native]::ClipboardText() } else { $null }
    $script:CellCopied = $false
    $script:CellForeign = $false
    $script:CellSeq = [HomesKZ.Native]::ClipSeq()
    $script:CellPid = 0
    if ($null -eq $saved) {
        [HomesKZ.Native]::ReleaseClipOwner()
        Write-Warning "the items of 入力不備チェック were not read: the clipboard $(if ($only -eq 0) { 'holds something other than text, which could not be put back' } else { 'could not be opened' })"
        return $r
    }
    try {
        $grids = @(Select-HkzCheckGrid @(Get-HkzChild $Check.Hwnd))
        # No caution: the window has the table of 【不備】 alone (docs/survey-results.md 38).
        $want = if ($Cautions -le 0) { 1 } else { 2 }
        if ($grids.Count -lt $want) { throw (New-HkzError "expected $want tables in '$($Check.Title)', found $($grids.Count)") }
        if ($Cautions -le 0 -and $grids.Count -ge 2) { Write-Warning "入力不備チェック has a second table although no caution was counted: only 【不備】 was read" }
        $tables = @(@{ Name = 'Errors'; Grid = $grids[0]; Count = $Errors; Head = '不備' })
        if ($Cautions -gt 0) { $tables += @{ Name = 'Cautions'; Grid = $grids[1]; Count = $Cautions; Head = '注意' } }
        foreach ($t in $tables) {
            # Each table on its own: one that fails does not drop the other.
            try {
                $items = @(Read-HkzCheckTable $t.Grid.Hwnd $t.Count)
                if ($items.Count -lt $t.Count) {
                    # Again; the longer of the two is kept (also when the second fails).
                    try { $again = @(Read-HkzCheckTable $t.Grid.Hwnd $t.Count); if ($again.Count -gt $items.Count) { $items = $again } }
                    catch { if ($script:CellForeign) { throw }; Write-Verbose "the second read of 【$($t.Head)】 failed: $_" }
                }
                if ($items.Count -lt $t.Count) { Write-Warning "read $($items.Count) of the $($t.Count) items of 【$($t.Head)】 of 入力不備チェック" }
                $r.($t.Name) = $items
            } catch {
                if ($script:CellForeign) { throw }   # someone else's copy: no more tables, nothing put back
                Write-Warning "could not read the items of 【$($t.Head)】 of 入力不備チェック: $_"
            }
        }
    } catch {
        Write-Warning "could not read the items of 入力不備チェック: $_"
        if ($script:CellForeign) { $r.Errors = @(); $r.Cautions = @() }   # none returned (docs/screens.md)
    } finally {
        # Only if a cell was copied, and not over something copied by someone
        # else meanwhile: the clipboard holds the last cell's text, or nothing.
        if ($script:CellForeign) { Write-Warning 'something was copied in another app during the read: it is left on the clipboard' }
        elseif ($script:CellCopied) {
            # Put back unless a window of another app owns the clipboard now.
            $owner = [HomesKZ.Native]::ClipOwnerPid()
            if ($owner -ne 0 -and $owner -ne $script:CellPid) { Write-Warning 'the clipboard was changed during the read: the text before it is not put back' }
            elseif (-not [HomesKZ.Native]::SetClipboardText($saved)) { Write-Warning 'could not put the text back on the clipboard' }
        }
        [HomesKZ.Native]::ReleaseClipOwner()
    }
    return $r
}

# One line of each item: 「番号 内容（問題箇所）」.
function Format-HkzCheckItem($Items) {
    @($Items | ForEach-Object { ('{0} {1}' -f $_.Number, (Format-HkzCellLine $_.Text)) + $(if ($_.Place) { "（$(Format-HkzCellLine $_.Place)）" } else { '' }) })
}

# ---------------------------------------------------------------- drawings (#24, #26)

# The drawings of the CAD input and 伏図 screens are drawn by HomesKZ2 itself:
# nothing in them can be chosen by name. The commands below click them at a
# point worked out from the grid numbers (docs/survey-results.md 16, 18), with
# messages posted to the drawing's window only (PostMessage).

# The size of one grid of the drawings, in mm (モジュール 910). Projects of
# another module (such as 1000) are not surveyed: the commands document it.
$script:GridMm = 910

# Messages HomesKZ2 shows after an edit of the drawing that only tell what it
# reset (parts of their text): OK. Each must be closed before the next click
# (docs/survey-results.md 18: clicks sent while one is open are lost).
$script:EditNotices = @('梁せい計算の結果がリセットされました。', '構造計算結果がリセットされました。', '許容応力度計算の結果がリセットされました。')

# The drawing of the screen shown in the main window $Main: the window next to
# the two scroll bars (one across as wide as it, one down as high as it; their
# parent is the drawing's parent), whose positions are the grid numbers at its
# left and top edges, and the scale chosen in the combo box of 1/20 to 1/250
# (not the one of the grid division, which also shows 1/…). Returns Hwnd,
# Parent, HBar, VBar, ProcessId, Scale (the denominator), PixelsPerGrid, Left,
# Top (the grid numbers at the edges), HPage, VPage, HMax, VMax (of the scroll
# bars) and Width and Height (pixels).
function Get-HkzPlanView($Main) {
    # The pixels of the drawing and those this process reads agree at 100 % (96 DPI),
    # or at any scaling while this process is not DPI-aware (seen at 125 %, #6).
    $dpi = [HomesKZ.Native]::SystemDpi()
    if ($dpi -ne 96 -and -not [HomesKZ.Native]::DpiUnaware) { throw (New-Object System.NotSupportedException "this PowerShell is DPI-aware and the display is at $dpi DPI, not 96 (100 %): start a new PowerShell and import HomesKZ first") }
    $kids = @(Get-HkzChild $Main.Hwnd)
    $found = @()
    foreach ($g in @($kids | Where-Object { $_.Visible -and $_.Class -like '*SCROLLBAR*' } | Group-Object { $_.Parent })) {
        $hbar = @($g.Group | Where-Object { $_.Rect[2] -gt $_.Rect[3] })
        $vbar = @($g.Group | Where-Object { $_.Rect[3] -gt $_.Rect[2] })
        if ($hbar.Count -ne 1 -or $vbar.Count -ne 1) { continue }
        $parent = $hbar[0].Parent
        foreach ($v in @($kids | Where-Object { $_.Visible -and $_.Parent -eq $parent -and $_.Class -like 'WindowsForms10.Window.8.*' -and $_.Rect[2] -eq $hbar[0].Rect[2] -and $_.Rect[3] -eq $vbar[0].Rect[3] })) {
            $found += , @($v, $hbar[0], $vbar[0])
        }
    }
    if ($found.Count -ne 1) { throw (New-HkzError "expected 1 drawing (a window beside 2 scroll bars) in '$($Main.Title)', found $($found.Count)") }
    $view, $hbar, $vbar = $found[0]
    $hs = [HomesKZ.Native]::ScrollInfo($hbar.Hwnd)
    $vs = [HomesKZ.Native]::ScrollInfo($vbar.Hwnd)
    if (-not $hs -or -not $vs) { throw (New-HkzError 'cannot read the scroll bars of the drawing') }
    $scales = @($kids | Where-Object { $_.Visible -and $_.Class -like '*COMBOBOX*' } | ForEach-Object {
            $items = @([HomesKZ.Native]::ComboItems($_.Hwnd))
            $cur = [HomesKZ.Native]::ComboCur($_.Hwnd)
            if ($items -ccontains '1/100' -and $cur -ge 0 -and $cur -lt $items.Count -and $items[$cur] -match '^1/(\d+)$') { [int]$Matches[1] }
        })
    if ($scales.Count -ne 1) { throw (New-HkzError "expected 1 scale (a combo box of 1/20 to 1/250) in '$($Main.Title)', found $($scales.Count)") }
    $size = [HomesKZ.Native]::ClientSize($view.Hwnd)
    [pscustomobject]@{
        Hwnd          = $view.Hwnd
        Parent        = $view.Parent
        HBar          = $hbar.Hwnd
        VBar          = $vbar.Hwnd
        ProcessId     = $Main.ProcessId
        Scale         = $scales[0]
        PixelsPerGrid = $script:GridMm / $scales[0] * 96 / 25.4
        Left          = $hs[3]
        Top           = $vs[3]
        HPage         = $hs[2]
        VPage         = $vs[2]
        HMin          = $hs[0]
        VMin          = $vs[0]
        HMax          = $hs[1]
        VMax          = $vs[1]
        Width         = $size[0]
        Height        = $size[1]
    }
}

# Whether grid ($X, $Y) is shown in $View at least $Margin pixels from its edges.
function Test-HkzPlanVisible($View, [double]$X, [double]$Y, [int]$Margin) {
    $px = ($X - $View.Left) * $View.PixelsPerGrid
    $py = ($Y - $View.Top) * $View.PixelsPerGrid
    return ($px -ge $Margin -and $py -ge $Margin -and $px -lt $View.Width - $Margin -and $py -lt $View.Height - $Margin)
}

# Scrolls the drawing of $Main, if needed, so that grid ($X, $Y) is shown (a
# page around it), and returns the drawing (Get-HkzPlanView). Throws an
# ArgumentException for a grid outside the drawing. $Ends: more points
# (x1, y1, x2, y2, ...) that must be shown too (the ends of a span whose
# middle is X, Y): if one is not, the drawing is centred on X, Y.
function Show-HkzPlanPoint($Main, [double]$X, [double]$Y, [int]$TimeoutSeconds = 60, [double[]]$Ends = @()) {
    # Choosing a storey can move the pos a moment later: wait until it stays.
    $view = Get-HkzPlanView $Main
    $pos = Wait-HkzScrollSettled $view @($view.Left, $view.Top) 1000
    if ($pos[0] -ne $view.Left -or $pos[1] -ne $view.Top) { $view = Get-HkzPlanView $Main }
    $margin = [int][Math]::Ceiling($view.PixelsPerGrid / 2)
    $endsShown = $true
    for ($i = 0; $i + 1 -lt $Ends.Count; $i += 2) { if (-not (Test-HkzPlanVisible $view $Ends[$i] $Ends[$i + 1] 1)) { $endsShown = $false } }
    if ($endsShown -and (Test-HkzPlanVisible $view $X $Y $margin)) { return $view }
    if ($X -lt $view.HMin -or $Y -lt $view.VMin -or $X -gt $view.HMax + 1 -or $Y -gt $view.VMax + 1) {
        throw (New-Object System.ArgumentException "grid ($X, $Y) is outside the drawing ($($view.HMin)–$($view.HMax + 1), $($view.VMin)–$($view.VMax + 1))")
    }
    $want = @(
        [int][Math]::Max($view.HMin, [Math]::Min($view.HMax - $view.HPage + 1, [Math]::Floor($X - $view.HPage / 2)))
        [int][Math]::Max($view.VMin, [Math]::Min($view.VMax - $view.VPage + 1, [Math]::Floor($Y - $view.VPage / 2)))
    )
    # Steps of a page, then of a line, each waited for (the pos read back is
    # the one HomesKZ2 set when it handled the step and redrew).
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $pos = @($view.Left, $view.Top)
    while ($pos[0] -ne $want[0] -or $pos[1] -ne $want[1]) {
        if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "the drawing did not scroll to $($want -join ', ') within $TimeoutSeconds s (it is at $($pos -join ', '))") }
        $dx = $want[0] - $pos[0]
        $dy = $want[1] - $pos[1]
        if ($dx -ne 0) { [HomesKZ.Native]::ScrollStep($view.Parent, $view.HBar, $true, $dx -gt 0, [Math]::Abs($dx) -ge $view.HPage) }
        if ($dy -ne 0) { [HomesKZ.Native]::ScrollStep($view.Parent, $view.VBar, $false, $dy -gt 0, [Math]::Abs($dy) -ge $view.VPage) }
        # The next step only after HomesKZ2 has moved the pos for this one (a
        # posted step can be handled after a sent message is answered). A step
        # that does not move it: HomesKZ2's end of the bar, go on from there.
        $was = $pos
        $pos = Wait-HkzScrollSettled $view $pos 2000
        $atEnd = { param($p, $min, $max, $page, $d) ($d -gt 0 -and $p -ge $max - $page + 1) -or ($d -lt 0 -and $p -le $min) -or $d -eq 0 }
        if ($pos[0] -eq $was[0] -and $pos[1] -eq $was[1] -and (& $atEnd $pos[0] $view.HMin $view.HMax $view.HPage $dx) -and (& $atEnd $pos[1] $view.VMin $view.VMax $view.VPage $dy)) { break }
    }
    $view = Get-HkzPlanView $Main
    if (-not (Test-HkzPlanVisible $view $X $Y $margin)) {
        throw (New-Object System.ArgumentException "grid ($X, $Y) is too near the edge of the drawing to be clicked")
    }
    return $view
}

# The scroll positions (across, down) of the drawing $View, read from its
# scroll bars after they have moved from $From (if they do within $Ms) and
# then stayed the same for 300 ms.
function Wait-HkzScrollSettled($View, [int[]]$From, [int]$Ms) {
    $read = { @([HomesKZ.Native]::ScrollInfo($View.HBar)[3], [HomesKZ.Native]::ScrollInfo($View.VBar)[3]) }
    $deadline = [DateTime]::UtcNow.AddMilliseconds($Ms)
    $pos = & $read
    while ($pos[0] -eq $From[0] -and $pos[1] -eq $From[1] -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 50
        $pos = & $read
    }
    $still = [DateTime]::UtcNow
    while (([DateTime]::UtcNow - $still).TotalMilliseconds -lt 300) {
        Start-Sleep -Milliseconds 50
        $now = & $read
        if ($now[0] -ne $pos[0] -or $now[1] -ne $pos[1]) { $pos = $now; $still = [DateTime]::UtcNow }
    }
    return $pos
}

# The point (client pixels of the drawing $View) of grid ($X, $Y), moved by
# $Shift pixels (x, y). Throws if it is not in the part of the drawing shown.
function Get-HkzPlanPoint($View, [double]$X, [double]$Y, [int[]]$Shift = @(0, 0)) {
    $px = [int][Math]::Round(($X - $View.Left) * $View.PixelsPerGrid) + $Shift[0]
    $py = [int][Math]::Round(($Y - $View.Top) * $View.PixelsPerGrid) + $Shift[1]
    if ($px -lt 0 -or $py -lt 0 -or $px -ge $View.Width -or $py -ge $View.Height) {
        throw (New-HkzError "grid ($X, $Y) is not in the part of the drawing shown (from $($View.Left), $($View.Top))")
    }
    return @($px, $py)
}

# Get-HkzPlanPoint for one end of a span whose middle was shown with
# Show-HkzPlanPoint: an end off the screen is an ArgumentException (the span is
# longer than the drawing shows at once).
function Get-HkzPlanSpanPoint($View, [double]$X, [double]$Y) {
    $px = [int][Math]::Round(($X - $View.Left) * $View.PixelsPerGrid)
    $py = [int][Math]::Round(($Y - $View.Top) * $View.PixelsPerGrid)
    if ($px -lt 0 -or $py -lt 0 -or $px -ge $View.Width -or $py -ge $View.Height) {
        throw (New-Object System.ArgumentException "grid ($X, $Y) is off the screen when the middle of the span is shown: the two points must fit in the drawing shown at once")
    }
    return @($px, $py)
}

# The drop-down windows of process $ProcId: visible top-level windows of the
# class WindowsForms10.Window.20808.* (WinForms ToolStripDropDown: the context
# menu of the drawings, also the drop-downs of the menu bar; UI Automation
# does not list them under the desktop).
function Get-HkzDropDown([int]$ProcId) {
    @([HomesKZ.Native]::TopWindows([uint32]$ProcId) | Where-Object { [HomesKZ.Native]::Cls($_) -like 'WindowsForms10.Window.20808.*' })
}

# The context menu that opened in process $ProcId: a drop-down window
# (Get-HkzDropDown) other than those in $Before (open before the click), with
# the names of its visible items (MSAA). Or $null.
function Get-HkzContextMenu([int]$ProcId, [IntPtr[]]$Before = @(), [switch]$KeepOpen) {
    foreach ($h in @(Get-HkzDropDown $ProcId)) {
        if ($Before -notcontains $h) {
            try { $names = [HomesKZ.Native]::MenuItemNames($h, 10000) }
            catch {
                # -KeepOpen: the caller reads it again (it may still be being made).
                if ($KeepOpen) { return [pscustomobject]@{ Hwnd = $h; Names = @() } }
                [HomesKZ.Native]::PostKey($h, 0x1B); throw   # do not leave it open
            }
            if ($null -eq $names) {
                [HomesKZ.Native]::PostKey($h, 0x1B)   # do not leave it open
                throw (New-HkzError 'the items of the context menu could not be read (MSAA) within 10 s')
            }
            return [pscustomobject]@{ Hwnd = $h; Names = @($names) }
        }
    }
    return $null
}

# Right-clicks the drawing $View at $Point and returns the context menu that
# opens (Get-HkzContextMenu), or $null if none opens within 5 s (nothing there
# has one). Throws if a menu opens whose items cannot be read (closing it). The menu is left open: choose an item (Invoke-HkzContextMenuItem)
# or close it (Close-HkzContextMenu).
function Open-HkzContextMenu($View, [int[]]$Point) {
    # A menu closed just before may still be fading: wait until it is gone, so
    # that a new menu shown in the same window is not taken for an old one.
    $before = @(Get-HkzDropDown $View.ProcessId)
    $deadline = [DateTime]::UtcNow.AddSeconds(2)
    while ($before.Count -gt 0 -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 100
        $before = @(Get-HkzDropDown $View.ProcessId)
    }
    # A menu shown again reuses its window: one still open would hide the new one.
    if ($before.Count -gt 0) { throw (New-HkzError 'a menu of HomesKZ2 is still open') }
    # The drawing must take the click: its thread answers (it is not blocked)
    # and no message of HomesKZ2 is open.
    if (-not [HomesKZ.Native]::Idle($View.Hwnd, 5000)) { throw (New-HkzError 'the drawing does not answer (HomesKZ2 is busy)') }
    $m = @(Get-HkzMessage $View.ProcessId)
    $m += @($script:EditNotices | ForEach-Object { Find-HkzWindowWithText $View.ProcessId $_ } | ForEach-Object { [pscustomobject]@{ Text = (Get-HkzWindowText $_) } })
    if ($m.Count -gt 0) { throw (New-HkzError "cannot click the drawing while HomesKZ2 shows: $($m[0].Text)") }
    [HomesKZ.Native]::PostRightClick($View.Hwnd, $Point[0], $Point[1])
    # A sent WM_NULL is answered before the posted messages waiting in the queue
    # are handled, so this does not tell that the click was handled: the menu
    # is waited for 5 s.
    if (-not [HomesKZ.Native]::Idle($View.Hwnd, 5000)) { throw (New-HkzError 'the drawing does not answer after the right click') }
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    $menu = $null
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 200
        $menu = Get-HkzContextMenu $View.ProcessId $before -KeepOpen
        if ($menu -and $menu.Names.Count -gt 0) { return $menu }
    }
    # A menu whose items could not be read: close it, so it does not stay.
    if ($menu) {
        [HomesKZ.Native]::PostKey($menu.Hwnd, 0x1B)
        Start-Sleep -Milliseconds 300
        if ([HomesKZ.Native]::IsWindowVisible($menu.Hwnd)) { throw (New-HkzError 'a context menu opened, but its items could not be read and it did not close') }
        throw (New-HkzError 'a context menu opened, but its items could not be read (MSAA)')
    }
    # A click handled later still opens its menu: look once more and close it.
    Start-Sleep -Milliseconds 1000
    foreach ($h in @(Get-HkzDropDown $View.ProcessId | Where-Object { $before -notcontains $_ })) { [HomesKZ.Native]::PostKey($h, 0x1B) }
    return $null
}

# Chooses the item $Name of the context menu $Menu (MSAA default action).
# On failure the menu is closed (Esc) before throwing, so it does not stay open.
function Invoke-HkzContextMenuItem($Menu, [string]$Name) {
    $chosen = $false
    try { $chosen = [HomesKZ.Native]::MenuChoose($Menu.Hwnd, $Name, $script:ActionWaitMs) }
    catch { [HomesKZ.Native]::PostKey($Menu.Hwnd, 0x1B); throw }
    if (-not $chosen) {
        [HomesKZ.Native]::PostKey($Menu.Hwnd, 0x1B)
        throw (New-HkzError "no item '$Name' in the context menu (items: $($Menu.Names -join ', '))")
    }
    # A chosen item closes the menu; one still open after 3 s: the choice
    # did not take (MSAA failed): close it and say so.
    $deadline = [DateTime]::UtcNow.AddSeconds(3)
    while ([HomesKZ.Native]::IsWindow($Menu.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Menu.Hwnd)) {
        if ([DateTime]::UtcNow -gt $deadline) {
            [HomesKZ.Native]::PostKey($Menu.Hwnd, 0x1B)
            throw (New-HkzError "the context menu stayed open after '$Name' was chosen")
        }
        Start-Sleep -Milliseconds 100
    }
}

# Closes the context menu $Menu without changing anything: its item
# 「キャンセル」 if it has one, else Esc. Best effort.
function Close-HkzContextMenu($Menu) {
    if (-not $Menu) { return }
    try {
        if ($Menu.Names -ccontains 'キャンセル') { $null = [HomesKZ.Native]::MenuChoose($Menu.Hwnd, 'キャンセル', $script:ActionWaitMs) }
        else { [HomesKZ.Native]::PostKey($Menu.Hwnd, 0x1B) }
        $deadline = [DateTime]::UtcNow.AddSeconds(3)
        while ([HomesKZ.Native]::IsWindow($Menu.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Menu.Hwnd)) {
            if ([DateTime]::UtcNow -gt $deadline) { [HomesKZ.Native]::PostKey($Menu.Hwnd, 0x1B); Write-Verbose 'the context menu is still open'; break }
            Start-Sleep -Milliseconds 100
        }
    } catch { Write-Verbose "could not close the context menu: $_" }
}

# The names of the items of the context menu at $Point of the drawing $View
# (empty if none opens); the menu is closed again.
function Read-HkzContextMenu($View, [int[]]$Point) {
    $menu = Open-HkzContextMenu $View $Point
    if (-not $menu) { return @() }
    $names = $menu.Names
    Close-HkzContextMenu $menu
    return $names
}

# The names of the items of the context menu at $Point after an edit: first
# closes the reset notices (Complete-HkzEdit), and if no menu opens while a
# message has come meanwhile (a click sent while a message is open is lost),
# closes it and right-clicks again (3 times at most). No menu is taken only
# when two right-clicks in a row open none with no message open. Throws if a
# message is still open after that.
function Read-HkzContextMenuAfterEdit($View, [int[]]$Point) {
    $empty = 0
    for ($try = 0; $try -lt 4; $try++) {
        Complete-HkzEdit $View.ProcessId
        try { $names = @(Read-HkzContextMenu $View $Point) }
        catch {
            # A notice came after Complete-HkzEdit: close it on the next turn.
            if ($_.Exception.Message.StartsWith('cannot click the drawing while', [StringComparison]::Ordinal)) { continue }
            throw
        }
        if ($names.Count -gt 0) { return $names }
        # Two empty reads in a row with nothing open: a message or a reset
        # notice (by its text, whatever its title) makes the read not count.
        $open = @(Get-HkzMessage $View.ProcessId).Count + @($script:EditNotices | ForEach-Object { Find-HkzWindowWithText $View.ProcessId $_ }).Count
        if ($open -gt 0) { $empty = 0; continue }
        if (++$empty -ge 2) { return $names }
    }
    # Not two empty reads with nothing open: the edit could not be checked.
    $m = @(Get-HkzMessage $View.ProcessId)
    if ($m.Count -gt 0) { Close-HkzMessage $m[0]; throw (New-HkzError "cannot check the edit: HomesKZ2 says: $($m[0].Text)") }
    throw (New-HkzError 'cannot check the edit: the drawing did not take the right clicks')
}

# Waits $Ms for the messages that follow an edit of the drawing: those that
# only tell what was reset ($script:EditNotices) are closed with OK (and the
# wait starts again); any other is closed and thrown.
function Complete-HkzEdit([int]$ProcId, [int]$Ms = 1500) {
    $notices = @($script:EditNotices) + $script:StairNotice
    $deadline = [DateTime]::UtcNow.AddMilliseconds($Ms)
    $tries = @{}   # notice window -> OK pressed, over the turns
    # Presses OK on a notice; the wait starts again. A notice that stays after
    # 3 presses is thrown (the wait would never end).
    $pressed = @{} # notice window -> when OK was last pressed
    $answer = {
        param($w, [string]$Text)
        # One just answered may take a moment to close: not pressed again for 2 s.
        if ($pressed.ContainsKey($w.Hwnd) -and ([DateTime]::UtcNow - $pressed[$w.Hwnd]).TotalSeconds -lt 2) { return }
        $tries[$w.Hwnd] = 1 + $(if ($tries.ContainsKey($w.Hwnd)) { $tries[$w.Hwnd] } else { 0 })
        if ($tries[$w.Hwnd] -gt 3) { throw (New-HkzError "a notice of HomesKZ2 does not close: $Text") }
        $pressed[$w.Hwnd] = [DateTime]::UtcNow
        # The caution of a storey without stairs is about the data: told once.
        if ($tries[$w.Hwnd] -eq 1 -and (Test-HkzTextHas $Text $script:StairNotice)) { Write-Warning (Get-HkzWindowText $w) }
        Write-Verbose "$Text -> OK ($($w.Title))"
        try { $null = Invoke-HkzButton $w 'OK' } catch { Write-Verbose "could not press OK: $_" }
        Set-Variable -Name deadline -Scope 1 -Value ([DateTime]::UtcNow.AddMilliseconds($Ms))
    }
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 300
        # The notices by their text, whatever the title of their window; each
        # once a turn (a window being closed can still be listed).
        $done = @()
        foreach ($n in $notices) {
            foreach ($w in @(Find-HkzWindowWithText $ProcId $n)) {
                if ($done -contains $w.Hwnd) { continue }
                $done += $w.Hwnd
                & $answer $w $n
            }
        }
        foreach ($m in @(Get-HkzMessage $ProcId)) {
            if ($done -contains $m.Hwnd -or -not [HomesKZ.Native]::IsWindowVisible($m.Hwnd)) { continue }
            if (@($notices | Where-Object { $m.Text.Contains($_) }).Count -gt 0) {
                & $answer ([pscustomobject]@{ Hwnd = $m.Hwnd; Title = $m.Title }) $m.Text
                continue
            }
            Close-HkzMessage $m
            throw (New-HkzError "HomesKZ2 says: $($m.Text)")
        }
    }
}

# The CAD input screen (Ver.5.20, 100 %; docs/survey-results.md 18): ［CAD］ of
# the input screens, else the image button 「CAD基本入力」 (104 x 50 at 272,81)
# of the menu screen; it has ［壁材種］ ［筋かい］ ［柱］ (and not the buttons of the
# 伏図 screen, which shows the same drawing window).
$script:CadScreen = @{ Name = 'CAD入力'; Button = 'CAD'; Image = @(104, 50, 272, 81); Has = @('壁材種', '筋かい', '柱'); HasNot = @('梁せい計算', '伏図・計算書') }

# Shows the CAD input screen with no kind of input going on, and the storey
# $Storey (1 to 3; 0: as it is). Returns the main window.
# The screen of ［柱･水平面］ (it has ［火打構面］; Add-HkzHorizontalBrace leaves it)
# has the buttons of the CAD screen too, but its drawing opens no context menu
# and the edits of walls are refused there (docs/survey-results.md 42): unless
# $KeepScreen, ［CAD］ goes back to the CAD screen. That screen has its own undo
# list, so $KeepScreen for the commands that read only (Get-HkzGridLine): an
# Undo-HkzEdit after them still undoes the 火打構面.
function Enter-HkzCadScreen($Main, [int]$Storey, [int]$TimeoutSeconds, [switch]$KeepScreen) {
    $Main = Enter-HkzCalcScreen $Main $TimeoutSeconds $script:CadScreen
    $onPlane = { @(Get-HkzChild $Main.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Visible -and $_.Text -and ($_.Text -replace '\s', '') -ceq '火打構面' }).Count -gt 0 }
    if (-not $KeepScreen -and (& $onPlane)) {
        $null = Invoke-HkzButton $Main 'CAD'
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        while (& $onPlane) {
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "the screen of ［柱･水平面］ is still shown $TimeoutSeconds s after ［CAD］") }
            Start-Sleep -Milliseconds 300
        }
        Complete-HkzEdit $Main.ProcessId 500
    }
    Exit-HkzCadInput $Main $TimeoutSeconds
    if ($Storey) { Select-HkzStorey $Main $Storey }
    return $Main
}

# Ends the kind of input chosen on the CAD input screen (such as ［柱］, which
# goes on until another is chosen): Esc and right clicks do not end it, closing
# the window 「壁材種」 does (docs/survey-results.md 18). So opens it with
# ［壁材種］ and closes it (WM_CLOSE).
function Exit-HkzCadInput($Main, [int]$TimeoutSeconds) {
    Close-HkzWindow (Open-HkzWallKind $Main $TimeoutSeconds)
}

# Presses ［壁材種］ of the CAD input screen and returns its window. On the screen
# of ［柱･水平面］, ［壁材種］ stays on (MSAA state checked) after its window is
# closed, and pressing it then opens no window: ［柱］ first turns it off
# (docs/survey-results.md 41). Only there (it has ［火打構面］): elsewhere ［柱］
# was not tried in this state.
function Open-HkzWallKind($Main, [int]$TimeoutSeconds) {
    $kids = @(Get-HkzChild $Main.Hwnd | Where-Object { Test-HkzButton $_ })
    $kind = @($kids | Where-Object { $_.Text -ceq '壁材種' })
    $plane = @($kids | Where-Object { $_.Visible -and $_.Text -and ($_.Text -replace '\s', '') -ceq '火打構面' }).Count -gt 0
    if ($plane -and $kind.Count -eq 1 -and ($s = [HomesKZ.Native]::AccState($kind[0].Hwnd)) -ge 0 -and ($s -band 0x10) -ne 0) {
        $null = Invoke-HkzButton $Main '柱'
        Start-Sleep -Milliseconds 500
    }
    $null = Invoke-HkzButton $Main '壁材種'
    return (Wait-HkzExactWindow '壁材種' $Main.ProcessId $TimeoutSeconds)
}

# Chooses the storey $Storey with the radio buttons 「1階 」 「2階 」 「3階 」
# above the drawing (disabled for a storey the building does not have).
function Select-HkzStorey($Main, [int]$Storey) {
    $r = @(Get-HkzChild $Main.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -and $_.Text.Trim() -ceq "${Storey}階" })
    if ($r.Count -ne 1) { throw (New-HkzError "expected 1 radio button '${Storey}階' in '$($Main.Title)', found $($r.Count)") }
    if (-not $r[0].Enabled) { throw (New-Object System.ArgumentException "the building has no storey $Storey") }
    $on = { $s = [HomesKZ.Native]::AccState($r[0].Hwnd); $s -ge 0 -and ($s -band 0x10) -ne 0 }
    if (& $on) { return }
    $null = Invoke-HkzPress $r[0].Hwnd
    Start-Sleep -Milliseconds 500
    if (-not (& $on)) { throw (New-HkzError "storey $Storey is not chosen after its radio button was pressed") }
}

# ---------------------------------------------------------------- lock (#11)

# HomesKZ2 shows one screen at a time, so two commands operating it at once
# would mix their steps. Each command holds this named mutex while it operates
# HomesKZ2 (after its argument checks); a command that cannot take it at once
# fails without touching HomesKZ2. Local\ is per logon session, which is where
# the windows of HomesKZ2 can be operated from. A sequence of commands (open,
# import, calculate, …) is not locked as a whole: the caller runs it.
$script:LockName = 'Local\HomesKZ.Module.Operation'

# Takes the lock or throws. Returns the mutex for Exit-HkzLock.
# The file versions of HomesKZ2.exe whose drawn tables (the entity table of
# 「IFC読込設定」) were checked on a real machine: Ver.5.16A and Ver.5.20 (#5).
$script:CheckedVersions = @('5.1.6.1', '5.2.0.0')

# Warns when HomesKZ2 (process $ProcessId) is of a version whose drawn tables
# were not checked: their columns are found at fixed places (Set-HkzTableChoice
# stops when the opened box is not in the last column, but cannot tell why).
# Says nothing when the version cannot be read.
function Test-HkzTableVersion([int]$ProcessId) {
    try { $path = (Get-Process -Id $ProcessId -ErrorAction Stop).Path } catch { $path = $null }
    if (-not $path) { Write-Verbose "the version of HomesKZ2 (process $ProcessId) could not be read"; return }
    $version = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($path).FileVersion
    if ($version -and $script:CheckedVersions -notcontains $version.Trim()) {
        Write-Warning "HomesKZ2 $version was not checked with this module (checked: $($script:CheckedVersions -join ', ')); the columns of its tables may be elsewhere (#5)"
    }
}

# The text of the start screen when no license is found (docs/screens.md, #13).
$script:NoLicenseText = '選択可能なライセンスが見つかりませんでした'

# Throws when the start screen $Welcome says that no license is found.
function Test-HkzLicense($Welcome) {
    $text = (@(Get-HkzChild $Welcome.Hwnd | Where-Object { Test-HkzLabel $_ } | ForEach-Object Text) -join ' ') -replace '\s+', ' '
    if (Test-HkzTextHas $text $script:NoLicenseText) {
        throw (New-HkzError "HomesKZ2 found no license ('$($text.Trim())'): attach the USB key or make the network key reachable, close HomesKZ2, then run the command again")
    }
}

function Enter-HkzLock {
    $m = New-Object System.Threading.Mutex($false, $script:LockName)
    $taken = $false
    try { $taken = $m.WaitOne(0) }
    catch {
        # Its holder exited without releasing it: this thread has it now.
        $ex = $_.Exception
        if ($ex -is [System.Management.Automation.MethodInvocationException]) { $ex = $ex.InnerException }
        if ($ex -isnot [System.Threading.AbandonedMutexException]) { $m.Dispose(); throw }
        $taken = $true
    }
    if (-not $taken) {
        $m.Dispose()
        throw (New-HkzError 'HomesKZ2 is being operated by another HomesKZ command (in this or another PowerShell); try again when it has finished')
    }
    return $m
}

function Exit-HkzLock($Mutex) {
    if (-not $Mutex) { return }
    try { $Mutex.ReleaseMutex() } finally { $Mutex.Dispose() }
}

# The absolute path of $Path, which may be relative to the current folder of
# PowerShell (not that of the process, which [IO.Path]::GetFullPath takes) and
# need not exist. $Cmdlet: the $PSCmdlet of the command.
function Resolve-HkzPath($Cmdlet, [string]$Path) {
    $provider = $null; $drive = $null
    try { $full = $Cmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive) }
    catch { throw (New-Object System.ArgumentException "Path cannot be used: $Path ($($_.Exception.GetBaseException().Message))") }
    if ($provider.Name -cne 'FileSystem') { throw (New-Object System.ArgumentException "Path must be a file, not of $($provider.Name): $Path") }
    return $full
}

# The arguments of a command, for the text of -WhatIf and -Confirm.
function Format-HkzArgument($Bound) {
    $skip = @('ProcessId', 'TimeoutSeconds', 'Path') + [System.Management.Automation.Cmdlet]::CommonParameters + [System.Management.Automation.Cmdlet]::OptionalCommonParameters
    $text = @(foreach ($k in $Bound.Keys) {
            if ($skip -contains $k) { continue }
            $v = $Bound[$k]
            if ($v -is [switch]) { if ($v) { "-$k" } else { "-${k}:`$false" }; continue }
            if ($v -is [System.Collections.IDictionary]) { $v = @(foreach ($n in $v.Keys) { "$n=$($v[$n])" }) }
            "-$k $(@($v) -join ', ')"
        })
    if ($text.Count -eq 0) { return '' }
    return "（$($text -join ' ')）"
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
The path of the .HK5 file.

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
    $Path = Resolve-HkzPath $PSCmdlet $Path
    if (-not [System.IO.Path]::IsPathRooted($Exe)) { $Exe = Resolve-HkzPath $PSCmdlet $Exe }
    if ([System.IO.Path]::GetExtension($Path) -ine '.hk5') { throw (New-Object System.ArgumentException 'Path must be a .HK5 file.') }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (New-Object System.ArgumentException "No such file: $Path") }
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw (New-HkzError "HomesKZ2.exe not found: $Exe") }
    # Outside the desktop of a signed-in user, HomesKZ2 exits at once (#13).
    $why = Test-HkzDesktop
    if ($why) { throw (New-HkzError "HomesKZ2 needs the desktop of the signed-in user: $why. Run the command in that user's desktop session (docs/tools.md).") }

    $lock = Enter-HkzLock
    try {
        $p = [System.Diagnostics.Process]::Start((New-HkzStartInfo $Exe $Path))
        Write-Verbose "started HomesKZ2 (process $($p.Id))"

        # The start screen: ［起動］ is an image button without text (docs/screens.md).
        # After HomesKZ2 ended abnormally, it first asks whether to restore the
        # data it kept (「…このデータを復元しますか？」): not answered here (#12).
        $welcome = Wait-HkzWindow -Title 'ようこそ' -ProcessId $p.Id -TimeoutSeconds $TimeoutSeconds -StopOn @('復元しますか') -LeaveLate
        # Without a license (USB key or network key), the start screen shows
        # 「選択可能なライセンスが見つかりませんでした。」 and does not go on
        # (docs/screens.md, Ver.5.16A): thrown at once (#13; not seen since this
        # check), also while looking for ［起動］, which may differ then. A text
        # that comes after the press is found by the wait below (-StopOn).
        $deadline = [DateTime]::UtcNow.AddMilliseconds($script:FindWaitMs)
        while ($true) {
            Test-HkzLicense $welcome
            try { $start = Find-HkzButtonAt $welcome -PanelWidth 974 -PanelHeight 83 -Width 190; break }
            catch { if ([DateTime]::UtcNow -gt $deadline) { throw } }
            Start-Sleep -Milliseconds 250
        }
        $null = Invoke-HkzPress $start
        Write-Verbose 'pressed ［起動］'

        $done = Wait-HkzWindow -Label 'データを開きました。' -ProcessId $p.Id -TimeoutSeconds $TimeoutSeconds -StopOn @('復元しますか', $script:NoLicenseText)
        $null = Invoke-HkzButton $done 'OK'
        Write-Verbose 'closed 「データを開きました。」'
        # Data of Ver.5.10x or older: the notice of グレー本2025年版 comes about 0.1 s
        # later (Ver.5.20, #32). Closed (Get-HkzMessage) within 2 s.
        $until = [DateTime]::UtcNow.AddSeconds(2)
        while ([DateTime]::UtcNow -lt $until) { Start-Sleep -Milliseconds 200; $null = @(Get-HkzMessage $p.Id) }

        [pscustomobject]@{
            ProcessId = $p.Id
            Path      = $Path
            Title     = (Find-HkzRetry { Get-HkzMainWindow $p.Id }).Title
        }
    } finally { Exit-HkzLock $lock }
}

# The radio button of 「IFC読込設定」 that reads into the chosen plan of the open
# data (Ver.5.20; the other, 「データを新規作成してプラン1に読み込む」, is chosen when it opens).
$script:IfcIntoCurrent = '現在のデータの選択中のプランに読み込む'

# The heights of 「天端の基準を選択」, from the bottom, for each number of storeys
# (Ver.5.16A; docs/screens.md), and the storeys of the IFC they take by default.
$script:IfcHeights = @{
    1 = @('土台天端', '1階床', '1階小屋梁天端')
    2 = @('土台天端', '1階床', '2階床梁天端', '2階床', '2階小屋梁天端')
    3 = @('土台天端', '1階床', '2階床梁天端', '2階床', '3階床梁天端', '3階床', '3階小屋梁天端')
}
function Get-HkzIfcDefaultLevel([int]$Storeys) {
    $names = @{ '土台天端' = 'FD'; '1階床' = '1F'; '2階床梁天端' = '2B'; '2階床' = '2F'; '3階床梁天端' = '3B'; '3階床' = '3F' }
    $levels = @{}
    foreach ($k in $script:IfcHeights[$Storeys]) { $levels[$k] = if ($names.ContainsKey($k)) { $names[$k] } else { 'RF' } }
    return $levels
}

# The names of the IfcBuildingStorey of an IFC file (the third attribute).
function Get-HkzIfcStoreyName([string]$Path) {
    $rx = [regex]"=\s*IFCBUILDINGSTOREY\s*\(((?:'(?:[^']|'')*'|[^;'])*)\)\s*;"
    foreach ($m in $rx.Matches([System.IO.File]::ReadAllText($Path))) {
        $a = ConvertFrom-HkzStepArgument $m.Groups[1].Value
        if ($a.Count -gt 2 -and $null -ne $a[2]) { [string]$a[2] }
    }
}

# The spacings (mm, whether the file is in mm or metres) between the lines of the IfcGrid of an
# IFC file, for each direction: @{ U = @(...); V = @(...) }. Only straight lines
# (IfcPolyline of 2 points or more, IfcLine) of one direction; a direction that cannot
# be read has none.
function Get-HkzIfcGridSpacing([string]$Path) {
    $text = [System.IO.File]::ReadAllText($Path)
    $out = @{ U = @(); V = @() }
    $grid = [regex]::Match($text, "=\s*IFCGRID\s*\(((?:'(?:[^']|'')*'|[^;'])*)\)\s*;")
    if (-not $grid.Success) { return $out }
    # The entities of some references, with one pass over the text.
    $find = {
        param($Refs)
        $ids = @($Refs | Where-Object { $_ -match '^#\d+$' } | ForEach-Object { $_.Substring(1) } | Sort-Object -Unique)
        $map = @{}
        if ($ids.Count -eq 0) { return $map }
        foreach ($m in [regex]::Matches($text, "#($($ids -join '|'))\s*=\s*(\w+)\s*\(((?:'(?:[^']|'')*'|[^;'])*)\)\s*;")) {
            $map['#' + $m.Groups[1].Value] = [pscustomobject]@{ Type = $m.Groups[2].Value.ToUpperInvariant(); Args = (ConvertFrom-HkzStepArgument $m.Groups[3].Value) }
        }
        return $map
    }
    $g = ConvertFrom-HkzStepArgument $grid.Groups[1].Value
    if ($g.Count -lt 9) { return $out }
    foreach ($k in 'U', 'V') {
        $refs = @($g[$(if ($k -eq 'U') { 7 } else { 8 })])
        $axes = & $find $refs
        $curves = & $find @($axes.Values | ForEach-Object { $_.Args[1] })
        $points = & $find @($curves.Values | Where-Object { $_.Type -ceq 'IFCPOLYLINE' } | ForEach-Object { @($_.Args[0]) })
        $lines = @()
        foreach ($c in $curves.Values) {
            if ($c.Type -cne 'IFCPOLYLINE') { $lines = @(); break }
            $ends = @(@($c.Args[0])[0], @($c.Args[0])[-1])
            if (-not $points.ContainsKey($ends[0]) -or -not $points.ContainsKey($ends[1])) { $lines = @(); break }
            $a = @($points[$ends[0]].Args[0]); $b = @($points[$ends[1]].Args[0])
            $lines += , @([double]$a[0], [double]$a[1], [double]$b[0], [double]$b[1])
        }
        if ($lines.Count -lt 2) { continue }
        # The distance of each line from the origin, across the first line.
        $dx = $lines[0][2] - $lines[0][0]; $dy = $lines[0][3] - $lines[0][1]
        $len = [Math]::Sqrt($dx * $dx + $dy * $dy)
        if ($len -eq 0) { continue }
        $at = @($lines | ForEach-Object { ($_[1] * $dx - $_[0] * $dy) / $len } | Sort-Object)
        $out[$k] = @(for ($i = 1; $i -lt $at.Count; $i++) { $at[$i] - $at[$i - 1] })
    }
    # Metres when no span reaches 100 (of mm, none is that short), else mm. Rounded in mm only.
    $max = (@(0) + $out.U + $out.V | Measure-Object -Maximum).Maximum
    $scale = if ($max -lt 100) { 1000 } else { 1 }
    foreach ($k in 'U', 'V') { $out[$k] = @($out[$k] | ForEach-Object { [Math]::Round($_ * $scale, 1) }) }
    return $out
}

# The parts that HomesKZ2 chooses itself at first in the entity table of
# 「IFC読込設定」, by the name the row shows: that of the type of the element, else its
# own (docs/survey-results.md 48, 50). Only names that were seen to do so.
$script:IfcNamedParts = @{
    IFCMEMBER   = '梁|桁|胴差|大引|土台|母屋|棟木|隅木|谷木|火打|筋かい'
    IFCSLAB     = '屋根'
    IFCCOVERING = '屋根'
    IFCBEAM     = '梁|桁|胴差|大引|土台|母屋|棟木|隅木|谷木'
}
# Names of IfcSlab, IfcCovering and IfcMember that were seen to be left unread.
$script:IfcUnreadParts = '垂木|頭つなぎ|根太|束|柱|方杖|破風|鼻隠し|貫|まぐさ|窓台|野地板|床|土間|バルコニー|基礎|天井|外壁'

# Writes a copy of the IFC file $Path into $Folder for reading its beams, and
# returns its path, the number of its IfcBeam (Beams) and of those that
# HomesKZ2 does not take as a part by their name (Unnamed). The entity table of
# 「IFC読込設定」 does not tell the type of a row, but shows 「読み込まない」 at first
# only for IfcBeam, IfcSlab, IfcCovering and IfcMember whose names tell no part
# (docs/survey-results.md 4, 8, 48), which are not read then. In the copy those
# of the last three are IfcBuildingElementProxy, which the table leaves out: the
# rows left at 「読み込まない」 are the beams. The bytes of the rest are kept
# (ISO 8859-1 maps each byte to one character). Dropped: the names of the elements
# changed so that HomesKZ2 may have taken as a part (Japanese or not decoded, and
# not seen to be left unread). Rows: the rows expected for the Unnamed beams
# (the table has one row for each name in a storey; docs/survey-results.md 50).
function New-HkzBeamIfc([string]$Path, [string]$Folder) {
    $enc = [System.Text.Encoding]::GetEncoding(28591)
    # Not ReadAllText, which takes a file with a byte order mark as UTF-8.
    $text = $enc.GetString([System.IO.File]::ReadAllBytes($Path))
    # The attributes of the elements are those of IFC2X3.
    $schema = [regex]::Match($text, "FILE_SCHEMA\s*\(\s*\(\s*'([^']*)'")
    if ($schema.Success -and $schema.Groups[1].Value -notmatch '^\s*IFC2X3') {
        throw (New-Object System.ArgumentException "-Beams reads IFC2X3 files only, not $($schema.Groups[1].Value): $Path")
    }
    $map = Read-HkzStepFile $Path
    $typeName = @{}   # element -> the name of its type
    foreach ($e in @($map.Values | Where-Object { $_.Type -ceq 'IFCRELDEFINESBYTYPE' })) {
        $f = ConvertFrom-HkzStepArgument $e.Args
        if ($f.Count -lt 6 -or -not $map.ContainsKey([string]$f[5])) { continue }
        $t = ConvertFrom-HkzStepArgument $map[[string]$f[5]].Args
        if ($t.Count -gt 2 -and $t[2]) { foreach ($o in @($f[4])) { $typeName[[string]$o] = [string]$t[2] } }
    }
    $storeyOf = @{}   # element -> the storey that contains it
    foreach ($e in @($map.Values | Where-Object { $_.Type -ceq 'IFCRELCONTAINEDINSPATIALSTRUCTURE' })) {
        $f = ConvertFrom-HkzStepArgument $e.Args
        if ($f.Count -gt 5) { foreach ($o in @($f[4])) { $storeyOf[[string]$o] = [string]$f[5] } }
    }
    $named = @{}
    $beams = 0; $unnamed = 0
    $rows = @{}; $dropped = @{}
    foreach ($id in $map.Keys) {
        $type = $map[$id].Type
        if ('IFCBEAM', 'IFCSLAB', 'IFCCOVERING', 'IFCMEMBER' -cnotcontains $type) { continue }
        $f = ConvertFrom-HkzStepArgument $map[$id].Args
        $name = if ($typeName.ContainsKey($id)) { $typeName[$id] } elseif ($f.Count -gt 2) { [string]$f[2] } else { '' }
        if ($script:IfcNamedParts.ContainsKey($type) -and $name -cmatch $script:IfcNamedParts[$type]) { $named[$id] = $true }
        if ($type -ceq 'IFCBEAM') {
            $beams++
            if (-not $named.ContainsKey($id)) {
                $unnamed++
                $row = if ($name) { "$($storeyOf[$id]) $name" } else { $id }
                $rows[$row] = $true
            }
        } elseif (-not $named.ContainsKey($id) -and $name -match '[^\x00-\x7F]' -and $name -cnotmatch $script:IfcUnreadParts) {
            $dropped[$name] = $true
        }
    }
    $rx = [regex]"(#\d+)(\s*=\s*)IFC(SLAB|COVERING|MEMBER)\s*\(((?:'(?:[^']|'')*'|[^;'])*)\)(\s*;)"
    $text = $rx.Replace($text, [System.Text.RegularExpressions.MatchEvaluator] {
            param($m)
            if ($named.ContainsKey($m.Groups[1].Value)) { return $m.Value }
            # The 9th attribute: CompositionType, where IfcSlab and IfcCovering
            # have their PredefinedType and IfcMember has none.
            $a = $m.Groups[4].Value
            if ($m.Groups[3].Value -cne 'MEMBER') { $a = $a.Substring(0, $a.LastIndexOf(',')) }
            $m.Groups[1].Value + $m.Groups[2].Value + 'IFCBUILDINGELEMENTPROXY(' + $a + ',$)' + $m.Groups[5].Value
        })
    $copy = Join-Path $Folder ([System.IO.Path]::GetFileName($Path))
    [System.IO.File]::WriteAllBytes($copy, $enc.GetBytes($text))
    return [pscustomobject]@{ Path = $copy; Beams = $beams; Unnamed = $unnamed; Rows = $rows.Count; Dropped = @($dropped.Keys | Sort-Object) }
}

# The number of storeys to read from the storey names $Names of the IFC and
# -Levels ($null: not given), when -Storeys is not given. An IFC that has some
# of the default names of an upper storey but not all is not guessed: read as
# fewer storeys, the upper ones would be left out without a word from HomesKZ2.
function Resolve-HkzIfcStorey([string[]]$Names, $Levels) {
    if ($Levels) {
        foreach ($n in 3, 2, 1) { if ($Levels.ContainsKey($script:IfcHeights[$n][-1])) { return $n } }
        return 1
    }
    foreach ($n in 3, 2, 1) {
        $need = @((Get-HkzIfcDefaultLevel $n).Values)
        if (@($need | Where-Object { $Names -cnotcontains $_ }).Count -eq 0) {
            $over = @($Names | Where-Object { $_ -cin @('2B', '2F', '3B', '3F') -and $need -cnotcontains $_ })
            if ($over.Count -eq 0) { return $n }
            break
        }
    }
    if (@($Names | Where-Object { $_ -cin @('2B', '2F', '3B', '3F') }).Count -gt 0) {
        throw (New-Object System.ArgumentException "cannot tell the number of storeys from the storeys of the IFC ($($Names -join ', ')): give -Storeys and -Levels.")
    }
    return 1
}

<#
.SYNOPSIS
Reads an IFC2x3 file of 1 to 3 storeys into new data (or the plan of the
open data) with 「IFCファイル読込」.

.DESCRIPTION
Chooses ファイル(F) > IFCファイル読込, closes 「IFC読込について」, opens the file,
and in 「IFC読込設定」 chooses the number of storeys (平屋, 2階建て or 3階建て),
the storeys of the IFC for the heights (each read again after all are
chosen, as choosing one can reset another), and 「通り芯」 for the IfcGrid rows of
the entity table, scrolling it when it has more rows than it shows. Then presses OK,
closes 「建物概要」 and 「IFCファイルを読み込みました。」. The IFC is read into new
data (「データを新規作成してプラン1に読み込む」), or with -IntoCurrentPlan into the
plan chosen in the open data. Returns the path, the number of storeys, the
number of IfcBeam in the file (with -Beams, else 0) and the title of the main window.

HomesKZ2 remembers the storeys of the elements of the IFC read last until it is
closed: to read a changed IFC of the same building, close and start HomesKZ2
first (docs/survey-results.md 46).

The IFC needs one IfcGrid and a storey for each height, each higher than the
one below (docs/tools.md).

.PARAMETER Path
The path of the .ifc file.

.PARAMETER Storeys
The number of storeys of the building: 1 (平屋), 2 or 3. Without it, taken from
-Levels (the highest 「…階小屋梁天端」 it gives), else from the storeys of the IFC:
the most storeys whose default names (see -Levels) it all has, 1 if it has none
of the names of an upper storey; an IFC that has only some of them is refused. A
warning names the storeys of the IFC that no height uses.

.PARAMETER Levels
The storey (IfcBuildingStorey name) of each height of 「天端の基準を選択」.
Default, as the test files HomesKZ/tests/fixtures/box*.ifc:
1: @{ '土台天端' = 'FD'; '1階床' = '1F'; '1階小屋梁天端' = 'RF' }
2: @{ '土台天端' = 'FD'; '1階床' = '1F'; '2階床梁天端' = '2B'; '2階床' = '2F'; '2階小屋梁天端' = 'RF' }
3: as 2, with '3階床梁天端' = '3B'; '3階床' = '3F'; '3階小屋梁天端' = 'RF' instead of '2階小屋梁天端'.

.PARAMETER IntoCurrentPlan
Read into the open data, replacing what its chosen plan has
(「現在のデータの選択中のプランに読み込む」). HomesKZ2 asks nothing: a 2-storey
project read with a 1-storey IFC (-Storeys 1) becomes 1 storey, without a
warning (Ver.5.20). The data is not saved: Save-HkzProject keeps it, closing
without saving drops it.

.PARAMETER Beams
Read the IfcBeam elements as 「梁・桁」. HomesKZ2 chooses the part of an element
itself when its name (that of its type, if it has one) tells it, such as 小屋梁,
土台 or 母屋: those keep that part. Without -Beams, only those are read, and a
warning tells that the file has IfcBeam.
HomesKZ2 is given a copy of the file, in a temporary folder, in which the
IfcSlab, IfcCovering and IfcMember whose name is not known to tell a part are IfcBuildingElementProxy: the entity table does not tell which
rows are beams otherwise. Throws, before anything is read, if more rows were
set than the file has such IfcBeam; warns if fewer were (beams of one name
in a storey share a row), or if more were than the names in each storey make. Warns with the names
left out that HomesKZ2 may read without -Beams (Japanese names that were not
tried). Throws if the file says it is not IFC2X3.
The shape of a beam must be its section (width x depth) extruded along it.
The plan (伏図) a beam goes to is that of the storey that contains it
(IfcRelContainedInSpatialStructure): a beam must be in the storey whose floor
or roof it carries (the 2nd floor: 2F, the 3rd floor: 3F, the top roof: the
storey given for 「…階小屋梁天端」), else it is put in the plan of the floor below,
raised.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER DiscardChanges
When HomesKZ2 asks whether to save the data open now (「…を保存しますか？」),
answer いいえ. Without it, answer キャンセル and throw.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Import-HkzIfc {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,
        [ValidateRange(1, 3)]
        [int]$Storeys,
        [hashtable]$Levels,
        [switch]$IntoCurrentPlan,
        [switch]$Beams,
        [int]$ProcessId,
        [switch]$DiscardChanges,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    $Path = Resolve-HkzPath $PSCmdlet $Path
    if ([System.IO.Path]::GetExtension($Path) -ine '.ifc') { throw (New-Object System.ArgumentException 'Path must be an .ifc file.') }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (New-Object System.ArgumentException "No such file: $Path") }
    $names = @(Get-HkzIfcStoreyName $Path)
    $count = if ($Storeys) { $Storeys } else { Resolve-HkzIfcStorey $names $Levels }
    $heights = $script:IfcHeights[$count]
    if (-not $Levels) {
        $Levels = Get-HkzIfcDefaultLevel $count
        # The default names are ASCII, so how the IFC encodes its names does not matter here.
        $missing = @($heights | Where-Object { $names -cnotcontains $Levels[$_] } | ForEach-Object { "$_=$($Levels[$_])" })
        if ($names.Count -gt 0 -and $missing.Count -gt 0) {
            throw (New-Object System.ArgumentException "the storeys of the IFC are $($names -join ', '), without the default names $($missing -join ', '): give -Levels, such as @{ $(($heights | ForEach-Object { "'$_' = '...'" }) -join '; ') }.")
        }
    }
    foreach ($k in $heights) {
        if (-not $Levels.ContainsKey($k)) { throw (New-Object System.ArgumentException "Levels must give '$k' for $count storeys.") }
    }
    # HomesKZ2 says nothing about storeys of the IFC that are left out.
    $used = @($heights | ForEach-Object { [string]$Levels[$_] })
    $unused = @($names | Where-Object { $used -cnotcontains $_ })
    if ($unused.Count -gt 0) { Write-Warning "the IFC is read as $count storey(s); its storeys $($unused -join ', ') are not used for any height (see -Storeys and -Levels)" }
    Write-Verbose "storeys: $count"
    # HomesKZ2 takes one only (「通り芯として読み込めるエンティティは１つだけです。」).
    $gridCount = @(Select-String -LiteralPath $Path -Pattern '=\s*IFCGRID\s*\(' -AllMatches | ForEach-Object Matches).Count
    if ($gridCount -gt 1) { throw (New-Object System.ArgumentException "the IFC has $gridCount IfcGrid: HomesKZ2 reads one only") }
    # HomesKZ2 numbers the grid lines one by one, whatever lies between them, while
    # the commands that click the drawings take every number as 910 mm
    # (docs/survey-results.md 52): told here, as the drawing does not tell it.
    try {
        $spacing = Get-HkzIfcGridSpacing $Path
        # Not two lines at one place (0.5 mm).
        $odd = @(@($spacing.U) + @($spacing.V) | Where-Object { $_ -gt 0.5 -and [Math]::Abs($_ - 910) -gt 1 } | Sort-Object -Unique)
        if ($odd.Count -gt 0) { Write-Warning "the grid lines of the IFC are not all 910 mm apart ($($odd -join ', ') mm): the commands that click a drawing (Add-HkzBeam, Set-HkzBrace, ...) would click another place beyond those spans. Give the IFC a grid line every 910 mm to use them" }
    } catch { Write-Verbose "could not read the spacing of the grid lines: $_" }
    # An upper bound of the rows of the entity table (one per element and per
    # storey): every product has a placement.
    $placements = @(Select-String -LiteralPath $Path -Pattern '=\s*IFCLOCALPLACEMENT\s*\(' -AllMatches | ForEach-Object Matches).Count

    if (-not $Beams) {
        $n = @(Select-String -LiteralPath $Path -Pattern '=\s*IFCBEAM\s*\(' -AllMatches | ForEach-Object Matches).Count
        if ($n -gt 0) { Write-Warning "the IFC has $n IfcBeam: without -Beams, only those whose name (that of the type, if any) tells HomesKZ2 the part, such as 小屋梁, are read" }
    }

    if (-not $PSCmdlet.ShouldProcess("$Path", "IFC を読み込む$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    $folder = $null
    try {
        $file = $Path
        $beamCount = 0
        if ($Beams) {
            $folder = Join-Path ([System.IO.Path]::GetTempPath()) ('hkz-' + [guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $folder
            $copy = New-HkzBeamIfc $Path $folder
            if ($copy.Beams -eq 0) { throw (New-Object System.ArgumentException "no IfcBeam in the IFC: $Path") }
            $file = $copy.Path
            $beamCount = $copy.Beams
            if ($copy.Dropped.Count -gt 0) { Write-Warning "-Beams leaves out the IfcSlab, IfcCovering and IfcMember of these names, which HomesKZ2 may read without -Beams (not verified): $($copy.Dropped -join ', ')" }
        }
        $main = Enter-HkzMenuScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds
        $procId = $main.ProcessId
        if (-not (Invoke-HkzMenu $main 'ファイル(F)', 'IFCファイル読込')) { Write-Verbose 'IFCファイル読込 opened a dialog' }
        $about = Wait-HkzWindow -Title 'IFC読込について' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds
        $null = Invoke-HkzButton $about 'OK'
        $open = Wait-HkzWindow -Title 'IFCファイル読込' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds
        Set-HkzFileName $open $file
        $null = Invoke-HkzButton $open '開く(&O)'
        Write-Verbose "opened $file"

        $set = Wait-HkzWindow -Title 'IFC読込設定' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds
        # A failure while 「IFC読込設定」 is shown closes it (［キャンセル］), else it blocks the next command.
        $cancelSet = { if ([HomesKZ.Native]::IsWindow($set.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($set.Hwnd)) { try { $null = Invoke-HkzButton $set 'キャンセル' } catch { Write-Verbose "could not cancel: $_" } } }
        try {
        # Where to read: the chosen plan of the open data (#3; docs/survey-results.md 31),
        # else new data as it is chosen. Chosen first: it may change the storeys shown.
        if ($IntoCurrentPlan) { Set-HkzRadio $set $script:IfcIntoCurrent }
        $null = Invoke-HkzButton $set @('平屋', '2階建て', '3階建て')[$count - 1]
        Start-Sleep -Milliseconds 500
        Select-HkzTab $set '天端の基準を選択'
        # The item of each height: 「<name>(GLから<height>mm)」.
        $want = @{}
        foreach ($k in $heights) {
            $name = [string]$Levels[$k]
            $combo = [HomesKZ.Native]::FieldNear((Get-HkzLabel $set $k), $true)
            $item = @([HomesKZ.Native]::ComboItems($combo) | Where-Object { $_.StartsWith($name + '(', [StringComparison]::Ordinal) })
            if ($item.Count -ne 1) { throw (New-HkzError "expected 1 storey '$name' for '$k', found $($item.Count); items: $([HomesKZ.Native]::ComboItems($combo) -join ', ')") }
            $want[$k] = $item[0]
        }
        # Choosing one height can reset another (3階小屋梁天端 went back to 未選択,
        # docs/survey-results.md): choose those that differ until none does.
        $shown = {
            param($k)
            $combo = [HomesKZ.Native]::FieldNear((Get-HkzLabel $set $k), $true)
            $i = [HomesKZ.Native]::ComboCur($combo)
            if ($i -lt 0) { return '' }
            return @([HomesKZ.Native]::ComboItems($combo))[$i]
        }
        for ($pass = 0; $pass -lt 3; $pass++) {
            $wrong = @($heights | Where-Object { (& $shown $_) -cne $want[$_] })
            if ($wrong.Count -eq 0) { break }
            foreach ($k in $wrong) { $null = Select-HkzFieldItem $set $k $want[$k]; Write-Verbose "$k = $($want[$k])" }
            Start-Sleep -Milliseconds 500
        }
        $wrong = @($heights | Where-Object { (& $shown $_) -cne $want[$_] })
        if ($wrong.Count -gt 0) { throw (New-HkzError ('the heights did not keep their storeys: {0}' -f (($wrong | ForEach-Object { "$_ = '$(& $shown $_)' (not '$($want[$_])')" }) -join ', '))) }
        Test-HkzTableVersion $procId
        $counts = @{}
        $grids = Set-HkzTableChoice $set 'エンティティごとの読込先設定' '通り芯' -MaxRows $placements -Unread $(if ($Beams) { '梁・桁' } else { '' }) -Count $counts
        if ($grids -lt 1) { throw (New-HkzError 'no IfcGrid row in the entity table') }
        Write-Verbose "IfcGrid rows set to 通り芯: $grids"
        if ($Beams) {
            $want = $copy.Unnamed
            if ($counts.Unread -gt $want) { throw (New-HkzError "set $($counts.Unread) rows of the entity table to 梁・桁, but the IFC has $want IfcBeam whose name tells no part: nothing was read") }
            # Beams of one name in a storey share a row. More rows: another element
            # that HomesKZ2 did not take as a part by its name may be among them.
            if ($counts.Unread -gt $copy.Rows) { Write-Warning "set $($counts.Unread) rows of the entity table to 梁・桁, but $($copy.Rows) were expected: another element (such as an IfcSlab or IfcMember) may have been read as a beam. Check the beams read (Export-HkzIfc, Get-HkzIfcBeam)" }
            elseif ($counts.Unread -lt $want) { Write-Warning "set $($counts.Unread) rows of the entity table to 梁・桁, for $want IfcBeam whose name tells no part (beams of one name, that of the type if any, share a row in a storey). Check the beams read (Export-HkzIfc, Get-HkzIfcBeam)" }
        }
        $null = Invoke-HkzButton $set 'OK'
        } catch { $err = $_; & $cancelSet; throw $err }

        # After OK: 「建物概要」, then the message 「IFCファイルを読み込みました。」. Any
        # other message is a failure (such as a height that is not accepted).
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $area = ''   # the text of $script:RoofAreaNotice, when it came
        while ($true) {
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "the IFC was not read within $TimeoutSeconds s") }
            Start-Sleep -Milliseconds 500
            $summary = @(Get-HkzTopWindow -ProcessId $procId | Where-Object { $_.Title.StartsWith('建物概要') })
            if ($summary.Count -gt 0) { $null = Invoke-HkzButton $summary[0] 'OK'; Write-Verbose 'closed 建物概要'; continue }
            $messages = @(Get-HkzMessage $procId)
            if ($messages.Count -eq 0) { continue }
            $text = $messages[0].Text
            if ($text.StartsWith('IFCファイルを読み込みました。')) { $null = Invoke-HkzButton $messages[0] 'OK'; break }
            # HomesKZ2 goes on reading after this one (docs/survey-results.md 52).
            if ($text.StartsWith($script:RoofAreaNotice, [StringComparison]::Ordinal)) { $area = $text -replace '\s+', ' '; $null = Invoke-HkzButton $messages[0] 'OK'; continue }
            if ($text.EndsWith('を保存しますか？')) {
                # The data open now has changes that are not saved.
                if ($DiscardChanges) { $null = Invoke-HkzButton $messages[0] 'いいえ(&N)'; Write-Verbose "discarded: $text"; continue }
                Close-HkzMessage $messages[0]
                Start-Sleep -Milliseconds 300; & $cancelSet
                throw (New-HkzError "HomesKZ2 asks: $text Save the data first, or give -DiscardChanges.")
            }
            Close-HkzMessage $messages[0]
            Start-Sleep -Milliseconds 300; & $cancelSet   # such as 「高さ設定が未設定の箇所があります。」: the settings stay open
            throw (New-HkzError "HomesKZ2 says: $text")
        }
        if ($area) { Write-Warning "HomesKZ2 says: $area The IFC was read, but 許容応力度計算 stops with the same message. Put the roof (IfcSlab .ROOF.) in the storey of the roof (RF), not in the storey below it, and read the IFC again" }
        [pscustomobject]@{
            Path    = $Path
            Storeys = $count
            Beams   = $beamCount   # IfcBeam in the file
            Title   = (Get-HkzMainWindow $procId).Title
        }
    } finally {
        if ($folder) { try { Remove-Item -LiteralPath $folder -Recurse -Force } catch { Write-Verbose "could not delete ${folder}: $_" } }
        Exit-HkzLock $lock
    }
}

# Presses ［閉じる］ of the judgement table $Table if it is still open (best
# effort: used before an exception is thrown).
function Close-HkzJudgementTable($Table) {
    if (-not ([HomesKZ.Native]::IsWindow($Table.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Table.Hwnd))) { return }
    $b = @(Get-HkzChild $Table.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -ceq '閉じる' })
    if ($b.Count -gt 0) { try { $null = Invoke-HkzPress $b[0].Hwnd } catch { Write-Verbose "閉じる: $_" } }
}

<#
.SYNOPSIS
Runs a check of the open data: ［判定］ of 建築基準法 壁量計算, 壁の配置, 柱の小径
or 接合部 (N値計算), or ［耐震等級チェック］ of 住宅性能表示 耐震等級.

.DESCRIPTION
Shows the screen of the calculation (「建築基準法 壁量計算」; 「壁の配置」 with
「判定方法」 偏心率; 「柱の小径」 with 「検討方法」 ③ 柱の負担面積) and presses
［判定］, which opens the judgement table (「建築基準法 壁量計算　判定表」,
「壁の配置判定表」, 「柱の小径判定表」, 「接合部判定表」 or 「耐震等級チェック」), then
closes it. HomesKZ2
draws the table itself and exposes nothing of it, so the result is not
returned: write the report with Export-HkzReport to read it. A message that
HomesKZ2 shows instead (such as 「壁量計算や柱の小径判定のための条件が未設定です。」)
is thrown.

With the table, HomesKZ2 tells when 壁量 is below half of what is needed
(「いずれかの階・方向で耐力壁の壁量が必要壁量の1/2を下回っています。…」, OK only):
it is answered OK and returned in Notices (the judgement is NG).

.PARAMETER Calculation
壁量計算 (the default); 偏心率, 四分割法 or 偏心率・四分割法 (壁の配置 with
「判定方法」 偏心率, 四分割法 or 両方); 柱小径 (柱の小径 by ③ 柱の負担面積);
接合部 (柱頭柱脚, N値計算); 耐震等級 (住宅性能表示). Showing the screen of
耐震等級 resets the result of 許容応力度計算 (「許容-済」 becomes 「許容-未」,
without a message; Ver.5.20). Of 住宅性能表示 also: 性能表示壁量計算;
性能表示偏心率, 性能表示四分割法 or 性能表示偏心率・四分割法 (壁の配置); 床倍率;
性能表示接合部 (they do not reset other results; Ver.5.20).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Invoke-HkzCalc {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [ValidateSet('壁量計算', '偏心率', '四分割法', '偏心率・四分割法', '柱小径', '接合部', '耐震等級', '性能表示壁量計算', '性能表示偏心率', '性能表示四分割法', '性能表示偏心率・四分割法', '床倍率', '性能表示接合部')]
        [string]$Calculation = '壁量計算',
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    $calc = $script:Calculations[$Calculation]
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "計算・判定する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds $calc
        $judge = if ($calc.ContainsKey('Judge')) { $calc.Judge } else { '判定' }
        $null = Invoke-HkzButton $main $judge
        # The notice of 1/2 (#12) comes before the table, which opens only
        # after its OK (Ver.5.20, 実機確認 PR 44), and can come again on top
        # of the table: answered while waiting for the table and 1.5 s after.
        $wall = @{ $script:WallNotice = 'OK' }
        $table = Wait-HkzWindow -Title $calc.Table -ProcessId $main.ProcessId -TimeoutSeconds $TimeoutSeconds -Answer $wall
        $notices = @($script:WaitAnswered)
        $title = $table.Title
        # A notice that will not close is thrown: the table is closed first, so
        # that it is not left open for the next command.
        try { $notices += @(Close-HkzNotice $main.ProcessId $wall 1500) }
        catch { Close-HkzJudgementTable $table; throw }
        # 「柱の小径判定表」 names the method it judged by (「検討方法：③ 柱の負担面積 …」).
        $method = @(Get-HkzChild $table.Hwnd | Where-Object { (Test-HkzLabel $_) -and $_.Text.StartsWith('検討方法：', [StringComparison]::Ordinal) })
        if ($calc.Radio -and $method.Count -gt 0 -and -not $method[0].Text.Contains($calc.Radio)) {
            throw (New-HkzError "the judgement was made by another method: $($method[0].Text.Trim())")
        }
        # 「壁の配置判定表」 has a ［閉じる］ on each of its tabs, at the same place: press the first.
        $close = @(Find-HkzRetry {
                $b = @(Get-HkzChild $table.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -ceq '閉じる' })
                if ($b.Count -eq 0) { throw (New-HkzError "no button '閉じる' in '$title'") }
                $b
            })
        $null = Invoke-HkzPress $close[0].Hwnd
        # A notice that came later held the table up: answered, and ［閉じる］ again.
        try { $late = @(Close-HkzNotice $main.ProcessId $wall 1000) }
        catch { Close-HkzJudgementTable $table; throw }
        if ($late.Count -gt 0) {
            $notices += $late
            if ([HomesKZ.Native]::IsWindow($table.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($table.Hwnd)) { $null = Invoke-HkzPress $close[0].Hwnd }
        }
        # One notice can be answered twice while its window closes.
        $notices = @($notices | ForEach-Object { ($_ -replace '\s+', ' ').Trim() } | Select-Object -Unique)
        [pscustomobject]@{
            Calculation = $calc.Name
            Table       = $title
            Title       = $main.Title
            Notices     = $notices
        }
    } finally { Exit-HkzLock $lock }
}

# Checks an output file path (absolute: Resolve-HkzPath) before HomesKZ2 is
# touched: of the extension, in a folder that exists, and, if the file exists,
# -Force given and the file replaceable (not open in another app). Returns the
# full path.
function Test-HkzOutputPath([string]$Path, [string]$Extension, [bool]$Force) {
    if ([System.IO.Path]::GetExtension($Path) -ine $Extension) { throw (New-Object System.ArgumentException "Path must be a $Extension file.") }
    if (-not (Test-Path -LiteralPath ([System.IO.Path]::GetDirectoryName($Path)) -PathType Container)) { throw (New-Object System.ArgumentException "No such folder: $([System.IO.Path]::GetDirectoryName($Path))") }
    $Path = [System.IO.Path]::GetFullPath($Path)
    if (Test-Path -LiteralPath $Path) {
        if (-not $Force) { throw (New-Object System.ArgumentException "The file exists: $Path (give -Force to replace it)") }
        try { ([System.IO.File]::Open($Path, 'Open', 'ReadWrite', 'None')).Dispose() }
        catch { throw (New-Object System.ArgumentException "The file cannot be replaced: $Path ($($_.Exception.InnerException.Message))") }
    }
    return $Path
}

# Deletes the old files at $Path once the save dialog $Dialog is shown (HomesKZ2
# is about to write them, so an earlier failure keeps the old files). Each is
# first opened alone to see that it can go; if one cannot, none is deleted, the
# dialog is cancelled and it throws.
function Remove-HkzOldOutput([string[]]$Path, $Dialog) {
    foreach ($p in $Path) {
        if (-not (Test-Path -LiteralPath $p)) { continue }
        try { ([System.IO.File]::Open($p, 'Open', 'ReadWrite', 'None')).Dispose() }
        catch {
            $err = $_
            try { $null = Invoke-HkzButton $Dialog 'キャンセル' } catch { Write-Verbose "could not cancel the save dialog: $_" }
            $why = if ($err.Exception.InnerException) { $err.Exception.InnerException.Message } else { $err.Exception.Message }
            throw (New-HkzError "the old file cannot be replaced: $p ($why)")
        }
    }
    foreach ($p in $Path) {
        if (-not (Test-Path -LiteralPath $p)) { continue }
        try { Remove-Item -LiteralPath $p; Write-Verbose "removed the old $p" }
        catch {
            $err = $_
            try { $null = Invoke-HkzButton $Dialog 'キャンセル' } catch { Write-Verbose "could not cancel the save dialog: $_" }
            throw $err
        }
    }
}

# The files <name>_N.pdf (N = 2, 3, ...) next to $Path (<name>.pdf), in the order
# of N: the parts of a PDF that HomesKZ2 splits (梁せい計算書 of many pages).
function Get-HkzSplitPdf([string]$Path) {
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    $base = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return }
    $pattern = '^' + [regex]::Escape($base) + '_([1-9][0-9]*)\.pdf$'   # as HomesKZ2 names them: no leading 0
    @(Get-ChildItem -LiteralPath $dir -File | ForEach-Object {
            $m = [regex]::Match($_.Name, $pattern, 'IgnoreCase')
            if ($m.Success -and $m.Groups[1].Value.Length -le 9 -and [int]$m.Groups[1].Value -ge 2) { [pscustomobject]@{ N = [int]$m.Groups[1].Value; Path = $_.FullName } }
        } | Sort-Object N | ForEach-Object Path)
}

# Whether the message $Text of HomesKZ2 names the file $Path on a line of its own.
# 「IFCファイルの出力が完了しました。」 wraps a long path every 25 characters
# (docs/survey-results.md), so the lines after the first are also joined.
function Test-HkzMessagePath([string]$Text, [string]$Path) {
    if ($Text.IndexOf($Path, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    $lines = @($Text -split '\r?\n')
    $joined = (($lines | Select-Object -Skip 1) -join '').Trim()
    if ($joined.EndsWith($Path, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    foreach ($line in ($Text -split '\r?\n')) {
        try { if ([System.IO.Path]::IsPathRooted($line.Trim()) -and [string]::Equals([System.IO.Path]::GetFullPath($line.Trim()), $Path, [StringComparison]::OrdinalIgnoreCase)) { return $true } } catch { Write-Verbose "not a path: $line" }
    }
    return $false
}

# Writes the PDF of a report window whose ［PDF出力］ was just pressed: waits for
# the save dialog 「名前を付けて保存」, deletes the old file (Remove-HkzOldOutput),
# gives $Path, and waits for 「PDFファイルを出力しました。」 naming $Path (or for the
# message starting with $Done, which does not name the file, as 「一括印刷を完了
# しました。」 of 梁せい計算書). Checks the file is a whole PDF. Returns the path and
# the size. HomesKZ2 then opens the PDF in the default PDF viewer, which is
# another app and is left as it is. The files $Also (old parts of a split
# output) are deleted with the old $Path. A message (with only OK) that starts
# with one of $Notices is closed and the wait goes on. With $Done, returns
# also its text (Text).
function Save-HkzPdf([string]$Path, [int]$ProcId, [int]$TimeoutSeconds, [string]$Done = '', [string[]]$Also = @(), [string[]]$Notices = @(), [hashtable]$Answer = @{}) {
    # $Answer: other messages to answer before the save dialog (Wait-HkzWindow).
    # The notice of 1/2 of 壁量 NG data comes with the save dialog of the
    # permit reports (#12): answered while waiting for it, and after it
    # before the file name is given.
    $wall = @{ $script:WallNotice = 'OK' }   # only it (the others were not seen here)
    $first = $Answer.Clone()
    foreach ($k in $wall.Keys) { $first[$k] = $wall[$k] }
    $save = Wait-HkzWindow -Title '名前を付けて保存' -ProcessId $ProcId -TimeoutSeconds $TimeoutSeconds -Answer $first
    $null = Close-HkzNotice $ProcId $first 1500
    # ［キャンセル］ of the save dialog also closes the report window (Ver.5.16A).
    Remove-HkzOldOutput (@($Path) + @($Also)) $save
    Set-HkzFileName $save $Path
    # A $Done message left from an earlier output (or shown again) is closed
    # first, so that the one that comes after 保存 is this output's.
    if ($Done) {
        foreach ($m in @(Get-HkzMessage $ProcId -IncludeRepeated | Where-Object { $_.Text.StartsWith($Done, [StringComparison]::Ordinal) })) { Close-HkzMessage $m }
    }
    $null = Invoke-HkzButton $save '保存(&S)'
    Write-Verbose "writing $Path"

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $sawDone = $false   # $Done came before the PDF was whole
    $doneText = ''
    $turns = @{}        # message window -> turns seen without being answered
    $answered = @{}     # notice window -> when answered (still listed while it closes)
    $count = @{}        # notice window -> times answered (one that stays after 3 is thrown)
    $repress = $false   # a notice was answered: 保存 may have been pressed while it was open
    while ($true) {
        if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "the PDF was not written within $TimeoutSeconds s") }
        Start-Sleep -Milliseconds 500
        # A press of 保存 made while the notice disabled the save dialog is lost:
        # pressed again once the dialog is enabled (it closes when it is taken).
        # Only while no file has been started (a second 保存 on a file being
        # written would ask to overwrite it), and the dialog may close meanwhile.
        # Kept until the dialog is gone or the file is started (the dialog can
        # stay disabled for a moment while the notice closes).
        if ($repress) {
            if ((Test-Path -LiteralPath $Path) -or -not ([HomesKZ.Native]::IsWindow($save.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($save.Hwnd))) {
                $repress = $false
            } elseif ([HomesKZ.Native]::IsWindowEnabled($save.Hwnd)) {
                Write-Verbose "the save dialog is still open after a notice: 保存 again"
                try { $null = Invoke-HkzButton $save '保存(&S)' } catch { Write-Verbose "保存 again: $_" }
                $repress = $false
            }
        }
        if ($sawDone -and (Test-HkzPdfFile $Path) -ge 0) {
            $doneText = Read-HkzLaterDone $ProcId $Done $doneText
            if ($script:LaterDoneFound) { $sawDone = $false }   # a later one was taken
            break
        }
        # Not a notice answered in the last 2 s (it is still listed while it closes).
        $msg = @(Get-HkzMessage $ProcId -IncludeRepeated:([bool]$Done) | Where-Object { -not ($answered.ContainsKey($_.Hwnd) -and ([DateTime]::UtcNow - $answered[$_.Hwnd]).TotalSeconds -lt 2) })
        if ($msg.Count -eq 0) { continue }
        $text = $msg[0].Text
        if ($null -ne (Resolve-HkzNotice $msg[0] $wall)) {   # also after 保存
            $count[$msg[0].Hwnd] = 1 + $(if ($count.ContainsKey($msg[0].Hwnd)) { $count[$msg[0].Hwnd] } else { 0 })
            if ($count[$msg[0].Hwnd] -gt 3) { throw (New-HkzError "a notice of HomesKZ2 does not close: $text") }
            $answered[$msg[0].Hwnd] = [DateTime]::UtcNow
            $repress = $true
            continue
        }
        # The notice whose OK could not be pressed yet: again on the next turn.
        if (Test-HkzTextHas $text $script:WallNotice) { continue }
        # Its text or buttons can come a moment after its window, or a press can
        # fail: 3 turns (1.5 s) before it is taken as it is.
        $turns[$msg[0].Hwnd] = 1 + $(if ($turns.ContainsKey($msg[0].Hwnd)) { $turns[$msg[0].Hwnd] } else { 0 })
        if ($turns[$msg[0].Hwnd] -lt 3) { continue }
        $buttons = @(Get-HkzChild $msg[0].Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
        # Compared without white space (HomesKZ2 breaks the lines of some).
        $flat = $text -replace '\s', ''
        $notice = $buttons.Count -eq 1 -and $buttons[0] -ceq 'OK' -and @($Notices | Where-Object { $_ -and $flat.StartsWith(($_ -replace '\s', ''), [StringComparison]::Ordinal) }).Count -gt 0
        Close-HkzMessage $msg[0]
        if ($notice) { Write-Verbose "notice while writing: $text"; continue }
        if ($Done) {
            if (-not $text.StartsWith($Done, [StringComparison]::Ordinal)) { throw (New-HkzError "HomesKZ2 says: $text") }
            # $Done does not name the file: one shown again from an earlier
            # output (Get-HkzMessage) comes before the file is whole. Wait on.
            # Also when HomesKZ2 still writes it: it is taken once it is whole.
            if ((Test-HkzPdfFile $Path) -lt 0) { Write-Verbose "'$text' before the PDF is whole: waiting on"; $sawDone = $true; $doneText = $text; continue }
            $doneText = Read-HkzLaterDone $ProcId $Done $text
            $sawDone = $false   # taken after the file was whole
            break
        }
        if (-not $text.StartsWith('PDFファイルを出力しました。')) { throw (New-HkzError "HomesKZ2 says: $text") }
        # The path follows 「■出力先ファイル」 on a line of its own.
        if (-not (Test-HkzMessagePath $text $Path)) { throw (New-HkzError "HomesKZ2 wrote another file: $text") }
        break
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (New-HkzError "HomesKZ2 reported the PDF, but there is no file: $Path") }
    $length = Test-HkzPdfFile $Path
    if ($length -lt 0) { throw (New-HkzError "the file is not a complete PDF: $Path") }
    $r = [pscustomobject]@{
        Path   = $Path
        Length = $length
    }
    # With $Done, its text too (for the caller, not the user).
    if ($Done) {
        $r | Add-Member -NotePropertyName Text -NotePropertyValue $doneText
        $r | Add-Member -NotePropertyName Early -NotePropertyValue $sawDone   # only a $Done from before the file was whole
    }
    $r
}

# The text of $Done to take: one that comes within 3 s after $Text (the first
# one seen may be of an earlier output, shown again), else $Text. Closes them.
function Read-HkzLaterDone([int]$ProcId, [string]$Done, [string]$Text) {
    $script:LaterDoneFound = $false   # whether one came
    $until = [DateTime]::UtcNow.AddSeconds(3)
    while ([DateTime]::UtcNow -lt $until) {
        Start-Sleep -Milliseconds 300
        foreach ($m in @(Get-HkzMessage $ProcId -IncludeRepeated | Where-Object { $_.Text.StartsWith($Done, [StringComparison]::Ordinal) })) {
            Close-HkzMessage $m
            $Text = $m.Text
            $script:LaterDoneFound = $true
        }
    }
    return $Text
}

# The size of the file $Path if it is a whole PDF (it starts with "%PDF-" and
# ends with "%%EOF"), else -1 (also while another program still writes it).
function Test-HkzPdfFile([string]$Path) {
    try { $bytes = [System.IO.File]::ReadAllBytes($Path) } catch { return -1 }
    $head = [System.Text.Encoding]::ASCII.GetString($bytes, 0, [Math]::Min(5, $bytes.Length))
    $tail = [System.Text.Encoding]::ASCII.GetString($bytes, [Math]::Max(0, $bytes.Length - 32), [Math]::Min(32, $bytes.Length))
    if ($head -cne '%PDF-' -or -not $tail.Contains('%%EOF')) { return -1 }
    return $bytes.Length
}

# The combo boxes of the group $Group (「平面図の用紙設定」, 「立面図の用紙設定」)
# of a 「印刷選択」 $Window: those from the top of its heading down to the next
# heading of a group (or 80 px), told apart by their items: Size (A4, A3),
# Scale (自動, 1/…), Layout (用紙　縦 …). $null if there is no such group
# (docs/survey-results.md 28).
function Get-HkzPaperComboSet($Window, [string]$Group) {
    $kids = @(Get-HkzChild $Window.Hwnd)
    $g = @($kids | Where-Object { $_.Visible -and $_.Text -and $_.Text.Trim() -ceq $Group })
    if ($g.Count -eq 0) { return $null }
    if ($g.Count -gt 1) { throw (New-HkzError "more than one heading '$Group' in '$($Window.Title)'") }
    $h = $g[0]
    $top = $h.Rect[1]
    # A group box (class BUTTON) bounds its own; a label: down to the next heading (or 80 px).
    $isBox = $h.Class -like '*BUTTON*' -and $h.Rect[3] -gt 30
    $bottom = if ($isBox) { $top + $h.Rect[3] } else { $top + [Math]::Max($h.Rect[3], 80) }
    $left = $h.Rect[0] - 20
    $right = if ($isBox) { $h.Rect[0] + $h.Rect[2] } else { [int]::MaxValue }
    $others = @($kids | Where-Object { $_.Visible -and $_.Text -and $_.Hwnd -ne $h.Hwnd -and $_.Text.Trim() -match '^\S+の用紙設定$' })
    # First the column: a heading right of this one (at any height) bounds it.
    foreach ($other in $others) { if ($other.Rect[0] -ge $h.Rect[0] + $h.Rect[2]) { $right = [Math]::Min($right, $other.Rect[0]) } }
    # Then the next heading below in the same column.
    foreach ($other in $others) { if ($other.Rect[1] -gt $top + 4 -and $other.Rect[0] -lt $right -and $other.Rect[0] + $other.Rect[2] -gt $left) { $bottom = [Math]::Min($bottom, $other.Rect[1]) } }
    $r = @{}
    $dup = @()
    foreach ($c in @($kids | Where-Object { $_.Visible -and $_.Class -like '*COMBOBOX*' -and $_.Rect[1] -ge $top -and $_.Rect[1] -lt $bottom -and $_.Rect[0] -ge $left -and $_.Rect[0] -lt $right })) {
        $items = @([HomesKZ.Native]::ComboItems($c.Hwnd))
        $part = if ($items -ccontains 'A4') { 'Size' } elseif ($items -ccontains '自動') { 'Scale' } elseif (@($items | Where-Object { $_ -like '用紙*' }).Count -gt 0) { 'Layout' } else { $null }
        if (-not $part) { continue }
        if ($r.ContainsKey($part)) { $dup += $part } else { $r[$part] = $c.Hwnd }
    }
    # Two of one part: which belongs to the group cannot be told (thrown by the caller for a part it sets).
    $r.Duplicate = @($dup | Select-Object -Unique)
    return $r
}

# Chooses the item $Want of the combo box $Combo, white space ignored (for the
# layout, also without the 「用紙」 in front: 横階別 is 「用紙　横　階別」), and
# checks it is chosen. An item it does not have is an ArgumentException that
# lists the items.
function Set-HkzComboItem([IntPtr]$Combo, [string]$Want, [string]$What) {
    $items = @([HomesKZ.Native]::ComboItems($Combo))
    $flat = { param($t) $t -replace '\s', '' }
    $w = & $flat $Want
    $i = -1
    for ($k = 0; $k -lt $items.Count; $k++) {
        $t = & $flat $items[$k]
        if ($t -ceq $w -or $t -ceq ('用紙' + $w)) { $i = $k; break }
    }
    if ($i -lt 0) { throw (New-Object System.ArgumentException ("No {0} '{1}'. The items are: {2}" -f $What, $Want, ($items -join ', '))) }
    if ([HomesKZ.Native]::ComboCur($Combo) -ne $i) {
        if (-not [HomesKZ.Native]::IsWindowEnabled($Combo)) { throw (New-Object System.ArgumentException "$What cannot be chosen now (HomesKZ2 has turned it off)") }
        if (-not [HomesKZ.Native]::ComboSelectWithin($Combo, $i, $script:ActionWaitMs * 2)) {
            # A message of HomesKZ2 holds it up: closed, and its text thrown.
            $m = @(Get-HkzMessage ([int][HomesKZ.Native]::Pid($Combo)))
            if ($m.Count -gt 0) { Close-HkzMessage $m[0]; throw (New-HkzError "choosing $What '$Want': HomesKZ2 says: $($m[0].Text)") }
            throw (New-HkzError "choosing $What '$Want' did not finish")
        }
        Start-Sleep -Milliseconds 200
        # A message HomesKZ2 showed for the choice: closed, and its text thrown.
        $m = @(Get-HkzMessage ([int][HomesKZ.Native]::Pid($Combo)))
        if ($m.Count -gt 0) { Close-HkzMessage $m[0]; throw (New-HkzError "choosing $What '$Want': HomesKZ2 says: $($m[0].Text)") }
        if ([HomesKZ.Native]::ComboCur($Combo) -ne $i) { throw (New-HkzError "$What '$Want' is not chosen") }
    }
    Write-Verbose "$What`: $($items[$i])"
}

<#
.SYNOPSIS
Writes the report (帳票) of 建築基準法 壁量計算, 壁の配置, 柱の小径 or 接合部, or
the report of 住宅性能表示 耐震等級, as PDF.

.DESCRIPTION
Shows the screen of the calculation (as Invoke-HkzCalc), presses ［印刷］ (for
耐震等級, ［耐震等級　耐風等級 計算書］), and in
「印刷選択」 ［PDF出力］ with the reports and paper settings as they are (the
「判定方法」 of 壁の配置 decides its reports: 偏心率, 四分割法 or both). Gives $Path to the
save dialog and waits for 「PDFファイルを出力しました。」. Returns the path and the
size of the file.

.PARAMETER Path
The path of the .pdf file to write. Its folder must exist.

.PARAMETER Calculation
壁量計算 (the default); 偏心率, 四分割法 or 偏心率・四分割法 (壁の配置 with
「判定方法」 偏心率, 四分割法 or 両方); 柱小径 (柱の小径 by ③ 柱の負担面積);
接合部 (柱頭柱脚金物算定表 and the rest, N値計算); 耐震等級 (耐震等級・耐風等級
計算書 of 住宅性能表示; showing its screen resets the result of 許容応力度計算).
Of 住宅性能表示 also: 性能表示壁量計算; 性能表示偏心率, 性能表示四分割法 or
性能表示偏心率・四分割法 (壁の配置); 床倍率; 性能表示接合部.

.PARAMETER PlanLayout
「平面図の用紙設定」 of 「印刷選択」: 縦, 横, 縦階別 or 横階別 (「用紙　縦」 …,
「用紙　横　階別」). The paper settings are left as they are when not given.
HomesKZ2 keeps the settings of a PDF it wrote as its own (C:\HomesKZ\Def2,
for every project), so they stay for the next report too (Ver.5.20).

.PARAMETER PlanPaperSize
The paper of the plans: A4 or A3.

.PARAMETER PlanScale
The scale of the plans: 自動 or 1/n (such as 1/100; the items of HomesKZ2,
1/30 to 1/500).

.PARAMETER ElevationLayout
「立面図の用紙設定」: 縦 or 横.

.PARAMETER ElevationPaperSize
The paper of the elevations: A4 or A3.

.PARAMETER Force
Replace the file if it exists (it is deleted first). Without it, an existing file is an error.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen and for the PDF. Default: 300.
#>
function Export-HkzReport {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,
        [ValidateSet('壁量計算', '偏心率', '四分割法', '偏心率・四分割法', '柱小径', '接合部', '耐震等級', '性能表示壁量計算', '性能表示偏心率', '性能表示四分割法', '性能表示偏心率・四分割法', '床倍率', '性能表示接合部')]
        [string]$Calculation = '壁量計算',
        [ValidateSet('縦', '横', '縦階別', '横階別')]
        [string]$PlanLayout,
        [ValidateSet('A4', 'A3')]
        [string]$PlanPaperSize,
        [ValidatePattern('^(自動|1/[0-9]+)$')]
        [string]$PlanScale,
        [ValidateSet('縦', '横')]
        [string]$ElevationLayout,
        [ValidateSet('A4', 'A3')]
        [string]$ElevationPaperSize,
        [switch]$Force,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 300
    )
    $ErrorActionPreference = 'Stop'
    $Path = Test-HkzOutputPath (Resolve-HkzPath $PSCmdlet $Path) '.pdf' $Force.IsPresent
    $calc = $script:Calculations[$Calculation]

    if (-not $PSCmdlet.ShouldProcess("$Path", "帳票を PDF に出力する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds $calc
        $procId = $main.ProcessId
        if ($calc.ContainsKey('Print')) { $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose $main $calc.Print }).Hwnd }
        else { $null = Invoke-HkzButton $main '印刷' }
        # HomesKZ2 may first ask 「設計者情報が未設定です。設定を行いますか？」 (いいえ)
        # and tell that the program's certification number is not printed (OK).
        $select = Wait-HkzWindow -Title '印刷選択' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds -Answer $script:ReportNotices
        # The paper settings (#8): group, part, value, name for the errors.
        $paper = @(
            @{ Group = '平面図の用紙設定'; Part = 'Layout'; Value = $PlanLayout; What = '平面図の用紙設定' }
            @{ Group = '平面図の用紙設定'; Part = 'Size'; Value = $PlanPaperSize; What = '平面図の用紙サイズ' }
            @{ Group = '平面図の用紙設定'; Part = 'Scale'; Value = $PlanScale; What = '平面図の縮尺' }
            @{ Group = '立面図の用紙設定'; Part = 'Layout'; Value = $ElevationLayout; What = '立面図の用紙設定' }
            @{ Group = '立面図の用紙設定'; Part = 'Size'; Value = $ElevationPaperSize; What = '立面図の用紙サイズ' }
        ) | Where-Object { $_.Value }
        try {
            foreach ($setting in $paper) {
                $combos = Get-HkzPaperComboSet $select $setting.Group
                if ($null -eq $combos) { throw (New-Object System.ArgumentException "The reports of $($calc.Name) have no '$($setting.Group)'.") }
                if (-not $combos.ContainsKey($setting.Part)) { throw (New-HkzError "no combo box of $($setting.What) in '$($setting.Group)'") }
                if ($combos.Duplicate -contains $setting.Part) { throw (New-HkzError "more than one combo box of $($setting.What) in '$($setting.Group)'") }
                Set-HkzComboItem $combos[$setting.Part] $setting.Value $setting.What
            }
        } catch {
            $err = $_
            try { Close-HkzWindow $select } catch { Write-Verbose "could not close: $_" }
            throw $err
        }
        $null = Invoke-HkzButton $select 'PDF出力'
        Save-HkzPdf $Path $procId $TimeoutSeconds
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Writes the calculation reports for the building permit (確認申請 計算書) as one PDF.

.DESCRIPTION
Shows the screen 「確認申請」 and presses ［ 印刷・PDF］ of 「▼計算書」, which opens
「確認申請  計算書  印刷・PDF」: the reports of 建築基準法 (壁量計算表, 柱頭柱脚金物
算定, 柱の小径, 基礎, …) each with a check box. With -Include, turns on exactly
those reports and turns the others off; without it, prints them as they are.
Then ［PDF出力］, gives $Path to the save dialog and waits for
「PDFファイルを出力しました。」. Returns the path, the size and the reports that
were on.

HomesKZ2 then opens the PDF in the default PDF viewer (another app, left as it is).

.PARAMETER Path
The path of the .pdf file to write. Its folder must exist.

.PARAMETER Include
The reports to print, by the names of their check boxes, such as
'計算条件', '壁量計算表 兼 耐力壁図', '柱頭柱脚金物算定', '柱の小径', '基礎'.
An unknown name is an error that lists the names.

.PARAMETER AllowUnset
When HomesKZ2 asks 「…が未設定です。このまま帳票を出力してよろしいですか？」 (such as
居室毎の機械換気設備), answer OK and print. Without it, the command answers キャンセル
and throws with the question: whether to print with an input not set is the
designer's decision. 「設計者情報が未設定です。設定を行いますか？」 is always answered
いいえ (printed without the designer, as Export-HkzReport).

.PARAMETER Force
Replace the file if it exists (it is deleted first). Without it, an existing file is an error.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen and for the PDF. Default: 300.
#>
function Export-HkzPermitReport {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,
        [string[]]$Include,
        [switch]$AllowUnset,
        [switch]$Force,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 300
    )
    $ErrorActionPreference = 'Stop'
    $Path = Test-HkzOutputPath (Resolve-HkzPath $PSCmdlet $Path) '.pdf' $Force.IsPresent
    # 「設計者情報が未設定です。設定を行いますか？」: いいえ, as Export-HkzReport.
    # 「…未設定です。このまま帳票を出力してよろしいですか？」 (such as 居室毎の機械換気設備):
    # OK with -AllowUnset, else キャンセル and throw. Both come after ［ 印刷・PDF］,
    # before 「確認申請  計算書  印刷・PDF」 (Ver.5.20).
    $answer = $script:ReportNotices.Clone()
    $decline = @{}
    if ($AllowUnset) { $answer[$script:UnsetNotice] = 'OK' } else { $decline[$script:UnsetNotice] = 'キャンセル' }

    if (-not $PSCmdlet.ShouldProcess("$Path", "確認申請の帳票を PDF に出力する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds $script:PermitScreen
        $procId = $main.ProcessId
        # Three buttons read 「 印刷・PDF」 (図面, 計算書, 図書保存): take the one
        # below the label 「▼計算書」 and above 「▼BIM図面審査」.
        $kids = @(Get-HkzChild $main.Hwnd)
        $top = @($kids | Where-Object { (Test-HkzLabel $_) -and $_.Text -ceq '▼計算書' })[0].Rect[1]
        $next = @($kids | Where-Object { (Test-HkzLabel $_) -and $_.Text -ceq '▼BIM図面審査' })
        $bottom = if ($next.Count -gt 0) { $next[0].Rect[1] } else { [int]::MaxValue }
        $print = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -and $_.Text.Trim() -ceq '印刷・PDF' -and $_.Rect[1] -gt $top -and $_.Rect[1] -lt $bottom } | Sort-Object { $_.Rect[1] })
        if ($print.Count -eq 0) { throw (New-HkzError "no button '印刷・PDF' under '▼計算書' in '$($main.Title)'") }
        $null = Invoke-HkzPress $print[0].Hwnd
        $dialog = Wait-HkzWindow -Title '計算書  印刷・PDF' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds -Answer $answer -Decline $decline
        $close = { try { $null = Invoke-HkzButton $dialog '閉じる' } catch { Write-Verbose "could not close: $_" } }

        # The reports: the check boxes (MSAA role 44) but the option 「印刷時刻を表示しない」.
        $boxes = @(Find-HkzRetry {
                $b = @(Get-HkzChild $dialog.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -and $_.Text -cne '印刷時刻を表示しない' -and [HomesKZ.Native]::AccRole($_.Hwnd) -eq 44 })
                if ($b.Count -eq 0) { throw (New-HkzError "no report check boxes in '$($dialog.Title)'") }
                $b
            })
        $isOn = {
            param($b)
            $st = [HomesKZ.Native]::AccState($b.Hwnd)
            if ($st -lt 0) { throw (New-HkzError "cannot read whether '$($b.Text)' is on (MSAA)") }
            return (($st -band 0x10) -ne 0)
        }
        if ($PSBoundParameters.ContainsKey('Include')) {
            $names = @($boxes | ForEach-Object Text)
            $unknown = @($Include | Where-Object { $names -cnotcontains $_ })
            if ($unknown.Count -gt 0) {
                & $close
                throw (New-Object System.ArgumentException ("Unknown reports: {0}. The reports are: {1}" -f ($unknown -join ', '), ($names -join ', ')))
            }
            foreach ($b in $boxes) {
                $want = $Include -ccontains $b.Text
                if ((& $isOn $b) -ne $want) {
                    $null = Invoke-HkzPress $b.Hwnd
                    Start-Sleep -Milliseconds 200
                    if ((& $isOn $b) -ne $want) { & $close; throw (New-HkzError "the report '$($b.Text)' did not turn $(if ($want) { 'on' } else { 'off' })") }
                }
            }
        }
        $on = @($boxes | Where-Object { & $isOn $_ } | ForEach-Object Text)
        if ($on.Count -eq 0) { & $close; throw (New-Object System.ArgumentException 'No report is on.') }
        Write-Verbose "reports: $($on -join ', ')"

        $null = Invoke-HkzButton $dialog 'PDF出力'
        $r = Save-HkzPdf $Path $procId $TimeoutSeconds
        [pscustomobject]@{
            Path    = $r.Path
            Length  = $r.Length
            Reports = $on
        }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Sets the designer's information (設計者情報) printed in the footer of the reports.

.DESCRIPTION
Shows the screen 「確認申請」 and opens ［設計者情報設定］. In the group
「フッター情報」 sets the given boxes, turns on 「設計者情報をフッターに表示する」
with -ShowInFooter (「…表示しない」 with -HideInFooter), and presses OK. Boxes
and the radio buttons that are not given are left as they are. The dialog is opened again to check what was kept.

The six boxes have no headings (Ver.5.20); they are told apart by their place:
two wide lines (Line1, Line2: such as the office, its registration and the
architect), then on the left the postal code and the address, on the right the
phone/fax and the URL. Each box is one line: a line feed cannot be put in.

.PARAMETER Line1
The first wide line (in the sample, the office).

.PARAMETER Line2
The second wide line.

.PARAMETER PostalCode
The postal code (〒).

.PARAMETER Address
The address.

.PARAMETER Phone
The phone and fax.

.PARAMETER Url
The URL.

.PARAMETER ShowInFooter
Turn on 「設計者情報をフッターに表示する」. This is a setting of HomesKZ2, not of the
project (C:\HomesKZ\Def2): it applies to every project opened afterwards, and
stays even if the project is closed without saving. -ShowInFooter:$false turns
on 「設計者情報をフッターに表示しない」. Without it, the radio buttons are left as they are.

.PARAMETER HideInFooter
The same as -ShowInFooter:$false.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Set-HkzDesignerInfo {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()][string]$Line1,
        [AllowEmptyString()][string]$Line2,
        [AllowEmptyString()][string]$PostalCode,
        [AllowEmptyString()][string]$Address,
        [AllowEmptyString()][string]$Phone,
        [AllowEmptyString()][string]$Url,
        [switch]$ShowInFooter,
        [switch]$HideInFooter,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    $names = @('Line1', 'Line2', 'PostalCode', 'Address', 'Phone', 'Url')
    foreach ($n in $names) {
        if ($PSBoundParameters.ContainsKey($n) -and $PSBoundParameters[$n] -match '[\r\n]') { throw (New-Object System.ArgumentException "$n has a line feed; each box is one line.") }
    }
    if ($ShowInFooter -and $HideInFooter) { throw (New-Object System.ArgumentException 'Give -ShowInFooter or -HideInFooter, not both.') }
    $hide = $HideInFooter -or ($PSBoundParameters.ContainsKey('ShowInFooter') -and -not $ShowInFooter)
    $radio = if ($hide) { '設計者情報をフッターに表示しない' } elseif ($ShowInFooter) { '設計者情報をフッターに表示する' } else { $null }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "設計者情報を設定する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $open = {
            $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds $script:PermitScreen
            $b = @(Get-HkzButtonStarting $main '設計者情報設定' | Where-Object { $_.Enabled })
            if ($b.Count -ne 1) { throw (New-HkzError "expected 1 button '設計者情報設定' in '$($main.Title)', found $($b.Count)") }
            $null = Invoke-HkzPress $b[0].Hwnd
            Wait-HkzWindow -Title '設計者情報設定' -ProcessId $main.ProcessId -TimeoutSeconds $TimeoutSeconds
        }
        $dialog = & $open
        try {
            $boxes = Get-HkzDesignerBox $dialog
            foreach ($n in $names) {
                if ($PSBoundParameters.ContainsKey($n)) { Set-HkzEditText $boxes[$n] ([string]$PSBoundParameters[$n]) $n }
            }
            if ($radio) { Set-HkzRadio $dialog $radio }
        } catch { Stop-HkzInputDialog $dialog; throw }
        Close-HkzInputDialog $dialog $script:ResetNotices $TimeoutSeconds

        $dialog = & $open
        try {
            $boxes = Get-HkzDesignerBox $dialog
            $kept = [ordered]@{}
            foreach ($n in $names) { $kept[$n] = [HomesKZ.Native]::Text($boxes[$n]) }
            $kept.ShowInFooter = Test-HkzOn $dialog '設計者情報をフッターに表示する'
        } finally { Stop-HkzInputDialog $dialog }
        $bound = $PSBoundParameters   # a script block of Where-Object has its own
        $bad = @($names | Where-Object { $bound.ContainsKey($_) -and $kept[$_] -cne [string]$bound[$_] } | ForEach-Object { "$_ shows '$($kept[$_])'" })
        if ($radio -and $kept.ShowInFooter -ne [bool]$ShowInFooter) { $bad += "'$radio' is not on" }
        if ($bad.Count -gt 0) { throw (New-HkzError ("「設計者情報設定」 did not keep the values: {0}" -f ($bad -join '; '))) }
        [pscustomobject]$kept
    } finally { Exit-HkzLock $lock }
}

# The six edit boxes of the group 「フッター情報」 of 「設計者情報設定」, by their place
# (Ver.5.20: no headings): Line1, Line2 (the two wide ones, top first), PostalCode
# and Address (on the left, top first), Phone and Url (on the right, top first).
function Get-HkzDesignerBox($Dialog) {
    $kids = @(Get-HkzChild $Dialog.Hwnd | Where-Object { $_.Visible })
    # A panel (WindowsForms10.Window.8, Ver.5.20) with the text, not a group box.
    $group = @($kids | Where-Object { $_.Text -ceq 'フッター情報' })
    if ($group.Count -ne 1) { throw (New-HkzError "expected 1 group 'フッター情報' in '$($Dialog.Title)', found $($group.Count)") }
    $g = $group[0].Rect   # left, top, width, height
    $edits = @($kids | Where-Object { $_.Class -like '*EDIT*' -and $_.Rect[0] -ge $g[0] -and $_.Rect[1] -ge $g[1] -and $_.Rect[0] + $_.Rect[2] -le $g[0] + $g[2] -and $_.Rect[1] + $_.Rect[3] -le $g[1] + $g[3] })
    if ($edits.Count -ne 6) { throw (New-HkzError "expected 6 edit boxes in 'フッター情報', found $($edits.Count)") }
    # Rows by their top (within half a box's height), top first: expected 1, 1, 2, 2 boxes.
    $rows = @()
    foreach ($e in @($edits | Sort-Object { $_.Rect[1] })) {
        if ($rows.Count -gt 0 -and [Math]::Abs($e.Rect[1] - $rows[-1][0].Rect[1]) -le [Math]::Max(3, $e.Rect[3] / 2)) { $rows[-1] += $e }
        else { $rows += , @($e) }
    }
    $counts = @($rows | ForEach-Object { $_.Count }) -join ','
    if ($counts -ne '1,1,2,2') { throw (New-HkzError "the edit boxes of 'フッター情報' are not laid out as expected (boxes per row: $counts)") }
    $wide = @($rows[0][0], $rows[1][0])
    $r3 = @($rows[2] | Sort-Object { $_.Rect[0] }); $r4 = @($rows[3] | Sort-Object { $_.Rect[0] })
    $left = @($r3[0], $r4[0]); $right = @($r3[1], $r4[1])
    return @{ Line1 = $wide[0].Hwnd; Line2 = $wide[1].Hwnd; PostalCode = $left[0].Hwnd; Address = $left[1].Hwnd; Phone = $right[0].Hwnd; Url = $right[1].Hwnd }
}

# The edit box just below the heading $Label (in another window than the
# heading's, Ver.5.20 「建物概要」: heading 71 x 24 at 140,438, box 38 x 19 at
# 145,461): a visible edit box whose left is within half the heading's width of
# the heading's left, and whose top is between the middle of the heading and
# half a heading below it (screen coordinates).
function Get-HkzEditBelow($Window, $Label) {
    $lr = $Label.Rect   # left, top, width, height
    $e = @(Get-HkzChild $Window.Hwnd | Where-Object {
            $_.Visible -and ($_.Class -ceq 'Edit' -or $_.Class -like '*.EDIT.*') -and
            [Math]::Abs($_.Rect[0] - $lr[0]) -le $lr[2] / 2 -and
            $_.Rect[1] -ge $lr[1] + $lr[3] / 2 -and $_.Rect[1] -le $lr[1] + $lr[3] * 1.5
        })
    if ($e.Count -ne 1) { throw (New-HkzError "expected 1 edit box below '$($Label.Text)' in '$($Window.Title)', found $($e.Count)") }
    return $e[0].Hwnd
}

<#
.SYNOPSIS
Sets the clear height between the horizontal members (横架材間内法寸法) of 「建物概要」.

.DESCRIPTION
Shows the menu screen and opens 「建物概要」 (the image button 94 x 50 at 17,81,
Ver.5.20), sets 「1階横架材間内法寸法」 and/or 「2階横架材間内法寸法」 and/or
「3階横架材間内法寸法」 (mm), and presses OK. HomesKZ2 takes the frame storey height as the height of the horizontal
member plus this, and the automatic buckling length of the columns (柱の小径)
from it: this is the setting that changes them for every column. The dialog is
opened again to check what was kept.

.PARAMETER Storey1
The clear height of the first storey (mm).

.PARAMETER Storey2
The clear height of the second storey (mm). A one-storey building has none.

.PARAMETER Storey3
The clear height of the third storey (mm), of a 3-storey building.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Set-HkzClearHeight {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [ValidateRange(1, 10000)]
        [int]$Storey1,
        [ValidateRange(1, 10000)]
        [int]$Storey2,
        [ValidateRange(1, 10000)]
        [int]$Storey3,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    $want = [ordered]@{}
    if ($Storey1) { $want['1階横架材間内法寸法'] = [string]$Storey1 }
    if ($Storey2) { $want['2階横架材間内法寸法'] = [string]$Storey2 }
    if ($Storey3) { $want['3階横架材間内法寸法'] = [string]$Storey3 }
    if ($want.Count -eq 0) { throw (New-Object System.ArgumentException 'Give -Storey1, -Storey2 and/or -Storey3.') }
    $cancel = { param($d) Stop-HkzInputDialog $d 'ｷｬﾝｾﾙ' }   # half-width kana
    $open = {
        $main = Enter-HkzMenuScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds
        Assert-HkzNotOpen $main.ProcessId '建物概要 -'
        $null = Invoke-HkzButtonAt $main -Width 94 -Height 50 -Offset 17, 81
        Wait-HkzWindow -Title '建物概要 -' -ProcessId $main.ProcessId -TimeoutSeconds $TimeoutSeconds
    }
    $field = { param($d, $label) Get-HkzEditBelow $d (Get-HkzLabelLoose $d $label) }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "横架材間内法寸法を設定する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $dialog = & $open
        try {
            foreach ($k in $want.Keys) {
                # A building without the storey has no such box (docs/survey-results.md 44).
                if (@(Get-HkzChild $dialog.Hwnd | Where-Object { (Test-HkzLabel $_) -and ($_.Text -replace '\s', '') -ceq $k }).Count -eq 0) { throw (New-Object System.ArgumentException "the building has no $($k.Substring(0, 2)): no 「$k」 in 「建物概要」") }
            }
            foreach ($k in $want.Keys) {
                Set-HkzEditText (& $field $dialog $k) $want[$k] $k
            }
        } catch { & $cancel $dialog; throw }
        Close-HkzInputDialog $dialog $script:ResetNotices $TimeoutSeconds 'ｷｬﾝｾﾙ'

        $dialog = & $open
        try {
            $kept = [ordered]@{}
            foreach ($k in $want.Keys) { $kept[$k] = [HomesKZ.Native]::Text((& $field $dialog $k)) }
        } finally { & $cancel $dialog }
        $bad = @($want.Keys | Where-Object { $kept[$_] -cne $want[$_] } | ForEach-Object { "$_ shows '$($kept[$_])'" })
        if ($bad.Count -gt 0) { throw (New-HkzError ("「建物概要」 did not keep the values: {0}" -f ($bad -join '; '))) }
        [pscustomobject]@{ Storey1 = $kept['1階横架材間内法寸法']; Storey2 = $kept['2階横架材間内法寸法']; Storey3 = $kept['3階横架材間内法寸法'] }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Sets the seismic zone factor, the base wind speed and the snow depth of 「建物概要」.

.DESCRIPTION
Shows the menu screen and opens 「建物概要」 (as Set-HkzClearHeight), sets what
is given, and presses OK; at least one must be given. The dialog is opened
again to check what was kept. The ground type, the terrain category, the
live loads and the route of the calculation are not in 「建物概要」
(docs/survey-results.md 39): the terrain category is set by
Set-HkzExternalForce -TerrainCategory.

.PARAMETER SeismicZone
The seismic zone factor Z (「地震地域係数Z」): 1.0, 0.9, 0.8 and 0.7 are its radio
buttons; another value is entered by hand (「任意入力」).

.PARAMETER WindSpeed
The base wind speed V0 in m/s (「基準風速Vo(m/sec)」): one of the items of its
list (30, 32, ... 46).

.PARAMETER SnowDepth
The vertical snow depth in cm (「垂直積雪量」).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Set-HkzSiteCondition {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [ValidateRange(0.1, 2.0)]
        [double]$SeismicZone,
        [ValidateRange(1, 100)]
        [int]$WindSpeed,
        [ValidateRange(1, 1000)]
        [int]$SnowDepth,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $hasZ = $PSBoundParameters.ContainsKey('SeismicZone')
    # The box takes 2 decimals: a value with more would be kept rounded.
    if ($hasZ -and [Math]::Round($SeismicZone, 2) -ne $SeismicZone) { throw (New-Object System.ArgumentException '-SeismicZone takes at most 2 decimals.') }
    if (-not $hasZ -and -not $WindSpeed -and -not $SnowDepth) { throw (New-Object System.ArgumentException 'Give at least one of -SeismicZone, -WindSpeed and -SnowDepth.') }
    # The radio button of Z, or 任意入力 and the text of its edit box.
    $zRadio = $null; $zText = $null
    if ($hasZ) {
        $zRadio = switch ($SeismicZone) { 1.0 { '1.0' } 0.9 { '0.9' } 0.8 { '0.8' } 0.7 { '0.7（沖縄県）' } default { '任意入力' } }
        if ($zRadio -ceq '任意入力') { $zText = $SeismicZone.ToString('0.00', $inv) }
    }
    $cancel = { param($d) Stop-HkzInputDialog $d 'ｷｬﾝｾﾙ' }   # half-width kana
    $open = {
        $main = Enter-HkzMenuScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds
        Assert-HkzNotOpen $main.ProcessId '建物概要 -'
        $null = Invoke-HkzButtonAt $main -Width 94 -Height 50 -Offset 17, 81
        Wait-HkzWindow -Title '建物概要 -' -ProcessId $main.ProcessId -TimeoutSeconds $TimeoutSeconds
    }
    $field = { param($d, $label) Get-HkzEditOnLine $d (Get-HkzLabelLoose $d $label) }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "建物概要の地域係数・風速・積雪を設定する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $dialog = & $open
        try {
            if ($zRadio) { Set-HkzRadio $dialog $zRadio }
            if ($zText) { Set-HkzEditText (Get-HkzZoneBox $dialog) $zText '地震地域係数Z' }
            # The heading as shown (compared without white space).
            if ($WindSpeed) { $null = Select-HkzFieldItem $dialog (Get-HkzLabelLoose $dialog $script:WindSpeedLabel).Text ([string]$WindSpeed) }
            if ($SnowDepth) { Set-HkzEditText (& $field $dialog '垂直積雪量：') ([string]$SnowDepth) '垂直積雪量' }
        } catch { & $cancel $dialog; throw }
        Close-HkzInputDialog $dialog $script:ResetNotices $TimeoutSeconds 'ｷｬﾝｾﾙ'

        $dialog = & $open
        try {
            $kept = [ordered]@{}
            if ($zRadio) {
                $kept.SeismicZone = if (-not (Test-HkzOn $dialog $zRadio)) { "not $zRadio" } elseif ($zText) { [HomesKZ.Native]::Text((Get-HkzZoneBox $dialog)) } else { $zRadio }
            }
            if ($WindSpeed) {
                $c = [HomesKZ.Native]::FieldNear((Get-HkzLabelLoose $dialog $script:WindSpeedLabel).Hwnd, $true)
                $items = @([HomesKZ.Native]::ComboItems($c)); $i = [HomesKZ.Native]::ComboCur($c)
                $kept.WindSpeed = if ($i -ge 0 -and $i -lt $items.Count) { $items[$i] } else { '' }
            }
            if ($SnowDepth) { $kept.SnowDepth = [HomesKZ.Native]::Text((& $field $dialog '垂直積雪量：')) }
        } finally { & $cancel $dialog }
        $num = { param($t, $want) $v = 0.0; [double]::TryParse($t, [System.Globalization.NumberStyles]::Float, $inv, [ref]$v) -and [Math]::Abs($v - $want) -le 0.005 }
        $bad = @()
        if ($zRadio) {
            $okZ = if ($zText) { & $num $kept.SeismicZone $SeismicZone } else { $kept.SeismicZone -ceq $zRadio }
            if (-not $okZ) { $bad += "地震地域係数Z shows '$($kept.SeismicZone)'" }
        }
        if ($WindSpeed -and $kept.WindSpeed -cne [string]$WindSpeed) { $bad += "基準風速 shows '$($kept.WindSpeed)'" }
        if ($SnowDepth -and -not (& $num $kept.SnowDepth $SnowDepth)) { $bad += "垂直積雪量 shows '$($kept.SnowDepth)'" }
        if ($bad.Count -gt 0) { throw (New-HkzError ("「建物概要」 did not keep the values: {0}" -f ($bad -join '; '))) }
        $out = [ordered]@{}
        if ($hasZ) { $out.SeismicZone = $SeismicZone }
        if ($WindSpeed) { $out.WindSpeed = $WindSpeed }
        if ($SnowDepth) { $out.SnowDepth = $SnowDepth }
        [pscustomobject]$out
    } finally { Exit-HkzLock $lock }
}

# The heading of the base wind speed in 「建物概要」 (Ver.5.20, docs/survey-results.md 39).
$script:WindSpeedLabel = '基準風速Vo(m/sec)：'

# The edit box of 「任意入力」 of 「地震地域係数Z」 in 「建物概要」: the one on the line
# of the radio button 「任意入力」, to its right (Ver.5.20: 33 x 19).
function Get-HkzZoneBox($Dialog) {
    $r = @(Get-HkzChild $Dialog.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq '任意入力' })
    if ($r.Count -ne 1) { throw (New-HkzError "expected 1 radio button '任意入力' in '$($Dialog.Title)', found $($r.Count)") }
    return (Get-HkzEditOnLine $Dialog $r[0])
}

<#
.SYNOPSIS
Sets the dead loads (固定荷重) of 「荷重設定」 by their load patterns (許容応力度計算).

.DESCRIPTION
Shows the input screen 荷重外力 of 許容応力度計算 (from the menu screen) and
opens ［荷重設定］. In the group 「固定荷重(G)」, chooses for each part (部位)
given the load pattern (荷重パターン), which fills in its unit load. Reads all
the given parts again and chooses again those that changed, then presses OK.
Parts that are not given are left as they are. Only 「全ての階で同一の設定」 (the
same for every storey, the default) is supported.

.PARAMETER DeadLoadPattern
The load pattern of each part: @{ '<部位>' = '<荷重パターン>' }, such as
@{ '屋根' = '屋根（瓦）'; '外壁' = '外壁（窯業系サイディング）'; '床' = '床（畳・フローリング）' }.
The parts are the headings of the screen (white space and line feeds do not
matter); the patterns are the items of their lists (docs/screens.md).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Set-HkzLoadSetting {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$DeadLoadPattern,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    if ($DeadLoadPattern.Count -eq 0) { throw (New-Object System.ArgumentException 'DeadLoadPattern must give at least one part.') }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "固定荷重の荷重パターンを設定する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $dialog = (Open-HkzInputDialog $ProcessId '荷重外力' '荷重設定' '荷重設定' $TimeoutSeconds)[0]
        try {
            if (-not (Test-HkzOn $dialog '全ての階で同一の設定')) { throw (New-Object System.NotSupportedException 'The dead loads are set for each storey (階ごとに個別の設定), which is not supported.') }
            $combos = @{}
            foreach ($part in $DeadLoadPattern.Keys) {
                try { $label = Get-HkzLabelLoose $dialog $part }
                catch [System.ArgumentException] {
                    # List the headings that have a list next to them.
                    $heads = @(Get-HkzChild $dialog.Hwnd | Where-Object { (Test-HkzLabel $_) -and $_.Text -and [HomesKZ.Native]::FieldNear($_.Hwnd, $true) -ne [IntPtr]::Zero } | ForEach-Object { $_.Text -replace '\s', '' })
                    throw (New-Object System.ArgumentException "'$part' is not a heading of '荷重設定'; the headings with a list are: $($heads -join ', ')")
                }
                $combo = [HomesKZ.Native]::FieldNear($label.Hwnd, $true)
                if ($combo -eq [IntPtr]::Zero) { throw (New-HkzError "no list next to '$part'") }
                $items = @([HomesKZ.Native]::ComboItems($combo))
                $want = [string]$DeadLoadPattern[$part]
                if ($items -cnotcontains $want) { throw (New-Object System.ArgumentException "'$want' is not a load pattern of '$part'; the patterns are: $($items -join ', ')") }
                $combos[$part] = @{ Combo = $combo; Index = [array]::IndexOf($items, $want); Item = $want }
            }
            $shown = { param($c) [HomesKZ.Native]::ComboCur($c.Combo) }
            for ($pass = 0; $pass -lt 3; $pass++) {
                $wrong = @($combos.Keys | Where-Object { (& $shown $combos[$_]) -ne $combos[$_].Index })
                if ($wrong.Count -eq 0) { break }
                foreach ($k in $wrong) {
                    $null = [HomesKZ.Native]::ComboSelectWithin($combos[$k].Combo, $combos[$k].Index, $script:ActionWaitMs)
                    Write-Verbose "$k = $($combos[$k].Item)"
                }
                Start-Sleep -Milliseconds 300
            }
            $wrong = @($combos.Keys | Where-Object { (& $shown $combos[$_]) -ne $combos[$_].Index })
            if ($wrong.Count -gt 0) { throw (New-HkzError "the load patterns of these parts did not stay: $($wrong -join ', ')") }
        } catch { Stop-HkzInputDialog $dialog; throw }
        Close-HkzInputDialog $dialog $script:ResetNotices $TimeoutSeconds
        [pscustomobject]@{ DeadLoadPattern = $DeadLoadPattern }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Sets 「建物の最高高さと軒高さの平均」 and/or 「地表面粗度区分」 of 「外力設定」 (許容応力度計算).

.DESCRIPTION
Shows the input screen 荷重外力 of 許容応力度計算 and opens ［外力設定］, gives
the height to 「建物の最高高さと軒高さの平均」 and/or chooses the terrain
category, and presses OK. Then opens 「外力設定」 again to read what HomesKZ2
kept (the other values shown in the window change only after OK), and closes
it with キャンセル. At least one of -AverageHeight and -TerrainCategory must be given.

The four radio buttons of 「地表面粗度区分」 have no text: they are, from the
left, Ⅰ to Ⅳ (the columns of the table under them; Ver.5.20,
docs/survey-results.md 39). New data has Ⅲ.

.PARAMETER AverageHeight
The average of the highest height and the eaves height of the building, in m (> 0).

.PARAMETER TerrainCategory
The terrain category (地表面粗度区分): 1 to 4 for Ⅰ to Ⅳ.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Set-HkzExternalForce {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [ValidateRange(0.01, 1000)]
        [double]$AverageHeight,
        [ValidateRange(1, 4)]
        [int]$TerrainCategory,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    $hasHeight = $PSBoundParameters.ContainsKey('AverageHeight')
    if (-not $hasHeight -and -not $TerrainCategory) { throw (New-Object System.ArgumentException 'Give -AverageHeight and/or -TerrainCategory.') }
    $label = '建物の最高高さと軒高さの平均'
    $text = $AverageHeight.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $open = { (Open-HkzInputDialog $ProcessId '荷重外力' '外力設定' '外力設定' $TimeoutSeconds)[0] }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "外力設定を変更する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $dialog = & $open
        try {
            if ($hasHeight) { Set-HkzFieldText $dialog $label $text }
            else {
                # HomesKZ2 refuses OK while the height is empty (new data, survey 41).
                $now = [HomesKZ.Native]::Text([HomesKZ.Native]::FieldNear((Get-HkzLabel $dialog $label), $false))
                if (-not "$now".Trim()) { throw (New-Object System.ArgumentException "'$label' is empty in this data: give -AverageHeight too") }
            }
            if ($TerrainCategory) {
                $r = (Get-HkzTerrainRadio $dialog)[$TerrainCategory - 1]
                $null = Invoke-HkzPress $r
                Start-Sleep -Milliseconds 200
                if (-not (Test-HkzAccOn $r)) { throw (New-HkzError "the radio button $TerrainCategory of 「地表面粗度区分」 is not on after it was pressed") }
            }
        } catch { Stop-HkzInputDialog $dialog; throw }
        Close-HkzInputDialog $dialog $script:ResetNotices $TimeoutSeconds
        # Read back what HomesKZ2 kept (it shows 「3.50」 for 3.5).
        $dialog = & $open
        try {
            $kept = if ($hasHeight) { [HomesKZ.Native]::Text([HomesKZ.Native]::FieldNear((Get-HkzLabel $dialog $label), $false)) } else { $null }
            $on = if ($TerrainCategory) { @(Get-HkzTerrainRadio $dialog | ForEach-Object { Test-HkzAccOn $_ }) } else { @() }
        } finally { Stop-HkzInputDialog $dialog }
        $out = [ordered]@{}
        if ($hasHeight) {
            $value = 0.0
            if (-not [double]::TryParse($kept, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$value) -or [Math]::Abs($value - $AverageHeight) -gt 0.005) {
                throw (New-HkzError "'$label' shows '$kept', not $text")
            }
            $out.AverageHeight = $value
        }
        if ($TerrainCategory) {
            $which = @(for ($i = 0; $i -lt $on.Count; $i++) { if ($on[$i]) { $i + 1 } })
            if ($which.Count -ne 1 -or $which[0] -ne $TerrainCategory) { throw (New-HkzError "「地表面粗度区分」 has $(if ($which.Count) { $which -join ', ' } else { 'none' }) on, not $TerrainCategory") }
            $out.TerrainCategory = $TerrainCategory
        }
        [pscustomobject]$out
    } finally { Exit-HkzLock $lock }
}

# The four radio buttons of 「地表面粗度区分」 in 「外力設定」, from the left (Ⅰ to Ⅳ):
# radio buttons (MSAA role 45) without text on the line of the heading, to its
# right (Ver.5.20: 13 x 13, docs/survey-results.md 39).
function Get-HkzTerrainRadio($Dialog) {
    $l = Get-HkzLabelLoose $Dialog '地表面粗度区分'
    $lr = $l.Rect
    $r = @(Get-HkzChild $Dialog.Hwnd | Where-Object {
            $_.Visible -and -not $_.Text -and $_.Rect[0] -gt $lr[0] + $lr[2] -and
            [Math]::Abs(($_.Rect[1] + $_.Rect[3] / 2) - ($lr[1] + $lr[3] / 2)) -le [Math]::Max($lr[3], $_.Rect[3]) / 2 -and
            [HomesKZ.Native]::AccRole($_.Hwnd) -eq 45
        } | Sort-Object { $_.Rect[0] })
    if ($r.Count -ne 4) { throw (New-HkzError "expected 4 radio buttons of 「地表面粗度区分」 in '$($Dialog.Title)', found $($r.Count)") }
    return @($r | ForEach-Object { $_.Hwnd })
}

# Whether the check box or radio button $Hwnd is on (MSAA).
function Test-HkzAccOn([IntPtr]$Hwnd) {
    $state = [HomesKZ.Native]::AccState($Hwnd)
    if ($state -lt 0) { throw (New-HkzError 'cannot read whether a button is on (MSAA)') }
    return (($state -band 0x10) -ne 0)
}

<#
.SYNOPSIS
Sets the roofing material (屋根葺き材) of 「屋根関連設定」 (許容応力度計算).

.DESCRIPTION
Shows the screen 許容応力度計算 and opens ［屋根関連設定］. In 「１．屋根葺き材の
設定」, gives the specification (仕様) and the short-term allowable uplift load
(短期許容引き上げ荷重) that are given, and the roof pitch of the dimensions for
the checks (「屋根勾配」), and presses OK. Setting the dialog with OK
also counts as 「屋根関連設定」 done.

.PARAMETER RoofingSpec
The specification of the roofing material (仕様), such as its product name.

.PARAMETER UpliftCapacity
The short-term allowable uplift load of the roofing material, in N/㎡ (> 0).

.PARAMETER Pitch
The roof pitch (寸, such as 4 for 4寸) of 「①②③の検定に使用する寸法」 (「屋根勾配」).
It must be that of the roof of the CAD input (Invoke-HkzAutoInput 屋根), or
許容応力度計算 has the input error 「屋根関連設定で設定された屋根勾配とCAD入力された屋根の
勾配が一致しません。」. HomesKZ2 refuses OK while the specification and the uplift
load are empty: give them too in new data. Once the building has roofs,
HomesKZ2 refuses OK until 「屋根面ピーク風力係数」 is set (「屋根面ピーク風力係数で
未設定の項目があります。…」, thrown; survey 40): give -VergeEnd and -VergeTop too.

.PARAMETER VergeEnd
Whether the roofs have 「けらば先端」 of 「屋根面ピーク風力係数」: 存在する or 存在しない.
Chosen for every roof pitch that the dialog lists. The building must have a
roof already (an ArgumentException is thrown if not, and nothing is changed).

.PARAMETER VergeTop
The same for 「けらば頂部」.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Set-HkzRoofSetting {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [string]$RoofingSpec,
        [ValidateRange(1, 1000000)]
        [double]$UpliftCapacity,
        [ValidateRange(0, 20)]
        [double]$Pitch,
        [ValidateSet('存在する', '存在しない')]
        [string]$VergeEnd,
        [ValidateSet('存在する', '存在しない')]
        [string]$VergeTop,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    $fields = [ordered]@{}
    if ($PSBoundParameters.ContainsKey('RoofingSpec')) { $fields['仕様：'] = $RoofingSpec }
    if ($PSBoundParameters.ContainsKey('UpliftCapacity')) { $fields['短期許容引き上げ荷重：'] = $UpliftCapacity.ToString([System.Globalization.CultureInfo]::InvariantCulture) }
    if ($PSBoundParameters.ContainsKey('Pitch')) { $fields['屋根勾配'] = $Pitch.ToString([System.Globalization.CultureInfo]::InvariantCulture) }
    # Column of 「屋根面ピーク風力係数」 -> choice.
    $peaks = [ordered]@{}
    if ($PSBoundParameters.ContainsKey('VergeEnd')) { $peaks['けらば先端'] = $VergeEnd }
    if ($PSBoundParameters.ContainsKey('VergeTop')) { $peaks['けらば頂部'] = $VergeTop }
    if ($fields.Count + $peaks.Count -eq 0) { throw (New-Object System.ArgumentException 'Give at least one of -RoofingSpec, -UpliftCapacity, -Pitch, -VergeEnd and -VergeTop.') }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "屋根関連設定を変更する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $dialog = (Open-HkzInputDialog $ProcessId '計算' '屋根関連設定' '屋根関連設定' $TimeoutSeconds)[0]
        try {
            if ($peaks.Count -gt 0) {
                $columns = Get-HkzRoofPeakCombo $dialog
                foreach ($k in $peaks.Keys) { foreach ($c in $columns[$k]) { Set-HkzComboItem $c $peaks[$k] $k } }
            }
            # The labels cover their edit boxes: take the edit box on each label's line.
            foreach ($k in $fields.Keys) {
                $edit = Get-HkzEditOnLine $dialog (Get-HkzLabelLoose $dialog $k)
                [HomesKZ.Native]::SetText($edit, $fields[$k])
                $now = [HomesKZ.Native]::Text($edit)
                if ($now -cne $fields[$k]) { throw (New-HkzError "the edit box of '$k' shows '$now', not '$($fields[$k])'") }
                Write-Verbose "$k $($fields[$k])"
            }
        } catch { Stop-HkzInputDialog $dialog; throw }
        Close-HkzInputDialog $dialog $script:ResetNotices $TimeoutSeconds
        # Only what was given: the rest is not read.
        $out = [ordered]@{}
        if ($PSBoundParameters.ContainsKey('RoofingSpec')) { $out.RoofingSpec = $RoofingSpec }
        if ($PSBoundParameters.ContainsKey('UpliftCapacity')) { $out.UpliftCapacity = $UpliftCapacity }
        if ($PSBoundParameters.ContainsKey('Pitch') -or $peaks.Count -gt 0) {
            # Read back what HomesKZ2 kept (it may show the pitch 4 as 「4.0」).
            $dialog = (Open-HkzInputDialog $ProcessId '計算' '屋根関連設定' '屋根関連設定' $TimeoutSeconds)[0]
            try {
                $kept = [HomesKZ.Native]::Text((Get-HkzEditOnLine $dialog (Get-HkzLabelLoose $dialog '屋根勾配')))
                if ($peaks.Count -gt 0) {
                    $columns = Get-HkzRoofPeakCombo $dialog
                    foreach ($k in $peaks.Keys) {
                        foreach ($c in $columns[$k]) {
                            $i = [HomesKZ.Native]::ComboCur($c)
                            $now = if ($i -ge 0) { @([HomesKZ.Native]::ComboItems($c))[$i] } else { '' }
                            if ($now -cne $peaks[$k]) { throw (New-HkzError "「$k」 of 「屋根関連設定」 shows '$now', not '$($peaks[$k])'") }
                        }
                    }
                }
            } finally { Stop-HkzInputDialog $dialog }
        }
        if ($peaks.Contains('けらば先端')) { $out.VergeEnd = $VergeEnd }
        if ($peaks.Contains('けらば頂部')) { $out.VergeTop = $VergeTop }
        if ($PSBoundParameters.ContainsKey('Pitch')) {
            $v = 0.0
            if (-not [double]::TryParse($kept, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v) -or [Math]::Abs($v - $Pitch) -gt 0.005) { throw (New-HkzError "「屋根勾配」 of 「屋根関連設定」 shows '$kept', not $Pitch") }
            $out.Pitch = $v
        }
        [pscustomobject]$out
    } finally { Exit-HkzLock $lock }
}

# The combo boxes of 「屋根面ピーク風力係数」 of 「屋根関連設定」 that can be used, one per
# roof pitch, by column: two columns of 5, 「けらば先端」 on the left and 「けらば頂部」 on
# the right; those of no roof are disabled (docs/survey-results.md 52).
function Get-HkzRoofPeakCombo($Dialog) {
    $combos = @(Get-HkzChild $Dialog.Hwnd | Where-Object {
            $_.Visible -and $_.Class -like '*COMBOBOX*' -and $_.Enabled -and
            (@([HomesKZ.Native]::ComboItems($_.Hwnd)) -join '/') -ceq '未設定/存在する/存在しない'
        })
    if ($combos.Count -eq 0) { throw (New-Object System.ArgumentException '「屋根面ピーク風力係数」 cannot be chosen: the building has no roof yet (read an IFC with a roof, or Invoke-HkzAutoInput 屋根). Nothing was changed') }
    $lefts = @($combos | ForEach-Object { $_.Rect[0] } | Sort-Object -Unique)
    if ($lefts.Count -ne 2) { throw (New-HkzError "expected 2 columns of 「屋根面ピーク風力係数」, found $($lefts.Count)") }
    return @{
        'けらば先端' = @($combos | Where-Object { $_.Rect[0] -eq $lefts[0] } | ForEach-Object Hwnd)
        'けらば頂部' = @($combos | Where-Object { $_.Rect[0] -eq $lefts[1] } | ForEach-Object Hwnd)
    }
}

<#
.SYNOPSIS
Sets 「基礎 仕様設定」 (許容応力度計算): the tie of the shear reinforcement, the
allowable bearing capacity qa, the reinforcement of the slab, and the sizes
(beam width, height above the ground, slab thickness, embedment, covers).

.DESCRIPTION
Shows the input screen 基礎伏図 of 許容応力度計算 and opens ［基礎 仕様設定］,
sets what is given, and presses OK. Parameters that are not given are left as
they are; at least one must be given. These are the values for the whole
building (each foundation can differ by 「基礎個別設定」, not handled here).

HomesKZ2 refuses OK while none of the ties is on (as in data read from an
IFC): -ShearRebarTie must then be given, or an ArgumentException is thrown
before anything is changed.

HomesKZ2 then notes, for 緊結あり (フックあり), the width of the foundation beam
that the shear reinforcement needs, and 「梁せい計算の結果がリセットされました。」;
both are closed with OK. The dialog is opened again to check what was kept.

.PARAMETER ShearRebarTie
How the shear reinforcement is tied to the main bars: フックあり (緊結あり (フックあり)),
ユニット鉄筋等, 設計者判断, or フックなし (緊結なし (フックなし)). None is on in new data.

.PARAMETER BearingCapacity
The long-term allowable bearing capacity of the ground qa (kN/㎡), entered by
hand (「qa ＝」).

.PARAMETER SlabRebarShort
The bar of the slab reinforcement in the short direction (短辺), such as 'D13'.

.PARAMETER SlabRebarShortPitch
Its pitch (mm), such as 200.

.PARAMETER SlabRebarLong
The bar in the long direction (長辺), such as 'D13'.

.PARAMETER SlabRebarLongPitch
Its pitch (mm).

.PARAMETER BeamWidth
The width of the foundation beam b (mm, 「基礎梁幅 b」).

.PARAMETER AboveGroundHeight
The height of the foundation beam above the ground Dg (mm, 「地上高さ Dg」; the
height of the upstand). The caution of 許容応力度計算 asks 400 or more.

.PARAMETER SlabThickness
The thickness of the slab d (mm, 「底盤厚 d」). A べた基礎 whose slab is 1/30 of
the short side of a section or thinner cannot be checked (input error 127).

.PARAMETER SlabAboveGround
The height of the slab above the ground dh (mm, 「底盤地上高さ dh」).

.PARAMETER EmbedmentDepth
The depth of embedment of the outer foundation Df (mm, 「根入れ深さ Df (外周部)」).

.PARAMETER CoverAboveGround
The cover of the upstand dt (mm, 「かぶり厚さ dt (立上がり部分)」; the caution asks
50 or more).

.PARAMETER CoverInGround
The cover of the part on the ground fdt (mm, 「かぶり厚さ fdt (接地部分)」; the
caution asks 70 or more).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Set-HkzFoundationSpec {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [ValidateSet('フックあり', 'ユニット鉄筋等', '設計者判断', 'フックなし')]
        [string]$ShearRebarTie,
        [ValidateRange(1, 10000)]
        [double]$BearingCapacity,
        [ValidatePattern('^D\d+$')]
        [string]$SlabRebarShort,
        [ValidateRange(1, 10000)]
        [int]$SlabRebarShortPitch,
        [ValidatePattern('^D\d+$')]
        [string]$SlabRebarLong,
        [ValidateRange(1, 10000)]
        [int]$SlabRebarLongPitch,
        [ValidateRange(1, 10000)]
        [int]$BeamWidth,
        [ValidateRange(1, 10000)]
        [int]$AboveGroundHeight,
        [ValidateRange(1, 10000)]
        [int]$SlabThickness,
        [ValidateRange(1, 10000)]
        [int]$SlabAboveGround,
        [ValidateRange(1, 10000)]
        [int]$EmbedmentDepth,
        [ValidateRange(1, 1000)]
        [int]$CoverAboveGround,
        [ValidateRange(1, 1000)]
        [int]$CoverInGround,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    $bound = $PSBoundParameters   # a script block of Where-Object has its own
    $sizes = @($script:FoundationSizeLabels.Keys | Where-Object { $bound.ContainsKey($_) })
    $given = @('ShearRebarTie', 'BearingCapacity', 'SlabRebarShort', 'SlabRebarShortPitch', 'SlabRebarLong', 'SlabRebarLongPitch') + $sizes | Where-Object { $bound.ContainsKey($_) }
    if (@($given).Count -eq 0) { throw (New-Object System.ArgumentException 'Give at least one setting.') }
    $radio = if ($ShearRebarTie) { $script:TieRadios[[array]::IndexOf(@('フックあり', 'ユニット鉄筋等', '設計者判断', 'フックなし'), $ShearRebarTie)] } else { $null }
    $qa = if ($PSBoundParameters.ContainsKey('BearingCapacity')) { $BearingCapacity.ToString([System.Globalization.CultureInfo]::InvariantCulture) } else { $null }
    $open = { (Open-HkzInputDialog $ProcessId '基礎伏図' '基礎 仕様設定' '基礎 仕様設定' $TimeoutSeconds)[0] }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "基礎の仕様を設定する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $dialog = & $open
        try {
            # OK is refused while none of the ties is on (「［基礎梁のせん断補強筋と主筋の緊結］が\n
            # 未設定です。…」, as in data read from an IFC: docs/survey-results.md 39).
            if (-not $radio -and @($script:TieRadios | Where-Object { Test-HkzOn $dialog $_ }).Count -eq 0) {
                throw (New-Object System.ArgumentException '「基礎梁のせん断補強筋と主筋の緊結」 is not set in this data, and HomesKZ2 refuses OK without it: give -ShearRebarTie too')
            }
            if ($radio) { Set-HkzRadio $dialog $radio }
            if ($null -ne $qa) { Set-HkzFieldText $dialog $script:QaLabel $qa }
            if ($SlabRebarShort) { $null = Select-HkzFieldItem $dialog '短辺' $SlabRebarShort }
            if ($SlabRebarLong) { $null = Select-HkzFieldItem $dialog '長辺' $SlabRebarLong }
            if ($SlabRebarShortPitch -or $SlabRebarLongPitch) { $pitch = @(Get-HkzSlabPitchBox $dialog) }
            if ($SlabRebarShortPitch) { Set-HkzEditText $pitch[0] ([string]$SlabRebarShortPitch) '短辺のピッチ' }
            if ($SlabRebarLongPitch) { Set-HkzEditText $pitch[1] ([string]$SlabRebarLongPitch) '長辺のピッチ' }
            foreach ($k in $sizes) { Set-HkzEditText (Get-HkzFoundationSizeBox $dialog $k) ([string]$bound[$k]) $script:FoundationSizeLabels[$k] }
        } catch { Stop-HkzInputDialog $dialog; throw }
        # Notes: the width of the beam for フックあり; a change of the tie (「[基礎梁の…緊結]\nの設定が
        # 変更されています。…よろしいですか？」, OK/キャンセル); the results reset (Ver.5.20).
        # The caution of フックなし (「▼留意事項 ：…プログラム認定の対象外になります。…」) is the
        # designer's to read: it is thrown.
        Close-HkzInputDialog $dialog (@('［基礎梁のせん断補強筋と主筋の緊結］が', '[基礎梁のせん断補強筋と主筋の緊結]') + $script:ResetNotices) $TimeoutSeconds

        # Read back what HomesKZ2 kept.
        $dialog = & $open
        try {
            $kept = [ordered]@{}
            if ($radio) { $kept.ShearRebarTie = if (Test-HkzOn $dialog $radio) { $radio } else { '' } }
            if ($null -ne $qa) { $kept.BearingCapacity = [HomesKZ.Native]::Text([HomesKZ.Native]::FieldNear((Get-HkzLabel $dialog $script:QaLabel), $false)) }
            $comboText = { param($label) $c = [HomesKZ.Native]::FieldNear((Get-HkzLabel $dialog $label), $true); $items = @([HomesKZ.Native]::ComboItems($c)); $i = [HomesKZ.Native]::ComboCur($c); if ($i -ge 0 -and $i -lt $items.Count) { $items[$i] } else { '' } }
            if ($SlabRebarShort) { $kept.SlabRebarShort = & $comboText '短辺' }
            if ($SlabRebarLong) { $kept.SlabRebarLong = & $comboText '長辺' }
            if ($SlabRebarShortPitch -or $SlabRebarLongPitch) { $pitch = @(Get-HkzSlabPitchBox $dialog) }
            if ($SlabRebarShortPitch) { $kept.SlabRebarShortPitch = [HomesKZ.Native]::Text($pitch[0]) }
            if ($SlabRebarLongPitch) { $kept.SlabRebarLongPitch = [HomesKZ.Native]::Text($pitch[1]) }
            foreach ($k in $sizes) { $kept[$k] = [HomesKZ.Native]::Text((Get-HkzFoundationSizeBox $dialog $k)) }
        } finally { Stop-HkzInputDialog $dialog }
        $bad = @()
        if ($radio -and $kept.ShearRebarTie -cne $radio) { $bad += "'$radio' is not on" }
        if ($null -ne $qa) { $v = 0.0; if (-not [double]::TryParse($kept.BearingCapacity, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v) -or [Math]::Abs($v - $BearingCapacity) -gt 0.005) { $bad += "qa shows '$($kept.BearingCapacity)'" } }
        if ($SlabRebarShort -and $kept.SlabRebarShort -cne $SlabRebarShort) { $bad += "短辺 shows '$($kept.SlabRebarShort)'" }
        if ($SlabRebarLong -and $kept.SlabRebarLong -cne $SlabRebarLong) { $bad += "長辺 shows '$($kept.SlabRebarLong)'" }
        if ($SlabRebarShortPitch -and $kept.SlabRebarShortPitch -cne [string]$SlabRebarShortPitch) { $bad += "the pitch of 短辺 shows '$($kept.SlabRebarShortPitch)'" }
        if ($SlabRebarLongPitch -and $kept.SlabRebarLongPitch -cne [string]$SlabRebarLongPitch) { $bad += "the pitch of 長辺 shows '$($kept.SlabRebarLongPitch)'" }
        foreach ($k in $sizes) {
            # The box may show the number with decimals (as 「3.50」 in 「外力設定」).
            $v = 0.0
            if (-not [double]::TryParse($kept[$k], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v) -or [Math]::Abs($v - $bound[$k]) -gt 0.005) { $bad += "$($script:FoundationSizeLabels[$k]) shows '$($kept[$k])'" }
        }
        if ($bad.Count -gt 0) { throw (New-HkzError ("「基礎 仕様設定」 did not keep the values: {0}" -f ($bad -join '; '))) }
        [pscustomobject]$kept
    } finally { Exit-HkzLock $lock }
}

# The heading of qa in 「基礎 仕様設定」 (Ver.5.20).
$script:QaLabel = 'qa ＝'

# The radio buttons of 「基礎梁のせん断補強筋と主筋の緊結」 in 「基礎 仕様設定」, in the
# order of the values of -ShearRebarTie (Ver.5.20).
$script:TieRadios = @('緊結あり (フックあり)', '緊結あり (ユニット鉄筋等)', '緊結あり (設計者判断)', '緊結なし (フックなし)')

# The headings of the sizes (mm) in 「基礎 仕様設定」 by the parameter of
# Set-HkzFoundationSpec (Ver.5.20, docs/survey-results.md 39; compared without
# white space, as some are on two lines).
$script:FoundationSizeLabels = [ordered]@{
    BeamWidth         = '基礎梁幅 b'
    AboveGroundHeight = '地上高さ Dg'
    SlabThickness     = '底盤厚 d'
    SlabAboveGround   = '底盤地上高さdh'
    EmbedmentDepth    = '根入れ深さDf(外周部)'
    CoverAboveGround  = 'かぶり厚さdt(立上がり部分)'
    CoverInGround     = 'かぶり厚さfdt(接地部分)'
}

# The edit box of the size $Key (a key of $script:FoundationSizeLabels) in 「基礎 仕様設定」:
# the one on the line of its heading.
function Get-HkzFoundationSizeBox($Dialog, [string]$Key) {
    return (Get-HkzEditOnLine $Dialog (Get-HkzLabelLoose $Dialog $script:FoundationSizeLabels[$Key]))
}

# Sets the text of the edit box $Hwnd and checks it ($What names it in errors).
function Set-HkzEditText([IntPtr]$Hwnd, [string]$Text, [string]$What) {
    if (-not [HomesKZ.Native]::IsWindowEnabled($Hwnd)) { throw (New-HkzError "the edit box of $What is disabled") }
    [HomesKZ.Native]::SetText($Hwnd, $Text)
    $now = [HomesKZ.Native]::Text($Hwnd)
    if ($now -cne $Text) { throw (New-HkzError "the edit box of $What shows '$now', not '$Text'") }
}

# The pitch boxes of the slab reinforcement in 「基礎 仕様設定」: in a small window of
# their own (32 x 41, Ver.5.20) to the right of the combo boxes 「短辺」「長辺」, the
# upper for 短辺 and the lower for 長辺. (The edit box nearest to 「短辺」 is another
# one, the cover 75.) Returns the two edit boxes, upper first.
function Get-HkzSlabPitchBox($Dialog) {
    $short = [HomesKZ.Native]::FieldNear((Get-HkzLabel $Dialog '短辺'), $true)
    $long = [HomesKZ.Native]::FieldNear((Get-HkzLabel $Dialog '長辺'), $true)
    if ($short -eq [IntPtr]::Zero -or $long -eq [IntPtr]::Zero) { throw (New-HkzError "no combo boxes 「短辺」「長辺」 in '$($Dialog.Title)'") }
    $s = [HomesKZ.Native]::Rect($short); $l = [HomesKZ.Native]::Rect($long)
    $kids = @(Get-HkzChild $Dialog.Hwnd | Where-Object { $_.Visible })
    # The window holding two edit boxes, just right of the combo boxes (within
    # two combo heights) and level with both: its top by the 短辺 one, its bottom
    # by the 長辺 one (within 0.6 of a combo height, so that it scales with DPI).
    # Rect: left, top, width, height.
    $right = $s[0] + $s[2]; $top = $s[1]; $bottom = $l[1] + $l[3]; $h = $s[3]
    $boxes = @($kids | Where-Object { $_.Class -notlike '*EDIT*' -and $_.Rect[0] -ge $right - 4 -and $_.Rect[0] -le $right + 2 * $h -and [Math]::Abs($_.Rect[1] - $top) -le 0.6 * $h -and [Math]::Abs($_.Rect[1] + $_.Rect[3] - $bottom) -le 0.6 * $h } | ForEach-Object {
            $holder = $_
            $edits = @($kids | Where-Object { $_.Class -like '*EDIT*' -and $_.Parent -eq $holder.Hwnd } | Sort-Object { $_.Rect[1] })
            if ($edits.Count -eq 2) { [pscustomobject]@{ Left = $holder.Rect[0]; Edits = $edits } }
        } | Sort-Object Left)
    if ($boxes.Count -eq 0) { throw (New-HkzError "no pitch boxes to the right of 「短辺」「長辺」 in '$($Dialog.Title)'") }
    return @($boxes[0].Edits[0].Hwnd, $boxes[0].Edits[1].Hwnd)
}

<#
.SYNOPSIS
Runs ［全自動］ of 構造区画, 基礎伏図 or the beams (梁伏図, 許容応力度計算), or ［屋根自動生成］ of the CAD input, with the conditions as they are.

.DESCRIPTION
構造区画: shows the input screen 構造区画設定 and presses ［全自動］, which
DELETES ALL the structural sections (構造区画) and makes them again; answers
OK to 「構造区画を全て削除して自動で構造区画を作成します。」 and to 「構造区画自動
入力 条件設定」 (the conditions as they are).

基礎伏図: shows the input screen 基礎伏図 and presses ［全自動］, which makes the
foundation plan (and the slab of a べた基礎): ［実行］ of 「アンカーボルト自動配置設定」
(as it is), OK to 「「基礎伏図」を自動入力しました。」, and ［閉じる］ of the check result
(「伏図配置チェック結果－基礎伏図」). It needs the structural sections: without
them HomesKZ2 says so, and the command throws.

梁伏図 (how the beams are laid out is a design decision that ［全自動］ does not
make: Add-HkzBeam and Import-HkzIfc -Beams enter given beams): shows the framing plan -Plan of 許容応力度計算 (2階床伏図 by default) and
presses ［全自動］, which makes the beams and girders (梁・桁) of that plan (a
3-storey building: run it for 2階床, 3階床 and 3階小屋): OK of 「全自動入力」 (the
conditions as they are), OK to each 「「…伏図」を自動入力しました。」 (one for each
plan, such as 1階母屋伏図 and 1階小屋梁伏図), and ［閉じる］ of the check result
(「伏図配置チェック結果－…」). Run it after 構造区画.

屋根: shows the CAD input screen, presses ［屋根(手入力・編集)］ and in its window
［屋根自動生成］, and in 「屋根(自動生成)」 ［自動生成］ with the conditions as
they are (new data: 寄棟, 4.0 寸, eaves 600 mm for each storey), which
REPLACES the roofs entered or edited by hand; answers OK to 「手入力・編集された
屋根をリセットして、…自動で生成します｡」, waits until HomesKZ2 answers with no
message for 1.5 s, then closes 「屋根(手入力・編集)」. If 「屋根(自動生成)」 stays
open (not surveyed), it is left as it is and an error is thrown. The roofs
made cannot be read (the plan does not change: docs/survey-results.md 40).
With roofs, HomesKZ2 refuses OK of 「屋根関連設定」 until the peak wind pressure
coefficients of the roof (屋根面ピーク風力係数) are set: run Set-HkzRoofSetting with
-VergeEnd and -VergeTop after this, and with the same pitch (-Pitch).

.PARAMETER Target
構造区画, 基礎伏図, 梁伏図 or 屋根.

.PARAMETER Plan
The framing plan of 梁伏図: 2階床 (the default), 3階床 or 3階小屋.

.PARAMETER Replace
基礎伏図 only: erase the plan that is there already (data read from an IFC can have
one). Without it, an error is thrown when there is one, and nothing is changed.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 300.
#>
function Invoke-HkzAutoInput {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [ValidateSet('構造区画', '基礎伏図', '梁伏図', '屋根')]
        [string]$Target,
        [ValidateSet('2階床', '3階床', '3階小屋')]
        [string]$Plan = '2階床',
        [switch]$Replace,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 300
    )
    $ErrorActionPreference = 'Stop'
    if ($PSBoundParameters.ContainsKey('Plan') -and $Target -ne '梁伏図') { throw (New-Object System.ArgumentException '-Plan is for 梁伏図 only.') }
    if ($Replace -and $Target -ne '基礎伏図') { throw (New-Object System.ArgumentException '-Replace is for 基礎伏図 only.') }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "自動で入力する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        if ($Target -eq '屋根') { return (Invoke-HkzRoofAutoInput $ProcessId $TimeoutSeconds) }
        $screen = if ($Target -eq '梁伏図') { "${Plan}伏図" } else { $Target }
        $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds $script:InputScreens[$screen]
        $procId = $main.ProcessId
        $null = Invoke-HkzButton $main '全自動'
        # The windows and messages (by a pattern of their text) that come, in
        # order, and what to press. A step with Repeat comes one or more times.
        # Any other message fails.
        $steps = switch ($Target) {
            '構造区画' {
                @(
                    @{ Message = '^構造区画を全て削除して自動で構造区画を作成します。'; Press = 'OK' }
                    @{ Window = '構造区画自動入力 条件設定'; Press = 'OK' }
                )
            }
            '基礎伏図' {
                @(
                    @{ Window = 'アンカーボルト自動配置設定'; Press = '実行' }
                    @{ Message = '^「基礎伏図」を自動入力しました。'; Press = 'OK' }
                    @{ Window = '伏図配置チェック結果'; Press = '閉じる' }
                )
            }
            '梁伏図' {
                @(
                    @{ Window = '全自動入力'; Press = 'OK' }
                    @{ Message = '^「[^」]+伏図」を自動入力しました。'; Press = 'OK'; Repeat = $true }
                    @{ Window = '伏図配置チェック結果'; Press = '閉じる' }
                )
            }
        }
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $i = 0
        $seen = 0   # times the step $i (with Repeat) came
        $asked = $false   # answered the question of 基礎伏図 that has a plan already
        while ($i -lt $steps.Count) {
            $step = $steps[$i]
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "［全自動］ of $Target did not finish within $TimeoutSeconds s (waiting for '$($step['Message'])$($step['Window'])')") }
            Start-Sleep -Milliseconds 500
            $msg = @(Get-HkzMessage $procId)
            if ($msg.Count -gt 0) {
                if ($step.ContainsKey('Message') -and $msg[0].Text -match $step.Message) {
                    $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $msg[0].Hwnd; Title = $msg[0].Title }) $step.Press
                    if ($step.ContainsKey('Repeat')) { $seen++ } else { $i++ }
                    continue
                }
                if ($Target -eq '基礎伏図' -and $i -eq 0 -and (Test-HkzTextHas $msg[0].Text '入力されている伏図を消去して、伏図を自動入力します。')) {
                    if ($Replace) {
                        # Once: the window is still listed while it closes.
                        if (-not $asked) { $asked = $true; $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $msg[0].Hwnd; Title = $msg[0].Title }) 'はい(&Y)' }
                        continue
                    }
                    Close-HkzMessage $msg[0]
                    throw (New-HkzError "HomesKZ2 asks: $($msg[0].Text) 基礎伏図 has a plan already (as after reading an IFC): nothing was changed. Give -Replace to erase it.")
                }
                # One more of the repeated messages of the step before.
                $prev = if ($i -gt 0) { $steps[$i - 1] } else { @{} }
                if ($prev.ContainsKey('Repeat') -and $msg[0].Text -match $prev.Message) {
                    $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $msg[0].Hwnd; Title = $msg[0].Title }) $prev.Press
                    continue
                }
                Close-HkzMessage $msg[0]
                throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)")
            }
            # After a repeated message has come, the next step may come instead.
            if ($step.ContainsKey('Repeat')) {
                if ($seen -gt 0 -and $i + 1 -lt $steps.Count) { $i++; $seen = 0 }
                continue
            }
            if ($step.ContainsKey('Window')) {
                $w = @(Get-HkzTopWindow -Title $step.Window -ProcessId $procId)
                if ($w.Count -gt 0) { $null = Invoke-HkzButton $w[0] $step.Press; $i++ }
            }
        }
        # The last window has closed and no message is left.
        Start-Sleep -Milliseconds 500
        $msg = @(Get-HkzMessage $procId)
        if ($msg.Count -gt 0) { Close-HkzMessage $msg[0]; throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)") }
        [pscustomobject]@{ Target = $Target; Title = (Get-HkzMainWindow $procId).Title }
    } finally { Exit-HkzLock $lock }
}

# ［屋根自動生成］ of the CAD input (Invoke-HkzAutoInput 屋根; docs/survey-results.md 39).
# The plan of the CAD input does not change with the roofs (survey 40): the result
# is not read.
function Invoke-HkzRoofAutoInput([int]$ProcessId, [int]$TimeoutSeconds) {
    $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) 0 $TimeoutSeconds
    $procId = $main.ProcessId
    $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose $main '屋根(手入力・編集)' }).Hwnd
    $edit = Wait-HkzExactWindow '屋根(手入力・編集)' $procId $TimeoutSeconds
    $auto = $null
    $pressed = $false   # ［自動生成］ was pressed: 「屋根(自動生成)」 is not cancelled then
    try {
        $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose $edit '屋根自動生成' }).Hwnd
        $auto = Wait-HkzExactWindow '屋根(自動生成)' $procId $TimeoutSeconds
        $before = @(Get-HkzTopWindow -ProcessId $procId | ForEach-Object Hwnd)
        $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose $auto '自動生成' }).Hwnd
        $pressed = $true
        # Its question is answered OK here: Close-HkzMessage would press キャンセル,
        # and no roof would be made.
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $asked = $false
        $quiet = $null
        $unread = 0   # turns with an unknown message: its text can come a moment after its window
        while ($true) {
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "［自動生成］ of 屋根 did not finish within $TimeoutSeconds s") }
            Start-Sleep -Milliseconds 300
            $msg = @(Get-HkzMessage $procId | Where-Object { $before -notcontains $_.Hwnd })
            if ($msg.Count -gt 0) {
                if (-not $asked -and (Test-HkzTextHas $msg[0].Text '手入力・編集された屋根をリセットして')) {
                    $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $msg[0].Hwnd; Title = $msg[0].Title }) 'OK'
                    # It may still be listed a moment while it closes.
                    $before += $msg[0].Hwnd
                    $asked = $true
                    $quiet = $null
                    continue
                }
                # A notice that results were reset (OK only) is answered.
                $t = $msg[0].Text
                if (@($script:ResetNotices + $script:EditNotices | Where-Object { $_ -and (Test-HkzTextHas $t $_) }).Count -gt 0) {
                    $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $msg[0].Hwnd; Title = $msg[0].Title }) 'OK'
                    $before += $msg[0].Hwnd
                    $quiet = $null
                    continue
                }
                $quiet = $null
                if (++$unread -lt 7) { continue }   # 2 s
                Close-HkzMessage $msg[0]
                throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)")
            }
            $unread = 0
            # Done once HomesKZ2 answers again after the question with no message
            # for 1.5 s, or, without the question (not seen in survey 39), once
            # 「屋根(自動生成)」 has closed and the same holds.
            $autoShown = [HomesKZ.Native]::IsWindow($auto.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($auto.Hwnd)
            if ($asked -or -not $autoShown) {
                $busy = -not [HomesKZ.Native]::Idle($main.Hwnd, 1000) -or ($autoShown -and -not [HomesKZ.Native]::Idle($auto.Hwnd, 1000))
                if ($busy) { $quiet = $null }
                elseif (-not $quiet) { $quiet = [DateTime]::UtcNow }
                elseif (([DateTime]::UtcNow - $quiet).TotalSeconds -ge 1.5) { break }
            }
        }
        # Whether 「屋根(自動生成)」 closes by itself after ［自動生成］ is not
        # surveyed, nor what キャンセル would do then: it is left as it is.
        if ([HomesKZ.Native]::IsWindow($auto.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($auto.Hwnd)) {
            throw (New-HkzError "「屋根(自動生成)」 stayed open after ［自動生成］ (not surveyed): it is left open; close it on the screen")
        }
        $null = Invoke-HkzButton $edit '閉じる'
        $until = [DateTime]::UtcNow.AddSeconds(5)
        while ([DateTime]::UtcNow -lt $until -and [HomesKZ.Native]::IsWindow($edit.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($edit.Hwnd)) { Start-Sleep -Milliseconds 100 }
        if ([HomesKZ.Native]::IsWindow($edit.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($edit.Hwnd)) { throw (New-HkzError "「屋根(手入力・編集)」 did not close") }
    } catch {
        $err = $_
        $shown = { param($w) $w -and [HomesKZ.Native]::IsWindow($w.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($w.Hwnd) }
        # Before ［自動生成］, nothing was changed: 「屋根(自動生成)」 is cancelled.
        if (-not $pressed -and $auto) { Stop-HkzInputDialog $auto }
        # 「屋根(手入力・編集)」 is closed when nothing else is shown over it;
        # otherwise the error says that it is left open.
        if (& $shown $edit) {
            if (-not (& $shown $auto) -and @(Get-HkzMessage $procId).Count -eq 0) {
                try { $null = Invoke-HkzButton $edit '閉じる' } catch { Write-Verbose "could not close '$($edit.Title)': $_" }
                Start-Sleep -Milliseconds 500
            }
            if (& $shown $edit) { throw (New-HkzError "$($err.Exception.Message) (「屋根(手入力・編集)」 is left open: close it on the screen before the next command)") }
        }
        throw $err
    }
    [pscustomobject]@{ Target = '屋根'; Title = (Get-HkzMainWindow $procId).Title }
}

<#
.SYNOPSIS
Runs 梁せい計算 (the check of the beams and girders, 伏図 梁せい算定) and reads the counts of its result list.

.DESCRIPTION
Shows the screen 2階床伏図 of 伏図 梁せい算定 (from the menu screen), presses
［梁せい計算］, which opens the window 「梁せい計算」, and there ［梁せい計算実行］.
When some beams have a depth given by hand, HomesKZ2 asks what to do
(「手入力値の処理選択」): ［手入力値を残す］ (keep them, the default) or, with
-ResetManualDepth, ［手入力値をリセット］. Waits for 「梁せい計算が終了しました。」.
Then, if 「梁せい計算」 has ［検定結果一覧］ (data without rafters may not), reads the
counts of 「検定結果一覧」: all the checks, those that are NG, and those over the
ratio of its list (0.90 by default). Closes 「検定結果一覧」 and 「梁せい計算」.

A 3-storey building has no 伏図 梁せい算定: the same window of 2階床伏図 of
許容応力度計算 is used, which has no ［検定結果一覧］ (Total, NG and OverRatio are
$null; the checks are those of Invoke-HkzAllowableStressCalc).

Once 許容応力度計算 is done, HomesKZ2 refuses it (「許容応力度計算済みです。(梁せい計算は
許容応力度計算に含まれます）」, thrown): an edit of the plans resets that result.

HomesKZ2 resets the results of 基礎 and 許容応力度計算 when it runs 梁せい計算.
A message instead of the end (such as 「軒桁・胴差の梁せい最低値が未設定です。」 or
「算定対象となる梁がありませんでした。」) is closed and thrown.

.PARAMETER ResetManualDepth
Answer ［手入力値をリセット］: the depths given by hand are replaced by those calculated.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen and for the calculation. Default: 300.
#>
function Invoke-HkzBeamCalc {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [switch]$ResetManualDepth,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 300
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "梁せい計算を行う$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzBeamCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds
        $procId = $main.ProcessId
        $null = Invoke-HkzButton $main '梁せい計算'
        $calc = Wait-HkzExactWindow '梁せい計算' $procId $TimeoutSeconds
        try {
            $run = Find-HkzRetry { Get-HkzButtonLoose $calc '梁せい計算実行' }
            $null = Invoke-HkzPress $run.Hwnd
            $answer = if ($ResetManualDepth) { '手入力値をリセット' } else { '手入力値を残す' }
            $manual = $null
            $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
            while ($true) {
                if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "梁せい計算 did not finish within $TimeoutSeconds s") }
                Start-Sleep -Milliseconds 500
                $choice = @(Get-HkzTopWindow -Title '手入力値の処理選択' -ProcessId $procId)
                if ($choice.Count -gt 0) { $null = Invoke-HkzButton $choice[0] $answer; $manual = $answer; continue }
                $msg = @(Get-HkzMessage $procId)
                if ($msg.Count -eq 0) { continue }
                Close-HkzMessage $msg[0]
                if ($msg[0].Text.StartsWith('梁せい計算が終了しました。', [StringComparison]::Ordinal)) { break }
                throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)")
            }
            $list = @(Get-HkzChild $calc.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -ceq '検定結果一覧' })
            $counts = if ($list.Count -gt 0) { Read-HkzResultList $list[0].Hwnd $procId $TimeoutSeconds } else { $null }
        } finally {
            if ([HomesKZ.Native]::IsWindow($calc.Hwnd)) { try { Close-HkzWindow $calc } catch { Write-Verbose "could not close '梁せい計算': $_" } }
        }
        # 「手入力した梁せいが算定で求めた梁せいに満たない梁があります。…」 (only OK)
        # comes about when the calculation ends (Ver.5.20, #32): Get-HkzMessage
        # writes it as a warning and closes it, here (2 s) or in a later command.
        $until = [DateTime]::UtcNow.AddSeconds(2)
        while ([DateTime]::UtcNow -lt $until) { Start-Sleep -Milliseconds 200; $null = @(Get-HkzMessage $procId) }
        [pscustomobject]@{
            Total       = if ($counts) { $counts.Total } else { $null }
            NG          = if ($counts) { $counts.NG } else { $null }
            OverRatio   = if ($counts) { $counts.OverRatio } else { $null }
            ManualDepth = $manual
            Title       = (Get-HkzMainWindow $procId).Title
        }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Writes a report of 梁せい計算 as PDF: the calculation sheets (梁せい計算書) or the conditions and result list (梁せい計算条件・計算結果一覧表).

.DESCRIPTION
Shows the screen 2階床伏図 of 伏図 梁せい算定 (for a 3-storey building, of
許容応力度計算) and presses ［伏図・計算書 印刷］. For a 3-storey building HomesKZ2
writes the reports only after 許容応力度計算: run Invoke-HkzBeamCalc, then
Invoke-HkzAllowableStressCalc, else it says 「先に許容応力度計算を実行してください。…」
(thrown).

計算書: ［梁せい計算書 一括印刷］, then in 「梁せい計算結果一括印刷」 the
［PDF出力］ of 「荷重負担図と計算表のみ印刷」 (load areas and tables only), or with
-All of 「すべて印刷」, with the beams and the settings as they are. Answers OK to
「…一括印刷を行います。」, gives $Path to the save dialog and waits for
「一括印刷を完了しました。」 (about 5 minutes for 200 pages).

計算結果一覧表: ［梁せい計算条件・計算結果一覧表］ opens a print preview without
a PDF button: presses its ［Print］, chooses the printer 「Microsoft Print to PDF」
(Windows), OK, gives $Path to 「印刷結果を名前を付けて保存」 and waits until the
PDF is written (HomesKZ2 says nothing), then closes the preview.

Returns the path and the size of the file. With many pages, HomesKZ2 splits
計算書 into <name>.pdf, <name>_2.pdf, ... (462 pages: 408 and 59): Paths lists
all the files it wrote, in order (Path is the first).

.PARAMETER Path
The path of the .pdf file to write. Its folder must exist. For
計算書, the files <name>_N.pdf of an earlier split output are also there, and
-Force replaces them too.

.PARAMETER Report
計算書 (the default) or 計算結果一覧表.

.PARAMETER All
For 計算書: 「すべて印刷」 instead of 「荷重負担図と計算表のみ印刷」 (about 1.5 times the pages).

.PARAMETER Force
Replace the file if it exists (it is deleted first; for 計算書 also every file
<name>_N.pdf next to it, N from 2 without a leading 0, as HomesKZ2 names the
parts of a split output, whoever wrote them). Without it, an existing file is
an error.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen and for the PDF. Default: 1200.
#>
function Export-HkzBeamReport {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,
        [ValidateSet('計算書', '計算結果一覧表')]
        [string]$Report = '計算書',
        [switch]$All,
        [switch]$Force,
        [int]$ProcessId,
        [ValidateRange(1, 7200)]
        [int]$TimeoutSeconds = 1200
    )
    $ErrorActionPreference = 'Stop'
    $Path = Test-HkzOutputPath (Resolve-HkzPath $PSCmdlet $Path) '.pdf' $Force.IsPresent
    if ($All -and $Report -ne '計算書') { throw (New-Object System.ArgumentException '-All is for -Report 計算書 only.') }
    # The parts of an earlier split 計算書 (<name>_2.pdf, ...) would be taken for
    # this output's: replaced with -Force like $Path, else an error.
    $oldParts = @()
    if ($Report -eq '計算書') {
        $oldParts = @(Get-HkzSplitPdf $Path)
        foreach ($part in $oldParts) { $null = Test-HkzOutputPath $part '.pdf' $Force.IsPresent }
    }

    if (-not $PSCmdlet.ShouldProcess("$Path", "梁せい計算の帳票を PDF に出力する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        # Listed again once the lock is held (another run may have written some).
        if ($Report -eq '計算書') {
            $oldParts = @(Get-HkzSplitPdf $Path)
            foreach ($part in $oldParts) { $null = Test-HkzOutputPath $part '.pdf' $Force.IsPresent }
        }
        $main = Enter-HkzBeamCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds
        $procId = $main.ProcessId
        $null = Invoke-HkzPress (Get-HkzButtonLoose $main '伏図・計算書 印刷').Hwnd
        $menu = Wait-HkzWindow -Title '伏図・計算書' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds
        try {
        if ($Report -eq '計算書') {
            $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose $menu '梁せい計算書一括印刷' }).Hwnd
            # 「…判定画面が未確認のため、計算書にはプログラム認定番号は表記されません。…」
            # comes first after the judgement of 偏心率 (Ver.5.20): OK.
            $dialog = Wait-HkzExactWindow '梁せい計算結果一括印刷' $procId $TimeoutSeconds @('認定番号は表記されません。')
            # Two ［PDF出力］: 「荷重負担図と計算表のみ印刷」 on the left, 「すべて印刷」 on the right.
            $pdf = @(Find-HkzRetry {
                    $b = @(Get-HkzChild $dialog.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -ceq 'PDF出力' } | Sort-Object { $_.Rect[0] })
                    if ($b.Count -ne 2) { throw (New-HkzError "expected 2 buttons 'PDF出力' in '$($dialog.Title)', found $($b.Count)") }
                    $b
                })
            $null = Invoke-HkzPress $pdf[$(if ($All) { 1 } else { 0 })].Hwnd
            # 「入力されている梁の算定結果の一括印刷を行います。n枚の帳票が印刷されます。」: OK.
            $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
            $unread = 0   # turns with a message not answered (its text can come late)
            while ($true) {
                $confirm = @(Find-HkzWindowWithText $procId '一括印刷を行います。')
                if ($confirm.Count -gt 0) { Write-Verbose (Get-HkzWindowText $confirm[0]); $null = Invoke-HkzButton $confirm[0] 'OK'; break }
                if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "no confirmation of 一括印刷 within $TimeoutSeconds s") }
                $msg = @(Get-HkzMessage $procId)
                # 「設計者情報が未設定です。設定を行いますか？」: いいえ; 「…認定番号は表記
                # されません。」: OK ($script:ReportNotices), and go on.
                if ($msg.Count -gt 0) {
                    $flat = $msg[0].Text -replace '\s+', ' '
                    $buttons = @(Get-HkzChild $msg[0].Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled } | ForEach-Object Text)
                    $known = @($script:ReportNotices.Keys | Where-Object { (Test-HkzTextHas $flat $_) -and $buttons -ccontains $script:ReportNotices[$_] })
                    if ($known.Count -gt 0) {
                        $press = $script:ReportNotices[$known[0]]
                        Write-Verbose "$($msg[0].Text) -> $press"
                        try { $null = Invoke-HkzButton $msg[0] $press } catch { Write-Verbose "could not answer: $_" }
                        $unread = 0
                        Start-Sleep -Milliseconds 300
                        continue
                    }
                    if (++$unread -ge 7) { Close-HkzMessage $msg[0]; throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)") }   # 2 s
                } else { $unread = 0 }
                Start-Sleep -Milliseconds 300
            }
            # The notice of a beam depth by hand under the computed one, if left from
            # Invoke-HkzBeamCalc, is closed while writing (the PDF is still written).
            $result = Save-HkzPdf $Path $procId $TimeoutSeconds '一括印刷を完了しました。' $oldParts @($script:ManualDepthNotice)
            # The parts: 「一括印刷を完了しました。」 (of this output: Save-HkzPdf
            # closed those left before) comes after all of them are written, and
            # says how many there are (「…2ファイルに分けて出力しました。」, Ver.5.20;
            # broken into lines, so read without white space).
            # A part not yet whole (still being flushed) or not yet listed is
            # waited for, up to 60 s.
            $until = [DateTime]::UtcNow.AddSeconds(60)
            $count = if (($result.Text -replace '\s', '') -match '([0-9]+)ファイルに分けて') { [int]$Matches[1] } else { 0 }
            if ($result.Early) {
                # The only message came before <name>.pdf was whole: it may be an earlier
                # output's shown again, while HomesKZ2 goes on to <name>_2.pdf. A later
                # message is waited for 120 s, and on while a part is still being
                # written (up to -TimeoutSeconds); without one, a warning (the message
                # may have been this output's, taken while the file was being flushed).
                $watch = [DateTime]::UtcNow.AddSeconds(120)
                $outputEnd = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
                $gotLater = $false
                while ([DateTime]::UtcNow -lt $outputEnd -and ([DateTime]::UtcNow -lt $watch -or
                        @(Get-HkzSplitPdf $Path | Where-Object { (Test-HkzPdfFile $_) -lt 0 }).Count -gt 0)) {
                    Start-Sleep -Milliseconds 500
                    $all = @(Get-HkzMessage $procId -IncludeRepeated)
                    $other = @($all | Where-Object { -not $_.Text.StartsWith('一括印刷を完了しました。', [StringComparison]::Ordinal) })
                    if ($other.Count -gt 0) { Close-HkzMessage $other[0]; throw (New-HkzError "HomesKZ2 says: $($other[0].Text)") }
                    $later = @($all | Where-Object { $_.Text.StartsWith('一括印刷を完了しました。', [StringComparison]::Ordinal) })
                    if ($later.Count -gt 0) {
                        Close-HkzMessage $later[0]
                        $count = if (($later[0].Text -replace '\s', '') -match '([0-9]+)ファイルに分けて') { [int]$Matches[1] } else { 0 }
                        $gotLater = $true
                        break
                    }
                }
                if (-not $gotLater) { Write-Warning "no later 「一括印刷を完了しました。」 after the PDF was whole: the parts found are returned" }
                $until = [DateTime]::UtcNow.AddSeconds(60)
            }
            $parts = @(Get-HkzSplitPdf $Path)
            # The count is checked with a warning only (the message may be an earlier
            # output's shown again).
            while ($count -gt 0 -and $parts.Count + 1 -lt $count -and [DateTime]::UtcNow -lt $until) {
                Start-Sleep -Milliseconds 500
                $parts = @(Get-HkzSplitPdf $Path)
            }
            if ($count -gt 0 -and $parts.Count + 1 -ne $count) { Write-Warning "HomesKZ2 says it wrote $count files, found $($parts.Count + 1): $($result.Text)" }
            foreach ($part in $parts) {
                while ((Test-HkzPdfFile $part) -lt 0) {
                    if ([DateTime]::UtcNow -gt $until) { throw (New-HkzError "the file is not a complete PDF: $part") }
                    Start-Sleep -Milliseconds 500
                }
                Write-Verbose "HomesKZ2 split the PDF: $part"
            }
            [pscustomobject]@{
                Path   = $result.Path
                Length = $result.Length
                Paths  = @(@($result.Path) + $parts)
            }
        } else {
            $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose $menu '梁せい計算条件・計算結果一覧表' }).Hwnd
            # 「性能表示の壁の配置の判定画面が未確認のため、計算書にはプログラム認定番号は
            # 表記されません。…」 (Ver.5.20): OK, as the other reports.
            $preview = Wait-HkzWindow -Title '印刷プレビュー' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds -Answer $script:ReportNotices
            try {
                $null = Find-HkzRetry { if (-not [HomesKZ.Native]::InvokeNamed($preview.Hwnd, 'Print', $script:ActionWaitMs)) { throw (New-HkzError "no button 'Print' in '$($preview.Title)'") } }
                $print = Wait-HkzExactWindow '印刷' $procId $TimeoutSeconds
                # The printer: 「Microsoft Print to PDF」 in the combo box that lists it.
                $printer = 'Microsoft Print to PDF'
                $combo = @(Get-HkzChild $print.Hwnd | Where-Object { $_.Visible -and $_.Class -like '*ComboBox*' -and @([HomesKZ.Native]::ComboItems($_.Hwnd)) -ccontains $printer })
                if ($combo.Count -eq 0) {
                    try { $null = Invoke-HkzButton $print 'キャンセル' } catch { Write-Verbose "could not cancel: $_" }
                    throw (New-HkzError "the printer '$printer' is not there (the PDF of 計算結果一覧表 is printed with it)")
                }
                $idx = [array]::IndexOf(@([HomesKZ.Native]::ComboItems($combo[0].Hwnd)), $printer)
                if ([HomesKZ.Native]::ComboCur($combo[0].Hwnd) -ne $idx) {
                    $null = [HomesKZ.Native]::ComboSelectWithin($combo[0].Hwnd, $idx, $script:ActionWaitMs)
                    if ([HomesKZ.Native]::ComboCur($combo[0].Hwnd) -ne $idx) { throw (New-HkzError "the printer '$printer' was not chosen") }
                }
                $null = Invoke-HkzButton $print 'OK'
                $save = Wait-HkzWindow -Title '印刷結果を名前を付けて保存' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds
                Remove-HkzOldOutput $Path $save
                Set-HkzFileName $save $Path
                $null = Invoke-HkzButton $save '保存(&S)'
                Write-Verbose "writing $Path"
                # No message: the progress window 「印刷 - …」 goes and the file is a whole PDF.
                $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
                $length = -1
                while ($true) {
                    Start-Sleep -Milliseconds 500
                    $busy = @(Get-HkzTopWindow -Title '印刷 - ' -ProcessId $procId).Count -gt 0
                    if (-not $busy -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
                        $length = Test-HkzPdfFile $Path
                        if ($length -ge 0) { break }
                    }
                    $msg = @(Get-HkzMessage $procId)
                    if ($msg.Count -gt 0) { Close-HkzMessage $msg[0]; throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)") }
                    if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "the PDF was not written within $TimeoutSeconds s") }
                }
            } finally {
                if ([HomesKZ.Native]::IsWindow($preview.Hwnd)) { try { Close-HkzWindow $preview } catch { Write-Verbose "could not close the preview: $_" } }
            }
            [pscustomobject]@{ Path = $Path; Length = $length; Paths = @($Path) }
        }
        } finally {
            # 「伏図・計算書 印刷」 closes when a report starts, but stays when HomesKZ2
            # refuses it; HomesKZ2 crashes if the next one is opened over it
            # (docs/survey-results.md 52).
            if ([HomesKZ.Native]::IsWindow($menu.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($menu.Hwnd)) { try { Close-HkzWindow $menu } catch { Write-Warning "could not close '$($menu.Title)' (close it on the screen before the next command): $($_.Exception.Message)" } }
        }
    } finally { Exit-HkzLock $lock }
}

# The parts of 「樹種・断面寸法（全体）」: a panel each, in rows (docs/survey-results.md 52).
$script:BeamSizeParts = @(
    @('垂木', '母屋・棟木', '隅木・谷木', '登り梁'),
    @('軒桁', '小屋梁', '胴差', '床大梁'),
    @('床小梁', '甲乙梁', '根太', '土台'),
    @(, '大引')
)
# Those without a depth.
$script:NoMinDepthParts = @('垂木', '根太')

# Opens 「樹種・断面寸法（全体）」 from the window 「梁せい計算」.
function Open-HkzBeamSizeDialog($Calc, [int]$TimeoutSeconds) {
    $unset = @{ '梁せい最低値が未設定です' = 'OK' }
    $null = Close-HkzNotice $Calc.ProcessId $unset 1000
    $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose $Calc '樹種・断面寸法（全体）' }).Hwnd
    $dialog = Wait-HkzWindow -Title '樹種・断面寸法（全体）' -ProcessId $Calc.ProcessId -TimeoutSeconds $TimeoutSeconds -Answer $unset
    # The notice comes over the window once it is open (Ver.5.20).
    $null = Close-HkzNotice $Calc.ProcessId $unset 1500
    return $dialog
}

# Opens 「部位設定」 of a part in 「樹種・断面寸法（全体）」 (a double click on its panel),
# chooses $Want for 「せい（自動算定の最低値）」 and presses OK, or with $Want '' only
# reads it and cancels. Returns the item shown.
function Invoke-HkzBeamPartDialog($Dialog, [string]$Part, [string]$Want, [int]$TimeoutSeconds) {
    # Compared by the rows and columns, not the places: 295 x 175 each at 100 %.
    $panels = @(Get-HkzChild $Dialog.Hwnd | Where-Object { $_.Visible -and $_.Class -like 'WindowsForms10.Window.*' -and [Math]::Abs($_.Rect[2] - 295) -le 2 -and [Math]::Abs($_.Rect[3] - 175) -le 2 })
    $rows = @($panels | Group-Object { $_.Rect[1] } | Sort-Object { [int]$_.Name })
    if ((@($rows | ForEach-Object Count) -join ',') -ne '4,4,4,1') { throw (New-HkzError "the parts of '$($Dialog.Title)' are not laid out as expected ($($panels.Count) panels)") }
    $panel = $null
    for ($i = 0; $i -lt 4; $i++) {
        $k = [array]::IndexOf($script:BeamSizeParts[$i], $Part)
        if ($k -ge 0) { $panel = @($rows[$i].Group | Sort-Object { $_.Rect[0] })[$k] }
    }
    [HomesKZ.Native]::PostDoubleClick($panel.Hwnd, 270, 10)
    $set = Wait-HkzWindow -Title '部位設定' -ProcessId $Dialog.ProcessId -TimeoutSeconds $TimeoutSeconds
    try {
        $combo = Find-HkzRetry {
            $kids = @(Get-HkzChild $set.Hwnd)
            if (@($kids | Where-Object { (Test-HkzLabel $_) -and ($_.Text -replace '\s', '') -ceq $Part }).Count -eq 0) { throw (New-HkzError "'部位設定' is not of '$Part'") }
            # The first row has two lists: the width, and the least depth on its right.
            $c = @($kids | Where-Object { $_.Visible -and $_.Class -like '*COMBOBOX*' })
            $top = ($c | ForEach-Object { $_.Rect[1] } | Measure-Object -Minimum).Minimum
            $c = @($c | Where-Object { $_.Rect[1] - $top -le 10 } | Sort-Object { $_.Rect[0] })
            if ($c.Count -ne 2) { throw (New-HkzError "expected 2 lists in the first row of '部位設定' of '$Part', found $($c.Count)") }
            if (@(@([HomesKZ.Native]::ComboItems($c[1].Hwnd)) | Where-Object { @('300mm', '90mm') -ccontains $_.Trim() }).Count -ne 2) { throw (New-HkzError "the second list of '部位設定' of '$Part' is not one of depths") }
            $c[1].Hwnd
        }
        if ($Want) { Set-HkzComboItem $combo $Want "the minimum depth of $Part" }
        $i = [HomesKZ.Native]::ComboCur($combo)
        $shown = if ($i -ge 0) { @([HomesKZ.Native]::ComboItems($combo))[$i].Trim() } else { '' }   # 「 90mm」 in some lists
        if ($Want) {
            $null = Invoke-HkzButton $set 'OK'
            $until = [DateTime]::UtcNow.AddSeconds(10)
            while ([HomesKZ.Native]::IsWindow($set.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($set.Hwnd)) {
                $m = @(Get-HkzMessage $Dialog.ProcessId)
                if ($m.Count -gt 0) { Close-HkzMessage $m[0]; throw (New-HkzError "HomesKZ2 says: $($m[0].Text)") }
                if ([DateTime]::UtcNow -gt $until) { throw (New-HkzError "'部位設定' of '$Part' did not close") }
                Start-Sleep -Milliseconds 200
            }
        }
        return $shown
    } finally {
        if ([HomesKZ.Native]::IsWindow($set.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($set.Hwnd)) { Stop-HkzInputDialog $set }
    }
}

<#
.SYNOPSIS
Sets the least beam depths of 梁せい計算 (「せい（自動算定の最低値）」).

.DESCRIPTION
Opens 「梁せい計算」 (as Invoke-HkzBeamCalc does), ［樹種・断面寸法（全体）］ and, for each
part given, its 「部位設定」, chooses 「せい（自動算定の最低値）」 and presses OK; then OK
of the whole. 梁せい計算 does not go below this depth for the beams of the part.
Data read from an IFC has it unset (未設定) for 軒桁 and 胴差, and HomesKZ2 does
not calculate until both are set. The results of 梁せい計算 and 構造計算 are reset.

The windows are opened again to check what was kept.

.PARAMETER MinDepth
The part and its least depth in mm (as the lists of HomesKZ2 have it: 90 to 300),
or '無し' (none): @{ '軒桁' = 120; '胴差' = 120 }. The parts: 母屋・棟木, 隅木・谷木,
登り梁, 軒桁, 小屋梁, 胴差, 床大梁, 床小梁, 甲乙梁, 土台, 大引. 隅木・谷木, 土台 and
大引 have no '無し' (an ArgumentException is thrown, and nothing is changed).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Set-HkzBeamMinDepth {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$MinDepth,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    if ($MinDepth.Count -eq 0) { throw (New-Object System.ArgumentException 'MinDepth must give at least one part.') }
    $parts = @($script:BeamSizeParts | ForEach-Object { $_ } | Where-Object { $script:NoMinDepthParts -cnotcontains $_ })
    $want = [ordered]@{}
    foreach ($k in $MinDepth.Keys) {
        if ($parts -cnotcontains $k) { throw (New-Object System.ArgumentException "'$k' is not a part with a least depth; the parts are: $($parts -join ', ')") }
        $v = ([string]$MinDepth[$k]).Trim()
        if ($v -match '^\d+$') { $v += 'mm' }
        if ($v -cne '無し' -and $v -notmatch '^\d+mm$') { throw (New-Object System.ArgumentException "the least depth of '$k' must be a number (mm) or '無し', not '$v'") }
        $want[$k] = $v
    }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "梁せいの最低値を設定する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzBeamCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds
        $procId = $main.ProcessId
        $null = Invoke-HkzButton $main '梁せい計算'
        $calc = Wait-HkzExactWindow '梁せい計算' $procId $TimeoutSeconds @('梁せい最低値が未設定です')
        try {
            $dialog = Open-HkzBeamSizeDialog $calc $TimeoutSeconds
            try { foreach ($k in $want.Keys) { $null = Invoke-HkzBeamPartDialog $dialog $k $want[$k] $TimeoutSeconds } }
            catch { Stop-HkzInputDialog $dialog; throw }
            Close-HkzInputDialog $dialog $script:ResetNotices $TimeoutSeconds
            $dialog = Open-HkzBeamSizeDialog $calc $TimeoutSeconds
            try {
                foreach ($k in $want.Keys) {
                    $now = Invoke-HkzBeamPartDialog $dialog $k '' $TimeoutSeconds
                    if ($now -cne $want[$k]) { throw (New-HkzError "the least depth of '$k' shows '$now', not '$($want[$k])'") }
                }
            } finally { Stop-HkzInputDialog $dialog }
        } finally {
            if ([HomesKZ.Native]::IsWindow($calc.Hwnd)) { try { Close-HkzWindow $calc } catch { Write-Verbose "could not close '梁せい計算': $_" } }
        }
        [pscustomobject]@{ MinDepth = $want }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Runs 許容応力度計算 and reads the counts of its result list.

.DESCRIPTION
Shows the input screen 許容応力度計算 (from the menu screen) and presses
［計算実行］. In 「許容応力度計算　入力不備チェック」, reads the numbers of 【不備】
(input errors) and 【注意】 (cautions), and the items of its two tables: each
cell is selected and copied with Ctrl+C (the tables are drawn and expose no
text), so the text of the clipboard is replaced while it runs and put back
after. With input errors, closes it and throws with their number and items.

The calculation needs 「設計者にて注意項目を確認済」 (the designer has checked the
cautions) on when there are cautions. That is the designer's judgement: when it
is off, the command throws, unless -CautionsChecked is given, which turns it on.

Then ［再計算］: answers いいえ to each 「…該当箇所を確認しますか？」, closes 「検定結果」,
and reads the counts of 「検定結果一覧」: all the checks, those that are NG, and
those over the ratio of its list (0.90 by default). NG 0 means every check is OK.
Returns also the items of 【注意】 (CautionItems: Number, Text, Place).

.PARAMETER CautionsChecked
Turn on 「設計者にて注意項目を確認済」: you have checked the cautions (【注意】).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen and for the calculation. Default: 300.
#>
function Invoke-HkzAllowableStressCalc {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [switch]$CautionsChecked,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 300
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "許容応力度計算を行う$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds $script:InputScreens['計算']
        $procId = $main.ProcessId
        $null = Invoke-HkzPress (Get-HkzButtonLoose $main '計算実行').Hwnd
        try { $check = Wait-HkzWindow -Title '入力不備チェック' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds }
        catch {
            # After 「見付面積の計算が行えませんでした。…」 the window of progress stays,
            # with no button (docs/survey-results.md 52).
            $err = $_
            if (Test-HkzTextHas $err.Exception.Message $script:RoofAreaNotice) {
                foreach ($w in @(Get-HkzTopWindow -Title '許容応力度計算中' -ProcessId $procId)) { try { Close-HkzWindow $w } catch { Write-Verbose "could not close '$($w.Title)': $_" } }
            }
            throw $err
        }
        # With no caution, the window has no 【注意】 at all, nor its text or
        # table (Ver.5.20, docs/survey-results.md 38 and 39; its height grows with
        # the errors: 769 x 294 for 4, 769 x 402 for 8): 0 then.
        $counts = Find-HkzRetry {
            # The size of the window when it has one table and none of the labels
            # of 【注意】; $null otherwise.
            $noCaution = {
                $kids = @(Get-HkzChild $check.Hwnd)
                $labels = @($kids | Where-Object { (Test-HkzLabel $_) -and ($_.Text.Trim() -ceq '【注意】' -or $_.Text.Contains('以下の注意項目があります')) })
                $grids = @(Select-HkzCheckGrid $kids)
                $r = [HomesKZ.Native]::Rect($check.Hwnd)
                # Without 【注意】 the window is the table and about 161 px more
                # (769 x 294 with a table 712 x 133, 769 x 402 with 712 x 241); with
                # it, the part of 【注意】 (about 250 px more) is there too, even
                # while it is made. Compared with the width of the table, which
                # scaling keeps.
                $rest = if ($grids.Count -eq 1 -and $grids[0].Rect[2] -gt 0) { ($r[3] - $grids[0].Rect[3]) / $grids[0].Rect[2] } else { 1 }
                if ($labels.Count -eq 0 -and $grids.Count -eq 1 -and $rest -lt 0.29) { (@($r) -join ',') } else { $null }
            }
            # Taken as none only when it is so twice 0.5 s apart with the window
            # of the same size (not while it is made).
            $none = $false
            $first = & $noCaution
            if ($first) { Start-Sleep -Milliseconds 500; $none = ((& $noCaution) -ceq $first) }
            @((Read-HkzCountRightOf $check '【不備】'), $(if ($none) { 0 } else { Read-HkzCountRightOf $check '【注意】' }))
        }
        $errors = $counts[0]; $cautions = $counts[1]
        Write-Verbose "不備 $errors, 注意 $cautions"
        $items = Read-HkzCheckItemList $check $errors $cautions
        $lines = { param($head, $list) if (@($list).Count -gt 0) { "`n$head`n  " + ((Format-HkzCheckItem $list) -join "`n  ") } else { '' } }
        if ($errors -gt 0) {
            Close-HkzWindow $check
            throw (New-HkzError ("許容応力度計算 has $errors input errors (【不備】) and $cautions cautions (【注意】); HomesKZ2 does not calculate until the errors are solved" + (& $lines '【不備】' $items.Errors) + (& $lines '【注意】' $items.Cautions)))
        }
        $confirmed = '設計者にて注意項目を確認済'
        if ($cautions -gt 0 -and -not (Test-HkzOn $check $confirmed)) {
            if (-not $CautionsChecked) {
                Close-HkzWindow $check
                throw (New-HkzError ("there are $cautions cautions (【注意】) and '$confirmed' is off: check them, then turn it on or give -CautionsChecked" + (& $lines '【注意】' $items.Cautions)))
            }
            $null = Invoke-HkzButton $check $confirmed
            Start-Sleep -Milliseconds 300
            if (-not (Test-HkzOn $check $confirmed)) { throw (New-HkzError "'$confirmed' did not turn on") }
        }
        $null = Invoke-HkzPress (Get-HkzButtonLoose $check '再計算').Hwnd

        # 「…該当箇所を確認しますか？」 (はい / いいえ) come with 「検定結果」: いいえ.
        # 「検定結果」 is closed once no message has come for 2 s.
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $quiet = 0
        $unread = 0   # polls that saw a message that is not the question
        while ($true) {
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "許容応力度計算 did not finish within $TimeoutSeconds s") }
            Start-Sleep -Milliseconds 500
            # The question may be a message of Get-HkzMessage or not, and its
            # text can come a moment after its window: read again before failing.
            $ask = @(Find-HkzWindowWithText $procId '該当箇所を確認しますか')
            if ($ask.Count -eq 0) { $ask = @(Get-HkzMessage $procId) }
            if ($ask.Count -gt 0) {
                $text = Get-HkzWindowText $ask[0]
                $no = @(Get-HkzChild $ask[0].Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -in @('いいえ', 'いいえ(&N)') })
                if ($text.Contains('該当箇所を確認しますか') -and $no.Count -gt 0) {
                    Write-Verbose "$text -> いいえ"
                    $null = Invoke-HkzPress $no[0].Hwnd
                    $quiet = 0; continue
                }
                if (-not $text -or ++$unread -lt 4) { $quiet = 0; continue }   # up to 2 s for the text
                Close-HkzMessage ([pscustomobject]@{ Hwnd = $ask[0].Hwnd; Title = $ask[0].Title })
                throw (New-HkzError "HomesKZ2 says: $text")
            }
            $unread = 0
            $result = @(Get-HkzTopWindow -Title '検定結果' -ProcessId $procId | Where-Object { $_.Title -ceq '検定結果' })
            if ($result.Count -eq 0) { $quiet = 0; continue }
            if (++$quiet -lt 4) { continue }
            $null = Invoke-HkzButton $result[0] '閉じる'
            break
        }
        # 「入力不備チェック」 may stay open.
        foreach ($w in @(Get-HkzTopWindow -Title '入力不備チェック' -ProcessId $procId)) { Close-HkzWindow $w }

        $main = Get-HkzMainWindow $procId
        $list = Get-HkzButtonLoose $main '検定結果一覧'
        $r = Read-HkzResultList $list.Hwnd $procId $TimeoutSeconds
        [pscustomobject]@{
            Errors       = $errors
            Cautions     = $cautions
            CautionItems = $items.Cautions
            Total        = $r.Total
            NG           = $r.NG
            OverRatio    = $r.OverRatio
            Title        = $main.Title
        }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Writes the calculation report of 許容応力度計算 (計算書) as PDF.

.DESCRIPTION
Shows the input screen 許容応力度計算 and presses ［計算書印刷］. HomesKZ2 first
shows messages that depend on the data; the command answers them so as to go on
printing: ［印刷に進む］ to 「…該当箇所を確認しますか？」, ［閉じる］ to the note on
openings of foundation beams, OK to 「検定結果にＮＧがあるため、計算書にプログラム認定
番号は表記されません。」, いいえ to 「設計者情報が未設定です。設定を行いますか？」.
「許容応力度計算が未計算です。」 and other messages are closed and thrown. Then, in
「計算書印刷」, ［PDF出力］ with the chapters and settings as they are, ［閉じる］ to the
note on drawings of isolated foundations (独立基礎) if it comes, gives $Path
to the save dialog and waits for 「PDFファイルを出力しました。」 (about 6 minutes
for 470 pages). Returns the path and the size of the file.

.PARAMETER Path
The path of the .pdf file to write. Its folder must exist.

.PARAMETER Force
Replace the file if it exists (it is deleted first). Without it, an existing file is an error.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen and for the PDF. Default: 1200.
#>
function Export-HkzAllowableStressReport {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,
        [switch]$Force,
        [int]$ProcessId,
        [ValidateRange(1, 7200)]
        [int]$TimeoutSeconds = 1200
    )
    $ErrorActionPreference = 'Stop'
    $Path = Test-HkzOutputPath (Resolve-HkzPath $PSCmdlet $Path) '.pdf' $Force.IsPresent

    if (-not $PSCmdlet.ShouldProcess("$Path", "許容応力度計算の計算書を PDF に出力する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds $script:InputScreens['計算']
        $procId = $main.ProcessId
        $before = @(Get-HkzTopWindow -ProcessId $procId | ForEach-Object { $_.Hwnd })
        $null = Invoke-HkzPress (Get-HkzButtonLoose $main '計算書印刷').Hwnd
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $unread = 0
        while ($true) {
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "no window '計算書印刷' within $TimeoutSeconds s") }
            Start-Sleep -Milliseconds 500
            $press = $null
            $dialog = @(Get-HkzTopWindow -Title '計算書印刷' -ProcessId $procId | Where-Object { $_.Title -ceq '計算書印刷' })
            if ($dialog.Count -gt 0) { $dialog = $dialog[0]; break }
            foreach ($w in @(Get-HkzTopWindow -ProcessId $procId | Where-Object { $_.Hwnd -ne $main.Hwnd })) {
                $text = Get-HkzWindowText $w
                if (-not $text) { continue }
                $buttons = @(Get-HkzChild $w.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text } | ForEach-Object Text)
                $press = $null
                if ($buttons -ccontains '印刷に進む') { $press = '印刷に進む' }
                elseif ($text.Contains('設計者情報が未設定です。')) { $press = 'いいえ(&N)' }
                # 「…プログラム認定番号は表記されません。」, 「平面不整形建築物の計算は…計算書に認定番号は表記されません。」
                elseif ($text.Contains('認定番号は表記されません。')) { $press = 'OK' }
                elseif ($text.Contains('基礎梁開口部') -and $buttons -ccontains '閉じる') { $press = '閉じる' }
                if ($press) { Write-Verbose "$text -> $press"; $null = Invoke-HkzButton $w $press; break }
            }
            if ($press) { $unread = 0; continue }
            # Another message: its text can come a moment after its window, so it
            # fails only when it is still not one of the above after 2 s.
            $msg = @(Get-HkzMessage $procId)
            if ($msg.Count -eq 0) { $unread = 0; continue }
            if (++$unread -lt 4) { continue }
            Close-HkzMessage $msg[0]
            # 「建物及び設計概要が未設定です。」 leaves its windows to fill in open
            # (docs/survey-results.md 53): closed, the one on top first.
            Start-Sleep -Milliseconds 500
            foreach ($w in @(Get-HkzTopWindow -ProcessId $procId | Where-Object { $before -notcontains $_.Hwnd })) {
                if (-not [HomesKZ.Native]::IsWindow($w.Hwnd) -or -not [HomesKZ.Native]::IsWindowVisible($w.Hwnd)) { continue }
                try { Close-HkzWindow $w } catch { Write-Warning "could not close '$($w.Title)' (close it on the screen before the next command): $($_.Exception.Message)" }
            }
            throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)")
        }
        $null = Invoke-HkzButton $dialog 'PDF出力'
        # 「独立基礎の寸法や配筋に関する伏図・詳細図・DXFの各出力、CEDXM入出力には対応して
        # いません。必要に応じて、別途対応してください。」 with ［閉じる］ only, before the
        # save dialog (Ver.5.20, data with isolated foundations: docs/survey-results.md 44).
        Save-HkzPdf $Path $procId $TimeoutSeconds -Answer @{ '独立基礎の寸法や配筋に関する' = '閉じる' }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Closes HomesKZ2 (its main window) and waits until the process has exited.

.DESCRIPTION
Closes the main window as its close box does. HomesKZ2 asks
「ホームズ君 構造EXを終了します。よろしいですか？」, answered はい, and, when the
data has changes that are not saved, 「「…」を保存しますか？」: with
-DiscardChanges it is answered いいえ (the changes are lost); without it,
キャンセル, and the command throws with HomesKZ2 left open. Save first with
Save-HkzProject to keep the changes. Any other message is closed and thrown.
Returns the process id.

.PARAMETER ProcessId
The HomesKZ2 to close, when more than one runs.

.PARAMETER DiscardChanges
Close without saving the changes of the open data.

.PARAMETER TimeoutSeconds
How long to wait for HomesKZ2 to exit. Default: 60.
#>
function Close-HkzProject {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [int]$ProcessId,
        [switch]$DiscardChanges,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2", "終了する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Get-HkzMainWindow $ProcessId
        $procId = $main.ProcessId
        $proc = Get-Process -Id $procId
        $null = [HomesKZ.Native]::PostClose($main.Hwnd)
        Write-Verbose "closing HomesKZ2 (process $procId)"
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        while (-not $proc.HasExited) {
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "HomesKZ2 (process $procId) did not exit within $TimeoutSeconds s") }
            Start-Sleep -Milliseconds 500
            foreach ($m in @(Get-HkzMessage $procId)) {
                $w = [pscustomobject]@{ Hwnd = $m.Hwnd; Title = $m.Title }
                if ($m.Text.EndsWith('を保存しますか？')) {
                    if ($DiscardChanges) { $null = Invoke-HkzButton $w 'いいえ(&N)'; Write-Verbose "discarded: $($m.Text)"; continue }
                    Close-HkzMessage $m   # キャンセル: HomesKZ2 stays open
                    throw (New-HkzError "HomesKZ2 asks: $($m.Text) Save the data first (Save-HkzProject), or give -DiscardChanges.")
                }
                if ($m.Text.StartsWith('ホームズ君 構造EXを終了します', [StringComparison]::Ordinal)) { $null = Invoke-HkzButton $w 'はい(&Y)'; continue }
                # 「基礎の構造計算について、入力不備または注意事項があります。表示しますか？」
                # also comes on closing from the screen of 耐震等級 (Ver.5.20): いいえ.
                if (($m.Text -replace '\s+', '').Contains('入力不備または注意事項があります。表示しますか')) {
                    $no = @(Get-HkzChild $m.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -in @('いいえ(&N)', 'いいえ') })
                    if ($no.Count -gt 0) { $null = Invoke-HkzPress $no[0].Hwnd; Write-Verbose "$($m.Text) -> いいえ"; continue }
                }
                Close-HkzMessage $m
                throw (New-HkzError "HomesKZ2 says: $($m.Text)")
            }
        }
        [pscustomobject]@{ ProcessId = $procId }
    } finally { Exit-HkzLock $lock }
}

# The items of the folder tree $Tree (SysTreeView32 of 「フォルダーの参照」) read
# with MSAA (Native.AccItems): Id, State, Depth, Name.
function Read-HkzFolderTree([IntPtr]$Tree, [switch]$Quiet) {
    $lines = [HomesKZ.Native]::AccItems($Tree, 5000)
    if ($null -eq $lines) {
        if ($Quiet) { return }   # nothing: read again later
        throw (New-HkzError 'the folder tree did not answer (MSAA)')
    }
    foreach ($l in $lines) {
        $f = $l -split "`t", 5
        $depth = 0
        if (-not [int]::TryParse($f[3], [ref]$depth)) { $depth = -1 }
        [pscustomobject]@{ Id = [int]$f[0]; State = [int]$f[2]; Depth = $depth; Name = $f[4] }
    }
}

# The index in $Items of the item reached by the names $Names from the top:
# the first a drive (or other item) anywhere, each next one a child (depth + 1)
# of the one before, below it and before the next item of its depth or less.
# -1 if one is not there (a folder not opened yet).
function Find-HkzFolderItem($Items, [string[]]$Names) {
    $at = -1
    for ($n = 0; $n -lt $Names.Count; $n++) {
        if ($n -eq 0) {
            # The drive: an item at the depth of drives (2: under PC).
            for ($i = 0; $i -lt $Items.Count; $i++) { if ($Items[$i].Depth -eq 2 -and $Items[$i].Name -ieq $Names[0]) { $at = $i; break } }
            if ($at -lt 0) { return -1 }
            continue
        }
        $depth = $Items[$at].Depth
        $found = -1
        for ($i = $at + 1; $i -lt $Items.Count -and ($Items[$i].Depth -gt $depth -or $Items[$i].Depth -eq -1); $i++) {
            # An item whose depth could not be read (-1): not known where it
            # belongs, so not found yet (read again).
            if ($Items[$i].Depth -eq -1) { return -1 }
            if ($Items[$i].Depth -eq $depth + 1 -and $Items[$i].Name -ieq $Names[$n]) { $found = $i; break }
        }
        if ($found -lt 0) { return -1 }
        $at = $found
    }
    return $at
}

# Waits up to $Seconds for the item reached by $Names (Find-HkzFolderItem) to be
# in the folder tree $Tree, the same item and id on two reads 300 ms apart
# (children come a moment after a folder is opened, maybe in parts, and the ids
# can be numbered again in between). Returns the items and the index (-1 if not there).
function Wait-HkzFolderItem([IntPtr]$Tree, [string[]]$Names, [int]$Seconds = 10) {
    $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
    while ($true) {
        $items = @(Read-HkzFolderTree $Tree -Quiet)
        $i = Find-HkzFolderItem $items $Names
        if ($i -ge 0) {
            Start-Sleep -Milliseconds 300
            $again = @(Read-HkzFolderTree $Tree -Quiet)
            $j = Find-HkzFolderItem $again $Names
            if ($j -ge 0 -and $again[$j].Id -eq $items[$i].Id) { return @{ Items = $again; Index = $j } }
        }
        if ([DateTime]::UtcNow -gt $deadline) { return @{ Items = $items; Index = -1 } }
        Start-Sleep -Milliseconds 500
    }
}

# Chooses the folder $Folder (an existing absolute path on a drive) in the
# folder tree $Tree of 「フォルダーの参照」: selects its drive (「… (C:)」; under
# 「PC」, which is opened first if the drive is not shown), then each folder
# below (accSelect selects and opens an item; docs/survey-results.md 30).
# Checks the last one is selected. Throws if a folder is not in the tree.
function Select-HkzFolderInTree([IntPtr]$Tree, [string]$Folder) {
    $parts = @($Folder.TrimEnd('\') -split '\\')
    $driveTail = '(' + $parts[0].ToUpperInvariant() + ')'
    # The tree may still be filled when the dialog shows: read until it has items (10 s).
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while ($true) {
        $items = @(Read-HkzFolderTree $Tree -Quiet)
        if ($items.Count -gt 0 -or [DateTime]::UtcNow -gt $deadline) { break }
        Start-Sleep -Milliseconds 500
    }
    if ($items.Count -eq 0) { throw (New-HkzError 'the folder tree did not answer (MSAA)') }
    $isDrive = { param($it) $it.Depth -eq 2 -and $it.Name.ToUpperInvariant().EndsWith($driveTail) }
    $drive = @($items | Where-Object { & $isDrive $_ })
    if ($drive.Count -eq 0) {
        # 「PC」 (Windows 10/11; older or other languages name it so too).
        $pc = @($items | Where-Object { $_.Depth -eq 1 -and @('PC', 'This PC', 'コンピューター', 'マイ コンピュータ', 'Computer') -contains $_.Name })
        if ($pc.Count -eq 0) { throw (New-HkzError "no drive '$($parts[0])' nor 'PC' in the folder tree") }
        if (-not [HomesKZ.Native]::AccSelect($Tree, $pc[0].Id, 5000)) { throw (New-HkzError "could not select '$($pc[0].Name)' in the folder tree") }
        # The drives come a moment after PC is opened (up to 10 s).
        $deadline = [DateTime]::UtcNow.AddSeconds(10)
        while ($true) {
            Start-Sleep -Milliseconds 500
            $items = @(Read-HkzFolderTree $Tree -Quiet)
            $drive = @($items | Where-Object { & $isDrive $_ })
            if ($drive.Count -gt 0 -or [DateTime]::UtcNow -gt $deadline) { break }
        }
        if ($drive.Count -eq 0) { throw (New-HkzError "no drive '$($parts[0])' in the folder tree") }
    }
    $names = @($drive[0].Name) + @($parts | Select-Object -Skip 1)
    for ($n = 1; $n -le $names.Count; $n++) {
        $w = Wait-HkzFolderItem $Tree ($names[0..($n - 1)])
        $items = $w.Items; $i = $w.Index
        if ($i -lt 0) { throw (New-HkzError "no folder '$($names[$n - 1])' in the folder tree (under $($names[0..([Math]::Max(0, $n - 2))] -join '\')). The tree shows the names Explorer shows: a folder whose name is translated (such as C:\Users), hidden (AppData) or given in a short 8.3 name cannot be chosen") }
        # Selected already but not open (such as the drive of the data folder
        # C:\): selecting it again opens nothing, so its parent first (open
        # already; not another drive, which may ask for a disk).
        $parent = -1
        for ($k = $i - 1; $k -ge 0; $k--) { if ($items[$k].Depth -ge 0 -and $items[$k].Depth -lt $items[$i].Depth) { $parent = $k; break } }
        if (($items[$i].State -band 0x2) -ne 0 -and ($items[$i].State -band 0x400) -ne 0 -and $parent -ge 0) {
            if (-not [HomesKZ.Native]::AccSelect($Tree, $items[$parent].Id, 5000)) { throw (New-HkzError "could not select the item above '$($names[$n - 1])' in the folder tree") }
            $w = Wait-HkzFolderItem $Tree ($names[0..($n - 1)])
            $items = $w.Items; $i = $w.Index
            if ($i -lt 0) { throw (New-HkzError "'$($names[$n - 1])' is gone from the folder tree after another item was selected") }
        }
        # A call that does not answer in 5 s is thrown (and the dialogs cancelled):
        # it could still go through later, so no step goes on after it.
        if (-not [HomesKZ.Native]::AccSelect($Tree, $items[$i].Id, 5000)) { throw (New-HkzError "could not select '$($names[$n - 1])' in the folder tree") }
        # The ids may have been numbered again just before: this item (by its
        # place in the tree) must be the one selected, within 5 s.
        $until = [DateTime]::UtcNow.AddSeconds(5)
        while ($true) {
            Start-Sleep -Milliseconds 300
            $now = @(Read-HkzFolderTree $Tree -Quiet)
            $k = Find-HkzFolderItem $now ($names[0..($n - 1)])
            if ($k -ge 0 -and ($now[$k].State -band 0x2) -ne 0) { break }
            if ([DateTime]::UtcNow -gt $until) {
                $sel = @($now | Where-Object { ($_.State -band 0x2) -ne 0 } | ForEach-Object Name)
                throw (New-HkzError "'$($names[$n - 1])' is not selected in the folder tree (selected: $($sel -join ', '))")
            }
        }
    }
}

<#
.SYNOPSIS
Saves the open data to a project file (.HK5) with 「建物データ保存」.

.DESCRIPTION
Chooses ファイル(F) > 名前を付けて保存(A), which opens 「建物データ保存」 on the
menu screen and on the input screens. Without -Path, presses OK with the file
name as it is: the data is saved over the file it was opened from, without a
question. With -Path, gives its name (without .HK5) to 「ファイル名」 and presses
OK; HomesKZ2 asks 「同名・同コードのデータが存在します。上書きしますか?」 when
another file of that name exists, answered OK with -Force, else キャンセル and
an error. Waits for 「データを保存しました。」. Returns the path and the title of
the main window (which shows the new file name).

HomesKZ2 saves into the folder shown as 「データフォルダ」 (the folder of the
open file; C:\HomesKZ\Data\ for new data). When the folder of -Path is
another, presses ［フォルダ選択］ and chooses it in the tree of 「フォルダーの参照」
(MSAA: UI Automation does not see the tree), then checks 「データフォルダ」
shows it. HomesKZ2 keeps that folder for the next save, also as its own
setting (C:\HomesKZ\Def2\TargetFolder.def changed; Ver.5.20).

.PARAMETER Path
The path of the .HK5 file to save as. Its folder must exist.
Needed for data that has no file yet (read from IFC, or new).

.PARAMETER Force
Replace another file at -Path.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 120.
#>
function Save-HkzProject {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Position = 0)]
        [string]$Path,
        [switch]$Force,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120
    )
    $ErrorActionPreference = 'Stop'
    if ($Path) {
        $Path = Resolve-HkzPath $PSCmdlet $Path
        if ([System.IO.Path]::GetExtension($Path) -ine '.hk5') { throw (New-Object System.ArgumentException 'Path must be a .HK5 file.') }
        if (-not (Test-Path -LiteralPath ([System.IO.Path]::GetDirectoryName($Path)) -PathType Container)) { throw (New-Object System.ArgumentException "No such folder: $([System.IO.Path]::GetDirectoryName($Path))") }
        $Path = [System.IO.Path]::GetFullPath($Path)
    }

    if (-not $PSCmdlet.ShouldProcess("$(if ($Path) { $Path } else { '開いているファイル' })", "データを保存する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Get-HkzMainWindow $ProcessId
        $procId = $main.ProcessId
        Clear-HkzStaleMessage $procId
        # The title names the file (「… - [s1.HK5]」); data read from IFC or new has none.
        if (-not $Path -and $main.Title -notmatch '\.HK5\]') { throw (New-Object System.ArgumentException "The data has no project file yet ('$($main.Title)'): give -Path.") }
        if (-not (Invoke-HkzMenu $main 'ファイル(F)', '名前を付けて保存(A)')) { Write-Verbose '名前を付けて保存 opened a dialog' }
        $dialog = Wait-HkzWindow -Title '建物データ保存' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds
        $cancel = { try { $null = Invoke-HkzButton $dialog 'キャンセル' } catch { Write-Verbose "could not cancel: $_" } }

        # The folder: the label that shows a rooted path ending with \.
        $kids = @(Get-HkzChild $dialog.Hwnd)
        $folders = @($kids | Where-Object { (Test-HkzLabel $_) -and $_.Text.EndsWith('\') -and $_.Text -match '^[A-Za-z]:\\|^\\\\' })
        if ($folders.Count -ne 1) { & $cancel; throw (New-HkzError "expected 1 data folder in '$($dialog.Title)', found $($folders.Count)") }
        $folder = [System.IO.Path]::GetFullPath($folders[0].Text)
        $nameBox = [HomesKZ.Native]::FieldNear((Get-HkzLabel $dialog 'ファイル名'), $false)
        if ($nameBox -eq [IntPtr]::Zero) { & $cancel; throw (New-HkzError "no edit box next to 'ファイル名' in '$($dialog.Title)'") }
        $current = [HomesKZ.Native]::Text($nameBox)
        $folderNote = ''   # told in an error after the folder was changed

        if ($Path) {
            $dir = [System.IO.Path]::GetDirectoryName($Path).TrimEnd('\') + '\'
            $name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
            $sameFolder = [string]::Equals($dir, $folder, [StringComparison]::OrdinalIgnoreCase)
            # The file the data was opened from is saved over without a question;
            # another needs -Force (checked before the folder is changed).
            if (-not ($sameFolder -and $name -ieq $current) -and (Test-Path -LiteralPath $Path) -and -not $Force) {
                & $cancel
                throw (New-Object System.ArgumentException "The file exists: $Path (give -Force to replace it)")
            }
            if (-not $sameFolder) {
                if ($dir -notmatch '^[A-Za-z]:\\') { & $cancel; throw (New-Object System.ArgumentException "Path must be on a drive (C:\...): $Path") }
                Write-Verbose "choosing the folder $dir (was $folder)"
                $browse = $null
                try {
                    $null = Invoke-HkzButton $dialog 'フォルダ選択'
                    $browse = Wait-HkzWindow -Title 'フォルダーの参照' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds
                    $trees = @(Get-HkzChild $browse.Hwnd | Where-Object { $_.Visible -and $_.Class -ceq 'SysTreeView32' })
                    if ($trees.Count -ne 1) { throw (New-HkzError "expected 1 folder tree in '$($browse.Title)', found $($trees.Count)") }
                    Select-HkzFolderInTree $trees[0].Hwnd $dir
                    $null = Invoke-HkzButton $browse 'OK'
                    # It closes (else its キャンセル below, before that of the save dialog).
                    $until = [DateTime]::UtcNow.AddSeconds(5)
                    while ([HomesKZ.Native]::IsWindow($browse.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($browse.Hwnd)) {
                        if ([DateTime]::UtcNow -gt $until) { throw (New-HkzError "'$($browse.Title)' did not close after OK") }
                        Start-Sleep -Milliseconds 200
                    }
                } catch {
                    $err = $_
                    if ($browse -and [HomesKZ.Native]::IsWindow($browse.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($browse.Hwnd)) {
                        try { $null = Invoke-HkzButton $browse 'キャンセル' } catch { Write-Verbose "could not cancel: $_" }
                    }
                    & $cancel
                    throw $err
                }
                # 「データフォルダ」 shows the folder chosen.
                $shown = $null
                $deadline = [DateTime]::UtcNow.AddSeconds(10)
                while ([DateTime]::UtcNow -lt $deadline) {
                    Start-Sleep -Milliseconds 300
                    $labels = @(Get-HkzChild $dialog.Hwnd | Where-Object { (Test-HkzLabel $_) -and $_.Text.EndsWith('\') -and $_.Text -match '^[A-Za-z]:\\|^\\\\' })
                    if ($labels.Count -eq 1) { $shown = [System.IO.Path]::GetFullPath($labels[0].Text); if ([string]::Equals($shown, $dir, [StringComparison]::OrdinalIgnoreCase)) { break } }
                }
                if (-not [string]::Equals($shown, $dir, [StringComparison]::OrdinalIgnoreCase)) {
                    & $cancel
                    throw (New-HkzError "the data folder is '$shown' after choosing $dir")
                }
                $folderNote = " (HomesKZ2's data folder is now $dir, not $folder)"
            }
            Set-HkzFieldText $dialog 'ファイル名' $name
        } else {
            $Path = Join-Path $folder ($current + '.HK5')
        }
        $null = Invoke-HkzButton $dialog 'OK'
        Write-Verbose "saving $Path"

        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        while ($true) {
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "the data was not saved within $TimeoutSeconds s") }
            Start-Sleep -Milliseconds 500
            $msg = @(Get-HkzMessage $procId)
            if ($msg.Count -eq 0) { continue }
            $text = $msg[0].Text
            $w = [pscustomobject]@{ Hwnd = $msg[0].Hwnd; Title = $msg[0].Title }
            if ($text.StartsWith('データを保存しました。', [StringComparison]::Ordinal)) { $null = Invoke-HkzButton $w 'OK'; break }
            if ($text.StartsWith('同名・同コードのデータが存在します。', [StringComparison]::Ordinal)) {
                if ($Force) { $null = Invoke-HkzButton $w 'OK'; continue }
                # キャンセル closes 「建物データ保存」 too, without saving.
                $null = Invoke-HkzButton $w 'キャンセル'
                throw (New-Object System.ArgumentException "The file exists: $Path (give -Force to replace it)$folderNote")
            }
            Close-HkzMessage $msg[0]
            if (@(Get-HkzTopWindow -Title '建物データ保存' -ProcessId $procId).Count -gt 0) { & $cancel }
            throw (New-HkzError "HomesKZ2 says: $text$folderNote")
        }
        # The title of the main window shows the new file name 1 or 2 s after OK.
        $fileName = [System.IO.Path]::GetFileName($Path)
        $deadline = [DateTime]::UtcNow.AddSeconds(10)
        while ($true) {
            $title = (Find-HkzRetry { Get-HkzMainWindow $procId }).Title
            if ($title.IndexOf('[' + $fileName + ']', [StringComparison]::OrdinalIgnoreCase) -ge 0 -or [DateTime]::UtcNow -gt $deadline) { break }
            Start-Sleep -Milliseconds 500
        }
        [pscustomobject]@{
            Path  = $Path
            Title = $title
        }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Writes the model of the open data as IFC2x3 with 「BIM図面審査（IFCファイル出力）」.

.DESCRIPTION
Shows the menu screen and presses its image button 「BIM図面審査（IFCファイル
出力）」, which opens the save dialog 「IFCファイルの保存」 at once (no settings).
Gives $Path to it and waits for 「IFCファイルの出力が完了しました。」. Returns the
path and the size of the file.

When some results are not calculated (such as after an edit reset 梁せい計算),
HomesKZ2 first asks 「…未設定・未計算の部位は、寸法が正しく出力されない場合が
あります。IFC出力を続行してもよろしいですか？」. Without -AllowUncalculated the
command answers ［キャンセル］ and throws (nothing is written): calculate first
(Invoke-HkzBeamCalc, ...). Beams without a calculated depth can be left out of
the IFC or have another depth (docs/survey-results.md 25).

.PARAMETER Path
The path of the .ifc file to write. Its folder must exist.

.PARAMETER AllowUncalculated
Answer OK to 「IFC出力を続行してもよろしいですか？」 and write the IFC with the parts
that are not calculated.

.PARAMETER Force
Replace the file if it exists (it is deleted first). Without it, an existing file is an error.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen and for the file. Default: 300.
#>
function Export-HkzIfc {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,
        [switch]$AllowUncalculated,
        [switch]$Force,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 300
    )
    $ErrorActionPreference = 'Stop'
    $Path = Test-HkzOutputPath (Resolve-HkzPath $PSCmdlet $Path) '.ifc' $Force.IsPresent

    if (-not $PSCmdlet.ShouldProcess("$Path", "モデルを IFC に出力する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzMenuScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds
        $procId = $main.ProcessId
        # 「BIM図面審査（IFCファイル出力）」: 150 x 47 at 995,617 of the menu screen's
        # panel; the other buttons of 「CAD・他ソフト連携」 have the same size (Ver.5.16A, 100 %).
        $null = Invoke-HkzButtonAt $main -Width 150 -Height 47 -Offset 995, 617
        # 「・梁せいが未設定・未計算の横架材があります。…IFC出力を続行してもよろしいですか？」
        # ([OK] [キャンセル], Ver.5.20) comes first when results are not calculated.
        $question = @{ 'IFC出力を続行してもよろしいですか' = $(if ($AllowUncalculated) { 'OK' } else { 'キャンセル' }) }
        $answer = if ($AllowUncalculated) { $question } else { @{} }
        $decline = if ($AllowUncalculated) { @{} } else { $question }
        try {
            $save = Wait-HkzWindow -Title 'IFCファイルの保存' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds -Answer $answer -Decline $decline
        } catch {
            $err = $_
            # A message closed with OK may let HomesKZ2 go on to the save dialog
            # after all: cancel it if it comes within 3 s (Wait-HkzWindow closes
            # one that comes in its 3 s; this is for one that comes later still).
            $late = @(Get-HkzTopWindow -Title 'IFCファイルの保存' -ProcessId $procId)
            for ($i = 0; $i -lt 6 -and $late.Count -eq 0; $i++) { Start-Sleep -Milliseconds 500; $late = @(Get-HkzTopWindow -Title 'IFCファイルの保存' -ProcessId $procId) }
            foreach ($w in $late) { try { $null = Invoke-HkzButton $w 'キャンセル' } catch { Write-Verbose "could not cancel '$($w.Title)': $_" } }
            if ($err.Exception.Message.Contains('IFC出力を続行してもよろしいですか')) { throw (New-HkzError "$($err.Exception.Message). Calculate first, or give -AllowUncalculated") }
            throw $err
        }
        # Delete the old file now, so that Windows does not ask to replace it.
        Remove-HkzOldOutput $Path $save
        Set-HkzFileName $save $Path
        $null = Invoke-HkzButton $save '保存(&S)'
        Write-Verbose "writing $Path"

        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        while ($true) {
            if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "the IFC was not written within $TimeoutSeconds s") }
            Start-Sleep -Milliseconds 500
            $msg = @(Get-HkzMessage $procId)
            if ($msg.Count -eq 0) { continue }
            $text = $msg[0].Text
            Close-HkzMessage $msg[0]
            # Seen when an IFC with beams was read in the same run after a 伏図 of other data
            # was shown (docs/survey-results.md 53).
            $hint = if ($text.StartsWith('IFCファイルの出力に失敗しました。', [StringComparison]::Ordinal)) { ' (if this data was read from an IFC after a 伏図 of other data was shown: close HomesKZ2, open it again and read the IFC first)' } else { '' }
            if (-not $text.StartsWith('IFCファイルの出力が完了しました。', [StringComparison]::Ordinal)) { throw (New-HkzError "HomesKZ2 says: $text$hint") }
            if (-not (Test-HkzMessagePath $text $Path)) { throw (New-HkzError "HomesKZ2 wrote another file: $text") }
            break
        }
        # The file is a whole STEP file (ISO-10303-21 … END-ISO-10303-21;).
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (New-HkzError "HomesKZ2 reported the IFC, but there is no file: $Path") }
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $head = [System.Text.Encoding]::ASCII.GetString($bytes, 0, [Math]::Min(13, $bytes.Length))
        $tail = [System.Text.Encoding]::ASCII.GetString($bytes, [Math]::Max(0, $bytes.Length - 64), [Math]::Min(64, $bytes.Length))
        if ($head -cne 'ISO-10303-21;' -or -not $tail.Contains('END-ISO-10303-21;')) { throw (New-HkzError "the file is not a complete IFC: $Path") }
        [pscustomobject]@{
            Path   = $Path
            Length = $bytes.Length
        }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Reads the grid lines (通り芯) of the project: their names and grid numbers.

.DESCRIPTION
The commands that edit the drawings (Remove-HkzBearingWall, Set-HkzBrace)
take a place as grid numbers: the numbers HomesKZ2 shows along the top and
left edges of its drawings (910 mm apart, across to the right and down). The
grid lines named X1, Y1, … sit at grid numbers set per project. This command
shows the CAD input screen, opens 「編集(E)」 > 「通芯設定」, reads the range of the
grid lines (「表示範囲」) and the first name (「開始記号」), and closes it with
［キャンセル］ (nothing is changed).

Only the origin 「左下」 for both directions is surveyed (X from left to right,
Y from bottom to top); with another origin the command throws. The commands
that click the drawings work out the place with a grid of 910 mm: projects of
another module (such as メーターモジュール) are not supported, and how to read
the module is not surveyed yet.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.

.OUTPUTS
One object per grid line: Axis (X or Y), Index (from the origin, from 0), Name
(such as X1; $null for names that are not a letter and a number) and Grid
(the grid number). A line between two grids (such as X3' of the reports of
梁せい計算) is not listed.
#>
function Get-HkzGridLine {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) 0 $TimeoutSeconds -KeepScreen
        $procId = $main.ProcessId
        $failed = $false
        $w = $null
        try {
            # The menu command does not return until the window closes.
            $null = Invoke-HkzMenu $main @('編集(E)', '通芯設定')
            $w = Wait-HkzExactWindow '通芯設定' $procId $TimeoutSeconds
            $kids = @(Get-HkzChild $w.Hwnd)
            # 「表示範囲」: X from, to, Y from, to (24 x 19, in one row; disabled with ［自動］ but filled).
            $boxes = @($kids | Where-Object { $_.Visible -and $_.Class -like '*EDIT*' -and $_.Rect[2] -eq 24 -and $_.Rect[3] -eq 19 } | Sort-Object { $_.Rect[0] })
            if ($boxes.Count -ne 4) { throw (New-HkzError "expected 4 boxes of 「表示範囲」 in '通芯設定', found $($boxes.Count)") }
            $range = @($boxes | ForEach-Object {
                    $t = $_.Text.Trim(); $n = 0
                    if (-not [int]::TryParse($t, [ref]$n)) { throw (New-HkzError "a box of 「表示範囲」 shows '$t', not a number") }
                    $n
                })
            # 「通り芯の原点」: X 左下 (a radio button with text); Y: four radio buttons
            # without text (14 x 13), from the left 左上, 左下, 右上, 右下.
            if (-not (Test-HkzOn $w '左下')) { throw (New-Object System.NotImplementedException 'the X grid lines do not start at the bottom left (通芯設定); only 左下 is surveyed') }
            $yOrigin = @($kids | Where-Object { (Test-HkzButton $_) -and -not $_.Text -and $_.Rect[2] -eq 14 -and $_.Rect[3] -eq 13 } | Sort-Object { $_.Rect[0] })
            if ($yOrigin.Count -ne 4) { throw (New-HkzError "expected 4 radio buttons of the Y origin in '通芯設定', found $($yOrigin.Count)") }
            $st = [HomesKZ.Native]::AccState($yOrigin[1].Hwnd)
            if ($st -lt 0 -or ($st -band 0x10) -eq 0) { throw (New-Object System.NotImplementedException 'the Y grid lines do not start at the bottom left (通芯設定); only 左下 is surveyed') }
            # 「開始記号」: the combo boxes of the chosen kind of names are enabled (such as
            # 「X1～」); X on the left, Y on the right (as the boxes of 「表示範囲」). Two
            # not clearly side by side are not told apart: no names then.
            $combos = @($kids | Where-Object { $_.Visible -and $_.Enabled -and $_.Class -like '*COMBOBOX*' } | Sort-Object { $_.Rect[0] })
            if ($combos.Count -eq 2 -and $combos[1].Rect[0] - $combos[0].Rect[0] -lt $combos[0].Rect[2]) { $combos = @() }
            $first = @($combos | ForEach-Object {
                    $items = @([HomesKZ.Native]::ComboItems($_.Hwnd)); $cur = [HomesKZ.Native]::ComboCur($_.Hwnd)
                    if ($cur -ge 0 -and $cur -lt $items.Count) { $items[$cur] }
                })
            Write-Verbose "通芯設定: range $($range -join ', '); first names $($first -join ', ')"
            if ($first.Count -ne 2) { Write-Warning "the first names of the grid lines (開始記号) could not be read ($($first.Count) combo boxes): Name is left empty" }
        } catch { $failed = $true; throw } finally {
            # Also one that opened after the wait gave up.
            if (-not $w) { Start-Sleep -Milliseconds 500; $w = @(Get-HkzTopWindow -Title '通芯設定' -ProcessId $procId | Where-Object { $_.Title -ceq '通芯設定' })[0] }
            # Wait until it has closed: it is modal, and the next command would find it.
            if ($w) { try { $null = Invoke-HkzButton $w 'キャンセル' } catch { Write-Verbose "could not cancel: $_" } }
            $deadline = [DateTime]::UtcNow.AddSeconds(10)
            while ($w -and [HomesKZ.Native]::IsWindow($w.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($w.Hwnd)) {
                if ([DateTime]::UtcNow -gt $deadline) {
                    # Do not hide the error that came first.
                    if ($failed) { Write-Warning "'通芯設定' did not close"; break }
                    throw (New-HkzError "'通芯設定' did not close")
                }
                Start-Sleep -Milliseconds 200
            }
        }
        $name = {
            param([int]$Axis, [int]$Index)
            if ($first.Count -ne 2 -or $first[$Axis] -notmatch '^(\D*)(\d+)～$') { return $null }
            return ('{0}{1}' -f $Matches[1], ([int]$Matches[2] + $Index))
        }
        for ($i = 0; $i -le $range[1] - $range[0]; $i++) {
            [pscustomobject]@{ Axis = 'X'; Index = $i; Name = (& $name 0 $i); Grid = $range[0] + $i }
        }
        for ($i = 0; $i -le $range[3] - $range[2]; $i++) {
            [pscustomobject]@{ Axis = 'Y'; Index = $i; Name = (& $name 1 $i); Grid = $range[3] - $i }
        }
    } finally { Exit-HkzLock $lock }
}

# The shift (pixels) from the center line of a wall to its board (面材), on
# the side $Face (docs/survey-results.md 16: 4 to 14 px at 1/100, 96 DPI).
function Get-HkzFaceShift($View, [string]$Face) {
    $d = [int][Math]::Round(9 * $View.PixelsPerGrid / 34.39)
    switch ($Face) {
        '上' { return @(0, -$d) }
        '下' { return @(0, $d) }
        '左' { return @(-$d, 0) }
        '右' { return @($d, 0) }
        default { return @(0, 0) }
    }
}

<#
.SYNOPSIS
Removes a bearing wall (耐力壁) at a place of the CAD input drawing.

.DESCRIPTION
Shows the storey on the CAD input screen, scrolls the drawing to the place
if needed, right-clicks it, and chooses 「耐力壁削除」 of the menu (HomesKZ2
asks nothing). Messages that tell that results were reset (梁せい計算,
許容応力度計算) are closed with OK. Then right-clicks the place again to check
that no bearing wall is left there.

Throws an ArgumentException if there is no bearing wall at the place (no
menu, or one without 「耐力壁削除」). Undo-HkzEdit puts the wall back.

The place is worked out with a grid of 910 mm: projects of another module are
not supported (Get-HkzGridLine).

.PARAMETER Storey
The storey: 1 to 3.

.PARAMETER GridX
The place across, as a grid number (Get-HkzGridLine): a point on the wall
away from its ends (such as 41.5 between the grid lines 41 and 42). At a
crossing of grid lines, the click can take another wall that meets there.

.PARAMETER GridY
The place down, as a grid number.

.PARAMETER Face
For a board (面材), the side of the center line it is on: 上, 下, 左 or 右 (the
click is 9 px that way at 1/100). Braces (筋かい) are on the center line.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Remove-HkzBearingWall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [ValidateSet('上', '下', '左', '右')]
        [string]$Face,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "耐力壁を削除する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) $Storey $TimeoutSeconds
        $view = Show-HkzPlanPoint $main $GridX $GridY $TimeoutSeconds
        $point = Get-HkzPlanPoint $view $GridX $GridY (Get-HkzFaceShift $view $Face)
        $menu = Open-HkzContextMenu $view $point
        if (-not $menu -or $menu.Names -cnotcontains '耐力壁削除') {
            Close-HkzContextMenu $menu
            throw (New-Object System.ArgumentException "no bearing wall at grid ($GridX, $GridY) of storey $Storey")
        }
        Invoke-HkzContextMenuItem $menu '耐力壁削除'
        $left = try { Read-HkzContextMenuAfterEdit $view $point } catch { throw (New-HkzError "$($_.Exception.Message) (after 耐力壁削除: the drawing may have been changed; Undo-HkzEdit undoes it)") }
        if (@($left) -ccontains '耐力壁削除') {
            throw (New-HkzError "a bearing wall is still at grid ($GridX, $GridY) after 耐力壁削除 (another wall there?). The drawing may have been changed: Undo-HkzEdit undoes it")
        }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; Removed = $true }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Makes a brace (筋かい) single (シングル) or double (ダブル, crossed).

.DESCRIPTION
Shows the storey on the CAD input screen, right-clicks the brace and chooses
「耐力壁変更」 of the menu; in the window 「耐力壁変更」 presses ［シングル］ or
［ダブル］ and OK. Messages that tell that results were reset are closed with
OK. Then right-clicks it again: the menu has 「筋かい向き反転」 for a single
brace only, which tells which it is now.

Throws an ArgumentException if there is no bearing wall at the place, or if
it is not a brace (the window of a board has no ［シングル］).

.PARAMETER Storey
The storey: 1 to 3.

.PARAMETER GridX
The place across, as a grid number (Get-HkzGridLine): a point on the brace
away from its ends (as for Remove-HkzBearingWall).

.PARAMETER GridY
The place down, as a grid number.

.PARAMETER Type
シングル or ダブル.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Set-HkzBrace {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [Parameter(Mandatory = $true)]
        [ValidateSet('シングル', 'ダブル')]
        [string]$Type,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "筋かいの種類を変更する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) $Storey $TimeoutSeconds
        $procId = $main.ProcessId
        $view = Show-HkzPlanPoint $main $GridX $GridY $TimeoutSeconds
        $point = Get-HkzPlanPoint $view $GridX $GridY
        $menu = Open-HkzContextMenu $view $point
        if (-not $menu -or $menu.Names -cnotcontains '耐力壁変更') {
            Close-HkzContextMenu $menu
            throw (New-Object System.ArgumentException "no bearing wall on the center line at grid ($GridX, $GridY) of storey $Storey (a board is right-clicked off the line: Set-HkzBrace is for braces)")
        }
        $before = @(Get-HkzTopWindow -ProcessId $procId | ForEach-Object Hwnd)
        Invoke-HkzContextMenuItem $menu '耐力壁変更'
        # The window of a brace is 「耐力壁変更」; that of a board (面材) is
        # another (its title is not surveyed): take the new window, whatever it is.
        $dialog = $null
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $isNotice = { param($w) $t = Get-HkzWindowText $w; @($script:EditNotices | Where-Object { $t.Contains($_) }).Count -gt 0 }
        while (-not $dialog) {
            if ([DateTime]::UtcNow -gt $deadline) {
                # One that opens late must not stay: cancel it.
                Start-Sleep -Milliseconds 500
                foreach ($w in @(Get-HkzTopWindow -ProcessId $procId | Where-Object { $before -notcontains $_.Hwnd -and $_.Title -notlike 'ホームズ君*' -and -not (& $isNotice $_) })) {
                    Stop-HkzInputDialog $w
                    if ([HomesKZ.Native]::IsWindowVisible($w.Hwnd)) { try { Close-HkzWindow $w } catch { Write-Verbose "could not close '$($w.Title)': $_" } }
                }
                throw (New-HkzError "no window opened within $TimeoutSeconds s after 耐力壁変更")
            }
            Start-Sleep -Milliseconds 300
            $new = @(Get-HkzTopWindow -ProcessId $procId | Where-Object { $before -notcontains $_.Hwnd })
            # A reset notice (whatever its title) is answered, not taken for the dialog.
            foreach ($n in @($new | Where-Object { & $isNotice $_ })) { try { $null = Invoke-HkzButton $n 'OK' } catch { Write-Verbose "could not press OK: $_" } }
            # 「耐力壁変更」 at once; another window (that of a board) only after
            # 3 s without it, so that another window that comes first is not taken.
            $dialog = @($new | Where-Object { $_.Title -ceq '耐力壁変更' })[0]
            if (-not $dialog -and [DateTime]::UtcNow -gt $deadline.AddSeconds(3 - $TimeoutSeconds)) {
                $dialog = @($new | Where-Object { $_.Title -notlike 'ホームズ君*' -and -not (& $isNotice $_) })[0]
            }
            $m = @(Get-HkzMessage $procId | Where-Object { $before -notcontains $_.Hwnd -and -not (& $isNotice $_) })
            if (-not $dialog -and $m.Count -gt 0) { Close-HkzMessage $m[0]; throw (New-HkzError "HomesKZ2 says: $($m[0].Text)") }
        }
        # The buttons can be made a moment after the window (Find-HkzRetry).
        $b = @()
        if ($dialog.Title -ceq '耐力壁変更') {
            try {
                $b = @(Find-HkzRetry {
                        $x = @(Get-HkzChild $dialog.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq $Type })
                        if ($x.Count -ne 1) { throw (New-HkzError "no ［$Type］") }
                        $x
                    })
            } catch { $b = @() }
        }
        if ($b.Count -ne 1) {
            Stop-HkzInputDialog $dialog
            if ([HomesKZ.Native]::IsWindowVisible($dialog.Hwnd)) { Close-HkzWindow $dialog }
            throw (New-Object System.ArgumentException "the bearing wall at grid ($GridX, $GridY) is not a brace ('$($dialog.Title)' has no ［$Type］)")
        }
        $null = Invoke-HkzPress $b[0].Hwnd
        Start-Sleep -Milliseconds 300
        if ([HomesKZ.Native]::AccRole($b[0].Hwnd) -eq 45) {
            $st = [HomesKZ.Native]::AccState($b[0].Hwnd)
            if (($st -band 0x10) -eq 0) { Stop-HkzInputDialog $dialog; throw (New-HkzError "［$Type］ is not on after it was pressed") }
        }
        # A message other than a reset notice cancels the dialog (nothing changed).
        Close-HkzInputDialog $dialog $script:EditNotices $TimeoutSeconds
        $names = try { @(Read-HkzContextMenuAfterEdit $view $point) } catch { throw (New-HkzError "$($_.Exception.Message) (after 耐力壁変更: the drawing may have been changed; Undo-HkzEdit undoes it)") }
        $changed = 'The drawing may have been changed: Undo-HkzEdit undoes it'
        if ($names -cnotcontains '耐力壁変更') { throw (New-HkzError "no bearing wall at grid ($GridX, $GridY) after 耐力壁変更. $changed") }
        $single = $names -ccontains '筋かい向き反転'
        if ($single -ne ($Type -ceq 'シングル')) { throw (New-HkzError "the brace at grid ($GridX, $GridY) is not $Type after 耐力壁変更. $changed") }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; Type = $Type }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Undoes the last edit of the drawings (「編集(E)」 > 「元に戻す」).

.DESCRIPTION
Chooses 「元に戻す」 of the menu 「編集(E)」 of the screen shown, which undoes
one edit of the CAD input or 伏図 drawings (such as Remove-HkzBearingWall).
Throws if the screen shown has no drawing.
Results of calculations that the edit reset are not brought back. Throws if
there is nothing to undo (the item is disabled).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for the undo. Default: 60.
#>
function Undo-HkzEdit {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "直前の編集を取り消す$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Get-HkzMainWindow $ProcessId
        Clear-HkzStaleMessage $main.ProcessId
        # A reset notice left open (after an edit that failed) would block the
        # menu: close it first (any other message is thrown).
        Complete-HkzEdit $main.ProcessId 300
        # Only on a screen with a drawing (CAD input, 伏図): another screen's
        # 「元に戻す」 would undo something else.
        $null = Get-HkzPlanView $main
        # A long undo does not return within the wait of the menu command: wait
        # until the main window answers again, then for the notices.
        if (-not (Invoke-HkzMenu $main @('編集(E)', '元に戻す'))) {
            if (-not [HomesKZ.Native]::Idle($main.Hwnd, $TimeoutSeconds * 1000)) { throw (New-HkzError "「元に戻す」 did not finish within $TimeoutSeconds s") }
        }
        Complete-HkzEdit $main.ProcessId
        [pscustomobject]@{ Undone = $true; Title = (Get-HkzMainWindow $main.ProcessId).Title }
    } finally { Exit-HkzLock $lock }
}

# ---------------------------------------------------------------- columns (#24, #25)

# The screen 柱の小径 for the columns, without choosing its 検討方法 (that would
# change the project): $script:Calculations['柱小径'] without Radio.
function Get-HkzColumnScreen {
    $c = $script:Calculations['柱小径'].Clone()
    $c['Radio'] = $null
    return $c
}

$script:ColumnTitle = '柱 断面寸法・樹種'

# Starts 「柱 個別設定」 on the screen 柱の小径 ($Main): presses
# ［ 柱 個別設定 (樹種,寸法,座屈長さ)］ and answers OK to its note
# 「クリックした柱の断面寸法・樹種および位置条件を設定します。…」
# (docs/survey-results.md 15, 22). The input goes on until Exit-HkzColumnInput.
function Start-HkzColumnInput($Main, [int]$TimeoutSeconds) {
    $procId = $Main.ProcessId
    $b = Find-HkzRetry { Get-HkzButtonLoose $Main '柱 個別設定 (樹種,寸法,座屈長さ)' }
    $null = Invoke-HkzPress $b.Hwnd
    $note = 'クリックした柱の'
    $deadline = [DateTime]::UtcNow.AddSeconds([Math]::Min(10, $TimeoutSeconds))
    $seen = $false
    $pressedAt = [DateTime]::MinValue   # not pressed again for 2 s while it closes
    while ([DateTime]::UtcNow -lt $deadline) {
        $n = @(Find-HkzWindowWithText $procId $note)
        if ($n.Count -eq 0) { if ($seen) { return } }
        else {
            $seen = $true
            if (([DateTime]::UtcNow - $pressedAt).TotalSeconds -ge 2) {
                $pressedAt = [DateTime]::UtcNow
                try { $null = Invoke-HkzButton $n[0] 'OK' } catch { Write-Verbose "could not press OK: $_" }
            }
        }
        Start-Sleep -Milliseconds 300
    }
    if (-not $seen) { throw (New-HkzError "no note '$note…' after ［ 柱 個別設定］") }
    throw (New-HkzError "the note '$note…' did not close")
}

# Ends 「柱 個別設定」: Esc, right clicks and ［柱の小径］ do not; opening the
# window of ［ 柱 全体設定 (樹種,寸法)］ and cancelling it does (docs/survey-results.md 22).
function Exit-HkzColumnInput($Main, [int]$TimeoutSeconds, [switch]$Quiet) {
    # -Quiet: after another error, which a failure here must not hide.
    if ($Quiet) { try { Exit-HkzColumnInput $Main $TimeoutSeconds } catch { Write-Verbose "could not end 柱 個別設定: $_" }; return }
    # A column window still open would take the press: cancel it first.
    foreach ($open in @(Get-HkzTopWindow -Title $script:ColumnTitle -ProcessId $Main.ProcessId | Where-Object { $_.Title -ceq $script:ColumnTitle })) { Stop-HkzInputDialog $open }
    $b = Find-HkzRetry { Get-HkzButtonLoose $Main '柱 全体設定 (樹種,寸法)' }
    $null = Invoke-HkzPress $b.Hwnd
    $w = Wait-HkzExactWindow '柱 断面寸法・樹種設定' $Main.ProcessId $TimeoutSeconds
    $null = Invoke-HkzButton $w 'キャンセル'
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while ([HomesKZ.Native]::IsWindow($w.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($w.Hwnd)) {
        if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "'柱 断面寸法・樹種設定' did not close") }
        Start-Sleep -Milliseconds 200
    }
}

# Clicks $Point of the drawing $View while 「柱 個別設定」 goes on and returns the
# window 「柱 断面寸法・樹種」 that opens for the column there, or $null if none
# opens (no column within about 7 px at 1/100). A window that opens late is
# cancelled and makes it an error.
function Open-HkzColumnAt($View, [int[]]$Point, [int]$TimeoutSeconds) {
    $procId = $View.ProcessId
    $find = { @(Get-HkzTopWindow -Title $script:ColumnTitle -ProcessId $procId | Where-Object { $_.Title -ceq $script:ColumnTitle })[0] }
    if (& $find) { throw (New-HkzError "'$($script:ColumnTitle)' is already open: close it first") }
    Send-HkzPlanClick $View $Point
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while ($true) {
        Start-Sleep -Milliseconds 200
        $dialog = & $find
        if ($dialog) { return $dialog }
        $m = @(Get-HkzMessage $procId)
        if ($m.Count -gt 0) { Close-HkzMessage $m[0]; throw (New-HkzError "HomesKZ2 says: $($m[0].Text)") }
        if ([DateTime]::UtcNow -gt $deadline) {
            if (-not [HomesKZ.Native]::Idle($View.Hwnd, $TimeoutSeconds * 1000)) { throw (New-HkzError "HomesKZ2 does not answer after the click on the column (within $TimeoutSeconds s)") }
            Start-Sleep -Milliseconds 500
            $dialog = & $find
            if ($dialog) {
                Stop-HkzInputDialog $dialog
                throw (New-HkzError "'$($script:ColumnTitle)' opened too late to be read (HomesKZ2 is slow): try again")
            }
            return $null
        }
    }
}

# Reads the window 「柱 断面寸法・樹種」 (docs/survey-results.md 22).
function Read-HkzColumnDialog($Dialog) {
    Find-HkzRetry {
        $kids = @(Get-HkzChild $Dialog.Hwnd)
        $auto = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq '自動設定値を使用' })
        $manual = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq '手入力値を使用' })
        if ($auto.Count -ne 1 -or $manual.Count -ne 1) { throw (New-HkzError "expected the radio buttons 自動設定値を使用 and 手入力値を使用 in '$($Dialog.Title)'") }
        # The value set automatically: the label right of 自動設定値を使用 on its line.
        $a = $auto[0].Rect
        $autoLabel = @($kids | Where-Object { (Test-HkzLabel $_) -and $_.Rect[0] -ge $a[0] + $a[2] - 4 -and $_.Rect[0] -le $a[0] + $a[2] + 60 -and [Math]::Abs(($_.Rect[1] + $_.Rect[3] / 2) - ($a[1] + $a[3] / 2)) -le $a[3] / 2 } | Sort-Object { $_.Rect[0] })
        $box = [HomesKZ.Native]::FieldNear($manual[0].Hwnd, $false)
        if ($box -eq [IntPtr]::Zero) { throw (New-HkzError "no box right of 手入力値を使用 in '$($Dialog.Title)'") }
        $heads = @('樹種名', '材料', '等級', '備考')
        $usesManual = Test-HkzOn $Dialog '手入力値を使用'
        if ($autoLabel.Count -eq 0) { throw (New-HkzError "no value right of 自動設定値を使用 in '$($Dialog.Title)'") }
        $autoValue = ConvertTo-HkzNumber (($autoLabel[0].Text -replace '[,\s]|mm$', ''))
        $manualValue = ConvertTo-HkzNumber (([HomesKZ.Native]::Text($box) -replace '[,\s]|mm$', ''))
        [pscustomobject]@{
            Width          = ConvertTo-HkzNumber ((Read-HkzComboText (Get-HkzComboRightOf $Dialog 'W')) -replace 'mm$', '')
            Depth          = ConvertTo-HkzNumber ((Read-HkzComboText (Get-HkzComboRightOf $Dialog 'D')) -replace 'mm$', '')
            Species        = Read-HkzLabelRightOf $Dialog '樹種名' $heads
            Material       = Read-HkzLabelRightOf $Dialog '材料' $heads
            Grade          = Read-HkzLabelRightOf $Dialog '等級' $heads
            AutoBuckling   = $autoValue
            ManualBuckling = $manualValue
            Buckling       = $(if ($usesManual) { $manualValue } else { $autoValue })
            BucklingSource = $(if ($usesManual) { '手入力値' } else { '自動設定値' })
            ManualBox      = $box
        }
    }
}

# The image of the window $Hwnd (Native.ClientImage) once it is idle and the
# same twice in a row (300 ms apart, at most 10 tries); $null if it cannot be
# read or does not settle.
function Get-HkzStableImage([IntPtr]$Hwnd) {
    $last = $null
    for ($i = 0; $i -lt 10; $i++) {
        $null = [HomesKZ.Native]::Idle($Hwnd, 2000)
        Start-Sleep -Milliseconds 300
        $img = [HomesKZ.Native]::ClientImage($Hwnd)
        if ($null -eq $img) { return $null }
        if ($null -ne $last -and [HomesKZ.Native]::ImageDiff($last, $img) -eq 0) { return $img }
        $last = $img
    }
    return $null
}

# Shows the screen 柱の小径 at storey $Storey with grid ($X, $Y) in view, and
# starts 「柱 個別設定」. Returns @{ Main; View; Point }.
function Enter-HkzColumnInput([int]$ProcessId, [int]$Storey, [double]$X, [double]$Y, [int]$TimeoutSeconds) {
    $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds (Get-HkzColumnScreen)
    if ($Storey) { Select-HkzStorey $main $Storey }
    $view = Show-HkzPlanPoint $main $X $Y $TimeoutSeconds
    $point = Get-HkzPlanPoint $view $X $Y
    # If starting fails after its button was pressed, end the input (as the
    # callers' finally would) so that HomesKZ2 is not left in it.
    try { Start-HkzColumnInput $main $TimeoutSeconds }
    catch { $err = $_; Exit-HkzColumnInput $main $TimeoutSeconds -Quiet; throw $err }
    return @{ Main = $main; View = $view; Point = $point }
}

# Whether a column stands at grid ($X, $Y) of storey $Storey: the click of
# 「柱 個別設定」 opens its window, which is cancelled (nothing changed).
function Test-HkzColumnAt([int]$ProcessId, [int]$Storey, [double]$X, [double]$Y, [int]$TimeoutSeconds, [double]$Near = 0) {
    $c = Enter-HkzColumnInput $ProcessId $Storey $X $Y $TimeoutSeconds
    $found = $false
    try {
        # With $Near (grids), also the 8 points that far across, down and diagonally.
        $points = @(@{ X = $X; Y = $Y })
        if ($Near -gt 0) {
            foreach ($d in @(@(-1, 0), @(1, 0), @(0, -1), @(0, 1), @(-1, -1), @(1, -1), @(-1, 1), @(1, 1))) { $points += @{ X = $X + $d[0] * $Near; Y = $Y + $d[1] * $Near } }
        }
        foreach ($q in $points) {
            # A point next to the given one outside the part shown (at the edge of
            # the drawing) has nothing there to find: left out.
            try { $p = Get-HkzPlanPoint $c.View $q.X $q.Y }
            catch { if ($q.X -eq $X -and $q.Y -eq $Y) { throw }; Write-Verbose "($($q.X), $($q.Y)) is not shown: $_"; continue }
            $dialog = Open-HkzColumnAt $c.View $p $TimeoutSeconds
            if ($dialog) { Stop-HkzInputDialog $dialog; $found = $true; break }
        }
    } catch { $err = $_; Exit-HkzColumnInput $c.Main $TimeoutSeconds -Quiet; throw $err }
    Exit-HkzColumnInput $c.Main $TimeoutSeconds
    return $found
}

<#
.SYNOPSIS
Reads a column (柱): its section, wood and buckling length (座屈長さ).

.DESCRIPTION
Shows the screen 柱の小径 (its 検討方法 is left as it is) and the storey,
scrolls the drawing to the place if needed, and with
［ 柱 個別設定 (樹種,寸法,座屈長さ)］ clicks the column there, reads the window
「柱 断面寸法・樹種」 and cancels it (nothing is changed). Then ends the input
with ［ 柱 全体設定］ > ［キャンセル］.

Throws an ArgumentException if there is no column at the place (the click
takes a column within about 7 px at 1/100: about 185 mm).

.PARAMETER Storey
The storey: 1 to 3.

.PARAMETER GridX
The place across, as a grid number (Get-HkzGridLine): the center of the column.

.PARAMETER GridY
The place down, as a grid number.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.

.OUTPUTS
Storey, GridX, GridY, Width and Depth (W and D, mm), Species (樹種名), Material,
Grade, AutoBuckling (自動設定値, mm), ManualBuckling (the value of 手入力値,
mm), Buckling (the one used), BucklingSource (自動設定値 or 手入力値).
#>
function Get-HkzColumn {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    $lock = Enter-HkzLock
    try {
        $c = Enter-HkzColumnInput $ProcessId $Storey $GridX $GridY $TimeoutSeconds
        try {
            $dialog = Open-HkzColumnAt $c.View $c.Point $TimeoutSeconds
            if (-not $dialog) { throw (New-Object System.ArgumentException "no column at grid ($GridX, $GridY) of storey $Storey") }
            try { $r = Read-HkzColumnDialog $dialog }
            finally { if ([HomesKZ.Native]::IsWindowVisible($dialog.Hwnd)) { Stop-HkzInputDialog $dialog } }
        } catch { $err = $_; Exit-HkzColumnInput $c.Main $TimeoutSeconds -Quiet; throw $err }
        Exit-HkzColumnInput $c.Main $TimeoutSeconds
        [pscustomobject]@{
            Storey = $Storey; GridX = $GridX; GridY = $GridY
            Width = $r.Width; Depth = $r.Depth; Species = $r.Species; Material = $r.Material; Grade = $r.Grade
            AutoBuckling = $r.AutoBuckling; ManualBuckling = $r.ManualBuckling; Buckling = $r.Buckling; BucklingSource = $r.BucklingSource
        }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Sets the buckling length (座屈長さ) of one column, or puts back the value set automatically.

.DESCRIPTION
As Get-HkzColumn, opens the window 「柱 断面寸法・樹種」 of the column; chooses
「手入力値を使用」 and types -Length, or with -Auto chooses 「自動設定値を使用」;
presses OK (HomesKZ2 says nothing, Ver.5.20). Then opens the window again to
check the value and cancels it.

Throws an ArgumentException if there is no column at the place.

.PARAMETER Storey
The storey: 1 to 3.

.PARAMETER GridX
The place across, as a grid number: the center of the column.

.PARAMETER GridY
The place down, as a grid number.

.PARAMETER Length
The buckling length, mm (「手入力値を使用」).

.PARAMETER Auto
Use the value set automatically (「自動設定値を使用」: from the storey height).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Set-HkzColumnBuckling {
    [CmdletBinding(DefaultParameterSetName = 'Length', SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [Parameter(Mandatory = $true, ParameterSetName = 'Length')]
        [ValidateRange(1, 99999)]
        [int]$Length,
        [Parameter(Mandatory = $true, ParameterSetName = 'Auto')]
        [switch]$Auto,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    # By the parameter set, not the switch's value (-Auto:$false would else type 0).
    $useAuto = $PSCmdlet.ParameterSetName -eq 'Auto'
    if ($useAuto -and -not $Auto) { throw (New-Object System.ArgumentException '-Auto:$false is not a length: give -Length') }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "柱の座屈長さを設定する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $c = Enter-HkzColumnInput $ProcessId $Storey $GridX $GridY $TimeoutSeconds
        try {
            $dialog = Open-HkzColumnAt $c.View $c.Point $TimeoutSeconds
            if (-not $dialog) { throw (New-Object System.ArgumentException "no column at grid ($GridX, $GridY) of storey $Storey") }
            $done = $false
            try {
                $r = Read-HkzColumnDialog $dialog
                if ($useAuto) { Set-HkzRadio $dialog '自動設定値を使用' }
                else {
                    Set-HkzRadio $dialog '手入力値を使用'
                    $null = Find-HkzRetry { if (-not [HomesKZ.Native]::IsWindowEnabled($r.ManualBox)) { throw (New-HkzError 'the box of 手入力値 is still disabled') } }
                    Set-HkzEditText $r.ManualBox ([string]$Length) '座屈長さ（手入力値）'
                }
                Close-HkzInputDialog $dialog $script:EditNotices $TimeoutSeconds
                $done = $true
            } finally { if (-not $done -and [HomesKZ.Native]::IsWindowVisible($dialog.Hwnd)) { Stop-HkzInputDialog $dialog } }
            Complete-HkzEdit $c.Main.ProcessId
            # Read back.
            $dialog = Open-HkzColumnAt $c.View $c.Point $TimeoutSeconds
            if (-not $dialog) { throw (New-HkzError "the column at grid ($GridX, $GridY) did not open again to check the buckling length") }
            try { $after = Read-HkzColumnDialog $dialog }
            finally { if ([HomesKZ.Native]::IsWindowVisible($dialog.Hwnd)) { Stop-HkzInputDialog $dialog } }
        } catch { $err = $_; Exit-HkzColumnInput $c.Main $TimeoutSeconds -Quiet; throw $err }
        Exit-HkzColumnInput $c.Main $TimeoutSeconds
        if ($useAuto -and $after.BucklingSource -cne '自動設定値') { throw (New-HkzError "the column at grid ($GridX, $GridY) does not use 自動設定値 after OK") }
        if (-not $useAuto -and ($after.BucklingSource -cne '手入力値' -or $after.ManualBuckling -ne $Length)) { throw (New-HkzError "the buckling length of the column at grid ($GridX, $GridY) reads $($after.ManualBuckling) ($($after.BucklingSource)) after OK, not $Length") }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; Buckling = $after.Buckling; BucklingSource = $after.BucklingSource }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Adds a column (柱) at a place of the CAD input drawing.

.DESCRIPTION
A click of ［柱］ on a column that is there removes it, without a question
(docs/survey-results.md 18), so the command first checks that there is no
column at the place (as Get-HkzColumn, on the screen 柱の小径), and throws an
ArgumentException if there is one. Then shows the storey on the CAD input
screen, presses ［柱］, clicks the place once, closes the notices that tell
what was reset, and ends the input. Last, checks on the screen 柱の小径 that
the column is there.

The section of the new column is that of 「柱 全体設定」 (［ 柱 全体設定
(樹種,寸法)］ of the screen 柱の小径; 105 in the samples): the CAD input
screen has no setting for it. Undo-HkzEdit removes the column.

HomesKZ2 has no screen 柱の小径 for a 3-storey building: there the image of the
drawing before and after the click tells whether a column came (darker) or
one that was there went (lighter: undone, and an ArgumentException).

.PARAMETER Storey
The storey: 1 to 3.

.PARAMETER GridX
The place across, as a grid number (Get-HkzGridLine), such as a crossing of
grid lines, or a half such as 41.5: HomesKZ2 puts the column at the nearest half
grid (docs/survey-results.md 44).

.PARAMETER GridY
The place down, as a grid number.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Add-HkzColumn {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "柱を追加する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        # Also a column up to 0.25 grid away: ［柱］ near one may remove it.
        $byImage = $false
        $editError = $null
        $changed = -2   # pixels changed by the click; -2: not compared
        $near = try { Test-HkzColumnAt $ProcessId $Storey $GridX $GridY $TimeoutSeconds 0.25 } catch {
            # No 柱の小径 for 3 storeys: told by the image of the drawing instead.
            if (-not (Test-HkzTextHas $_.Exception.Message $script:ThreeStoreyNotice)) { throw }
            $byImage = $true
            $false
        }
        # HomesKZ2 moves a point off the grid to the nearest half (survey 44), which
        # the image cannot tell from the place asked for.
        if ($byImage -and (($GridX * 2) % 1 -ne 0 -or ($GridY * 2) % 1 -ne 0)) { throw (New-Object System.ArgumentException "give a grid number or a half (such as 41.5) in a 3-storey building: ($GridX, $GridY) (a column elsewhere can be read from an IFC: Import-HkzIfc)") }
        if ($near) {
            throw (New-Object System.ArgumentException "a column is at or near grid ($GridX, $GridY) of storey $Storey (［柱］ there could remove it)")
        }
        $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) $Storey $TimeoutSeconds
        $view = Show-HkzPlanPoint $main $GridX $GridY $TimeoutSeconds
        $point = Get-HkzPlanPoint $view $GridX $GridY
        $null = Invoke-HkzButton $main '柱'
        try {
            Start-Sleep -Milliseconds 300
            if ($byImage) { [HomesKZ.Native]::PostMove($view.Hwnd, $point[0], $point[1]); $imgBefore = Get-HkzPlanImage $view }
            if (-not $byImage) {
                Send-HkzPlanClick $view $point
                Complete-HkzEdit $main.ProcessId
            } else {
                # The click may remove a column that is there: a failure from here
                # on is kept until it is known what the click did (below).
                try { Send-HkzPlanClick $view $point; Complete-HkzEdit $main.ProcessId } catch {
                    if (-not $script:PlanClicked) { throw }   # nothing done: nothing to undo
                    $editError = $_.Exception.Message
                }
                try {
                    [HomesKZ.Native]::PostMove($view.Hwnd, $point[0], $point[1])
                    $imgAfter = Get-HkzPlanImage $view
                    $changed = Compare-HkzPlanImage $imgBefore $imgAfter
                } catch { if (-not $editError) { $editError = $_.Exception.Message } }
            }
        } finally {
            try { Exit-HkzCadInput (Get-HkzMainWindow $main.ProcessId) $TimeoutSeconds }
            catch { if (-not $byImage) { throw }; if (-not $editError) { $editError = $_.Exception.Message } }
        }
        if ($byImage) {
            $at = "grid ($GridX, $GridY) of storey $Storey"
            if ($changed -eq -2) { throw (New-HkzError "cannot tell what ［柱］ did at ${at}: a column may have been added, or one that was there removed (look at the drawing; Undo-HkzEdit undoes it): $editError") }
            $undo = {
                try { $null = Undo-HkzEdit -ProcessId $main.ProcessId -TimeoutSeconds $TimeoutSeconds; 'undone' }
                catch { "NOT undone, undo it on the screen: $($_.Exception.Message)" }
            }
            if ($editError) { throw (New-HkzError "［柱］ at $at failed ($(if ($changed -eq 0) { 'the drawing did not change' } else { & $undo })): $editError") }
            if ($changed -eq 0) { throw (New-HkzError "the drawing did not change after ［柱］ at grid ($GridX, $GridY) of storey ${Storey}: no column was added") }
            # A column that came makes the place (half a grid around) darker, one that went lighter.
            $width = [HomesKZ.Native]::ClientWidth($view.Hwnd)
            $radius = [int][Math]::Max(6, $view.PixelsPerGrid / 2)
            $change = [HomesKZ.Native]::ImageSum($imgAfter, $width, $point[0], $point[1], $radius) - [HomesKZ.Native]::ImageSum($imgBefore, $width, $point[0], $point[1], $radius)
            Write-Verbose "brightness changed by $change"
            if ($change -ge 0) {
                throw (New-Object System.ArgumentException "the drawing at $at did not get darker after ［柱］: a column that was there was probably removed ($(& $undo))")
            }
        } elseif (-not (Test-HkzColumnAt $main.ProcessId $Storey $GridX $GridY $TimeoutSeconds)) {
            throw (New-HkzError "no column at grid ($GridX, $GridY) of storey $Storey after ［柱］ (the click did not take, or HomesKZ2 put the column at the nearest half grid: look at the drawing)")
        }
        # Back from 柱の小径 to the CAD input, whose undo list has the column (Undo-HkzEdit).
        if (-not $byImage) {
            try { $null = Enter-HkzCalcScreen (Get-HkzMainWindow $main.ProcessId) $TimeoutSeconds $script:CadScreen }
            catch { Write-Warning "the column was added, but the CAD input screen was not shown again: $($_.Exception.Message)" }
        }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; Added = $true }
    } finally { Exit-HkzLock $lock }
}

# The button of $Window on the line of the button $Row (same top within half
# its height, to its right) whose text is $Text, such as ［削除］ of the line of
# ［小屋裏収納等］ (several lines of the CAD input panel have a ［削除］).
function Get-HkzButtonOnLine($Window, [string]$Row, [string]$Text) {
    $kids = @(Get-HkzChild $Window.Hwnd)
    $r = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text -and ($_.Text -replace '\s', '') -ceq ($Row -replace '\s', '') })
    if ($r.Count -ne 1) { throw (New-HkzError "expected 1 button '$Row' in '$($Window.Title)', found $($r.Count)") }
    $rr = $r[0].Rect
    $b = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -ceq $Text -and $_.Rect[0] -gt $rr[0] -and [Math]::Abs($_.Rect[1] - $rr[1]) -le $rr[3] / 2 } | Sort-Object { $_.Rect[0] })
    if ($b.Count -eq 0) { throw (New-HkzError "no button '$Text' on the line of '$Row' in '$($Window.Title)'") }
    return $b[0]
}

<#
.SYNOPSIS
Removes an attic storage (小屋裏収納) of the CAD input drawing.

.DESCRIPTION
Shows the storey on the CAD input screen, presses ［削除］ of the line of
［小屋裏収納等］ and clicks inside the attic storage at the place (HomesKZ2 asks
nothing; docs/survey-results.md 15). Closes the notices that tell what was
reset and ends the input. Whether something was removed is told by the image
of the drawing (PrintWindow, kept in memory only): if it did not change,
there was no attic storage at the place, and an ArgumentException is thrown.
Undo-HkzEdit puts it back.

.PARAMETER Storey
The storey of the attic storage as the CAD input shows it: 1 to 3.

.PARAMETER GridX
The place across, as a grid number (Get-HkzGridLine): a point inside the
attic storage, away from its edges and from walls.

.PARAMETER GridY
The place down, as a grid number.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Remove-HkzAtticStorage {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "小屋裏収納を削除する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) $Storey $TimeoutSeconds
        $view = Show-HkzPlanPoint $main $GridX $GridY $TimeoutSeconds
        $point = Get-HkzPlanPoint $view $GridX $GridY
        $b = Find-HkzRetry { Get-HkzButtonOnLine $main '小屋裏収納等' '削除' }
        $null = Invoke-HkzPress $b.Hwnd
        $diff = -1
        try {
            # The image before: taken once the drawing is idle and the same twice
            # (a repaint after ［削除］ would read as a change); without it, nothing is clicked.
            # The mouse is moved to the point first, so that what HomesKZ2 draws
            # for the hover alone is in the image before too.
            [HomesKZ.Native]::PostMove($view.Hwnd, $point[0], $point[1])
            $before = Get-HkzStableImage $view.Hwnd
            if ($null -eq $before) { throw (New-HkzError "cannot read a steady image of the drawing ($([HomesKZ.Native]::LastImageError)); nothing was removed") }
            Send-HkzPlanClick $view $point
            Complete-HkzEdit $main.ProcessId
            if (-not [HomesKZ.Native]::Idle($view.Hwnd, $TimeoutSeconds * 1000)) { throw (New-HkzError "HomesKZ2 does not answer after the click (within $TimeoutSeconds s)") }
            $after = Get-HkzStableImage $view.Hwnd
            $diff = if ($null -eq $after) { -1 } else { [HomesKZ.Native]::ImageDiff($before, $after) }
        } finally { Exit-HkzCadInput (Get-HkzMainWindow $main.ProcessId) $TimeoutSeconds }
        Write-Verbose "pixels changed: $diff"
        if ($diff -lt 0) { throw (New-HkzError "cannot read the image of the drawing to check the removal ($([HomesKZ.Native]::LastImageError)); Undo-HkzEdit undoes it if something was removed") }
        if ($diff -eq 0) { throw (New-Object System.ArgumentException "no attic storage at grid ($GridX, $GridY) of storey $Storey (the drawing did not change)") }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; Removed = $true }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Adds a horizontal angle-braced area (火打構面) on the CAD input drawing.

.DESCRIPTION
Shows the storey on the CAD input screen, presses ［柱･水平面］, the display
［水平構面］ and ［火打構面］, answers OK to 「横架材で囲まれた区画を火打構面の範囲として
入力してください。」, and clicks the corners -Point in order, then the first one
again, which ends the area (docs/survey-results.md 39). HomesKZ2 takes corners
that do not enclose a section bounded by horizontal members (横架材) too, and
then reports 「火打構面に含まれていない火打が存在します。」 in the input check of
許容応力度計算 (survey 40); an area over one already entered is refused
(「火打ち構面を重複して入力することはできません。」, thrown). Closes the notices that
tell what was reset and ends the input (［柱］, then ［壁材種］ opened and closed).
Whether the area was entered is told by the image of the drawing in the display
［水平構面］ (PrintWindow, kept in memory only), before ［火打構面］ and after ［水平構面］
again: if it did not change, an error is thrown. Undo-HkzEdit takes it away.

The points are grid numbers as Get-HkzGridLine gives them, turned into places
on the drawing as 910 mm modules: data whose module (ﾓｼﾞｭｰﾙ幅 of the status bar)
is not 910 mm is refused with an ArgumentException; with a partly changed
module width (which cannot be read) the places are wrong (survey 39).

.PARAMETER Storey
The storey as the CAD input shows it: 1 to 3.

.PARAMETER Point
The corners as grid numbers: x1, y1, x2, y2, ... (3 corners or more), in
order around the area. All must fit in the drawing shown at once.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Add-HkzHorizontalBrace {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double[]]$Point,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if ($Point.Count % 2 -ne 0 -or $Point.Count -lt 6) { throw (New-Object System.ArgumentException 'Give -Point as x1, y1, x2, y2, ... with 3 corners or more.') }
    $n = $Point.Count / 2
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "火打構面を追加する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) $Storey $TimeoutSeconds -KeepScreen
        $procId = $main.ProcessId
        # The places are worked out as 910 mm modules (survey 39: IFC data can have another).
        $module = [regex]::Match((@([HomesKZ.Native]::StatusTexts($main.Hwnd, 3000)) -join ' '), 'ﾓｼﾞｭｰﾙ幅:(\d+)mm')
        if ($module.Success -and $module.Groups[1].Value -cne '910') { throw (New-Object System.ArgumentException "the module of this data is $($module.Groups[1].Value) mm (ﾓｼﾞｭｰﾙ幅): the points are worked out only for 910 mm") }
        if (-not $module.Success) { Write-Warning 'cannot read ﾓｼﾞｭｰﾙ幅 from the status bar: the points are worked out as 910 mm modules' }
        $press = { param($text) $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose (Get-HkzMainWindow $procId) $text }).Hwnd }
        $diff = -1
        try {
            & $press '柱･水平面'
            # 「3階に階段が入力されていません。…」 can come on entering this screen (survey 44).
            Complete-HkzEdit $procId
            # The display ［水平構面］ draws the areas of 火打構面 (light blue); that of
            # ［柱･水平面］ at first (柱/接合部) does not (docs/survey-results.md 40).
            & $press '水平構面'
            Complete-HkzEdit $procId
            $before = @(Get-HkzTopWindow -ProcessId $procId | ForEach-Object Hwnd)
            $xs = @(for ($i = 0; $i -lt $n; $i++) { $Point[2 * $i] })
            $ys = @(for ($i = 0; $i -lt $n; $i++) { $Point[2 * $i + 1] })
            $cx = ($xs | Measure-Object -Average).Average
            $cy = ($ys | Measure-Object -Average).Average
            $view = Show-HkzPlanPoint (Get-HkzMainWindow $procId) $cx $cy $TimeoutSeconds $Point
            $pts = @(for ($i = 0; $i -lt $n; $i++) { , (Get-HkzPlanSpanPoint $view $xs[$i] $ys[$i]) })
            [HomesKZ.Native]::PostMove($view.Hwnd, $pts[0][0], $pts[0][1])
            $imgBefore = Get-HkzPlanImage $view
            & $press '火打構面'
            # Its guide (OK), then the input of the points.
            $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
            $unread = 0   # turns with another message: its text can come a moment after its window
            while ($true) {
                if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "no guide of 火打構面 within $TimeoutSeconds s after ［火打構面］") }
                Start-Sleep -Milliseconds 300
                $msg = @(Get-HkzMessage $procId | Where-Object { $before -notcontains $_.Hwnd })
                if ($msg.Count -eq 0) { $unread = 0; continue }
                if (Test-HkzTextHas $msg[0].Text '火打構面の範囲として') { $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $msg[0].Hwnd; Title = $msg[0].Title }) 'OK'; break }
                if (++$unread -lt 7) { continue }   # 2 s
                Close-HkzMessage $msg[0]
                throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)")
            }
            foreach ($p in ($pts + , $pts[0])) { Send-HkzPlanStep $view $p }
            # The image after, in the display ［水平構面］ again (which does not end
            # the input: ［柱］ and ［壁材種］ below do; survey 41), with the mouse
            # where it was.
            & $press '水平構面'
            Complete-HkzEdit $procId
            [HomesKZ.Native]::PostMove($view.Hwnd, $pts[0][0], $pts[0][1])
            $diff = Compare-HkzPlanImage $imgBefore (Get-HkzPlanImage $view)
        } finally {
            # On this screen, ［壁材種］ opens no window while it is the kind chosen
            # (survey 40): ［柱］ first, which Exit-HkzCadInput then ends. Its failure
            # is a warning: it must not hide the error or the result above.
            try { & $press '柱' } catch { Write-Verbose "could not press ［柱］: $_" }
            try { Exit-HkzCadInput (Get-HkzMainWindow $procId) $TimeoutSeconds }
            catch { Write-Warning "could not end the input of the CAD screen (press ［CAD］ on the screen): $($_.Exception.Message)" }
        }
        Write-Verbose "pixels changed: $diff"
        if ($diff -eq 0) { throw (New-HkzError "the drawing (display 水平構面) did not change after the corners of 火打構面 were clicked: no area was entered") }
        [pscustomobject]@{ Storey = $Storey; Point = $Point; Added = $true }
    } finally { Exit-HkzLock $lock }
}

# The radio buttons of 「荷重割増」 for 線荷重 and 点荷重 (Ver.5.20, 100 %, 平屋;
# docs/survey-results.md 41): the member that takes the load starts with ① ② ③,
# the layer whose seismic force includes it with Ａ Ｂ Ｃ.
$script:LoadMemberMarks = @('①', '②', '③')
$script:LoadLayerMarks = @{ A = 'Ａ'; B = 'Ｂ'; C = 'Ｃ' }

<#
.SYNOPSIS
Adds a line load or a point load (線荷重・点荷重) on the drawing of 荷重外力, such as the weight of a penthouse (塔屋).

.DESCRIPTION
HomesKZ2 has no input of a penthouse itself: its weight is added as a load
(#66). Shows the input screen 荷重外力 of 許容応力度計算 and the storey, opens
［荷重割増］, presses ［線荷重追加］ or ［点荷重追加］, sets 「追加荷重」 (the one edit
box of the window then), the member that takes it (「荷重を受ける部材」 ①②③) and the
layer whose seismic force includes it (「荷重を地震力に算入する層」 ＡＢＣ), and
clicks the start and the end (線荷重) or the place (点荷重) on the drawing
(docs/survey-results.md 41). Closes 「荷重割増」 (WM_CLOSE: it has no close button).
All three settings are set each time: the window keeps the last ones (also
in the defaults of HomesKZ2).

HomesKZ2 says nothing when a load is not entered: a load where one already is
is ignored (the old value stays). So whether a load was added is told by the
image of the drawing (PrintWindow, kept in memory only) before and after the
clicks, in the window's mode, which shows the loads: if it did not change, an
error is thrown. Undo-HkzEdit takes the load away. HomesKZ2 takes clicks off
the members or the building too (the load is then on nothing).

The points are grid numbers as Get-HkzGridLine gives them (clicks snap to grid
lines and the points halfway between), turned into places on the drawing as
910 mm modules, as in Add-HkzHorizontalBrace.

.PARAMETER Storey
The storey of the drawing: 1 to 3. The members of ①②③ and the layers of ＡＢＣ
change with it (below): the result has their texts (MemberText, SeismicLayerText).

.PARAMETER Kind
Line (線荷重, N/m, two points) or Point (点荷重, N, one point).

.PARAMETER Load
The load: N/m for Line, N for Point. Not 0.

.PARAMETER Member
The member that takes the load: 1 to 3, the radio buttons ① ② ③ of 「荷重を受ける部材」
① the beams above the storey (1: 2階床・1階小屋伏図, 2: 3階床・2階小屋伏図, 3: 3階小屋伏図),
② those below it (1: 土台・基礎, 2: 2階床・1階小屋伏図, 3: 3階床・2階小屋伏図), ③ half each.

.PARAMETER SeismicLayer
The layer whose seismic force includes the load: A, B or C, the radio buttons
Ａ Ｂ Ｃ of 「荷重を地震力に算入する層」 Ａ the layer of the storey's upper half (1: 1層, 2: 2層, 3: 3層), Ｂ the one below
(1: 0層, 2: 1層, 3: 2層), Ｃ half each.

.PARAMETER Point
The grid numbers: x1, y1, x2, y2 (Line) or x, y (Point).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Add-HkzAdditionalLoad {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [ValidateSet('Line', 'Point')]
        [string]$Kind,
        [Parameter(Mandatory = $true)]
        [ValidateRange(-10000000, 10000000)]
        [double]$Load,
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Member,
        [Parameter(Mandatory = $true)]
        [ValidateSet('A', 'B', 'C')]
        [string]$SeismicLayer,
        [Parameter(Mandatory = $true)]
        [double[]]$Point,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    # ValidateSet ignores case: -eq, not -ceq.
    $isLine = $Kind -eq 'Line'
    $want = if ($isLine) { 4 } else { 2 }
    if ($Point.Count -ne $want) { throw (New-Object System.ArgumentException "Give -Point as $(if ($want -eq 4) { 'x1, y1, x2, y2' } else { 'x, y' }) for -Kind $Kind.") }
    # Fixed-point text (HomesKZ2 takes text it cannot read as 0, survey 41).
    $loadText = $Load.ToString('0.###', [Globalization.CultureInfo]::InvariantCulture)
    if ([double]::Parse($loadText, [Globalization.CultureInfo]::InvariantCulture) -eq 0) { throw (New-Object System.ArgumentException '-Load must be a number other than 0 (to 3 decimals).') }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "荷重を追加する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCalcScreen (Get-HkzMainWindow $ProcessId) $TimeoutSeconds $script:InputScreens['荷重外力']
        $procId = $main.ProcessId
        # The storey radio buttons 「1階 」…: on the input screens of 許容応力度計算
        # they are there, those of storeys the building lacks disabled (survey
        # 39); if 1階 is not found, the drawing is taken as it is (平屋).
        $radios = @(Get-HkzChild $main.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -and $_.Text.Trim() -ceq '1階' })
        if ($radios.Count -eq 0 -and $Storey -ne 1) { throw (New-HkzError "no storey radio buttons on the screen 荷重外力: cannot show storey $Storey") }
        if ($radios.Count -gt 0) { Select-HkzStorey $main $Storey }
        $module = [regex]::Match((@([HomesKZ.Native]::StatusTexts($main.Hwnd, 3000)) -join ' '), 'ﾓｼﾞｭｰﾙ幅:(\d+)mm')
        if ($module.Success -and $module.Groups[1].Value -cne '910') { throw (New-Object System.ArgumentException "the module of this data is $($module.Groups[1].Value) mm (ﾓｼﾞｭｰﾙ幅): the points are worked out only for 910 mm") }
        if (-not $module.Success) { Write-Verbose 'cannot read ﾓｼﾞｭｰﾙ幅 from the status bar: the points are worked out as 910 mm modules' }
        Assert-HkzNotOpen $procId '荷重割増'
        $b = @(Get-HkzButtonStarting $main '荷重割増' | Where-Object { $_.Enabled })
        if ($b.Count -ne 1) { throw (New-HkzError "expected 1 button '荷重割増' in '$($main.Title)', found $($b.Count)") }
        $null = Invoke-HkzPress $b[0].Hwnd
        $dialog = Wait-HkzWindow -Title '荷重割増' -ProcessId $procId -TimeoutSeconds $TimeoutSeconds
        $diff = -1
        try {
            $null = Invoke-HkzButton $dialog $(if ($isLine) { '線荷重追加' } else { '点荷重追加' })
            Start-Sleep -Milliseconds 500
            $kids = @(Get-HkzChild $dialog.Hwnd | Where-Object { $_.Visible })
            $edit = @($kids | Where-Object { $_.Class -like '*EDIT*' })
            if ($edit.Count -ne 1) { throw (New-HkzError "expected 1 edit box (追加荷重) in '荷重割増', found $($edit.Count)") }
            Set-HkzEditText $edit[0].Hwnd $loadText '追加荷重'
            $chosen = @(foreach ($mark in @($script:LoadMemberMarks[$Member - 1], $script:LoadLayerMarks[$SeismicLayer])) {
                $r = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text -and $_.Text.Trim().StartsWith($mark, [StringComparison]::Ordinal) })
                if ($r.Count -ne 1) { throw (New-HkzError "expected 1 radio button '$mark…' in '荷重割増', found $($r.Count)") }
                if (-not $r[0].Enabled) { throw (New-Object System.ArgumentException "the radio button '$($r[0].Text.Trim())' is disabled for this data") }
                $on = { $st = [HomesKZ.Native]::AccState($r[0].Hwnd); $st -ge 0 -and ($st -band 0x10) -ne 0 }
                if (-not (& $on)) { $null = Invoke-HkzPress $r[0].Hwnd; Start-Sleep -Milliseconds 300 }
                if (-not (& $on)) { throw (New-HkzError "'$($r[0].Text.Trim())' is not chosen after its radio button was pressed") }
                $r[0].Text.Trim()
            })
            $now = [HomesKZ.Native]::Text($edit[0].Hwnd)
            if ($now -cne $loadText) { throw (New-HkzError "the edit box of 追加荷重 shows '$now', not '$loadText'") }
            $n = $Point.Count / 2
            $cx = $(if ($n -eq 2) { ($Point[0] + $Point[2]) / 2 } else { $Point[0] })
            $cy = $(if ($n -eq 2) { ($Point[1] + $Point[3]) / 2 } else { $Point[1] })
            $view = Show-HkzPlanPoint (Get-HkzMainWindow $procId) $cx $cy $TimeoutSeconds $Point
            $pts = @(for ($i = 0; $i -lt $n; $i++) { , (Get-HkzPlanSpanPoint $view $Point[2 * $i] $Point[2 * $i + 1]) })
            [HomesKZ.Native]::PostMove($view.Hwnd, $pts[0][0], $pts[0][1])
            $imgBefore = Get-HkzPlanImage $view
            foreach ($p in $pts) { Send-HkzPlanStep $view $p }
            [HomesKZ.Native]::PostMove($view.Hwnd, $pts[0][0], $pts[0][1])
            $diff = Compare-HkzPlanImage $imgBefore (Get-HkzPlanImage $view)
        } finally {
            # Closing it also ends the input (survey 41). Its failure must not
            # hide the error or the result above.
            if ([HomesKZ.Native]::IsWindow($dialog.Hwnd)) {
                try { Close-HkzWindow $dialog } catch { Write-Warning "could not close '荷重割増': $($_.Exception.Message)" }
            }
        }
        Write-Verbose "pixels changed: $diff"
        if ($diff -eq 0) { throw (New-HkzError 'the drawing did not change after the clicks: no load was added (HomesKZ2 ignores a load where one already is)') }
        [pscustomobject]@{ Storey = $Storey; Kind = $Kind; Load = [double]::Parse($loadText, [Globalization.CultureInfo]::InvariantCulture); Member = $Member; MemberText = $chosen[0]; SeismicLayer = $SeismicLayer; SeismicLayerText = $chosen[1]; Point = $Point; Added = $true }
    } finally { Exit-HkzLock $lock }
}

# ---------------------------------------------------------------- roofs and parapets by hand (#67)

# The window of ［屋根(手入力・編集)］ of the CAD input (232 x 743, Ver.5.20;
# docs/survey-results.md 54). It shows the roofs and the parapets on the drawing
# only while it is open; the storey is that of the CAD input screen.
$script:RoofTitle = '屋根(手入力・編集)'

# The guide (OK only) that comes after ［入力］ of ﾊﾟﾗﾍﾟｯﾄ, once each time the window is opened.
$script:ParapetGuide = 'パラペットは屋根上に入力できます。'

# Shows storey $Storey of the CAD input and opens 「屋根(手入力・編集)」. Returns
# @{ Main; Window }.
function Open-HkzRoofWindow([int]$ProcessId, [int]$Storey, [int]$TimeoutSeconds) {
    $main = Get-HkzMainWindow $ProcessId
    Assert-HkzNotOpen $main.ProcessId $script:RoofTitle
    $main = Enter-HkzCadScreen $main $Storey $TimeoutSeconds
    Assert-HkzModule $main
    $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose $main $script:RoofTitle }).Hwnd
    return @{ Main = $main; Window = (Wait-HkzExactWindow $script:RoofTitle $main.ProcessId $TimeoutSeconds) }
}

# Closes 「屋根(手入力・編集)」 with ［閉じる］, which ends its input. A failure is a
# warning: it must not hide the error or the result of the command.
function Close-HkzRoofWindow($Window) {
    $shown = { [HomesKZ.Native]::IsWindow($Window.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($Window.Hwnd) }
    try {
        if (& $shown) { $null = Invoke-HkzButton $Window '閉じる' }
        $until = [DateTime]::UtcNow.AddSeconds(10)
        while (& $shown) {
            if ([DateTime]::UtcNow -gt $until) { throw (New-HkzError 'it did not close') }
            Start-Sleep -Milliseconds 100
        }
    } catch { Write-Warning "could not close '$($Window.Title)' (close it on the screen before the next command): $($_.Exception.Message)" }
}

# Presses the button $Text of 「屋根(手入力・編集)」, closes its guide (its text has
# $Guide) and the notices of what was reset with OK, and checks that the status bar then has $Status (the kind of
# input). $Width: of two buttons with the same text (［削除］: 76 wide for the
# roof, 67 for ﾊﾟﾗﾍﾟｯﾄ), the one this wide.
function Start-HkzRoofInput($Roof, [string]$Text, [string]$Status, [int]$Width = 0, [string]$Guide = '') {
    $procId = $Roof.Main.ProcessId
    $b = Find-HkzRetry {
        $found = @(Get-HkzChild $Roof.Window.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -and ($_.Text -replace '\s', '') -ceq ($Text -replace '\s', '') -and (-not $Width -or $_.Rect[2] -eq $Width) })
        if ($found.Count -ne 1) { throw (New-HkzError "expected 1 button '$Text' in '$($Roof.Window.Title)', found $($found.Count)") }
        $found[0]
    }
    $null = Invoke-HkzPress $b.Hwnd
    # The guide comes only the first time: wait 1.5 s with nothing shown.
    $quiet = [DateTime]::UtcNow
    $unread = 0   # turns with another message: its text can come a moment after its window
    $closed = @()
    while (([DateTime]::UtcNow - $quiet).TotalMilliseconds -lt 1500) {
        Start-Sleep -Milliseconds 200
        $msg = @(Get-HkzMessage $procId | Where-Object { $closed -notcontains $_.Hwnd })
        if ($msg.Count -eq 0) { $unread = 0; continue }
        $quiet = [DateTime]::UtcNow
        $said = $msg[0].Text
        # The guide, or a notice of what a change made by the press itself reset.
        if (@(@($Guide) + $script:EditNotices + $script:StairNotice | Where-Object { $_ -and (Test-HkzTextHas $said $_) }).Count -gt 0) {
            $null = Invoke-HkzButton ([pscustomobject]@{ Hwnd = $msg[0].Hwnd; Title = $msg[0].Title }) 'OK'
            $closed += $msg[0].Hwnd   # it can be listed a moment while it closes
            continue
        }
        if (++$unread -lt 10) { continue }   # 2 s
        Close-HkzMessage $msg[0]
        throw (New-HkzError "［$Text］: HomesKZ2 says: $($msg[0].Text)")
    }
    if ($Status) {
        $now = @([HomesKZ.Native]::StatusTexts((Get-HkzMainWindow $procId).Hwnd, 3000)) -join ' '
        if (-not (Test-HkzTextHas $now $Status)) { throw (New-HkzError "［$Text］ did not start its input (status bar: $now)") }
    }
}

# Clicks $Points on the drawing $View and returns the pixels that changed, the
# mouse at the first point before and after (a mark at the mouse is no change).
function Send-HkzRoofClick($View, $Points) {
    $p = $Points[0]
    [HomesKZ.Native]::PostMove($View.Hwnd, $p[0], $p[1])
    $before = Get-HkzPlanImage $View
    foreach ($q in $Points) { Send-HkzPlanStep $View $q }
    [HomesKZ.Native]::PostMove($View.Hwnd, $p[0], $p[1])
    return (Compare-HkzPlanImage $before (Get-HkzPlanImage $View))
}

# Throws unless all of $Values are whole or half grid numbers.
function Assert-HkzHalfPoint([double[]]$Values) {
    foreach ($v in $Values) { if ($v * 2 -ne [Math]::Round($v * 2)) { throw (New-Object System.ArgumentException "the points must be at whole or half grid numbers, not $v") } }
}

<#
.SYNOPSIS
Adds one rectangular roof plane (屋根面), such as a flat roof (陸屋根), on the CAD input drawing.

.DESCRIPTION
Shows the storey on the CAD input screen, opens ［屋根(手入力・編集)］, chooses the
pitch (勾配), draws the outline with ［下書き BOX］ (two corners), makes it a roof
with ［屋根面 確定］, and gives it its direction with ［登り方向］ (a point on the
plane, one on its lower edge and one on its upper edge). Then closes the
window (docs/survey-results.md 54). Closes the notices that tell what was reset.

The outline is the edge of the roof itself: no eaves (軒の出) are added. A flat
roof has pitch 0; HomesKZ2 needs a direction for it too. After every step the
image of the drawing must have changed (PrintWindow, kept in memory only);
otherwise an error is thrown, and what was drawn until then stays: each
Undo-HkzEdit takes one step away. A roof drawn over one already there was not
tried.

許容応力度計算 also needs the pitch and the peak wind pressure coefficients of
「屋根関連設定」: Set-HkzRoofSetting. A flat roof can be read from an IFC as well
(docs/screens.md, Import-HkzIfc).

The points are grid numbers (Get-HkzGridLine) turned into places on the drawing
as 910 mm modules, as in Add-HkzBeam.

.PARAMETER Storey
The storey whose roof it is, as the CAD input shows it: 1 to 3.

.PARAMETER GridX
One corner across, as a grid number, whole or half (41.5). The roof must be at
least 1 grid wide and deep.

.PARAMETER GridY
That corner down.

.PARAMETER ToGridX
The opposite corner across.

.PARAMETER ToGridY
The opposite corner down.

.PARAMETER Pitch
The pitch in 寸: 0 (default, a flat roof) to 10, in steps of 0.5.

.PARAMETER Rise
The side of the drawing to which the roof rises: 上 (default), 下, 左 or 右.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Add-HkzRoof {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [Alias('FromX')]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [Alias('FromY')]
        [double]$GridY,
        [Parameter(Mandatory = $true)]
        [Alias('ToX')]
        [double]$ToGridX,
        [Parameter(Mandatory = $true)]
        [Alias('ToY')]
        [double]$ToGridY,
        [ValidateRange(0, 10)]
        [double]$Pitch = 0,
        [ValidateSet('上', '下', '左', '右')]
        [string]$Rise = '上',
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    $all = @($GridX, $GridY, $ToGridX, $ToGridY)
    Assert-HkzHalfPoint $all
    # The middle of a plane half a grid wide would be moved to its edge, or to the plane beside it.
    if ([Math]::Abs($GridX - $ToGridX) -lt 1 -or [Math]::Abs($GridY - $ToGridY) -lt 1) { throw (New-Object System.ArgumentException 'the two corners must be at least 1 grid apart both across and down') }
    if ($Pitch * 2 -ne [Math]::Round($Pitch * 2)) { throw (New-Object System.ArgumentException "-Pitch must be in steps of 0.5, not $Pitch") }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "屋根を追加する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $roof = Open-HkzRoofWindow $ProcessId $Storey $TimeoutSeconds
        try {
            $midX = ($GridX + $ToGridX) / 2; $midY = ($GridY + $ToGridY) / 2
            # The middle is clicked too (［登り方向］).
            if (@(($all + $midX + $midY) | Where-Object { $_ -ne [Math]::Floor($_) }).Count -gt 0) { Assert-HkzHalfGrid $roof.Main }
            $view = Show-HkzPlanPoint $roof.Main $midX $midY $TimeoutSeconds -Ends $all
            $left = [Math]::Min($GridX, $ToGridX); $right = [Math]::Max($GridX, $ToGridX)
            $top = [Math]::Min($GridY, $ToGridY); $bottom = [Math]::Max($GridY, $ToGridY)
            $low, $high = switch ($Rise) {
                '上' { @($midX, $bottom), @($midX, $top) }
                '下' { @($midX, $top), @($midX, $bottom) }
                '左' { @($right, $midY), @($left, $midY) }
                '右' { @($left, $midY), @($right, $midY) }
            }
            $corners = @((Get-HkzPlanSpanPoint $view $GridX $GridY), (Get-HkzPlanSpanPoint $view $ToGridX $ToGridY))
            $slope = @((Get-HkzPlanSpanPoint $view $midX $midY), (Get-HkzPlanSpanPoint $view $low[0] $low[1]), (Get-HkzPlanSpanPoint $view $high[0] $high[1]))
            Set-HkzRoofPitchBox $roof.Window $Pitch

            $undo = 'Undo-HkzEdit takes away what was drawn'
            Start-HkzRoofInput $roof '下書き BOX' '2点入力'
            if ((Send-HkzRoofClick $view $corners) -eq 0) { throw (New-HkzError 'the drawing did not change after the two corners of ［下書き BOX］: no outline was drawn') }
            $image = Get-HkzPlanImage $view
            Start-HkzRoofInput $roof '屋根面 確定' ''
            Complete-HkzEdit $roof.Main.ProcessId
            if ((Compare-HkzPlanImage $image (Get-HkzPlanImage $view)) -eq 0) { throw (New-HkzError "the drawing did not change after ［屋根面 確定］: no roof was made. $undo") }
            Start-HkzRoofInput $roof '登り方向' '3点指示'
            # The first point only marks the plane (grey): the change of the last one tells.
            $null = Send-HkzRoofClick $view $slope[0..1]
            if ((Send-HkzRoofClick $view @(, $slope[2])) -eq 0) { throw (New-HkzError "the drawing did not change after the three points of ［登り方向］: the roof has no direction. $undo") }
        } finally { Close-HkzRoofWindow $roof.Window }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; ToGridX = $ToGridX; ToGridY = $ToGridY; Pitch = $Pitch; Rise = $Rise }
    } finally { Exit-HkzLock $lock }
}

# Chooses $Pitch in the combo box of 勾配 of 「屋根(手入力・編集)」: the one whose
# items are all numbers from 0 to 10 (that of 軒出 has mm, such as 600).
function Set-HkzRoofPitchBox($Window, [double]$Pitch) {
    $number = { param($t) $v = 0.0; if ([double]::TryParse($t, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v)) { $v } else { -1.0 } }
    $c = @(Find-HkzRetry {
            $found = @(Get-HkzChild $Window.Hwnd | Where-Object { $_.Visible -and $_.Class -like '*COMBOBOX*' } | Where-Object {
                    $v = @([HomesKZ.Native]::ComboItems($_.Hwnd) | ForEach-Object { & $number $_ })
                    $v -contains 0.0 -and $v -contains 10.0 -and @($v | Where-Object { $_ -lt 0 -or $_ -gt 10 }).Count -eq 0
                })
            if ($found.Count -ne 1) { throw (New-HkzError "expected 1 combo box of 勾配 in '$($Window.Title)', found $($found.Count)") }
            $found
        })[0]
    $item = @([HomesKZ.Native]::ComboItems($c.Hwnd) | Where-Object { (& $number $_) -eq $Pitch })
    if ($item.Count -ne 1) { throw (New-Object System.ArgumentException "勾配 has no item $Pitch") }
    Set-HkzComboItem $c.Hwnd $item[0] '勾配'
}

<#
.SYNOPSIS
Adds one parapet (パラペット) on a roof of the CAD input drawing.

.DESCRIPTION
Shows the storey on the CAD input screen, opens ［屋根(手入力・編集)］, presses
［入力］ of ﾊﾟﾗﾍﾟｯﾄ (its guide is answered OK), sets 「上端高さ(立ち上がり高さ)」 and
clicks the start and the end on the drawing. Then closes the window
(docs/survey-results.md 54). Closes the notices that tell what was reset.

A parapet stands on one roof plane: along its edge, or inside it, such as the
four sides of a penthouse (塔屋) with another height. HomesKZ2 refuses one that
is not wholly on a roof (「パラペットは1つの屋根の上のみ入力できます。」) and one over
another (「パラペットは重ねて入力できません。」): both are thrown. To change the
height, remove it (Remove-HkzParapet) and add it again.

HomesKZ2 counts it by itself (Ver.5.20): the wind area (見付面積) up to the top
of the highest parapet, and its weight (length x height x the unit load of
「外部袖壁」 of 「荷重設定」) in the seismic force. So do not add the same weight with
Add-HkzAdditionalLoad, and choose the load of 外部袖壁 with
Set-HkzLoadSetting -DeadLoadPattern: without it the calculations stop.

The height is shown only as drawn text while the window is open, and cannot
be read. Whether a parapet was added is told by the image of the drawing; check
the height in the calculation report (見付面積, 5.3.6).

The points are grid numbers as in Add-HkzRoof.

.PARAMETER Storey
The storey whose roof it stands on: 1 to 3.

.PARAMETER GridX
The start across, as a grid number, whole or half (41.5).

.PARAMETER GridY
The start down.

.PARAMETER ToGridX
The end across.

.PARAMETER ToGridY
The end down.

.PARAMETER Height
「上端高さ(立ち上がり高さ)」 in mm: 1 to 10000.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Add-HkzParapet {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [Alias('FromX')]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [Alias('FromY')]
        [double]$GridY,
        [Parameter(Mandatory = $true)]
        [Alias('ToX')]
        [double]$ToGridX,
        [Parameter(Mandatory = $true)]
        [Alias('ToY')]
        [double]$ToGridY,
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 10000)]
        [int]$Height,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    $all = @($GridX, $GridY, $ToGridX, $ToGridY)
    Assert-HkzHalfPoint $all
    if ($GridX -eq $ToGridX -and $GridY -eq $ToGridY) { throw (New-Object System.ArgumentException 'the start and the end of the parapet are the same point') }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "パラペットを追加する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $roof = Open-HkzRoofWindow $ProcessId $Storey $TimeoutSeconds
        try {
            if (@($all | Where-Object { $_ -ne [Math]::Floor($_) }).Count -gt 0) { Assert-HkzHalfGrid $roof.Main }
            $view = Show-HkzPlanPoint $roof.Main (($GridX + $ToGridX) / 2) (($GridY + $ToGridY) / 2) $TimeoutSeconds -Ends $all
            $points = @((Get-HkzPlanSpanPoint $view $GridX $GridY), (Get-HkzPlanSpanPoint $view $ToGridX $ToGridY))
            Start-HkzRoofInput $roof '入力' '2点指示' -Guide $script:ParapetGuide
            # Once a parapet got the old height (1000) while the box showed the new
            # one (survey 54, cause unknown): another text first, so that the new one
            # is always a change for HomesKZ2.
            $box = Find-HkzRetry { Get-HkzParapetHeightBox $roof.Window }
            Set-HkzEditText $box $(if ($Height -eq 1) { '2' } else { '1' }) '上端高さ'
            $null = [HomesKZ.Native]::Idle($box, 5000)
            Set-HkzEditText $box ([string]$Height) '上端高さ'
            $null = [HomesKZ.Native]::Idle($box, 5000)
            Start-Sleep -Milliseconds 300
            $diff = Send-HkzRoofClick $view $points
            $now = [HomesKZ.Native]::Text($box)
            if ($diff -eq 0) { throw (New-HkzError 'the drawing did not change after the two clicks: no parapet was added') }
            if ($now -cne [string]$Height) { throw (New-HkzError "上端高さ shows '$now', not '$Height', after the input: the parapet may have another height. Undo-HkzEdit undoes it") }
        } finally { Close-HkzRoofWindow $roof.Window }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; ToGridX = $ToGridX; ToGridY = $ToGridY; Height = $Height }
    } finally { Exit-HkzLock $lock }
}

# The edit box 「上端高さ(立ち上がり高さ)」 of 「屋根(手入力・編集)」: the lowest one that
# is above ［入力］ and within 50 px of it.
function Get-HkzParapetHeightBox($Window) {
    $b = Get-HkzButtonLoose $Window '入力'
    $e = @(Get-HkzChild $Window.Hwnd | Where-Object {
            $_.Visible -and ($_.Class -ceq 'Edit' -or $_.Class -like '*.EDIT.*') -and
            $_.Rect[1] -lt $b.Rect[1] -and $b.Rect[1] - $_.Rect[1] -le 50
        })
    if ($e.Count -ne 1) { throw (New-HkzError "expected 1 edit box of 上端高さ in '$($Window.Title)', found $($e.Count)") }
    return $e[0].Hwnd
}

<#
.SYNOPSIS
Removes one parapet (パラペット) of the CAD input drawing.

.DESCRIPTION
Shows the storey on the CAD input screen, opens ［屋根(手入力・編集)］, presses
［削除］ of ﾊﾟﾗﾍﾟｯﾄ and clicks the parapet (HomesKZ2 asks nothing). Then closes the
window (docs/survey-results.md 54). Closes the notices that tell what was reset.
If the image of the drawing did not change, there is no parapet at the place:
an ArgumentException is thrown. Undo-HkzEdit brings the parapet back.

.PARAMETER Storey
The storey whose roof it stands on: 1 to 3.

.PARAMETER GridX
A point on the line of the parapet, away from the others, across (a grid
number, Get-HkzGridLine).

.PARAMETER GridY
The point down.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Remove-HkzParapet {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "パラペットを削除する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $roof = Open-HkzRoofWindow $ProcessId $Storey $TimeoutSeconds
        try {
            $view = Show-HkzPlanPoint $roof.Main $GridX $GridY $TimeoutSeconds
            Start-HkzRoofInput $roof '削除' 'パラペット削除' -Width 67
            if ((Send-HkzRoofClick $view @(, (Get-HkzPlanPoint $view $GridX $GridY))) -eq 0) { throw (New-Object System.ArgumentException "no parapet at grid ($GridX, $GridY) of storey $Storey (the drawing did not change)") }
        } finally { Close-HkzRoofWindow $roof.Window }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; Removed = $true }
    } finally { Exit-HkzLock $lock }
}

# ---------------------------------------------------------------- walls, openings, dimensions (#24)

# The size of the table of 「壁材種」 (Ver.5.20, 100 %): 216 x 273; its rows are
# 15 px below a heading of about 25 px; a turn of the wheel moves 3 rows; 16
# rows are shown (docs/survey-results.md 16, 23).
$script:WallTable = @{ Width = 216; Height = 273; Head = 25; Row = 15; Shown = 16; RowsPerNotch = 3 }

# One click of an input of several points on the drawing $View: waits until
# HomesKZ2 answers, then closes the reset notices and throws on any other
# message (Complete-HkzEdit), so that the next click is not lost.
function Send-HkzPlanStep($View, [int[]]$Point) {
    # What came late from the click before: a notice is answered, another
    # message closed and thrown (the click would be refused, the message left open).
    Complete-HkzEdit $View.ProcessId 300
    Send-HkzPlanClick $View $Point
    if (-not [HomesKZ.Native]::Idle($View.Hwnd, 10000)) { throw (New-HkzError 'HomesKZ2 does not answer after the click') }
    Complete-HkzEdit $View.ProcessId
}

# The image of the drawing $View once HomesKZ2 answers (ClientImage).
function Get-HkzPlanImage($View) {
    $null = [HomesKZ.Native]::Idle($View.Hwnd, 10000)
    $img = Get-HkzStableImage $View.Hwnd
    if ($null -eq $img) { throw (New-HkzError "cannot read a steady image of the drawing ($([HomesKZ.Native]::LastImageError))") }
    return , $img
}

# The pixels that differ between two images of the drawing (Native.ImageDiff);
# throws when they cannot be compared (not of the same size).
function Compare-HkzPlanImage([byte[]]$Before, [byte[]]$After) {
    $d = [HomesKZ.Native]::ImageDiff($Before, $After)
    if ($d -lt 0) { throw (New-HkzError 'cannot compare the images of the drawing (their sizes differ)') }
    return $d
}

<#
.SYNOPSIS
Adds a board bearing wall (面材の耐力壁) on one side of a wall of the CAD input drawing.

.DESCRIPTION
Shows the storey on the CAD input screen and presses ［壁材種］; in the window
「壁材種」 chooses ［部分入力］ and ［耐力壁］ and clicks the row -Row of its table
(the names cannot be read: count the rows as listed in 「壁材種設定」, see
below). Then clicks the drawing at the start, the end, and a point on the
side -Face of the wall (docs/survey-results.md 23: the side of the center
line decides it). Closes the notices that tell what was reset, closes
「壁材種」 (which ends the input), and right-clicks the side to check that a
bearing wall is there.

HomesKZ2 refuses a board where one is already on that side (「他の面材と重なる
位置には入力できません。」) and on an opening (「開口部と重なる位置には入力でき
ません。」): the command closes the message and throws. A wall with a column in
the middle is taken in one go (start and end two grids apart). Undo-HkzEdit
removes the board.

The ends can be off the grid, where a column read from an IFC is: 105 mm past
grid 12 is 12 + 105 / 910. Parallel walls 105 mm apart (三重壁) take their boards
one by one, and HomesKZ2 counts them as separate walls (docs/survey-results.md
55). With another wall that near, the check by the right-click may see that one:
make sure of the boards in the calculation report.

.PARAMETER Storey
The storey: 1 to 3.

.PARAMETER GridX
The start across, as a grid number (Get-HkzGridLine): at a column of the wall.

.PARAMETER GridY
The start down, as a grid number.

.PARAMETER ToGridX
The end across. A wall across has the same GridY and ToGridY; a wall down the
same GridX and ToGridX.

.PARAMETER ToGridY
The end down.

.PARAMETER Face
The side of the board: 上 or 下 for a wall across, 左 or 右 for a wall down.

.PARAMETER Row
The row of the material in the table of 「壁材種」 (from 1). The table lists,
in order, the user-defined boards that are used (marked ※) and then the
standard ones of 「壁材種設定」 > 「標準材種」 whose 「使用する」 is on, without the
braces, 「倍率なし」 and 「高倍率合板張耐力壁」 (in the samples, row 1 is
構造用合板(大壁)2.5倍).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Add-HkzBoardWall {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [Alias('FromX')]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [Alias('FromY')]
        [double]$GridY,
        [Parameter(Mandatory = $true)]
        [Alias('ToX')]
        [double]$ToGridX,
        [Parameter(Mandatory = $true)]
        [Alias('ToY')]
        [double]$ToGridY,
        [Parameter(Mandatory = $true)]
        [ValidateSet('上', '下', '左', '右')]
        [string]$Face,
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 200)]
        [int]$Row,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    $across = $GridY -eq $ToGridY -and $GridX -ne $ToGridX
    $down = $GridX -eq $ToGridX -and $GridY -ne $ToGridY
    if (-not $across -and -not $down) { throw (New-Object System.ArgumentException 'the wall must be across (GridY = ToGridY) or down (GridX = ToGridX), and of some length') }
    if ($across -and @('上', '下') -cnotcontains $Face) { throw (New-Object System.ArgumentException "a wall across takes -Face 上 or 下, not $Face") }
    if ($down -and @('左', '右') -cnotcontains $Face) { throw (New-Object System.ArgumentException "a wall down takes -Face 左 or 右, not $Face") }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "面材の耐力壁を追加する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) $Storey $TimeoutSeconds
        $procId = $main.ProcessId
        $midX = ($GridX + $ToGridX) / 2; $midY = ($GridY + $ToGridY) / 2
        $view = Show-HkzPlanPoint $main $midX $midY $TimeoutSeconds -Ends @($GridX, $GridY, $ToGridX, $ToGridY)
        $from = Get-HkzPlanSpanPoint $view $GridX $GridY
        $to = Get-HkzPlanSpanPoint $view $ToGridX $ToGridY
        $side = Get-HkzPlanPoint $view $midX $midY (Get-HkzFaceShift $view $Face)
        # To see after the input that the drawing changed; the mouse at the side
        # point first, where it rests after the check by the right-click.
        [HomesKZ.Native]::PostMove($view.Hwnd, $side[0], $side[1])
        $base = Get-HkzPlanImage $view
        $w = Open-HkzWallKind $main $TimeoutSeconds
        try {
            foreach ($r in @('部分入力', '耐力壁')) { if (-not (Test-HkzOn $w $r)) { Set-HkzRadio $w $r } }
            $t = $script:WallTable
            $table = @(Find-HkzRetry {
                    $x = @(Get-HkzChild $w.Hwnd | Where-Object { $_.Visible -and $_.Rect[2] -eq $t.Width -and $_.Rect[3] -eq $t.Height })
                    if ($x.Count -ne 1) { throw (New-HkzError "expected 1 table ($($t.Width) x $($t.Height)) in '壁材種', found $($x.Count)") }
                    $x
                })[0]
            # The wheel (WM_MOUSEWHEEL, at a point of the table in screen
            # coordinates) moves it 3 rows a notch; to the top first.
            $cx = $table.Rect[0] + [int]($t.Width / 2); $cy = $table.Rect[1] + [int]($t.Height / 2)
            for ($i = 0; $i -lt 70; $i++) { [HomesKZ.Native]::PostWheel($table.Hwnd, 120, $cx, $cy) }
            $notches = [int][Math]::Max(0, [Math]::Ceiling(($Row - $t.Shown) / $t.RowsPerNotch))
            # The rows each notch moved, from the image before and after it: 3,
            # but at the end of the table the last notch moves 1 or 2 rows and
            # then it stops (Ver.5.20, docs/survey-results.md 36), so the rows
            # are counted, and the row is found from where the table stopped.
            $moved = 0
            for ($i = 0; $i -lt $notches; $i++) {
                $null = [HomesKZ.Native]::Idle($table.Hwnd, 5000)
                $ti = Get-HkzStableImage $table.Hwnd
                [HomesKZ.Native]::PostWheel($table.Hwnd, -120, $cx, $cy)
                $null = [HomesKZ.Native]::Idle($table.Hwnd, 5000)
                $tj = Get-HkzStableImage $table.Hwnd
                if ($null -eq $ti -or $null -eq $tj) { throw (New-HkzError "cannot read the image of the table of 壁材種 ($([HomesKZ.Native]::LastImageError))") }
                $by = -1
                for ($d = $t.RowsPerNotch; $d -ge 1; $d--) {
                    if ([HomesKZ.Native]::ShiftedUp($ti, $tj, [HomesKZ.Native]::ClientWidth($table.Hwnd), $t.Head, $t.Row * $d)) { $by = $d; break }
                }
                if ($by -lt 0 -and [HomesKZ.Native]::ImageDiff($ti, $tj) -eq 0) {
                    # No change: at its end already, unless it was not drawn yet. Read again once.
                    Start-Sleep -Milliseconds 500
                    $null = [HomesKZ.Native]::Idle($table.Hwnd, 5000)
                    $tj = Get-HkzStableImage $table.Hwnd
                    if ($null -eq $tj) { throw (New-HkzError "cannot read the image of the table of 壁材種 ($([HomesKZ.Native]::LastImageError))") }
                    for ($d = $t.RowsPerNotch; $d -ge 1; $d--) {
                        if ([HomesKZ.Native]::ShiftedUp($ti, $tj, [HomesKZ.Native]::ClientWidth($table.Hwnd), $t.Head, $t.Row * $d)) { $by = $d; break }
                    }
                    if ($by -lt 0 -and [HomesKZ.Native]::ImageDiff($ti, $tj) -eq 0) { $by = 0 }
                }
                if ($by -lt 0) { throw (New-HkzError "the table of 壁材種 moved by an unknown number of rows a notch before row $Row") }
                $moved += $by
                if ($by -lt $t.RowsPerNotch) { break }   # its end
            }
            if (-not [HomesKZ.Native]::Idle($table.Hwnd, 5000)) { throw (New-HkzError 'the table of 壁材種 does not answer') }
            Start-Sleep -Milliseconds 300
            $k = $Row - $moved
            if ($k -gt $t.Shown) { throw (New-Object System.ArgumentException "no row $Row in the table of 壁材種 (it ends before)") }
            # A row with nothing drawn in it is past the last one.
            $timg = Get-HkzStableImage $table.Hwnd
            if ($null -eq $timg) { throw (New-HkzError "cannot read the image of the table of 壁材種 ($([HomesKZ.Native]::LastImageError))") }
            if ([HomesKZ.Native]::BandPlain($timg, [HomesKZ.Native]::ClientWidth($table.Hwnd), $t.Head + $t.Row * ($k - 1) + 2, $t.Head + $t.Row * $k - 2)) {
                throw (New-Object System.ArgumentException "no row $Row in the table of 壁材種 (it is empty there)")
            }
            [HomesKZ.Native]::PostClick($table.Hwnd, 60, $t.Head + $t.Row * ($k - 1) + [int]($t.Row / 2))
            $null = [HomesKZ.Native]::Idle($table.Hwnd, 5000)
            Start-Sleep -Milliseconds 300
            # 「面材（耐力壁）」「3点入力（始点，終点，方向）」 once a row is chosen.
            $status = @([HomesKZ.Native]::StatusTexts((Get-HkzMainWindow $procId).Hwnd, 3000))
            if (-not ($status -join ' ').Contains('3点入力')) { throw (New-HkzError "the row $Row of 壁材種 did not start the input of a board (status bar: $($status -join ' | '))") }
            foreach ($p in @($from, $to, $side)) { Send-HkzPlanStep $view $p }
            Complete-HkzEdit $procId
        } finally {
            if ([HomesKZ.Native]::IsWindow($w.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($w.Hwnd)) { try { Close-HkzWindow $w } catch { Write-Verbose "could not close '壁材種': $_" } }
        }
        Start-Sleep -Milliseconds 1000
        # The image before the right-click below (its menu or a selection left by it is not the board).
        $after = Get-HkzPlanImage $view
        # 耐力壁削除 may not be in the menu at once: read it again a few times.
        for ($try = 0; $try -lt 3; $try++) {
            if ($try -gt 0) { Start-Sleep -Milliseconds 1000 }
            $names = try { @(Read-HkzContextMenuAfterEdit $view $side) } catch { throw (New-HkzError "$($_.Exception.Message) (after the board was put: the drawing may have been changed; Undo-HkzEdit undoes it)") }
            if ($names -ccontains '耐力壁削除') { break }
        }
        if ($names -cnotcontains '耐力壁削除') { throw (New-HkzError "no bearing wall on the side $Face of the wall ($GridX, $GridY)-($ToGridX, $ToGridY) after the input. The drawing may have been changed: Undo-HkzEdit undoes it") }
        # A bearing wall already there (such as a brace) also shows 耐力壁削除: the drawing must have changed.
        if ((Compare-HkzPlanImage $base $after) -eq 0) { throw (New-HkzError "the drawing did not change: no board was put on the wall ($GridX, $GridY)-($ToGridX, $ToGridY)") }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; ToGridX = $ToGridX; ToGridY = $ToGridY; Face = $Face; Row = $Row }
    } finally { Exit-HkzLock $lock }
}

# Presses ［移動］ or ［幅変更］ of the openings (the line below ［開口部］ of the
# CAD input panel: ［移動］ left of ［幅変更］; another ［移動］ may be elsewhere).
function Invoke-HkzOpeningButton($Main, [string]$Name) {
    $kids = @(Get-HkzChild $Main.Hwnd)
    $width = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq '幅変更' })
    if ($width.Count -ne 1) { throw (New-HkzError "expected 1 button '幅変更' in '$($Main.Title)', found $($width.Count)") }
    if ($Name -ceq '幅変更') { $null = Invoke-HkzPress $width[0].Hwnd; return }
    $wr = $width[0].Rect
    $m = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -ceq $Name -and $_.Rect[0] -lt $wr[0] -and [Math]::Abs($_.Rect[1] - $wr[1]) -le $wr[3] / 2 })
    if ($m.Count -ne 1) { throw (New-HkzError "expected 1 button '$Name' left of ［幅変更］ in '$($Main.Title)', found $($m.Count)") }
    $null = Invoke-HkzPress $m[0].Hwnd
}

# The two clicks of ［移動］ or ［幅変更］ of an opening: the first picks it (it is
# drawn highlighted: the image of the drawing changes), the second gives the
# new place. Throws an ArgumentException if the first click picks nothing.
function Invoke-HkzOpeningEdit([int]$ProcessId, [int]$Storey, [string]$Button, [double]$X, [double]$Y, [double]$ToX, [double]$ToY, [int]$TimeoutSeconds) {
    $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) $Storey $TimeoutSeconds
    $view = Show-HkzPlanPoint $main (($X + $ToX) / 2) (($Y + $ToY) / 2) $TimeoutSeconds -Ends @($X, $Y, $ToX, $ToY)
    $p1 = Get-HkzPlanSpanPoint $view $X $Y
    $p2 = Get-HkzPlanSpanPoint $view $ToX $ToY
    # The drawing before anything, to compare with after the input has ended
    # (the highlight of a pick, or a mode, is then gone).
    [HomesKZ.Native]::PostMove($view.Hwnd, $p2[0], $p2[1])   # where the mouse rests after
    $base = Get-HkzPlanImage $view
    Invoke-HkzOpeningButton $main $Button
    try {
        # The mouse at the point first: what HomesKZ2 draws for the hover alone
        # is then in the image before the pick too.
        [HomesKZ.Native]::PostMove($view.Hwnd, $p1[0], $p1[1])
        $a = Get-HkzPlanImage $view
        Send-HkzPlanStep $view $p1
        $picked = Compare-HkzPlanImage $a (Get-HkzPlanImage $view)
        Write-Verbose "pixels changed by the pick: $picked"
        if ($picked -eq 0) { throw (New-Object System.ArgumentException "no opening at grid ($X, $Y) of storey $Storey (the click picked nothing)") }
        Send-HkzPlanStep $view $p2
        Complete-HkzEdit $main.ProcessId
    } catch {
        # The input ended as well as it can, the first error kept.
        $err = $_
        try { Exit-HkzCadInput (Get-HkzMainWindow $main.ProcessId) $TimeoutSeconds } catch { Write-Verbose "could not end the input: $_" }
        throw $err
    }
    Exit-HkzCadInput (Get-HkzMainWindow $main.ProcessId) $TimeoutSeconds
    $changed = Compare-HkzPlanImage $base (Get-HkzPlanImage $view)
    Write-Verbose "pixels changed: $changed"
    if ($changed -eq 0) { throw (New-HkzError "the opening at grid ($X, $Y) did not change") }
}

<#
.SYNOPSIS
Moves an opening (開口部, such as a sash) of the CAD input drawing.

.DESCRIPTION
Shows the storey on the CAD input screen, presses ［移動］ (of the openings),
clicks the opening at (GridX, GridY) and then (ToGridX, ToGridY): the opening
moves by the difference of the two points (docs/survey-results.md 24). Closes
the notices that tell what was reset and ends the input. HomesKZ2 refuses a
place on a bearing wall (「耐力壁と重なる位置には移動できません。」): the command
closes the message and throws. The image of the drawing (PrintWindow, in
memory only) tells whether the opening was picked and moved; the new place
cannot be read. Undo-HkzEdit undoes it.

.PARAMETER Storey
The storey: 1 to 3.

.PARAMETER GridX
A point on the opening across, as a grid number (within 6 px of its line at 1/100).

.PARAMETER GridY
The point down.

.PARAMETER ToGridX
Where that point goes, across.

.PARAMETER ToGridY
Where that point goes, down.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Move-HkzOpening {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [Parameter(Mandatory = $true)]
        [double]$ToGridX,
        [Parameter(Mandatory = $true)]
        [double]$ToGridY,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "開口を移動する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        Invoke-HkzOpeningEdit $ProcessId $Storey '移動' $GridX $GridY $ToGridX $ToGridY $TimeoutSeconds
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; ToGridX = $ToGridX; ToGridY = $ToGridY }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Moves one end of an opening (開口部) of the CAD input drawing: changes its width.

.DESCRIPTION
As Move-HkzOpening with ［幅変更］: the first click picks the end of the
opening nearest to it (give a point inside the opening, 6 to 12 px from the
end at 1/100), the second is where that end goes (docs/survey-results.md 24).

.PARAMETER Storey
The storey: 1 to 3.

.PARAMETER GridX
A point inside the opening near the end to move, across, as a grid number.

.PARAMETER GridY
The point down.

.PARAMETER ToGridX
The new place of the end, across.

.PARAMETER ToGridY
The new place of the end, down.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Resize-HkzOpening {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [Parameter(Mandatory = $true)]
        [double]$ToGridX,
        [Parameter(Mandatory = $true)]
        [double]$ToGridY,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "開口の幅を変更する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        Invoke-HkzOpeningEdit $ProcessId $Storey '幅変更' $GridX $GridY $ToGridX $ToGridY $TimeoutSeconds
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; ToGridX = $ToGridX; ToGridY = $ToGridY }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Adds a division point to a dimension line (寸法線) of the CAD input drawing.

.DESCRIPTION
Shows the storey on the CAD input screen, presses ［寸法線］, and in the window
「寸法線」 chooses ［分割点追加（数値入力）］; clicks the end or division point
of the dimension line at the place, and in 「寸法線　位置入力」 chooses
「<Direction>に」 and types -Distance, then OK (docs/survey-results.md 24: 3,640
split into 455 and 3,185). Closes 「寸法線」 (which ends the input). The image of
the drawing (PrintWindow, in memory only) tells whether the line changed.
Undo-HkzEdit undoes it.

Throws an ArgumentException if the click picks no point of a dimension line
(no window 「寸法線　位置入力」 opens).

.PARAMETER Storey
The storey: 1 to 3.

.PARAMETER GridX
The end or division point of the dimension line, across, as a grid number
(the dimension lines are drawn outside the building: read the place on the drawing).

.PARAMETER GridY
The point down.

.PARAMETER Distance
How far from the point the new division point is, mm.

.PARAMETER Direction
Which way from the point: the radio button 「<Direction>に」 of 「寸法線　位置入力」
(上 or 下 on a dimension line down; the names on a line across are not surveyed).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Add-HkzDimensionPoint {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 3)]
        [int]$Storey,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 99999)]
        [int]$Distance,
        [Parameter(Mandatory = $true)]
        [ValidateSet('上', '下', '左', '右')]
        [string]$Direction,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "寸法線に分割点を追加する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzCadScreen (Get-HkzMainWindow $ProcessId) $Storey $TimeoutSeconds
        $procId = $main.ProcessId
        $view = Show-HkzPlanPoint $main $GridX $GridY $TimeoutSeconds
        $point = Get-HkzPlanPoint $view $GridX $GridY
        # The drawing before anything, to compare with after the input has ended
        # (a mode or a hover is then gone); the mouse where it rests after.
        [HomesKZ.Native]::PostMove($view.Hwnd, $point[0], $point[1])
        $base = Get-HkzPlanImage $view
        $b = Find-HkzRetry { Get-HkzButtonLoose $main '寸法線' }
        $null = Invoke-HkzPress $b.Hwnd
        $w = Wait-HkzExactWindow '寸法線' $procId $TimeoutSeconds
        $title = '寸法線　位置入力'
        $find = { @(Get-HkzTopWindow -Title $title -ProcessId $procId | Where-Object { $_.Title -ceq $title })[0] }
        $posDialog = $null
        $changed = -1
        try {
            $radio = Find-HkzRetry { Get-HkzButtonLoose $w '分割点追加（数値入力）' }
            $null = Invoke-HkzPress $radio.Hwnd
            Start-Sleep -Milliseconds 300
            $st = [HomesKZ.Native]::AccState($radio.Hwnd)
            if ($st -ge 0 -and ($st -band 0x10) -eq 0) { throw (New-HkzError "'分割点追加（数値入力）' is not on after it was pressed") }
            Send-HkzPlanClick $view $point
            $deadline = [DateTime]::UtcNow.AddSeconds(5)
            while (-not $posDialog) {
                Start-Sleep -Milliseconds 200
                $posDialog = & $find
                if (-not $posDialog) {
                    # A notice of what was reset (by its text, whatever its title): OK, and wait on.
                    $notices = @(foreach ($n in $script:EditNotices) { Find-HkzWindowWithText $procId $n })
                    if ($notices.Count -gt 0) {
                        # OK on each (Complete-HkzEdit: each window at most 3 times, 2 s apart).
                        Complete-HkzEdit $procId 500
                        $deadline = [DateTime]::UtcNow.AddSeconds(5)   # from the last notice
                        continue
                    }
                }
                $m = @(Get-HkzMessage $procId)
                if (-not $posDialog -and $m.Count -gt 0) { Close-HkzMessage $m[0]; throw (New-HkzError "HomesKZ2 says: $($m[0].Text)") }
                if (-not $posDialog -and [DateTime]::UtcNow -gt $deadline) {
                    if (-not [HomesKZ.Native]::Idle($view.Hwnd, $TimeoutSeconds * 1000)) { throw (New-HkzError 'HomesKZ2 does not answer after the click') }
                    Start-Sleep -Milliseconds 500
                    $posDialog = & $find
                    if (-not $posDialog) { throw (New-Object System.ArgumentException "no end or division point of a dimension line at grid ($GridX, $GridY) of storey $Storey") }
                }
            }
            $dirName = "${Direction}に"
            $null = Find-HkzRetry { if (@(Get-HkzChild $posDialog.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq $dirName }).Count -ne 1) { throw (New-HkzError "no radio button '$dirName' in '$title'") } }
            if (-not (Test-HkzOn $posDialog $dirName)) { Set-HkzRadio $posDialog $dirName }
            $box = @(Get-HkzChild $posDialog.Hwnd | Where-Object { $_.Visible -and $_.Class -like '*EDIT*' })
            if ($box.Count -ne 1) { throw (New-HkzError "expected 1 edit box in '$title', found $($box.Count)") }
            Set-HkzEditText $box[0].Hwnd ([string]$Distance) '寸法線の位置（mm）'
            Close-HkzInputDialog $posDialog $script:EditNotices $TimeoutSeconds
            Complete-HkzEdit $procId
            $changed = 0
        } finally {
            if (-not $posDialog) { Start-Sleep -Milliseconds 300; $posDialog = & $find }
            if ($posDialog -and [HomesKZ.Native]::IsWindowVisible($posDialog.Hwnd)) { Stop-HkzInputDialog $posDialog }
            if ([HomesKZ.Native]::IsWindow($w.Hwnd) -and [HomesKZ.Native]::IsWindowVisible($w.Hwnd)) { try { Close-HkzWindow $w } catch { Write-Verbose "could not close '寸法線': $_" } }
        }
        # After 「寸法線」 is closed (the input ended).
        $changed = Compare-HkzPlanImage $base (Get-HkzPlanImage $view)
        Write-Verbose "pixels changed: $changed"
        if ($changed -eq 0) { throw (New-HkzError "the dimension line at grid ($GridX, $GridY) did not change after OK") }
        [pscustomobject]@{ Storey = $Storey; GridX = $GridX; GridY = $GridY; Distance = $Distance; Direction = $Direction }
    } finally { Exit-HkzLock $lock }
}

# ---------------------------------------------------------------- beams of the 伏図 (#26)

# The framing plans (伏図) whose buttons were surveyed (Ver.5.20, 2 storeys;
# docs/survey-results.md 20). ［基礎］ is left out: choosing it resets the
# results of 許容応力度計算.
$script:FramingPlans = @('2階小屋', '2階床', '1階床')

# Shows the framing plan $Plan (伏図 梁せい算定, then its button) and returns the
# main window. The plan shown is read from the first text of the status bar
# (「【2階床伏図】」). The note shown when the 伏図 are first opened (a window
# titled 「ホームズ君構造EX」) is closed with OK.
function Enter-HkzFramingPlan($Main, [string]$Plan, [int]$TimeoutSeconds) {
    $procId = $Main.ProcessId
    # A 3-storey building has no 伏図 梁せい算定 (「3階建て建物では、[許容応力度計算]
    # オプションの計算書を…」): its plans are those of 許容応力度計算, which have the same
    # ［梁せい計算］ and ［横架材　編集］ (docs/survey-results.md 44).
    $stress = $Plan -in @('3階小屋', '3階床')
    if (-not $stress) {
        try { $Main = Enter-HkzCalcScreen $Main $TimeoutSeconds $script:BeamScreen }
        catch {
            if (-not (Test-HkzTextHas $_.Exception.Message $script:ThreeStoreyNotice)) { throw }
            if ($Plan -ne '2階床') { throw (New-Object System.ArgumentException "the plans of a 3-storey building are 3階小屋, 3階床 (with the roof of the 2nd storey) and 2階床, not $Plan") }
            $stress = $true
            $Main = Get-HkzMainWindow $procId
        }
    }
    if ($stress) { $Main = Enter-HkzCalcScreen $Main $TimeoutSeconds $script:InputScreens["${Plan}伏図"] }
    # The texts of the status bar (an empty pane is not listed).
    $status = { @([HomesKZ.Native]::StatusTexts((Get-HkzMainWindow $procId).Hwnd, 3000)) }
    $pressed = @{}   # note window -> when OK was pressed (one closing slowly is not pressed again for 2 s)
    # Waits up to $Seconds for 「【$P伏図】」, closing the notes (「ホームズ君構造EX」)
    # meanwhile; with -Idle, once the main window answers and no note has been
    # open for 2 s, gives up early. Returns whether it was shown.
    $wait = {
        param([string]$P, [int]$Seconds, [switch]$Idle, [string]$Or = '')
        $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
        # -Idle gives up no sooner than 5 s after the press.
        $quiet = [DateTime]::UtcNow.AddSeconds(3)
        while ($true) {
            Start-Sleep -Milliseconds 500
            foreach ($n in @(Get-HkzTopWindow -ProcessId $procId | Where-Object { $_.Title -ceq 'ホームズ君構造EX' })) {
                $quiet = [DateTime]::UtcNow
                if ($pressed.ContainsKey($n.Hwnd) -and ([DateTime]::UtcNow - $pressed[$n.Hwnd]).TotalSeconds -lt 2) { continue }
                $pressed[$n.Hwnd] = [DateTime]::UtcNow
                try { $null = Invoke-HkzButton $n 'OK'; Write-Verbose 'closed a note (ホームズ君構造EX)' } catch { Write-Verbose "could not press OK: $_" }
            }
            $msg = @(Get-HkzMessage $procId)
            if ($msg.Count -gt 0) { Close-HkzMessage $msg[0]; throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)") }
            $now = & $status
            if ($now -ccontains "【$($P)伏図】") { return $true }
            if ($Or -and $now -ccontains "【$($Or)伏図】") { return $true }
            if ([DateTime]::UtcNow -gt $deadline) { return $false }
            if ($Idle -and ([DateTime]::UtcNow - $quiet).TotalSeconds -ge 2 -and [HomesKZ.Native]::Idle((Get-HkzMainWindow $procId).Hwnd, 1000)) {
                if ((& $status) -ccontains "【$($P)伏図】") { return $true }
                return $false
            }
        }
    }
    $press = {
        param([string]$P)
        $b = Find-HkzRetry { Get-HkzButtonLoose (Get-HkzMainWindow $procId) $P }
        $null = Invoke-HkzPress $b.Hwnd
    }
    if (-not $stress -and (& $status) -cnotcontains "【$($Plan)伏図】") {
        & $press $Plan
        # After an input of the plan is left (WM_CLOSE), its name goes from the
        # status bar and pressing its button again does not bring it back;
        # another plan and back does (docs/survey-results.md 21). Another plan is
        # pressed only once HomesKZ2 has finished with this press (it answers,
        # no note for 2 s) and the name is still missing.
        if (-not (& $wait $Plan $TimeoutSeconds -Idle)) {
            $main = Get-HkzMainWindow $procId
            $done = $false
            foreach ($o in @($script:FramingPlans | Where-Object { $_ -cne $Plan })) {
                try { $null = Get-HkzButtonLoose $main $o } catch { continue }   # not in this project
                & $press $o
                # The first press may still bring the plan: taken then. A plan
                # that the data has not (平屋: 「平屋では2階小屋伏図は入力できません。」,
                # docs/survey-results.md 38): the next one.
                $shown = try { & $wait $o $TimeoutSeconds -Or $Plan } catch { if ($_.Exception.Message.Contains('平屋では') -and $_.Exception.Message.Contains('入力できません')) { Write-Verbose "skipped $($o): $($_.Exception.Message)"; continue }; throw }
                if (-not $shown) { throw (New-HkzError "the plan 【$($o)伏図】 was not shown within $TimeoutSeconds s (the status bar shows '$((& $status) -join ' ')')") }
                # The press of $o may be handled after the plan showed: wait until
                # HomesKZ2 has handled it, then look again.
                Start-Sleep -Milliseconds 2000
                $null = [HomesKZ.Native]::Idle((Get-HkzMainWindow $procId).Hwnd, $TimeoutSeconds * 1000)
                $done = (& $status) -ccontains "【$($Plan)伏図】"
                if (-not $done) {
                    & $press $Plan
                    $done = & $wait $Plan $TimeoutSeconds
                }
                break
            }
            if (-not $done) { throw (New-HkzError "the plan 【$($Plan)伏図】 was not shown within $TimeoutSeconds s (the status bar shows '$((& $status) -join ' ')')") }
        }
    }
    $Main = Get-HkzMainWindow $procId
    # The part of the right panel: that of the beams (2階床/1階小屋梁伏図,
    # 2階小屋梁伏図), not that of the purlins (…母屋伏図), whose beams 梁せい計算
    # does not read and whose ［横架材　編集］ has no ［配置高］ (docs/survey-results.md
    # 21). ［1階床］ has no such radio buttons. Radio buttons only (MSAA role 45):
    # not a heading such as 「1階床伏図」.
    # The panel can be made a moment after the status bar changes: waited for
    # (Find-HkzRetry) on the plans that have parts (not ［1階床］).
    $findParts = { @(Get-HkzChild (Get-HkzMainWindow $procId).Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -and $_.Text.EndsWith('伏図', [StringComparison]::Ordinal) -and $_.Text -cnotlike '*母屋*' -and [HomesKZ.Native]::AccRole($_.Hwnd) -eq 45 }) }
    # @(): one part must stay an array (Set-StrictMode).
    $parts = @(if ($Plan -ceq '1階床') { & $findParts } else {
            Find-HkzRetry { $p = @(& $findParts); if ($p.Count -eq 0) { throw (New-HkzError "no part of the beams (…伏図, not 母屋) in the right panel of 【$($Plan)伏図】") }; $p }
        })
    if ($parts.Count -gt 1) { throw (New-HkzError "expected 1 part of the beams (…伏図) in the right panel, found $($parts.Count)") }
    if ($parts.Count -eq 1) {
        $st = [HomesKZ.Native]::AccState($parts[0].Hwnd)
        if ($st -lt 0 -or ($st -band 0x10) -eq 0) {
            $null = Invoke-HkzPress $parts[0].Hwnd
            $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
            while ($true) {
                Start-Sleep -Milliseconds 300
                foreach ($n in @(Get-HkzTopWindow -ProcessId $procId | Where-Object { $_.Title -ceq 'ホームズ君構造EX' })) {
                    if ($pressed.ContainsKey($n.Hwnd) -and ([DateTime]::UtcNow - $pressed[$n.Hwnd]).TotalSeconds -lt 2) { continue }
                    $pressed[$n.Hwnd] = [DateTime]::UtcNow
                    try { $null = Invoke-HkzButton $n 'OK' } catch { Write-Verbose "could not press OK: $_" }
                }
                $msg = @(Get-HkzMessage $procId)
                if ($msg.Count -gt 0) { Close-HkzMessage $msg[0]; throw (New-HkzError "HomesKZ2 says: $($msg[0].Text)") }
                $st = [HomesKZ.Native]::AccState($parts[0].Hwnd)
                if ($st -ge 0 -and ($st -band 0x10) -ne 0) { break }
                if ([DateTime]::UtcNow -gt $deadline) { throw (New-HkzError "'$($parts[0].Text)' is not on within $TimeoutSeconds s after it was pressed (MSAA state $st)") }
            }
        }
    }
    return $Main
}

# Left-clicks the drawing $View at $Point (an input mode of HomesKZ2 waits for
# it), when its thread answers and no message or reset notice is open (a click
# sent while one is open is lost). $script:PlanClicked tells a caller that
# catches its error whether the click was sent.
$script:PlanClicked = $false
function Send-HkzPlanClick($View, [int[]]$Point) {
    $script:PlanClicked = $false
    if (-not [HomesKZ.Native]::Idle($View.Hwnd, 5000)) { throw (New-HkzError 'the drawing does not answer (HomesKZ2 is busy)') }
    $m = @(Get-HkzMessage $View.ProcessId)
    $m += @($script:EditNotices | ForEach-Object { Find-HkzWindowWithText $View.ProcessId $_ } | ForEach-Object { [pscustomobject]@{ Text = (Get-HkzWindowText $_) } })
    if ($m.Count -gt 0) { throw (New-HkzError "cannot click the drawing while HomesKZ2 shows: $($m[0].Text)") }
    $script:PlanClicked = $true
    [HomesKZ.Native]::PostClick($View.Hwnd, $Point[0], $Point[1])
    if (-not [HomesKZ.Native]::Idle($View.Hwnd, 5000)) { throw (New-HkzError 'the drawing does not answer after the click') }
}

# The value of the heading $Head of $Window (「樹種名」 and the like of
# 「樹種・断面寸法（個別）」): the heading is a label whose text is $Head, with
# 「：」 or 「:」 after it or not; a value after the colon in the same label is
# taken, else the nearest window with text (a label, a panel or a read-only
# box) on the same line, starting right of the heading's left (the heading's
# box can reach under it, but not past its middle), at least 100 pixels
# wide. '' if there is none or it is one of $Headings
# (an empty value is not listed, so the next heading would be taken).
function Read-HkzLabelRightOf($Window, [string]$Head, [string[]]$Headings = @()) {
    $combos = @(Get-HkzChild $Window.Hwnd | Where-Object { $_.Class -like '*COMBOBOX*' } | ForEach-Object Hwnd)
    # Labels, panels with no children (not a frame such as 「Frame1」, whose
    # text is its name) and read-only boxes (ES_READONLY).
    $kids = @(Get-HkzChild $Window.Hwnd | Where-Object {
            $_.Visible -and $_.Text -and $combos -notcontains $_.Parent -and (
                $_.Class -like '*STATIC*' -or ($_.Class -like 'WindowsForms10.Window.*' -and @([HomesKZ.Native]::Children($_.Hwnd)).Count -eq 0) -or
                (($_.Class -ceq 'Edit' -or $_.Class -like '*.EDIT.*') -and ([HomesKZ.Native]::Style($_.Hwnd) -band 0x0800) -ne 0))
        })
    $h = @($kids | Where-Object { (Test-HkzLabel $_) -and $_.Text.Trim() -match "^$([regex]::Escape($Head))\s*(?:[:：]|$)" })
    # Exactly the heading first; a heading with more after it (「備考欄」) only if none is.
    if ($h.Count -eq 0) { $h = @($kids | Where-Object { (Test-HkzLabel $_) -and $_.Text.Trim().StartsWith($Head, [StringComparison]::Ordinal) }) }
    if ($h.Count -ne 1) { throw (New-HkzError "expected 1 heading '$Head' in '$($Window.Title)', found $($h.Count)") }
    $hr = $h[0].Rect
    $rest = ($h[0].Text.Trim() -replace "^$([regex]::Escape($Head))\s*[:：]?\s*", '')
    if ($rest) { return $rest }
    $r = @($kids | Where-Object {
            # The value boxes are 230 x 18 at x 60 (Ver.5.20, docs/survey-results.md
            # 20): at least 100 wide, which no heading on its line is; their top
            # on the heading's line (a box of several lines can be taller).
            $_.Hwnd -ne $h[0].Hwnd -and $_.Rect[0] -ge $hr[0] + $hr[2] / 2 -and $_.Rect[2] -ge 100 -and
            [Math]::Abs($_.Rect[1] - $hr[1]) -le [Math]::Max(4, $hr[3] / 2)
        } | Sort-Object { $_.Rect[0] })
    if ($r.Count -eq 0) { return '' }
    $v = $r[0].Text.Trim()
    if ($v -match '[:：]$' -or @($Headings | Where-Object { $v -match "^$([regex]::Escape($_))\s*(?:[:：]|$)" }).Count -gt 0) { return '' }
    return $v
}

# The combo box right of the label $Head of $Window on its line, whatever its
# parent (梁幅 of 「樹種・断面寸法（個別）」 can be in a panel 「Frame1」 of its
# own, Ver.5.20): the nearest one that starts right of the label's left edge
# and within 120 px of its right edge (W and D of 「柱 断面寸法・樹種」 start
# inside their label's rectangle, Ver.5.20).
function Get-HkzComboRightOf($Window, [string]$Head) {
    $kids = @(Get-HkzChild $Window.Hwnd)
    $l = @($kids | Where-Object { (Test-HkzLabel $_) -and $_.Text.Trim() -ceq $Head })
    if ($l.Count -ne 1) { throw (New-HkzError "expected 1 label '$Head' in '$($Window.Title)', found $($l.Count)") }
    $lr = $l[0].Rect
    $c = @($kids | Where-Object {
            $_.Visible -and $_.Class -like '*COMBOBOX*' -and $_.Rect[0] -gt $lr[0] -and $_.Rect[0] -le $lr[0] + $lr[2] + 120 -and
            [Math]::Abs(($_.Rect[1] + $_.Rect[3] / 2) - ($lr[1] + $lr[3] / 2)) -le [Math]::Max($lr[3], $_.Rect[3]) / 2
        } | Sort-Object { $_.Rect[0] })
    if ($c.Count -eq 0) { throw (New-HkzError "no combo box right of '$Head' (within 120 px) in '$($Window.Title)'") }
    return $c[0].Hwnd
}

# The text a combo box shows.
function Read-HkzComboText([IntPtr]$Hwnd) {
    $t = [HomesKZ.Native]::Text($Hwnd)
    if ($t) { return $t.Trim() }
    $items = @([HomesKZ.Native]::ComboItems($Hwnd))
    $cur = [HomesKZ.Native]::ComboCur($Hwnd)
    if ($cur -ge 0 -and $cur -lt $items.Count) { return $items[$cur] }
    return ''
}

# A whole number, or $null (「未計算」, empty).
function ConvertTo-HkzNumber([string]$Text) {
    if ($Text -match '^\s*(\d+)\s*$') { return [int]$Matches[1] }
    return $null
}

# Reads the beam at $Point of the plan shown ($Main, drawing $View) with
# 「樹種・断面寸法（個別）」 of 梁せい計算 (docs/survey-results.md 20), changing
# nothing: ［梁せい計算］, ［樹種・断面寸法（個別）］, OK to its note, a click on the
# beam, the window read, ［キャンセル］, and the window 「梁せい計算」 closed (which
# ends the input). Returns $null if the click opens no window (no beam there).
function Read-HkzBeamAt($Main, $View, [int[]]$Point, [int]$TimeoutSeconds) {
    $procId = $Main.ProcessId
    $null = Invoke-HkzButton $Main '梁せい計算'
    $calc = Wait-HkzExactWindow '梁せい計算' $procId $TimeoutSeconds
    $dialog = $null
    $findDialog = $null
    $none = $false   # returning $null (no beam): a window that opens late makes it an error
    try {
        $b = Find-HkzRetry { Get-HkzButtonLoose $calc '樹種・断面寸法（個別）' }
        $null = Invoke-HkzPress $b.Hwnd
        # The note 「クリックした部材(梁、桁)の…を設定します。」: OK, and wait until it is gone.
        $note = 'クリックした部材'
        $deadline = [DateTime]::UtcNow.AddSeconds(10)
        $seen = $false
        $pressedAt = [DateTime]::MinValue   # not pressed again for 2 s while it closes
        while ([DateTime]::UtcNow -lt $deadline) {
            $n = @(Find-HkzWindowWithText $procId $note)
            if ($n.Count -eq 0) { if ($seen) { break } }
            else {
                $seen = $true
                if (([DateTime]::UtcNow - $pressedAt).TotalSeconds -ge 2) {
                    $pressedAt = [DateTime]::UtcNow
                    try { $null = Invoke-HkzButton $n[0] 'OK' } catch { Write-Verbose "could not press OK: $_" }
                }
            }
            Start-Sleep -Milliseconds 300
        }
        if (-not $seen) { throw (New-HkzError "no note '$note…' within 10 s after ［樹種・断面寸法（個別）］") }
        if (@(Find-HkzWindowWithText $procId $note).Count -gt 0) { throw (New-HkzError "the note '$note…' did not close") }
        $title = '樹種・断面寸法（個別）'
        # One left open (by a run that failed) would be taken for this beam's.
        $old = @(Get-HkzTopWindow -Title $title -ProcessId $procId | Where-Object { $_.Title -ceq $title })
        if ($old.Count -gt 0) { throw (New-HkzError "'$title' is already open: close it first") }
        $findDialog = { @(Get-HkzTopWindow -Title $title -ProcessId $procId | Where-Object { $_.Title -ceq $title })[0] }
        Send-HkzPlanClick $View $Point
        # No window within 5 s while HomesKZ2 answers: no beam there. A busy
        # HomesKZ2 is waited for (up to $TimeoutSeconds), then looked at again.
        $deadline = [DateTime]::UtcNow.AddSeconds(5)
        while (-not $dialog) {
            Start-Sleep -Milliseconds 200
            $dialog = & $findDialog
            $m = @(Get-HkzMessage $procId)
            if (-not $dialog -and $m.Count -gt 0) { Close-HkzMessage $m[0]; throw (New-HkzError "HomesKZ2 says: $($m[0].Text)") }
            if (-not $dialog -and [DateTime]::UtcNow -gt $deadline) {
                if (-not [HomesKZ.Native]::Idle($View.Hwnd, $TimeoutSeconds * 1000)) { throw (New-HkzError "HomesKZ2 does not answer after the click on the beam (within $TimeoutSeconds s)") }
                Start-Sleep -Milliseconds 500
                $dialog = & $findDialog
                if (-not $dialog) { $none = $true; return $null }
            }
        }
        $heads = @('樹種名', '材料', '等級', '備考', '部位', '梁幅', '梁せい')
        $read = Find-HkzRetry {
            $kids = @(Get-HkzChild $dialog.Hwnd)
            $auto = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq '自動算定値を使用' })
            $edit = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text -ceq '編集値を使用' })
            if ($auto.Count -ne 1 -or $edit.Count -ne 1) { throw (New-HkzError "expected the radio buttons 自動算定値を使用 and 編集値を使用 in '$title'") }
            $part = Get-HkzComboRightOf $dialog '部位'
            $width = Get-HkzComboRightOf $dialog '梁幅'
            # The value 自動算定値: the label between the two radio buttons, right
            # of the left of the first. The value 編集値: the combo box below 編集値を使用.
            $a = $auto[0].Rect; $e = $edit[0].Rect
            $autoLabel = @($kids | Where-Object { (Test-HkzLabel $_) -and $_.Rect[1] -ge $a[1] + $a[3] / 2 -and $_.Rect[1] -lt $e[1] -and $_.Rect[0] -ge $a[0] -and $_.Rect[0] -le $a[0] + 60 } | Sort-Object { $_.Rect[1] })
            # (Ver.5.20: a number such as 「180」, or 「未計算」.)
            if ($autoLabel.Count -gt 0 -and $autoLabel[0].Text.Trim() -notmatch '^(\d+|未計算)$') { throw (New-HkzError "the value of 自動算定値 reads '$($autoLabel[0].Text.Trim())', not a number or 未計算") }
            $editBox = [HomesKZ.Native]::FieldNear($edit[0].Hwnd, $true)
            if ($editBox -eq [IntPtr]::Zero) { throw (New-HkzError "no combo box below 編集値を使用 in '$title'") }
            [pscustomobject]@{
                Part        = Read-HkzComboText $part
                Width       = ConvertTo-HkzNumber (Read-HkzComboText $width)
                AutoText    = if ($autoLabel.Count -gt 0) { $autoLabel[0].Text.Trim() } else { '' }
                EditDepth   = ConvertTo-HkzNumber (Read-HkzComboText $editBox)
                UsesEdit    = Test-HkzOn $dialog '編集値を使用'
                Species     = Read-HkzLabelRightOf $dialog '樹種名' $heads
                Material    = Read-HkzLabelRightOf $dialog '材料' $heads
                Grade       = Read-HkzLabelRightOf $dialog '等級' $heads
                Note        = Read-HkzLabelRightOf $dialog '備考' $heads
            }
        }
        return $read
    } finally {
        # One that opened late (after the wait, or while throwing) must not stay either.
        $late = $false
        if (-not $dialog -and $findDialog) { Start-Sleep -Milliseconds 500; $dialog = & $findDialog; $late = [bool]$dialog }
        if ($dialog -and [HomesKZ.Native]::IsWindowVisible($dialog.Hwnd)) {
            Stop-HkzInputDialog $dialog
            if ([HomesKZ.Native]::IsWindowVisible($dialog.Hwnd)) { try { Close-HkzWindow $dialog } catch { Write-Verbose "could not close '$($dialog.Title)': $_" } }
        }
        if ([HomesKZ.Native]::IsWindow($calc.Hwnd)) { try { Close-HkzWindow $calc } catch { Write-Verbose "could not close '梁せい計算': $_" } }
        # Not "no beam" after all: the window came too late to be read.
        if ($none -and $late) { throw (New-HkzError "'$title' opened too late to be read (HomesKZ2 is slow): try again") }
    }
}

<#
.SYNOPSIS
Reads a beam (梁) of a framing plan (伏図): its part, width, depth and wood.

.DESCRIPTION
Shows the framing plan (伏図 梁せい算定), scrolls the drawing to the place if
needed, and with ［梁せい計算］ > ［樹種・断面寸法（個別）］ clicks the beam there,
reads the window 「樹種・断面寸法（個別）」 and cancels it (nothing is changed),
then closes the window 「梁せい計算」.

Returns Plan, GridX, GridY, Part (部位: 床小梁, 床大梁, 小屋梁, 軒桁, 胴差, 甲乙梁),
Width (梁幅, mm), AutoDepth (自動算定値, mm; $null before 梁せい計算), EditDepth
(編集値, mm), Depth (the one used, by the radio button on), DepthSource
(自動算定値 or 編集値), Species (樹種名), Material (材料), Grade (等級), Note (備考).

The height of the top (天端, 配置高) is not shown in that window and cannot
be read (docs/survey-results.md 20).

Throws an ArgumentException if there is no beam at the place.

.PARAMETER Plan
The framing plan: 2階小屋, 2階床 or 1階床 (a 2-storey building); 3階小屋, 3階床
(with the roof of the 2nd storey) or 2階床 (a 3-storey building, on the plans of
許容応力度計算, as it has no 伏図 梁せい算定).

.PARAMETER GridX
The place across, as a grid number (Get-HkzGridLine): a point on the beam away
from its ends and from other beams (within 7 px at 1/100).

.PARAMETER GridY
The place down, as a grid number.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Get-HkzBeam {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('3階小屋', '3階床', '2階小屋', '2階床', '1階床')]
        [string]$Plan,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzFramingPlan (Get-HkzMainWindow $ProcessId) $Plan $TimeoutSeconds
        $view = Show-HkzPlanPoint $main $GridX $GridY $TimeoutSeconds
        $point = Get-HkzPlanPoint $view $GridX $GridY
        $b = Read-HkzBeamAt $main $view $point $TimeoutSeconds
        if (-not $b) { throw (New-Object System.ArgumentException "no beam at grid ($GridX, $GridY) of the plan $Plan") }
        $auto = ConvertTo-HkzNumber $b.AutoText
        [pscustomobject]@{
            Plan        = $Plan
            GridX       = $GridX
            GridY       = $GridY
            Part        = $b.Part
            Width       = $b.Width
            AutoDepth   = $auto
            EditDepth   = $b.EditDepth
            Depth       = if ($b.UsesEdit) { $b.EditDepth } else { $auto }
            DepthSource = if ($b.UsesEdit) { '編集値' } else { '自動算定値' }
            Species     = $b.Species
            Material    = $b.Material
            Grade       = $b.Grade
            Note        = $b.Note
        }
    } finally { Exit-HkzLock $lock }
}

# The button ［横架材　編集］ of the part of the right panel chosen: the one below the
# radio button 「…伏図」 that is on (MSAA), nearest to it (Enter-HkzFramingPlan chose
# the part of the beams; ［1階床］ has no parts and one ［横架材　編集］).
function Get-HkzBeamEditButton($Main) {
    $kids = @(Get-HkzChild $Main.Hwnd)
    $radios = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Text -and $_.Text.EndsWith('伏図', [StringComparison]::Ordinal) -and [HomesKZ.Native]::AccRole($_.Hwnd) -eq 45 })
    $parts = @($radios | Where-Object { $(($st = [HomesKZ.Native]::AccState($_.Hwnd)) -ge 0 -and ($st -band 0x10) -ne 0) })
    $all = @($kids | Where-Object { (Test-HkzButton $_) -and $_.Enabled -and $_.Text -and ($_.Text -replace '\s', '') -ceq '横架材編集' } | Sort-Object { $_.Rect[1] })
    if ($radios.Count -eq 0 -and $all.Count -eq 1) { return $all[0] }
    if ($parts.Count -ne 1 -or $parts[0].Text -clike '*母屋*') { throw (New-HkzError "expected the part of the beams chosen in the right panel, found: $(@($parts | ForEach-Object Text) -join ', ')") }
    $pr = $parts[0].Rect
    $edits = @($all | Where-Object { $_.Rect[1] -gt $pr[1] })
    if ($edits.Count -eq 0) { throw (New-HkzError "no ［横架材　編集］ below '$($parts[0].Text)'") }
    return $edits[0]
}

<#
.SYNOPSIS
Moves the top of a beam (梁) of a framing plan (伏図) up or down from its base height (配置高).

.DESCRIPTION
Shows the framing plan, scrolls the drawing to the place if needed, and checks
that a beam is there (as Get-HkzBeam). Then presses ［横架材　編集］ of the part of
the right panel chosen (1階母屋伏図 or 2階床/1階小屋梁伏図), chooses ［配置高］ in
the window 「横架材　編集」 (it opens with ［勝ち負け］, which a click would
change), 「上に」 or 「下に」 and the mm, clicks the beam, closes the reset
notices (梁せい計算 and the like) with OK, and closes the window (WM_CLOSE),
which ends the input.

HomesKZ2 shows the height only as a picture ((-100) over the beam): the
result cannot be read back. Undo-HkzEdit undoes it.

Throws an ArgumentException if there is no beam at the place.

.PARAMETER Plan
The framing plan: 2階小屋, 2階床 or 1階床 (a 2-storey building); 3階小屋, 3階床
(with the roof of the 2nd storey) or 2階床 (a 3-storey building, on the plans of
許容応力度計算, as it has no 伏図 梁せい算定).

.PARAMETER GridX
The place across, as a grid number (Get-HkzGridLine): a point on the beam away
from its ends and from other beams.

.PARAMETER GridY
The place down, as a grid number.

.PARAMETER Offset
mm from the base height: negative is down (「下に」), positive up (「上に」),
0 back to the base height.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Set-HkzBeamLevel {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('3階小屋', '3階床', '2階小屋', '2階床', '1階床')]
        [string]$Plan,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [Parameter(Mandatory = $true)]
        [ValidateRange(-9999, 9999)]
        [int]$Offset,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "梁の天端の高さを変更する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzFramingPlan (Get-HkzMainWindow $ProcessId) $Plan $TimeoutSeconds
        $procId = $main.ProcessId
        $view = Show-HkzPlanPoint $main $GridX $GridY $TimeoutSeconds
        $point = Get-HkzPlanPoint $view $GridX $GridY
        $b = Read-HkzBeamAt $main $view $point $TimeoutSeconds
        if (-not $b) { throw (New-Object System.ArgumentException "no beam at grid ($GridX, $GridY) of the plan $Plan") }
        $edit = Get-HkzBeamEditButton $main
        $null = Invoke-HkzPress $edit.Hwnd
        $title = '横架材　編集'
        $dialog = Wait-HkzExactWindow $title $procId $TimeoutSeconds
        try {
            Find-HkzRetry { Set-HkzRadio $dialog '配置高' }
            # The group 「配置高さ」 is shown after ［配置高］ (the window grows).
            $dir = if ($Offset -gt 0) { '上に' } else { '下に' }
            Find-HkzRetry { Set-HkzRadio $dialog $dir }
            $box = Find-HkzRetry {
                $e = @(Get-HkzChild $dialog.Hwnd | Where-Object { $_.Visible -and ($_.Class -ceq 'Edit' -or $_.Class -like '*.EDIT.*') })
                if ($e.Count -ne 1) { throw (New-HkzError "expected 1 edit box (mm) in '$title', found $($e.Count)") }
                $e[0].Hwnd
            }
            Set-HkzEditText $box ([string][Math]::Abs($Offset)) '配置高さ (mm)'
            # The drawing must still show the place as when the beam was read.
            $now = Get-HkzPlanView (Get-HkzMainWindow $procId)
            if ($now.Left -ne $view.Left -or $now.Top -ne $view.Top -or $now.Scale -ne $view.Scale) { throw (New-HkzError 'the drawing moved after the beam was read (nothing changed): try again') }
            Send-HkzPlanClick $view $point
            Complete-HkzEdit $procId 2000
        } finally {
            if ([HomesKZ.Native]::IsWindow($dialog.Hwnd)) { try { Close-HkzWindow $dialog } catch { Write-Verbose "could not close '$title': $_" } }
        }
        Complete-HkzEdit $procId 500
        [pscustomobject]@{ Plan = $Plan; GridX = $GridX; GridY = $GridY; Part = $b.Part; Offset = $Offset }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Changes once which beam goes through at a joint (勝ち負け) of a framing plan (伏図).

.DESCRIPTION
Shows the framing plan, scrolls the drawing to the place if needed, presses
［横架材　編集］, chooses ［勝ち負け］ in its window, clicks the place once, closes the
reset notices with OK, and closes the window, which ends the input.

A click does one step, by where it is (Ver.5.20, docs/survey-results.md 52):

- At the crossing of beams, the ends that meet there change together, one step
  of a cycle for each run. A corner on a column: none goes through (両方負け),
  the beam across, the beam down. A corner without a column (the end of a
  cantilever): the beam across, the beam down. A T: the beam that passes, none (it is
  split in two), the branch. A cross: the beam down, none, the beam across.
- On a beam away from the crossing, near one end (0.25 to 1 grid from it): that
  end only, 勝ち to 負け or back.

HomesKZ2 shows the state only in the drawing: it is not returned. Export-HkzIfc
(after 梁せい計算) and Get-HkzIfcBeam tell it: an end that goes through reaches
beyond the crossing by half the width of the other beam, one that does not
stops short of it by as much. Undo-HkzEdit undoes one run, until another plan
is shown. The results of 梁せい計算 and 許容応力度計算 are reset.

Do not let an end of a 甲乙梁 go through: 許容応力度計算 then has input errors (such
as 「端部が勝ちとなっている甲乙梁が存在します。」).

Throws an ArgumentException if the drawing did not change (no beam there, or the
middle of a long beam).

.PARAMETER Plan
The framing plan: 2階小屋 or 2階床 (1 or 2 storeys); 3階小屋, 3階床 or 2階床 (3 storeys).
Seen working on Ver.5.20: 2階床 of 2 storeys and all three of 3 storeys; the others are
not verified (docs/roadmap.md).

.PARAMETER GridX
The place across, as a grid number (Get-HkzGridLine): the crossing of the
beams, or a point on the beam near the end to change.

.PARAMETER GridY
The place down, as a grid number.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Switch-HkzBeamJoint {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('3階小屋', '3階床', '2階小屋', '2階床')]
        [string]$Plan,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    $script:PlanClicked = $false
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "梁の勝ち負けを切り替える$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzFramingPlan (Get-HkzMainWindow $ProcessId) $Plan $TimeoutSeconds
        $procId = $main.ProcessId
        Assert-HkzModule $main
        $view = Show-HkzPlanPoint $main $GridX $GridY $TimeoutSeconds
        $point = Get-HkzPlanPoint $view $GridX $GridY
        $title = '横架材　編集'
        Assert-HkzNotOpen $procId $title
        $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzBeamEditButton (Get-HkzMainWindow $procId) }).Hwnd
        $dialog = Wait-HkzExactWindow $title $procId $TimeoutSeconds
        try {
            Find-HkzRetry { Set-HkzRadio $dialog '勝ち負け' }
            $null = Find-HkzRetry {
                $status = @([HomesKZ.Native]::StatusTexts((Get-HkzMainWindow $procId).Hwnd, 3000)) -join ' '
                if (-not $status.Contains('勝ち負け変更')) { throw (New-HkzError "［勝ち負け］ did not start (status bar: $status)") }
            }
            $now = Get-HkzPlanView (Get-HkzMainWindow $procId)
            if ($now.Left -ne $view.Left -or $now.Top -ne $view.Top -or $now.Scale -ne $view.Scale) { throw (New-HkzError 'the drawing moved before the click (nothing changed): try again') }
            # Both images with the pointer at the place: the beam under it is highlighted.
            [HomesKZ.Native]::PostMove($view.Hwnd, $point[0], $point[1])
            $before = Get-HkzPlanImage $view
            Send-HkzPlanStep $view $point
            [HomesKZ.Native]::PostMove($view.Hwnd, $point[0], $point[1])
            $changed = Compare-HkzPlanImage $before (Get-HkzPlanImage $view)
        } finally {
            if ([HomesKZ.Native]::IsWindow($dialog.Hwnd)) { try { Close-HkzWindow $dialog } catch { Write-Warning "could not close '$title': a click on the drawing may change another joint: $($_.Exception.Message)" } }
        }
        Complete-HkzEdit $procId 500
        Write-Verbose "pixels changed: $changed"
        if ($changed -eq 0) { throw (New-Object System.ArgumentException "nothing changed at grid ($GridX, $GridY) of the plan ${Plan}: no joint or end of a beam there") }
        [pscustomobject]@{ Plan = $Plan; GridX = $GridX; GridY = $GridY }
    } catch {
        # A click counts on: running the command again would change the joint further.
        if (-not $script:PlanClicked -or $_.Exception -is [System.ArgumentException]) { throw }
        throw (New-HkzError "$($_.Exception.Message) (after the click: the joint may have been changed; look at the drawing, and Undo-HkzEdit undoes it)")
    } finally { Exit-HkzLock $lock }
}

# Throws unless the module of the data (ﾓｼﾞｭｰﾙ幅 of the status bar) is 910 mm,
# which the places on the drawing are worked out for; a warning if it cannot be read.
function Assert-HkzModule($Main) {
    $module = [regex]::Match((@([HomesKZ.Native]::StatusTexts($Main.Hwnd, 3000)) -join ' '), 'ﾓｼﾞｭｰﾙ幅:(\d+)mm')
    if (-not $module.Success) { Write-Warning 'cannot read ﾓｼﾞｭｰﾙ幅 from the status bar: the points are worked out as 910 mm modules'; return }
    if ($module.Groups[1].Value -cne '910') { throw (New-Object System.ArgumentException "the module of this data is $($module.Groups[1].Value) mm (ﾓｼﾞｭｰﾙ幅): the points are worked out only for 910 mm") }
}

# Throws unless 「グリッド分割」 of the drawing (the combo box that offers 1, 1/2,
# 1/3, … 1/10) divides a grid in halves: a click at a half is moved to the
# nearest division otherwise (docs/survey-results.md 45).
function Assert-HkzHalfGrid($Main) {
    $c = @(Get-HkzChild $Main.Hwnd | Where-Object { $_.Visible -and $_.Class -like '*COMBOBOX*' -and @([HomesKZ.Native]::ComboItems($_.Hwnd)) -ccontains '1/2' })
    if ($c.Count -ne 1) { throw (New-HkzError "expected 1 combo box of グリッド分割 (1/2 …), found $($c.Count): cannot tell whether a half grid can be entered") }
    $t = Read-HkzComboText $c[0].Hwnd
    if ($t -notmatch '^1/(\d+)$' -or [int]$Matches[1] % 2 -ne 0) { throw (New-Object System.ArgumentException "グリッド分割 of the drawing is '$t': points at half grid numbers need 1/2") }
}

# The place (x, y) where a beam from ($X1, $Y1) to ($X2, $Y2) is looked for:
# the first one along it farthest from the grid lines and the lines halfway
# between (0.25 grid, 8.6 px at 1/100), on which the beams that cross or bear it
# are: a click takes a beam within 7 px. The line that a beam not slanted is on
# itself is left out.
function Get-HkzBeamCheckPoint([double]$X1, [double]$Y1, [double]$X2, [double]$Y2) {
    $dx = $X2 - $X1; $dy = $Y2 - $Y1
    $len = [Math]::Sqrt($dx * $dx + $dy * $dy)
    $off = { param([double]$v) [Math]::Abs($v * 2 - [Math]::Round($v * 2)) / 2 }
    $best = -1.0; $at = $null
    for ($i = 1; $i * 0.05 -lt $len; $i++) {
        $x = $X1 + $dx * $i * 0.05 / $len; $y = $Y1 + $dy * $i * 0.05 / $len
        $d = [Math]::Min($(if ($dx -ne 0) { & $off $x } else { 1.0 }), $(if ($dy -ne 0) { & $off $y } else { 1.0 }))
        if ($d -gt $best + 0.001) { $best = $d; $at = @([Math]::Round($x, 4), [Math]::Round($y, 4)) }
    }
    return $at
}

<#
.SYNOPSIS
Adds one beam (梁・桁) between two points of a framing plan (伏図).

.DESCRIPTION
Shows the framing plan, looks whether a beam is there (as Get-HkzBeam, at
a place away from the grid lines), presses ［梁・桁］ of the part of the beams in
the right panel, sets 「端部の勝ち負け」 and 「配置高さ」 in the window 「梁・桁」,
clicks the start and the end on the drawing, closes the notices that tell
what was reset with OK, and closes the window, which ends the input. Then
reads the beam at the same place: if there is none, an error is thrown (where
one was there before, at another height, the image of the drawing must have
changed instead).

HomesKZ2 refuses a beam over one at the same height (「同じ高さの梁・桁同士が重なる
ような入力はできません。」, thrown). A beam put across others is split at them, and
one Undo-HkzEdit takes all its pieces away. HomesKZ2 does not check that a post
or a beam bears the ends.

HomesKZ2 decides the part (床小梁, 床大梁, 胴差, 軒桁, 小屋梁) from what bears what,
and that of the beams around it can change; the depth is computed by
Invoke-HkzBeamCalc.

Returns Plan, GridX, GridY, ToGridX, ToGridY, Offset, End, Part, Width (mm) and
SnapsToRoof: whether 「端部を屋根に吸着する」 of the window is on (HomesKZ2 has it on
at first; $null: not read). It is left as it is. Under a hip roof (寄棟) the ends
were at Offset with it on and off; other roofs were not tried.
Part and Width are $null, with a warning, where another beam was there before.

.PARAMETER Plan
The framing plan: 2階小屋 or 2階床 (1 or 2 storeys); 3階小屋, 3階床 or 2階床 (3 storeys).

.PARAMETER GridX
The start across, as a grid number (Get-HkzGridLine), whole or half (41.5).
Half ones need a 「グリッド分割」 of the drawing that has them (1/2, the default):
HomesKZ2 moves a point off its divisions to the nearest one without a word.

.PARAMETER GridY
The start down.

.PARAMETER ToGridX
The end across.

.PARAMETER ToGridY
The end down.

.PARAMETER Offset
The height of the top, in mm from the base height: negative is down. Default: 0.

.PARAMETER End
「端部の勝ち負け」: 両端負け (default), 両端勝ち, 始点勝ち (1点目勝ち　2点目負け) or
終点勝ち (1点目負け　2点目勝ち).

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Add-HkzBeam {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('3階小屋', '3階床', '2階小屋', '2階床')]
        [string]$Plan,
        [Parameter(Mandatory = $true)]
        [Alias('FromX')]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [Alias('FromY')]
        [double]$GridY,
        [Parameter(Mandatory = $true)]
        [Alias('ToX')]
        [double]$ToGridX,
        [Parameter(Mandatory = $true)]
        [Alias('ToY')]
        [double]$ToGridY,
        [ValidateRange(-9999, 9999)]
        [int]$Offset = 0,
        [ValidateSet('両端負け', '両端勝ち', '始点勝ち', '終点勝ち')]
        [string]$End = '両端負け',
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    foreach ($v in $GridX, $GridY, $ToGridX, $ToGridY) { if ($v * 2 -ne [Math]::Round($v * 2)) { throw (New-Object System.ArgumentException "the points must be at whole or half grid numbers, not $v (a beam elsewhere can be read from an IFC: Import-HkzIfc -Beams)") } }
    if ($GridX -eq $ToGridX -and $GridY -eq $ToGridY) { throw (New-Object System.ArgumentException 'the start and the end of the beam are the same point') }
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "梁を追加する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzFramingPlan (Get-HkzMainWindow $ProcessId) $Plan $TimeoutSeconds
        $procId = $main.ProcessId
        Assert-HkzModule $main
        if (@($GridX, $GridY, $ToGridX, $ToGridY | Where-Object { $_ -ne [Math]::Floor($_) }).Count -gt 0) { Assert-HkzHalfGrid $main }
        $view = Show-HkzPlanPoint $main (($GridX + $ToGridX) / 2) (($GridY + $ToGridY) / 2) $TimeoutSeconds -Ends @($GridX, $GridY, $ToGridX, $ToGridY)
        $from = Get-HkzPlanSpanPoint $view $GridX $GridY
        $to = Get-HkzPlanSpanPoint $view $ToGridX $ToGridY
        $at = Get-HkzBeamCheckPoint $GridX $GridY $ToGridX $ToGridY
        $check = Get-HkzPlanPoint $view $at[0] $at[1]
        $old = Read-HkzBeamAt $main $view $check $TimeoutSeconds
        $image = $null
        if ($old) {
            [HomesKZ.Native]::PostMove($view.Hwnd, $check[0], $check[1])
            $image = Get-HkzPlanImage $view
        }
        $title = '梁・桁'
        Assert-HkzNotOpen $procId $title
        $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonLoose (Get-HkzMainWindow $procId) $title }).Hwnd
        $dialog = Wait-HkzExactWindow $title $procId $TimeoutSeconds
        try {
            # Each setting is set: the window may keep the last ones.
            $start = @{ '両端負け' = '両端負け'; '両端勝ち' = '両端勝ち'; '始点勝ち' = '1点目勝ち'; '終点勝ち' = '1点目負け' }[$End]
            Find-HkzRetry {
                $r = @(Get-HkzChild $dialog.Hwnd | Where-Object { (Test-HkzButton $_) -and $_.Text -and $_.Text.Trim().StartsWith($start, [StringComparison]::Ordinal) })
                if ($r.Count -ne 1) { throw (New-HkzError "expected 1 radio button '$start…' in '$title', found $($r.Count)") }
                Set-HkzRadio $dialog $r[0].Text
            }
            Set-HkzRadio $dialog $(if ($Offset -gt 0) { '上に' } else { '下に' })
            # Only told, not changed: it did not move the ends (docs/survey-results.md 50).
            $snaps = try { Test-HkzOn $dialog '端部を屋根に吸着する' } catch { $null }
            $e = @(Get-HkzChild $dialog.Hwnd | Where-Object { $_.Visible -and ($_.Class -ceq 'Edit' -or $_.Class -like '*.EDIT.*') })
            if ($e.Count -ne 1) { throw (New-HkzError "expected 1 edit box (mm) in '$title', found $($e.Count)") }
            Set-HkzEditText $e[0].Hwnd ([string][Math]::Abs($Offset)) '配置高さ (mm)'
            $now = Get-HkzPlanView (Get-HkzMainWindow $procId)
            if ($now.Left -ne $view.Left -or $now.Top -ne $view.Top -or $now.Scale -ne $view.Scale) { throw (New-HkzError 'the drawing moved before the input (nothing changed): try again') }
            $status = @([HomesKZ.Native]::StatusTexts((Get-HkzMainWindow $procId).Hwnd, 3000)) -join ' '
            if (-not $status.Contains('2点入力')) { throw (New-HkzError "［梁・桁］ did not start the input of two points (status bar: $status)") }
            foreach ($p in @($from, $to)) { Send-HkzPlanStep $view $p }
        } finally {
            if ([HomesKZ.Native]::IsWindow($dialog.Hwnd)) { try { Close-HkzWindow $dialog } catch { Write-Warning "could not close '$title': $($_.Exception.Message)" } }
        }
        Complete-HkzEdit $procId 500
        $b = Read-HkzBeamAt (Get-HkzMainWindow $procId) $view $check $TimeoutSeconds
        if (-not $b) { throw (New-HkzError "no beam at grid ($($at[0]), $($at[1])) of the plan $Plan after the input. The drawing may have been changed: Undo-HkzEdit undoes it") }
        if ($old) {
            [HomesKZ.Native]::PostMove($view.Hwnd, $check[0], $check[1])
            if ((Compare-HkzPlanImage $image (Get-HkzPlanImage $view)) -eq 0) { throw (New-HkzError 'the drawing did not change after the clicks: no beam was added') }
            # The click may read the beam that was there before (at another height).
            Write-Warning "another beam was already at grid ($($at[0]), $($at[1])) of the plan ${Plan}: Part and Width of the added beam are not read"
            $b = [pscustomobject]@{ Part = $null; Width = $null }
        }
        [pscustomobject]@{ Plan = $Plan; GridX = $GridX; GridY = $GridY; ToGridX = $ToGridX; ToGridY = $ToGridY; Offset = $Offset; End = $End; Part = $b.Part; Width = $b.Width; SnapsToRoof = $snaps }
    } finally { Exit-HkzLock $lock }
}

<#
.SYNOPSIS
Removes one beam (梁・桁) of a framing plan (伏図).

.DESCRIPTION
Shows the framing plan, reads the beam at the place (as Get-HkzBeam), presses
［削除］ on the line of ［梁・桁］ in the right panel, clicks the beam, closes the
notices that tell what was reset with OK, and ends the input (［梁・桁］, then its
window closed). Then looks at the same place again: if a beam is still there,
an error is thrown.

HomesKZ2 asks nothing. A beam split where it crosses others loses only the
piece clicked; a beam that goes on over its supports with joints (継手) is
removed over its whole length. Undo-HkzEdit brings it back.

Returns Plan, GridX, GridY, Part and Width (mm) of the beam removed. Throws
an ArgumentException if there is no beam at the place.

.PARAMETER Plan
The framing plan: 2階小屋 or 2階床 (1 or 2 storeys); 3階小屋, 3階床 or 2階床 (3 storeys).

.PARAMETER GridX
The place across, as a grid number (Get-HkzGridLine): a point on the beam away
from its ends and from other beams (within 7 px at 1/100).

.PARAMETER GridY
The place down.

.PARAMETER ProcessId
The HomesKZ2 to use, when more than one runs.

.PARAMETER TimeoutSeconds
How long to wait for each screen. Default: 60.
#>
function Remove-HkzBeam {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('3階小屋', '3階床', '2階小屋', '2階床')]
        [string]$Plan,
        [Parameter(Mandatory = $true)]
        [double]$GridX,
        [Parameter(Mandatory = $true)]
        [double]$GridY,
        [int]$ProcessId,
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if (-not $PSCmdlet.ShouldProcess("HomesKZ2 で開いているデータ", "梁を削除する$(Format-HkzArgument $PSBoundParameters)")) { return }
    $ConfirmPreference = 'None'   # -Confirm was answered: no more questions of the cmdlets below
    $lock = Enter-HkzLock
    try {
        $main = Enter-HkzFramingPlan (Get-HkzMainWindow $ProcessId) $Plan $TimeoutSeconds
        $procId = $main.ProcessId
        Assert-HkzModule $main
        $view = Show-HkzPlanPoint $main $GridX $GridY $TimeoutSeconds
        $point = Get-HkzPlanPoint $view $GridX $GridY
        $b = Read-HkzBeamAt $main $view $point $TimeoutSeconds
        if (-not $b) { throw (New-Object System.ArgumentException "no beam at grid ($GridX, $GridY) of the plan $Plan") }
        $title = '梁・桁'
        Assert-HkzNotOpen $procId $title
        $null = Invoke-HkzPress (Find-HkzRetry { Get-HkzButtonOnLine (Get-HkzMainWindow $procId) $title '削除' }).Hwnd
        try {
            # 「梁・桁削除」「1点指示」: every beam clicked from now on is removed.
            $null = Find-HkzRetry {
                $status = @([HomesKZ.Native]::StatusTexts((Get-HkzMainWindow $procId).Hwnd, 3000)) -join ' '
                if (-not $status.Contains('梁・桁削除')) { throw (New-HkzError "［削除］ of 梁・桁 did not start (status bar: $status)") }
            }
            $now = Get-HkzPlanView (Get-HkzMainWindow $procId)
            if ($now.Left -ne $view.Left -or $now.Top -ne $view.Top -or $now.Scale -ne $view.Scale) { throw (New-HkzError 'the drawing moved after the beam was read (nothing changed): try again') }
            Send-HkzPlanStep $view $point
        } finally {
            # Neither Esc nor ［削除］ again ends it; ［梁・桁］ and closing its window do
            # (docs/survey-results.md 45).
            try {
                $null = Invoke-HkzPress (Get-HkzButtonLoose (Get-HkzMainWindow $procId) $title).Hwnd
                Close-HkzWindow (Wait-HkzExactWindow $title $procId $TimeoutSeconds)
            } catch { Write-Warning "could not end ［削除］ of 梁・桁: a click on the drawing may remove another beam (show another plan on the screen): $($_.Exception.Message)" }
        }
        Complete-HkzEdit $procId 500
        if (Read-HkzBeamAt (Get-HkzMainWindow $procId) $view $point $TimeoutSeconds) { throw (New-HkzError "a beam is still at grid ($GridX, $GridY) of the plan $Plan after ［削除］ (it was not removed, or there was another at another height). Undo-HkzEdit undoes a removal") }
        [pscustomobject]@{ Plan = $Plan; GridX = $GridX; GridY = $GridY; Part = $b.Part; Width = $b.Width }
    } finally { Exit-HkzLock $lock }
}

# ---------------------------------------------------------------- beams of an IFC file (#26)

# Splits the arguments of a STEP entity, such as "'a',#12,(1.,2.),$,.T.", into
# a list: strings (without quotes), references ('#12' as [string]), numbers
# ([double]), $null ($ and *), enumerations ('.T.'), and nested lists.
function ConvertFrom-HkzStepArgument([string]$Text) {
    $pos = 0
    $parse = $null
    $parse = {
        $list = New-Object System.Collections.ArrayList
        while ($script:stepPos -lt $Text.Length) {
            $c = $Text[$script:stepPos]
            if ($c -eq ')') { $script:stepPos++; break }
            if ($c -eq ',' -or [char]::IsWhiteSpace($c)) { $script:stepPos++; continue }
            if ($c -eq '(') {
                $script:stepPos++
                $null = $list.Add((& $parse))
                continue
            }
            if ($c -eq "'") {
                $sb = New-Object System.Text.StringBuilder
                $script:stepPos++
                while ($script:stepPos -lt $Text.Length) {
                    $d = $Text[$script:stepPos]
                    if ($d -eq "'") {
                        if ($script:stepPos + 1 -lt $Text.Length -and $Text[$script:stepPos + 1] -eq "'") { $null = $sb.Append("'"); $script:stepPos += 2; continue }
                        $script:stepPos++; break
                    }
                    $null = $sb.Append($d); $script:stepPos++
                }
                $null = $list.Add((ConvertFrom-HkzStepString $sb.ToString()))
                continue
            }
            $end = $script:stepPos
            while ($end -lt $Text.Length -and ',)('.IndexOf($Text[$end]) -lt 0) { $end++ }
            $tok = $Text.Substring($script:stepPos, $end - $script:stepPos).Trim()
            $script:stepPos = $end
            # A typed value such as IFCLABEL('x'): the value inside.
            if ($end -lt $Text.Length -and $Text[$end] -eq '(') {
                $script:stepPos++
                $inner = (& $parse)
                $null = $list.Add($(if ($inner.Count -gt 0) { $inner[0] } else { $null }))
                continue
            }
            if ($tok -eq '$' -or $tok -eq '*') { $null = $list.Add($null); continue }
            $n = 0.0
            if ([double]::TryParse($tok, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { $null = $list.Add($n); continue }
            $null = $list.Add($tok)
        }
        return , $list.ToArray()
    }
    $script:stepPos = $pos
    return , (& $parse)
}

# Decodes the escapes of a STEP string: \X2\hhhh…\X0\ (UTF-16), \X\hh (8 bits)
# and \S\c (the upper half of ISO 8859-1). HomesKZ2 writes Japanese names with \X2\.
function ConvertFrom-HkzStepString([string]$Text) {
    $t = [regex]::Replace($Text, '\\X2\\((?:[0-9A-Fa-f]{4})+)\\X0\\', {
            param($m)
            $hex = $m.Groups[1].Value
            -join (0..($hex.Length / 4 - 1) | ForEach-Object { [char][Convert]::ToInt32($hex.Substring($_ * 4, 4), 16) })
        })
    $t = [regex]::Replace($t, '\\X\\([0-9A-Fa-f]{2})', { param($m) [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) })
    $t = [regex]::Replace($t, '\\S\\(.)', { param($m) [string][char]([int][char]$m.Groups[1].Value[0] + 128) })
    return $t.Replace('\\', '\')
}

# The entities of a STEP file: a hashtable of '#id' -> @{ Type; Args (the raw text) }.
function Read-HkzStepFile([string]$Path) {
    $text = [System.IO.File]::ReadAllText($Path)
    # DATA; on a line of its own, after the header section (a header string could hold the word).
    $data = [regex]::Match($text, '(?m)ENDSEC;\s*^\s*DATA;')
    if (-not $text.TrimStart().StartsWith('ISO-10303-21;') -or -not $data.Success) { throw (New-Object System.ArgumentException "not a STEP (IFC) file: $Path") }
    $start = $data.Index + $data.Length
    $map = @{}
    # One entity: #12=IFCTYPE(...); (strings can hold ';' and newlines).
    $rx = [regex]"#(\d+)\s*=\s*([A-Z0-9_]+)\s*\(((?:'(?:[^']|'')*'|[^;'])*)\)\s*;"
    foreach ($m in $rx.Matches($text, $start)) {
        $map['#' + $m.Groups[1].Value] = @{ Type = $m.Groups[2].Value; Args = $m.Groups[3].Value }
    }
    return $map
}

# A 3D rigid transform as @{ O = origin; X; Y; Z = axes } (arrays of 3 doubles).
function New-HkzFrame([double[]]$O = @(0, 0, 0), [double[]]$X = @(1, 0, 0), [double[]]$Y = @(0, 1, 0), [double[]]$Z = @(0, 0, 1)) { @{ O = $O; X = $X; Y = $Y; Z = $Z } }

# Applies the frame $F to the point (or, with -Vector, the direction) $P.
function Convert-HkzFramePoint($F, [double[]]$P, [switch]$Vector) {
    $r = @(0.0, 0.0, 0.0)
    for ($i = 0; $i -lt 3; $i++) {
        $r[$i] = $F.X[$i] * $P[0] + $F.Y[$i] * $P[1] + $F.Z[$i] * $P[2]
        if (-not $Vector) { $r[$i] += $F.O[$i] }
    }
    return , $r
}

# $Parent applied after $Child (the child's frame expressed in the parent's).
function Join-HkzFrame($Parent, $Child) {
    New-HkzFrame -O (Convert-HkzFramePoint $Parent $Child.O) -X (Convert-HkzFramePoint $Parent $Child.X -Vector) -Y (Convert-HkzFramePoint $Parent $Child.Y -Vector) -Z (Convert-HkzFramePoint $Parent $Child.Z -Vector)
}

function Get-HkzUnitVector([double[]]$V) {
    $len = [Math]::Sqrt($V[0] * $V[0] + $V[1] * $V[1] + $V[2] * $V[2])
    if ($len -eq 0) { throw (New-HkzError 'a direction of length 0 in the IFC') }
    return , @(($V[0] / $len), ($V[1] / $len), ($V[2] / $len))
}

# The entity '#id' of $Map with its arguments parsed, or $null.
function Get-HkzStepEntity($Map, $Ref) {
    if (-not ($Ref -is [string]) -or -not $Map.ContainsKey($Ref)) { return $null }
    $e = $Map[$Ref]
    if (-not $e.ContainsKey('Values')) { $e['Values'] = ConvertFrom-HkzStepArgument $e.Args }
    return $e
}

# The coordinates of an IFCCARTESIANPOINT / IFCDIRECTION, as 3 doubles.
function Get-HkzStepXyz($Map, $Ref, [double[]]$Default) {
    $e = Get-HkzStepEntity $Map $Ref
    if (-not $e) { return , $Default }
    $c = @($e.Values[0])
    $r = @(0.0, 0.0, 0.0)
    for ($i = 0; $i -lt [Math]::Min(3, $c.Count); $i++) { $r[$i] = [double]$c[$i] }
    return , $r
}

# The frame of an IFCAXIS2PLACEMENT3D (or 2D) '#id'.
function Get-HkzStepAxisFrame($Map, $Ref) {
    $e = Get-HkzStepEntity $Map $Ref
    if (-not $e) { return (New-HkzFrame) }
    $o = Get-HkzStepXyz $Map $e.Values[0] @(0, 0, 0)
    if ($e.Type -eq 'IFCAXIS2PLACEMENT2D') {
        $x = Get-HkzUnitVector (Get-HkzStepXyz $Map $e.Values[1] @(1, 0, 0))
        return (New-HkzFrame -O $o -X $x -Y @((-$x[1]), $x[0], 0) -Z @(0, 0, 1))
    }
    $z = Get-HkzUnitVector (Get-HkzStepXyz $Map $e.Values[1] @(0, 0, 1))
    $ref = Get-HkzStepXyz $Map $e.Values[2] @(1, 0, 0)
    # X: RefDirection made perpendicular to Z (IFC); Y = Z x X.
    $d = $ref[0] * $z[0] + $ref[1] * $z[1] + $ref[2] * $z[2]
    $x = @(($ref[0] - $d * $z[0]), ($ref[1] - $d * $z[1]), ($ref[2] - $d * $z[2]))
    if ([Math]::Abs($x[0]) + [Math]::Abs($x[1]) + [Math]::Abs($x[2]) -lt 1e-9) { $x = if ([Math]::Abs($z[0]) -lt 0.9) { @(1.0, 0.0, 0.0) } else { @(0.0, 1.0, 0.0) } }
    $x = Get-HkzUnitVector $x
    $y = @(($z[1] * $x[2] - $z[2] * $x[1]), ($z[2] * $x[0] - $z[0] * $x[2]), ($z[0] * $x[1] - $z[1] * $x[0]))
    return (New-HkzFrame -O $o -X $x -Y $y -Z $z)
}

# The absolute frame of an IFCLOCALPLACEMENT '#id' (following PlacementRelTo).
function Get-HkzStepPlacement($Map, $Ref, [int]$Depth = 0) {
    $e = Get-HkzStepEntity $Map $Ref
    if (-not $e -or $Depth -gt 64) { return (New-HkzFrame) }
    $local = Get-HkzStepAxisFrame $Map $e.Values[1]
    if ($e.Values[0]) { return (Join-HkzFrame (Get-HkzStepPlacement $Map $e.Values[0] ($Depth + 1)) $local) }
    return $local
}

<#
.SYNOPSIS
Lists the beams (横架材) of an IFC file written by Export-HkzIfc, with their
places and top levels.

.DESCRIPTION
Reads the IFC file (does not use HomesKZ2): for each IFCBEAM, works out the
absolute place of its section (IfcLocalPlacement, followed to the top) and
its rectangle (IfcExtrudedAreaSolid of IfcRectangleProfileDef). The top level
is the center of the section plus half the depth (the IFC of HomesKZ2 places
the center of the section: docs/survey-results.md 25). Places are given as
grid numbers of 910 mm (as the drawing commands take them: X across, Y down;
the IFC's Y is up).

HomesKZ2 leaves out of the IFC, or writes with another depth, the beams whose
depth (梁せい) is not calculated: run Invoke-HkzBeamCalc before Export-HkzIfc
(Export-HkzIfc asks for -AllowUncalculated otherwise).

.PARAMETER Path
The IFC file (from Export-HkzIfc).

.OUTPUTS
One object per beam: Name (such as 木梁:軒桁:1_1_0), Part (部位: the second
part of Name, such as 軒桁), Id (the IFC entity), StartX, StartY, EndX, EndY
(grid numbers of the ends of the center line), Length, Width, Depth, Top,
Bottom (mm; Top and Bottom are levels in the IFC, from its origin).
#>
function Get-HkzIfcBeam {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path
    )
    $ErrorActionPreference = 'Stop'
    $Path = Resolve-HkzPath $PSCmdlet $Path
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (New-Object System.ArgumentException "No such file: $Path") }
    $map = Read-HkzStepFile $Path
    # The length unit, of IFCUNITASSIGNMENT: mm in the IFC of HomesKZ2; metres
    # (no prefix), cm and dm are scaled; another is an error.
    $scale = 1.0
    $units = @($map.Keys | Where-Object { $map[$_].Type -eq 'IFCUNITASSIGNMENT' })
    $lengths = @(foreach ($a in $units) { foreach ($u in @((Get-HkzStepEntity $map $a).Values[0])) { $e = Get-HkzStepEntity $map $u; if ($e -and $map[$u].Args -match '\.LENGTHUNIT\.') { $e } } })
    if ($lengths.Count -gt 0 -and $lengths[0].Type -ne 'IFCSIUNIT') { throw (New-HkzError "unsupported length unit $($lengths[0].Type) in $Path") }
    if ($lengths.Count -gt 0) {
        $scale = switch ($lengths[0].Values[2]) { '.MILLI.' { 1.0 } '.CENTI.' { 10.0 } '.DECI.' { 100.0 } $null { 1000.0 } default { throw (New-HkzError "unsupported length unit prefix $($lengths[0].Values[2]) in $Path") } }
    }
    $grid = 910.0 / $scale   # one grid in the units of the file
    $round = { param([double]$v) [Math]::Round($v, 3) }
    $beams = @($map.Keys | Where-Object { $map[$_].Type -eq 'IFCBEAM' -or $map[$_].Type -eq 'IFCBEAMSTANDARDCASE' } | Sort-Object { [int]$_.Substring(1) })
    foreach ($id in $beams) {
        $b = Get-HkzStepEntity $map $id
        $name = [string]$b.Values[2]
        $frame = Get-HkzStepPlacement $map $b.Values[5]
        $solid = $null; $rectangle = $null
        $shape = Get-HkzStepEntity $map $b.Values[6]
        if ($shape) {
            foreach ($r in @($shape.Values[2])) {
                $rep = Get-HkzStepEntity $map $r
                if (-not $rep) { continue }
                foreach ($it in @($rep.Values[3])) {
                    $s = Get-HkzStepEntity $map $it
                    # A beam with cut ends: the solid is the first operand of a boolean result.
                    for ($n = 0; $n -lt 8 -and $s -and ($s.Type -eq 'IFCBOOLEANCLIPPINGRESULT' -or $s.Type -eq 'IFCBOOLEANRESULT'); $n++) { $s = Get-HkzStepEntity $map $s.Values[1] }
                    if ($s -and $s.Type -eq 'IFCEXTRUDEDAREASOLID') {
                        $p = Get-HkzStepEntity $map $s.Values[0]
                        if ($p -and $p.Type -eq 'IFCRECTANGLEPROFILEDEF') { $solid = $s; $rectangle = $p; break }
                    }
                }
                if ($solid) { break }
            }
        }
        if (-not $solid) { Write-Warning "the beam $id ('$name') has no rectangular extruded solid: left out"; continue }
        # Solid frame (in the beam's) and profile frame (2D, in the solid's).
        $sf = Join-HkzFrame $frame (Get-HkzStepAxisFrame $map $solid.Values[1])
        $pf = Join-HkzFrame $sf (Get-HkzStepAxisFrame $map $rectangle.Values[2])
        $xDim = [double]$rectangle.Values[3]; $yDim = [double]$rectangle.Values[4]
        $dir = Convert-HkzFramePoint $sf (Get-HkzUnitVector (Get-HkzStepXyz $map $solid.Values[2] @(0, 0, 1))) -Vector
        $len = [double]$solid.Values[3]
        # Width, depth and top are read for a level beam only (a sloped one, such as
        # 登り梁, would need them across its axis and at both ends).
        if ([Math]::Abs($dir[2]) -gt 1e-6) { Write-Warning "the beam $id ('$name') is not level: left out"; continue }
        $start = $pf.O
        $end = @(($start[0] + $dir[0] * $len), ($start[1] + $dir[1] * $len), ($start[2] + $dir[2] * $len))
        # Height of the section: how much of each side of the rectangle is vertical.
        $half = ([Math]::Abs($pf.X[2]) * $xDim + [Math]::Abs($pf.Y[2]) * $yDim) / 2
        $depth = [Math]::Abs($pf.X[2]) * $xDim + [Math]::Abs($pf.Y[2]) * $yDim
        $width = [Math]::Sqrt($pf.X[0] * $pf.X[0] + $pf.X[1] * $pf.X[1]) * $xDim + [Math]::Sqrt($pf.Y[0] * $pf.Y[0] + $pf.Y[1] * $pf.Y[1]) * $yDim
        $parts = $name -split ':'
        [pscustomobject]@{
            Name   = $name
            Part   = $(if ($parts.Count -ge 3) { $parts[1] } else { $null })
            Id     = $id
            StartX = & $round ($start[0] / $grid)
            StartY = & $round (-$start[1] / $grid)
            EndX   = & $round ($end[0] / $grid)
            EndY   = & $round (-$end[1] / $grid)
            Length = & $round ($len * $scale)
            Width  = & $round ($width * $scale)
            Depth  = & $round ($depth * $scale)
            Top    = & $round (($start[2] + $half) * $scale)
            Bottom = & $round (($start[2] - $half) * $scale)
        }
    }
}

Export-ModuleMember -Function Add-HkzRoof, Add-HkzParapet, Remove-HkzParapet, Open-HkzProject, Import-HkzIfc, Invoke-HkzCalc, Export-HkzReport, Export-HkzPermitReport, Set-HkzDesignerInfo, Set-HkzClearHeight, Close-HkzProject, Save-HkzProject, Export-HkzIfc, Set-HkzLoadSetting, Set-HkzExternalForce, Set-HkzRoofSetting, Set-HkzFoundationSpec, Invoke-HkzAutoInput, Set-HkzBeamMinDepth, Invoke-HkzBeamCalc, Export-HkzBeamReport, Invoke-HkzAllowableStressCalc, Export-HkzAllowableStressReport, Get-HkzGridLine, Remove-HkzBearingWall, Set-HkzBrace, Undo-HkzEdit, Get-HkzBeam, Add-HkzBeam, Remove-HkzBeam, Set-HkzBeamLevel, Switch-HkzBeamJoint, Get-HkzIfcBeam, Get-HkzColumn, Set-HkzColumnBuckling, Add-HkzColumn, Remove-HkzAtticStorage, Add-HkzBoardWall, Move-HkzOpening, Resize-HkzOpening, Add-HkzDimensionPoint, Set-HkzSiteCondition, Add-HkzHorizontalBrace, Add-HkzAdditionalLoad

