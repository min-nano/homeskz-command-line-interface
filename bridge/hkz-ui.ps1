<#
.SYNOPSIS
UI Automation / MSAA operations on the windows of HomesKZ2 (ホームズ君「構造EX」).

.DESCRIPTION
Interface (docs/tools.md "hkz-ui.ps1"):
    hkz-ui.ps1 read     [-Window <title substring>]
    hkz-ui.ps1 tabs     [-Window <title substring>]
    hkz-ui.ps1 tab      -Name <tab label> [-Window <title substring>]
    hkz-ui.ps1 press    -Name <button text> [-Window <title substring>]
    hkz-ui.ps1 press-at -Panel <w>x<h> -Width <n> [-Window <title substring>]
    hkz-ui.ps1 menu     -Path "<menu>><item>[>...]" [-Window <title substring>]

Output: exactly one line of JSON on standard output (UTF-8).
    success: the result, exit status 0
    failure: {"error":{"code":"...","message":"..."}}, exit status 1

Acts ONLY on windows owned by a process named HomesKZ2.
Keep this file UTF-8 with BOM (Windows PowerShell 5.1 reads BOM-less files as ANSI).
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, Mandatory = $true)]
    [ValidateSet('read', 'tabs', 'tab', 'press', 'press-at', 'menu')]
    [string]$Command,
    [string]$Name,
    [string]$Window,
    [string]$Panel,
    [int]$Width,
    [string]$Path
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false

function Out-Json($obj, [int]$code = 0) {
    [Console]::Out.WriteLine((ConvertTo-Json -InputObject $obj -Compress -Depth 6))
    exit $code
}
function Fail([string]$msg, [string]$code = 'tool_failed') {
    Out-Json ([ordered]@{ error = [ordered]@{ code = $code; message = $msg } }) 1
}
# Anything unexpected still answers one line of JSON.
trap { Fail ("{0}: {1}" -f $Command, $_.Exception.Message) }

