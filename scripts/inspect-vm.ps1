<#
.SYNOPSIS
Writes what the windows of a running HomesKZ2 show (menus, buttons, fields, tabs) to a JSON file, for finding the steps of a new command.

.DESCRIPTION
For the Windows machine where HomesKZ2 runs, in the logged-on desktop session
with Windows PowerShell 5.1 (docs/survey.md). It only reads: it presses no
button and chooses no menu command. -Menus opens and closes the menus of the
main window to read their items (as hovering over them would), which runs no
command.

For each visible HomesKZ2 window (or those whose title contains -Title) it
writes: the title, the child windows (class, text, position and size in the
window, visible, enabled, parent), the headings of tab controls, the items of
combo boxes and list boxes, and the image buttons without text with their size
and offset in their panel (what Invoke-HkzButtonAt needs). With -Menus, also
the menu tree of the main window.

The file holds the names shown by HomesKZ2: keep it out of the repository and
of issues (CONTRIBUTING.md). Quote only the names a command needs.

.PARAMETER Title
Only the windows whose title contains this text.

.PARAMETER Menus
Also read the menu tree of the main window (opens and closes each menu).

.PARAMETER MenuDepth
How deep to open menus. Default: 3.

.PARAMETER OutFile
The JSON file to write. Default: hkz-inspect-<time>.json in the temp folder.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\inspect-vm.ps1 -Menus

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\inspect-vm.ps1 -Title 印刷選択
#>
[CmdletBinding()]
param(
    [string]$Title,
    [switch]$Menus,
    [ValidateRange(1, 5)]
    [int]$MenuDepth = 3,
    [string]$OutFile = (Join-Path ([System.IO.Path]::GetTempPath()) ('hkz-inspect-{0:yyyyMMdd-HHmmss}.json' -f (Get-Date)))
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'HomesKZ\HomesKZ.psd1') -Force

$result = & (Get-Module HomesKZ) {
    param($Title, $Menus, $MenuDepth)
    $lock = Enter-HkzLock
    try {
        $windows = @(Get-HkzTopWindow -Title $Title)
        if ($windows.Count -eq 0) { throw (New-HkzError 'no HomesKZ2 window is shown') }

        $out = foreach ($w in $windows) {
            $wr = [HomesKZ.Native]::Rect($w.Hwnd)
            $kids = @(Get-HkzChild $w.Hwnd)
            $index = @{}
            for ($i = 0; $i -lt $kids.Count; $i++) { $index[[long]$kids[$i].Hwnd] = $i }
            $children = for ($i = 0; $i -lt $kids.Count; $i++) {
                $c = $kids[$i]
                $parent = if ($index.ContainsKey([long]$c.Parent)) { $index[[long]$c.Parent] } else { -1 }
                $pr = [HomesKZ.Native]::Rect($c.Parent)
                $entry = [ordered]@{
                    Index = $i; Parent = $parent; Class = $c.Class; Text = $c.Text
                    Visible = $c.Visible; Enabled = $c.Enabled
                    X = $c.Rect[0] - $wr[0]; Y = $c.Rect[1] - $wr[1]; Width = $c.Rect[2]; Height = $c.Rect[3]
                    # The offset in the parent and the parent's size: what Invoke-HkzButtonAt takes.
                    OffsetInParent = @(($c.Rect[0] - $pr[0]), ($c.Rect[1] - $pr[1])); ParentSize = @($pr[2], $pr[3])
                }
                if ($c.Class -like '*SysTabControl32*') { $entry.Tabs = @([HomesKZ.Native]::TabLabels($c.Hwnd)); $entry.TabSelected = [HomesKZ.Native]::TabCur($c.Hwnd) }
                if ($c.Class -like '*COMBOBOX*') { $entry.Items = @([HomesKZ.Native]::ComboItems($c.Hwnd)); $entry.Selected = [HomesKZ.Native]::ComboCur($c.Hwnd) }
                if ($c.Class -like '*LISTBOX*') { $entry.Items = @([HomesKZ.Native]::ListItems($c.Hwnd)) }
                [pscustomobject]$entry
            }
            [pscustomobject]@{
                Title = $w.Title; ProcessId = $w.ProcessId; Width = $wr[2]; Height = $wr[3]
                Status = [HomesKZ.Native]::StatusTexts($w.Hwnd, 3000)
                Children = @($children)
            }
        }

        $menuTree = $null
        if ($Menus) {
            $main = Get-HkzMainWindow
            $AE = [System.Windows.Automation.AutomationElement]
            $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
            $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuBar)
            $bar = $AE::FromHandle($main.Hwnd).FindFirst('Children', $cond)
            if (-not $bar) { throw (New-HkzError "no menu bar in '$($main.Title)'") }
            # Reads the items under $Element, opening each item that has a submenu
            # (ExpandCollapse) and closing it again. Never invokes an item.
            $readItems = $null
            $readItems = {
                param($Element, [int]$Depth)
                $c = $walker.GetFirstChild($Element)
                while ($c) {
                    $item = [ordered]@{ Name = $c.Current.Name; Enabled = $c.Current.IsEnabled; Type = $c.Current.ControlType.ProgrammaticName }
                    $ec = $null
                    try { $ec = $c.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern) } catch { $ec = $null }
                    if ($ec -and $c.Current.IsEnabled -and $Depth -lt $MenuDepth) {
                        try {
                            $ec.Expand()
                            Start-Sleep -Milliseconds 400
                            $item.Items = @(& $readItems $c ($Depth + 1))
                        } catch { $item.Error = $_.Exception.Message }
                        finally { try { $ec.Collapse() } catch { Write-Verbose $_ } }
                        Start-Sleep -Milliseconds 200
                    }
                    [pscustomobject]$item
                    $c = $walker.GetNextSibling($c)
                }
            }
            $menuTree = @(& $readItems $bar 1)
        }
        [pscustomobject]@{ Windows = @($out); Menus = $menuTree }
    } finally { Exit-HkzLock $lock }
} $Title $Menus $MenuDepth

$json = $result | ConvertTo-Json -Depth 12
[System.IO.File]::WriteAllText($OutFile, $json, (New-Object System.Text.UTF8Encoding $true))
Write-Information -InformationAction Continue ('{0} window(s){1} -> {2}' -f @($result.Windows).Count, $(if ($Menus) { ', menus' } else { '' }), $OutFile)