Add-Type -ReferencedAssemblies Accessibility -TypeDefinition @'
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices; using Accessibility;
public static class Hkz {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, StringBuilder l);
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(uint a, bool i, uint pid);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] public static extern IntPtr VirtualAllocEx(IntPtr p, IntPtr a, UIntPtr s, uint t, uint pr);
    [DllImport("kernel32.dll")] public static extern bool VirtualFreeEx(IntPtr p, IntPtr a, UIntPtr s, uint t);
    [DllImport("kernel32.dll")] public static extern bool WriteProcessMemory(IntPtr p, IntPtr a, byte[] b, UIntPtr s, out UIntPtr w);
    [DllImport("kernel32.dll")] public static extern bool ReadProcessMemory(IntPtr p, IntPtr a, byte[] b, UIntPtr s, out UIntPtr r);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr h, uint id, ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object o);

    public static uint Pid(IntPtr h) { uint p; GetWindowThreadProcessId(h, out p); return p; }
    public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
    public static string Text(IntPtr h) { var s = new StringBuilder(2048); SendMessage(h, 0x000D, (IntPtr)2048, s); return s.ToString(); }
    public static List<IntPtr> TopWindows(uint pid) { var r = new List<IntPtr>(); EnumWindows((h, l) => { if (Pid(h) == pid && IsWindowVisible(h)) r.Add(h); return true; }, IntPtr.Zero); return r; }
    public static List<IntPtr> Children(IntPtr parent) { var r = new List<IntPtr>(); EnumChildWindows(parent, (h, l) => { r.Add(h); return true; }, IntPtr.Zero); return r; }
    public static int[] Rect(IntPtr h) { RECT r; GetWindowRect(h, out r); return new int[] { r.L, r.T, r.R - r.L, r.B - r.T }; }
    public static IAccessible Acc(IntPtr h) { Guid g = new Guid("618736E0-3C3D-11CF-810C-00AA00389B71"); object o; return AccessibleObjectFromWindow(h, 0xFFFFFFFC, ref g, out o) == 0 ? (IAccessible)o : null; }

    // MSAA default action ("押す"); returns true if called without error.
    public static bool AccPress(IntPtr h) { try { var a = Acc(h); if (a == null) return false; a.accDoDefaultAction(0); return true; } catch { return false; } }
    // BM_CLICK posted via SendMessage.
    public static void BmClick(IntPtr h) { SendMessage(h, 0x00F5, IntPtr.Zero, IntPtr.Zero); }

    // --- SysTabControl32 (x64 target) ---
    const uint TCM_GETITEMCOUNT = 0x1304, TCM_GETCURSEL = 0x130B, TCM_SETCURSEL = 0x130C, TCM_SETCURFOCUS = 0x1330, TCM_GETITEMW = 0x133C;
    public static int TabCount(IntPtr tab) { return (int)SendMessage(tab, TCM_GETITEMCOUNT, IntPtr.Zero, IntPtr.Zero); }
    public static int TabCur(IntPtr tab) { return (int)SendMessage(tab, TCM_GETCURSEL, IntPtr.Zero, IntPtr.Zero); }
    public static string[] TabLabels(IntPtr tab) {
        int n = TabCount(tab); var res = new string[n];
        IntPtr hp = OpenProcess(0x0008 | 0x0010 | 0x0020 | 0x0400, false, Pid(tab)); // VM_OPERATION|VM_READ|VM_WRITE|QUERY_INFORMATION
        if (hp == IntPtr.Zero) throw new Exception("OpenProcess failed");
        const int STRUCT = 40, TEXTOFF = 64, CCH = 260, SIZE = TEXTOFF + CCH * 2;
        IntPtr mem = VirtualAllocEx(hp, IntPtr.Zero, (UIntPtr)SIZE, 0x3000, 0x04);
        try {
            for (int i = 0; i < n; i++) {
                var b = new byte[STRUCT];
                BitConverter.GetBytes((uint)0x0001).CopyTo(b, 0);                    // mask = TCIF_TEXT
                BitConverter.GetBytes((long)mem + TEXTOFF).CopyTo(b, 16);            // pszText
                BitConverter.GetBytes(CCH).CopyTo(b, 24);                            // cchTextMax
                UIntPtr w; WriteProcessMemory(hp, mem, b, (UIntPtr)STRUCT, out w);
                WriteProcessMemory(hp, mem + TEXTOFF, new byte[CCH * 2], (UIntPtr)(CCH * 2), out w);
                SendMessage(tab, TCM_GETITEMW, (IntPtr)i, mem);
                var t = new byte[CCH * 2]; UIntPtr r; ReadProcessMemory(hp, mem + TEXTOFF, t, (UIntPtr)t.Length, out r);
                var s = Encoding.Unicode.GetString(t); int z = s.IndexOf('\0'); res[i] = z >= 0 ? s.Substring(0, z) : s;
            }
        } finally { VirtualFreeEx(hp, mem, UIntPtr.Zero, 0x8000); CloseHandle(hp); }
        return res;
    }
    public static void TabFocus(IntPtr tab, int i) { SendMessage(tab, TCM_SETCURFOCUS, (IntPtr)i, IntPtr.Zero); }
    // Fallback: TCM_SETCURSEL + WM_NOTIFY(TCN_SELCHANGING, TCN_SELCHANGE) to parent, NMHDR placed in target process.
    public static void TabSelNotify(IntPtr tab, int i) {
        IntPtr parent = GetParent(tab); int id = GetDlgCtrlID(tab);
        IntPtr hp = OpenProcess(0x0008 | 0x0010 | 0x0020 | 0x0400, false, Pid(tab));
        IntPtr mem = VirtualAllocEx(hp, IntPtr.Zero, (UIntPtr)24, 0x3000, 0x04);
        try {
            foreach (int code in new int[] { -552, -551 }) { // TCN_SELCHANGING, TCN_SELCHANGE
                if (code == -551) SendMessage(tab, TCM_SETCURSEL, (IntPtr)i, IntPtr.Zero);
                var b = new byte[24];
                BitConverter.GetBytes((long)tab).CopyTo(b, 0); BitConverter.GetBytes((long)id).CopyTo(b, 8); BitConverter.GetBytes(code).CopyTo(b, 16);
                UIntPtr w; WriteProcessMemory(hp, mem, b, (UIntPtr)24, out w);
                SendMessage(parent, 0x004E, (IntPtr)id, mem);
            }
        } finally { VirtualFreeEx(hp, mem, UIntPtr.Zero, 0x8000); CloseHandle(hp); }
    }
}
'@


# ---- locate target window (HomesKZ2 only) ----
$procs = @(Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue)
if ($procs.Count -eq 0) { Fail 'HomesKZ2 is not running' }
$tops = @()
foreach ($p in $procs) {
    foreach ($h in [Hkz]::TopWindows([uint32]$p.Id)) {
        $title = [Hkz]::Text($h)
        if ($title) { $tops += [pscustomobject]@{ Hwnd = $h; Title = $title; Pid = $p.Id } }
    }
}
if ($Window) { $tops = @($tops | Where-Object { $_.Title -like "*$Window*" }) }
if ($tops.Count -eq 0) { Fail "no visible HomesKZ2 window matches '$Window'" }
$win = $tops[0]
# double-check ownership
if ((Get-Process -Id ([Hkz]::Pid($win.Hwnd))).ProcessName -ne 'HomesKZ2') { Fail 'target window is not owned by HomesKZ2' }

function Get-ChildWindow($hwnd) {
    foreach ($c in [Hkz]::Children($hwnd)) {
        [pscustomobject]@{ Hwnd = $c; Class = [Hkz]::Cls($c); Text = [Hkz]::Text($c); Visible = [Hkz]::IsWindowVisible($c); Enabled = [Hkz]::IsWindowEnabled($c); Parent = [Hkz]::GetParent($c); Rect = [Hkz]::Rect($c) }
    }
}
function Get-Tab($kids) {
    $t = @($kids | Where-Object { $_.Class -like '*SysTabControl32*' -and $_.Visible })
    if ($t.Count -eq 0) { Fail 'no visible SysTabControl32 in window' }
    $t[0]
}
function Get-VisiblePageSig($kids) {
    # signature of visible buttons' texts: used to detect whether the tab panel really changed
    (($kids | Where-Object { $_.Visible -and $_.Class -like '*BUTTON*' -and $_.Text } | ForEach-Object Text) -join '|')
}
function Press($hwnd) {
    if ([Hkz]::AccPress($hwnd)) { return 'msaa' }
    [Hkz]::BmClick($hwnd); return 'bm_click'
}

switch ($Command) {
    'read' {
        $kids = @(Get-ChildWindow $win.Hwnd)
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $AE = [System.Windows.Automation.AutomationElement]
        $sbar = $AE::FromHandle($win.Hwnd).FindFirst('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::StatusBar)))
        $status = @(); if ($sbar) { $c = [System.Windows.Automation.TreeWalker]::ControlViewWalker.GetFirstChild($sbar); while ($c) { if ($c.Current.Name) { $status += $c.Current.Name }; $c = [System.Windows.Automation.TreeWalker]::ControlViewWalker.GetNextSibling($c) } }
        Out-Json ([ordered]@{
                command = 'read'; hwnd = [int64]$win.Hwnd; title = $win.Title
                windows = @($tops | ForEach-Object { $_.Title })
                status = $status
                labels = @($kids | Where-Object { $_.Visible -and $_.Class -like '*STATIC*' -and $_.Text } | ForEach-Object Text)
                buttons = @($kids | Where-Object { $_.Visible -and $_.Class -like '*BUTTON*' -and $_.Text } | ForEach-Object { [ordered]@{ text = $_.Text; enabled = $_.Enabled } })
            })
    }
    'tabs' {
        $tab = Get-Tab (Get-ChildWindow $win.Hwnd)
        Out-Json ([ordered]@{ command = 'tabs'; title = $win.Title; count = [Hkz]::TabCount($tab.Hwnd); current = [Hkz]::TabCur($tab.Hwnd); labels = [Hkz]::TabLabels($tab.Hwnd) })
    }
    'tab' {
        if (-not $Name) { Fail '-Name is required' 'invalid_args' }
        $kids = @(Get-ChildWindow $win.Hwnd); $tab = Get-Tab $kids
        $labels = [Hkz]::TabLabels($tab.Hwnd); $idx = [array]::IndexOf($labels, $Name)
        if ($idx -lt 0) { Fail "tab '$Name' not found; labels: $($labels -join ', ')" }
        $before = Get-VisiblePageSig $kids
        $method = 'setcurfocus'; [Hkz]::TabFocus($tab.Hwnd, $idx); Start-Sleep -Milliseconds 700
        $after = Get-VisiblePageSig (Get-ChildWindow $win.Hwnd)
        if ($after -eq $before -and [Hkz]::TabCur($tab.Hwnd) -ne $idx) { $method = 'setcursel+notify'; [Hkz]::TabSelNotify($tab.Hwnd, $idx); Start-Sleep -Milliseconds 700; $after = Get-VisiblePageSig (Get-ChildWindow $win.Hwnd) }
        $cur = [Hkz]::TabCur($tab.Hwnd)
        $changed = ($after -ne $before)
        if ($cur -ne $idx) { Fail "tab '$Name' (index $idx) was not selected; current is $cur (method $method)" }
        Out-Json ([ordered]@{ command = 'tab'; name = $Name; index = $idx; current = $cur; method = $method; panelChanged = $changed })
    }
    'press' {
        if (-not $Name) { Fail '-Name is required' 'invalid_args' }
        $m = @(Get-ChildWindow $win.Hwnd | Where-Object { $_.Class -like '*BUTTON*' -and $_.Visible -and $_.Text -ceq $Name })
        if ($m.Count -eq 0) { Fail "no visible button with text '$Name'" }
        if ($m.Count -gt 1) { Fail "ambiguous: $($m.Count) visible buttons with text '$Name'" }
        if (-not $m[0].Enabled) { Fail "button '$Name' is disabled" }
        $how = Press $m[0].Hwnd
        Out-Json ([ordered]@{ command = 'press'; name = $Name; hwnd = [int64]$m[0].Hwnd; method = $how; window = $win.Title })
    }
    'press-at' {
        if ($Panel -notmatch '^(\d+)x(\d+)$' -or -not $Width) { Fail 'usage: press-at -Panel <w>x<h> -Width <n>' 'invalid_args' }
        $pw = [int]$matches[1]; $ph = [int]$matches[2]
        $kids = @(Get-ChildWindow $win.Hwnd)
        $panels = @($kids | Where-Object { $_.Visible -and $_.Rect[2] -eq $pw -and $_.Rect[3] -eq $ph })
        if ($panels.Count -ne 1) { Fail "expected 1 panel ${pw}x${ph}, found $($panels.Count)" }
        $m = @($kids | Where-Object { $_.Class -like '*BUTTON*' -and $_.Visible -and $_.Parent -eq $panels[0].Hwnd -and $_.Rect[2] -eq $Width })
        if ($m.Count -ne 1) { Fail "expected 1 button width $Width in panel, found $($m.Count)" }
        $how = Press $m[0].Hwnd
        Out-Json ([ordered]@{ command = 'press-at'; panel = $Panel; width = $Width; hwnd = [int64]$m[0].Hwnd; method = $how; window = $win.Title })
    }
    'menu' {
        if (-not $Path) { Fail '-Path is required' 'invalid_args' }
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $AE = [System.Windows.Automation.AutomationElement]; $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
        $ECP = [System.Windows.Automation.ExpandCollapsePattern]::Pattern; $IP = [System.Windows.Automation.InvokePattern]::Pattern
        $root = $AE::FromHandle($win.Hwnd)
        $cur = $root.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuBar)))
        if (-not $cur) { Fail 'menu bar not found' }
        $parts = $Path -split '>'; $opened = @()
        for ($i = 0; $i -lt $parts.Count; $i++) {
            $found = $null; $c = $walker.GetFirstChild($cur)
            while ($c) { if ($c.Current.Name -ceq $parts[$i]) { $found = $c; break }; $c = $walker.GetNextSibling($c) }
            if (-not $found) { foreach ($o in $opened) { try { $o.Collapse() } catch { Write-Verbose $_ } }; Fail "menu item '$($parts[$i])' not found" }
            if (-not $found.Current.IsEnabled) { foreach ($o in $opened) { try { $o.Collapse() } catch { Write-Verbose $_ } }; Fail "menu item '$($parts[$i])' is disabled" }
            if ($i -lt $parts.Count - 1) {
                $e = $found.GetCurrentPattern($ECP); $e.Expand(); $opened += $e; Start-Sleep -Milliseconds 500; $cur = $found
            } else {
                $p = $found.GetCurrentPattern($IP); $p.Invoke()
            }
        }
        Out-Json ([ordered]@{ command = 'menu'; path = $Path; window = $win.Title })
    }
}
