// Win32 / MSAA / UI Automation helpers of the HomesKZ module (HomesKZ.psm1
// compiles this file with Add-Type). Every function takes a window handle the
// module has already checked to belong to a HomesKZ2 process.
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Accessibility;

namespace HomesKZ {
public static class Native {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, StringBuilder l);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, string l);
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, StringBuilder l, uint flags, uint ms, out IntPtr result);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint a, bool i, uint pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr VirtualAllocEx(IntPtr p, IntPtr a, UIntPtr s, uint t, uint pr);
    [DllImport("kernel32.dll")] static extern bool VirtualFreeEx(IntPtr p, IntPtr a, UIntPtr s, uint t);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool WriteProcessMemory(IntPtr p, IntPtr a, byte[] b, UIntPtr s, out UIntPtr w);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool ReadProcessMemory(IntPtr p, IntPtr a, byte[] b, UIntPtr s, out UIntPtr r);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr h, uint id, ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object o);

    public static uint Pid(IntPtr h) { uint p; GetWindowThreadProcessId(h, out p); return p; }
    public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
    // WM_GETTEXT, given up after 2 s (SMTO_ABORTIFHUNG) so a hung window cannot hang the caller.
    public static string Text(IntPtr h) {
        var s = new StringBuilder(2048); IntPtr r;
        if (SendMessageTimeout(h, 0x000D, (IntPtr)2048, s, 0x0002, 2000, out r) == IntPtr.Zero) return "";
        return s.ToString();
    }
    public static List<IntPtr> TopWindows(uint pid) { var r = new List<IntPtr>(); EnumWindows((h, l) => { if (Pid(h) == pid && IsWindowVisible(h)) r.Add(h); return true; }, IntPtr.Zero); return r; }
    public static List<IntPtr> Children(IntPtr parent) { var r = new List<IntPtr>(); EnumChildWindows(parent, (h, l) => { r.Add(h); return true; }, IntPtr.Zero); return r; }
    public static int[] Rect(IntPtr h) { RECT r; GetWindowRect(h, out r); return new int[] { r.L, r.T, r.R - r.L, r.B - r.T }; }
    static IAccessible Acc(IntPtr h) { Guid g = new Guid("618736E0-3C3D-11CF-810C-00AA00389B71"); object o; return AccessibleObjectFromWindow(h, 0xFFFFFFFC, ref g, out o) == 0 ? (IAccessible)o : null; }

    // MSAA default action ("押す"); returns true if called without error.
    static bool AccPress(IntPtr h) { try { var a = Acc(h); if (a == null) return false; a.accDoDefaultAction(0); return true; } catch { return false; } }
    // The MSAA role and state of a window's own object (CHILDID_SELF), or -1 if
    // MSAA is not available. The check boxes and radio buttons of HomesKZ2 tell
    // whether they are on only this way (BM_GETCHECK gives 0, UI Automation a
    // Pane): role 44 check box, 45 radio button, 43 push button; state 0x10 checked.
    public static int AccRole(IntPtr h) { return AccInt(h, true); }
    public static int AccState(IntPtr h) { return AccInt(h, false); }
    static int AccInt(IntPtr h, bool role) {
        try {
            var a = Acc(h);
            if (a == null) return -1;
            return Convert.ToInt32(role ? a.get_accRole(0) : a.get_accState(0));
        }
        catch (COMException) { return -1; }        // the window went away or does not answer
        catch (InvalidCastException) { return -1; } // a role given as a string, not a number
    }
    static void BmClick(IntPtr h) { SendMessage(h, 0x00F5, IntPtr.Zero, IntPtr.Zero); } // BM_CLICK

    // Runs an action on another thread and waits at most ms. HomesKZ2 does not
    // return from a press or a menu command that opens a modal dialog until the
    // dialog closes, so the caller must not wait for it. Returns true if the
    // action finished; rethrows its exception if it failed.
    public static bool Within(Action action, int ms) {
        Exception err = null;
        var t = new System.Threading.Thread(() => { try { action(); } catch (Exception e) { err = e; } });
        t.IsBackground = true;
        t.SetApartmentState(System.Threading.ApartmentState.STA);
        t.Start();
        bool done = t.Join(ms);
        if (done && err != null) throw err;
        return done;
    }
    // Press: the MSAA default action, or BM_CLICK if MSAA is not available.
    // method is "msaa" or "bm_click"; returns whether the press finished in ms.
    public static bool PressWithin(IntPtr h, int ms, out string method) {
        string m = "msaa";
        bool done = Within(() => { if (!AccPress(h)) { m = "bm_click"; BmClick(h); } }, ms);
        method = m;
        return done;
    }
    // The texts of the status bar directly under a window, through UI Automation,
    // given up after ms (UI Automation can hang on a window that is busy).
    // Children only: searching the descendants of a file dialog walks the shell
    // view and can take minutes. Null if it did not finish in time.
    public static string[] StatusTexts(IntPtr h, int ms) {
        var r = new List<string>();
        bool done = Within(() => {
            var AE = System.Windows.Automation.AutomationElement.FromHandle(h);
            var bar = AE.FindFirst(System.Windows.Automation.TreeScope.Children,
                new System.Windows.Automation.PropertyCondition(System.Windows.Automation.AutomationElement.ControlTypeProperty, System.Windows.Automation.ControlType.StatusBar));
            if (bar == null) return;
            var w = System.Windows.Automation.TreeWalker.ControlViewWalker;
            for (var c = w.GetFirstChild(bar); c != null; c = w.GetNextSibling(c)) { if (!string.IsNullOrEmpty(c.Current.Name)) lock (r) r.Add(c.Current.Name); }
        }, ms);
        if (!done) return null;
        return r.ToArray();
    }
    // A UI Automation Invoke (a menu item), waited for at most ms as in Within.
    public static bool InvokeWithin(System.Windows.Automation.InvokePattern p, int ms) {
        return Within(() => p.Invoke(), ms);
    }
    // Invokes (UI Automation) the descendant of a window named name that can be
    // invoked, such as a button of a WinForms tool strip (not a window of its
    // own, so Win32 and MSAA do not see it). False if there is none; the Invoke
    // is waited for at most ms as in Within.
    public static bool InvokeNamed(IntPtr h, string name, int ms) {
        var AE = System.Windows.Automation.AutomationElement.FromHandle(h);
        var e = AE.FindFirst(System.Windows.Automation.TreeScope.Descendants, new System.Windows.Automation.AndCondition(
            new System.Windows.Automation.PropertyCondition(System.Windows.Automation.AutomationElement.NameProperty, name),
            new System.Windows.Automation.PropertyCondition(System.Windows.Automation.AutomationElement.IsInvokePatternAvailableProperty, true)));
        if (e == null) return false;
        var p = (System.Windows.Automation.InvokePattern)e.GetCurrentPattern(System.Windows.Automation.InvokePattern.Pattern);
        Within(() => p.Invoke(), ms);
        return true;
    }

    static bool IsEdit(string c) { c = c.ToUpperInvariant(); return c == "EDIT" || c.Contains(".EDIT."); }
    static bool IsCombo(string c) { return c.ToUpperInvariant().Contains("COMBOBOX"); }
    static IntPtr FindEdit(IntPtr parent) {
        foreach (IntPtr h in Children(parent)) { if (IsEdit(Cls(h))) return h; }
        return IntPtr.Zero;
    }
    // The field a label names: among the label's visible siblings that are edit
    // boxes (combo: false) or combo boxes (combo: true), the nearest one to the
    // right of the label on the same line or below it. An edit box inside a combo
    // box (as in the file dialogs) counts as an edit box. Zero if there is none.
    // (WinForms creates labels and fields in reverse order, so the order of the
    // windows does not tell which field a label belongs to.)
    public static IntPtr FieldNear(IntPtr label, bool combo) {
        IntPtr parent = GetParent(label); RECT l; GetWindowRect(label, out l);
        IntPtr best = IntPtr.Zero; long bestScore = long.MaxValue;
        foreach (IntPtr h in Children(parent)) {
            if (GetParent(h) != parent || h == label || !IsWindowVisible(h)) continue;
            string c = Cls(h); IntPtr target = IntPtr.Zero;
            if (combo) { if (IsCombo(c)) target = h; }
            else if (IsEdit(c)) target = h;
            else if (IsCombo(c)) target = FindEdit(h);
            if (target == IntPtr.Zero) continue;
            RECT r; GetWindowRect(h, out r);
            long score;
            if (r.T < l.B && r.B > l.T && r.L >= l.R - 4) score = r.L - l.R;                 // same line, to the right
            else if (r.T >= l.T + 2) score = 10000 + (r.T - l.B) * 4 + Math.Abs(r.L - l.L);   // below
            else continue;
            if (score < bestScore) { bestScore = score; best = target; }
        }
        return best;
    }
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    // The style of a window (GWL_STYLE), such as ES_READONLY of an edit box.
    public static int Style(IntPtr h) { return GetWindowLong(h, -16); }
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int i);
    // The width of the vertical scroll bar a window draws in its frame (WS_VSCROLL), or 0.
    public static int FrameVScrollWidth(IntPtr h) {
        return (GetWindowLong(h, -16) & 0x00200000) != 0 ? GetSystemMetrics(2) : 0; // GWL_STYLE, WS_VSCROLL, SM_CXVSCROLL
    }
    // WM_CLOSE, posted: what the close box of the window does, without waiting for it.
    public static bool PostClose(IntPtr h) { return PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero); }
    // A left click at a point of one window, given in its client coordinates,
    // posted to that window only (not input to the desktop). For controls that
    // draw themselves and expose nothing to UI Automation or MSAA.
    public static void PostClick(IntPtr h, int x, int y) {
        IntPtr lp = (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF));
        PostMessage(h, 0x0200, IntPtr.Zero, lp);       // WM_MOUSEMOVE
        PostMessage(h, 0x0201, (IntPtr)0x0001, lp);    // WM_LBUTTONDOWN, MK_LBUTTON
        PostMessage(h, 0x0202, IntPtr.Zero, lp);       // WM_LBUTTONUP
    }

    // A double click with the left button in a window, posted to that window only.
    public static void PostDoubleClick(IntPtr h, int x, int y) {
        PostMessage(h, 0x0203, (IntPtr)0x0001, (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF)));  // WM_LBUTTONDBLCLK
    }
    // A right click at a point of one window (client coordinates), posted to it
    // only, as PostClick: opens the context menu of what is under the point.
    public static void PostRightClick(IntPtr h, int x, int y) {
        IntPtr lp = (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF));
        PostMessage(h, 0x0200, IntPtr.Zero, lp);       // WM_MOUSEMOVE
        PostMessage(h, 0x0204, (IntPtr)0x0002, lp);    // WM_RBUTTONDOWN, MK_RBUTTON
        PostMessage(h, 0x0205, IntPtr.Zero, lp);       // WM_RBUTTONUP
    }
    // The mouse moved to a point of one window (client coordinates), posted to it.
    public static void PostMove(IntPtr h, int x, int y) {
        PostMessage(h, 0x0200, IntPtr.Zero, (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF)));
    }
    [DllImport("oleacc.dll")] static extern int AccessibleChildren(IAccessible a, int start, int count, [Out] object[] children, out int obtained);
    // The menu items (MSAA role 12) of a window's client object and its
    // descendants (2 levels), without the invisible ones (STATE_SYSTEM_INVISIBLE):
    // a WinForms context menu lists the items it hides for the clicked thing
    // too (UI Automation even shows them), MSAA marks them.
    static void MenuItems(IAccessible a, int depth, List<KeyValuePair<IAccessible, object>> r) {
        int n = a.accChildCount; if (n <= 0) return;
        var kids = new object[n]; int got;
        if (AccessibleChildren(a, 0, n, kids, out got) < 0) return; // S_FALSE: fewer than counted
        for (int i = 0; i < got; i++) {
            IAccessible ca = kids[i] as IAccessible;
            IAccessible owner = ca ?? a; object id = ca != null ? (object)0 : kids[i];
            int role = -1, state = 0;
            try { role = Convert.ToInt32(owner.get_accRole(id)); state = Convert.ToInt32(owner.get_accState(id)); } catch (Exception) { continue; }
            if (role == 12) { if ((state & 0x8000) == 0) r.Add(new KeyValuePair<IAccessible, object>(owner, id)); }
            else if (ca != null && depth > 0) MenuItems(ca, depth - 1, r);
        }
    }
    // The simple children of a window's client object (MSAA), such as the items
    // of the folder tree (SysTreeView32) of 「フォルダーの参照」, which UI
    // Automation shows as one Pane: "id<TAB>role<TAB>state<TAB>value<TAB>name"
    // each (for a tree item the value is its depth, the state 0x200 expanded,
    // 0x400 collapsed, 0x2 selected). The ids are given again when an item opens
    // or closes. Read on a thread of its own and given up after ms: null then.
    public static string[] AccItems(IntPtr h, int ms) {
        string[] result = null;
        if (!Within(() => {
            var r = new List<string>();
            IAccessible a = null; int n = 0;
            // A tree being rebuilt can refuse the call: null (read again later).
            try { a = Acc(h); if (a != null) n = a.accChildCount; } catch (Exception) { return; }
            if (a != null) {
                var kids = new object[Math.Max(n, 0)]; int got = 0;
                if (n > 0 && AccessibleChildren(a, 0, n, kids, out got) < 0) got = 0;
                for (int i = 0; i < got; i++) {
                    if (kids[i] is IAccessible) continue;   // not a simple item
                    object id = kids[i];
                    try {
                        string name = a.get_accName(id) ?? "";
                        string value = ""; try { value = a.get_accValue(id) ?? ""; } catch (Exception) { }
                        int role = Convert.ToInt32(a.get_accRole(id)), state = Convert.ToInt32(a.get_accState(id));
                        r.Add(Convert.ToInt32(id) + "\t" + role + "\t" + state + "\t" + value.Replace("\t", " ") + "\t" + name.Replace("\t", " "));
                    } catch (Exception) {
                        // Kept in its place with nothing known (no depth): not passed over.
                        try { r.Add(Convert.ToInt32(id) + "\t0\t0\t\t"); } catch (Exception) { }
                    }
                }
            }
            result = r.ToArray();
        }, ms)) return null;
        return result;
    }
    // accSelect(SELFLAG_TAKEFOCUS | SELFLAG_TAKESELECTION) of the child id of a
    // window's client object: selects a tree item (which also opens it). Given
    // up after ms; true if it was called without error.
    public static bool AccSelect(IntPtr h, int id, int ms) {
        bool ok = false;
        Within(() => { try { var a = Acc(h); if (a != null) { a.accSelect(3, id); ok = true; } } catch (COMException) { } catch (ArgumentException) { } }, ms);
        return ok;
    }
    static List<KeyValuePair<IAccessible, object>> MenuItemList(IntPtr h) {
        var r = new List<KeyValuePair<IAccessible, object>>();
        var a = Acc(h); if (a != null) MenuItems(a, 2, r);
        return r;
    }
    // The names of the visible menu items of a menu window (MSAA), read on a
    // thread of its own and given up after ms (MSAA calls to a busy process can
    // block): null then.
    public static string[] MenuItemNames(IntPtr h, int ms) {
        var r = new List<string>();
        bool done = Within(() => {
            foreach (var kv in MenuItemList(h)) { string n = null; try { n = kv.Key.get_accName(kv.Value); } catch (Exception) { } lock (r) r.Add(n ?? ""); }
        }, ms);
        if (!done) return null;
        return r.ToArray();
    }
    // Chooses the visible item named name of a menu window (MSAA default
    // action). False if there is no such item. The lookup and the action run on
    // one thread (the MSAA objects of another process belong to the apartment
    // that got them): the lookup is waited for up to 10 s (else a
    // TimeoutException, and the item is not chosen later), the action up to ms
    // as in Within (it may open a modal window and not return).
    public static bool MenuChoose(IntPtr h, string name, int ms) {
        var searched = new System.Threading.ManualResetEvent(false);
        bool found = false, cancelled = false; Exception err = null; object gate = new object();
        var t = new System.Threading.Thread(() => {
            try {
                foreach (var kv in MenuItemList(h)) {
                    string n = null; try { n = kv.Key.get_accName(kv.Value); } catch (Exception) { }
                    if (n != name) continue;
                    lock (gate) { if (cancelled) return; found = true; }
                    searched.Set();
                    // Chosen: an error of the call itself (the menu closing as it runs)
                    // does not tell that the command did not run; the caller checks.
                    try { kv.Key.accDoDefaultAction(kv.Value); } catch (Exception) { }
                    return;
                }
            }
            catch (Exception e) { err = e; }
            finally { searched.Set(); }
        });
        t.IsBackground = true;
        t.SetApartmentState(System.Threading.ApartmentState.STA);
        t.Start();
        if (!searched.WaitOne(10000)) {
            lock (gate) { if (!found) { cancelled = true; throw new TimeoutException("the menu items could not be read (MSAA) within 10 s"); } }
        }
        bool done = t.Join(ms);
        if (done && err != null) throw err;
        return found;
    }
    // Scrolls a view whose scroll bar is the control bar, a child of parent, by
    // one step: posts WM_HSCROLL or WM_VSCROLL (lParam: the bar) to the parent
    // with SB_LINEUP / SB_LINEDOWN (page: SB_PAGEUP / SB_PAGEDOWN). HomesKZ2
    // moves the bar's pos and redraws the view only when it handles it.
    public static void ScrollStep(IntPtr parent, IntPtr bar, bool across, bool down, bool page) {
        int code = (page ? 2 : 0) + (down ? 1 : 0);
        PostMessage(parent, across ? 0x0114u : 0x0115u, (IntPtr)code, bar);
    }
    // Whether the thread of a window has handled the messages posted to it
    // before: WM_NULL sent and answered within ms (SMTO_NORMAL: a thread busy
    // for long, which Windows calls hung, is still waited for until ms).
    public static bool Idle(IntPtr h, int ms) {
        IntPtr r;
        return SendMessageTimeout(h, 0x0000, IntPtr.Zero, null, 0x0000, (uint)ms, out r) != IntPtr.Zero;
    }
    [StructLayout(LayoutKind.Sequential)] struct SCROLLINFO { public uint cbSize, fMask; public int nMin, nMax; public uint nPage; public int nPos, nTrackPos; }
    [DllImport("user32.dll")] static extern bool GetScrollInfo(IntPtr h, int bar, ref SCROLLINFO si);
    // A scroll bar control (SB_CTL): { min, max, page, pos }, or null if it does not tell.
    public static int[] ScrollInfo(IntPtr h) {
        var si = new SCROLLINFO(); si.cbSize = (uint)Marshal.SizeOf(typeof(SCROLLINFO)); si.fMask = 0x17; // SIF_RANGE | SIF_PAGE | SIF_POS
        if (!GetScrollInfo(h, 2, ref si)) return null;
        return new int[] { si.nMin, si.nMax, (int)si.nPage, si.nPos };
    }
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
    // The size of a window's client area: { width, height }.
    public static int[] ClientSize(IntPtr h) { RECT r; GetClientRect(h, out r); return new int[] { r.R - r.L, r.B - r.T }; }
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] static extern int GetDeviceCaps(IntPtr dc, int i);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    // The real DPI of the screen (LOGPIXELSX of the screen's DC), read with the
    // thread made per-monitor DPI-aware for the read: a process that is not
    // DPI-aware is told 96 at every scaling. On Windows before 10 1607 (no
    // SetThreadDpiAwarenessContext), what the process is told.
    public static int SystemDpi() {
        IntPtr old = IntPtr.Zero; bool set = false;
        // PER_MONITOR_AWARE_V2, else PER_MONITOR_AWARE, else SYSTEM_AWARE (Windows 10 1607, 1703).
        try {
            foreach (int ctx in new int[] { -4, -3, -2 }) {
                old = SetThreadDpiAwarenessContext((IntPtr)ctx);
                if (old != IntPtr.Zero) { set = true; break; }
            }
        }
        catch (EntryPointNotFoundException) { }
        try {
            IntPtr dc = GetDC(IntPtr.Zero);
            try { return GetDeviceCaps(dc, 88); } finally { ReleaseDC(IntPtr.Zero, dc); }
        }
        finally { if (set) SetThreadDpiAwarenessContext(old); }
    }
    [DllImport("shcore.dll")] static extern int SetProcessDpiAwareness(int value);
    [DllImport("shcore.dll")] static extern int GetProcessDpiAwareness(IntPtr process, out int value);
    static bool dpiUnaware;
    // True once this process is kept not DPI-aware (KeepDpiUnaware).
    public static bool DpiUnaware { get { return dpiUnaware; } }
    // Keeps this process not DPI-aware, as HomesKZ2 is: Windows then tells both the
    // same pixels (those of 100 %) at every scaling. Without it, UI Automation makes
    // the process DPI-aware when first used, and every size read after that is
    // scaled (Ver.5.20 at 125 %, docs/survey-results.md 53). It can be set once in a
    // process, before anything else set it; false when that came too late.
    public static bool KeepDpiUnaware() {
        try {
            int hr = SetProcessDpiAwareness(0);   // PROCESS_DPI_UNAWARE; E_ACCESSDENIED: set already
            int now;
            dpiUnaware = (hr == 0 || hr == unchecked((int)0x80070005)) && GetProcessDpiAwareness(IntPtr.Zero, out now) == 0 && now == 0;
        }
        catch (DllNotFoundException) { dpiUnaware = false; }
        catch (EntryPointNotFoundException) { dpiUnaware = false; }
        return dpiUnaware;
    }
    [DllImport("user32.dll", SetLastError=true)] static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern int GetDIBits(IntPtr dc, IntPtr bmp, uint start, uint lines, [Out] byte[] bits, byte[] info, uint usage);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    // Why the last ClientImage returned null (for the errors of the module).
    public static string LastImageError = "";
    // The pixels of the client area of one window as HomesKZ2 draws it
    // (PrintWindow: the window is asked to paint into memory, so nothing on
    // the desktop is read): 32-bit BGRA rows from the top, or null. A child
    // window that does not paint itself this way is taken from the image of
    // its top-level window. Kept in this process only, to tell whether a
    // drawing changed.
    public static byte[] ClientImage(IntPtr h) {
        LastImageError = "";
        RECT r; GetClientRect(h, out r);
        int w = r.R - r.L, ht = r.B - r.T;
        if (w <= 0 || ht <= 0) { LastImageError = "the window has no client area"; return null; }
        byte[] bits = Paint(h, w, ht, 1, 0, 0);                    // PW_CLIENTONLY
        // A window that does not paint for PrintWindow gives a bitmap of one
        // color (black) although PrintWindow succeeds: then the root is tried.
        if (bits != null && !Plain(bits)) return bits;
        if (bits != null) LastImageError = "the window painted nothing for PrintWindow";
        IntPtr root = GetAncestor(h, 2);                            // GA_ROOT
        if (root == IntPtr.Zero || root == h) return null;
        RECT rr; GetWindowRect(root, out rr);
        POINT p = new POINT(); ClientToScreen(h, ref p);
        bits = Paint(root, w, ht, 0, p.X - rr.L, p.Y - rr.T, rr.R - rr.L, rr.B - rr.T);
        if (bits == null) return null;
        if (Plain(bits)) { LastImageError = "the window painted nothing for PrintWindow, also through its top-level window"; return null; }
        LastImageError = "";                                        // the error of the child's own attempt
        return bits;
    }
    // Whether every pixel of the bits has the same color.
    static bool Plain(byte[] bits) {
        for (int i = 4; i + 3 < bits.Length; i += 4)
            if (bits[i] != bits[0] || bits[i + 1] != bits[1] || bits[i + 2] != bits[2]) return false;
        return true;
    }
    // PrintWindow of $h into a bitmap of fw x fh (its own size if 0), and the
    // part w x ht at x, y of it.
    static byte[] Paint(IntPtr h, int w, int ht, uint flags, int x, int y, int fw = 0, int fh = 0) {
        if (fw == 0) { fw = w; fh = ht; }
        if (x < 0 || y < 0 || x + w > fw || y + ht > fh) { LastImageError = "the child is outside its top-level window"; return null; }
        IntPtr screen = GetDC(IntPtr.Zero);
        IntPtr dc = CreateCompatibleDC(screen);
        IntPtr bmp = CreateCompatibleBitmap(screen, fw, fh);
        IntPtr old = SelectObject(dc, bmp);
        try {
            if (!PrintWindow(h, dc, flags)) { LastImageError = "PrintWindow failed (" + Marshal.GetLastWin32Error() + ")"; return null; }
            SelectObject(dc, old);
            var info = new byte[44]; // BITMAPINFOHEADER (+ room): 32 bpp, top-down, BI_RGB
            BitConverter.GetBytes(40).CopyTo(info, 0);
            BitConverter.GetBytes(fw).CopyTo(info, 4);
            BitConverter.GetBytes(-fh).CopyTo(info, 8);
            BitConverter.GetBytes((short)1).CopyTo(info, 12);
            BitConverter.GetBytes((short)32).CopyTo(info, 14);
            var all = new byte[fw * fh * 4];
            if (GetDIBits(screen, bmp, 0, (uint)fh, all, info, 0) != fh) { LastImageError = "GetDIBits failed"; return null; }
            if (fw == w && fh == ht) return all;
            var bits = new byte[w * ht * 4];
            for (int row = 0; row < ht; row++) Buffer.BlockCopy(all, ((y + row) * fw + x) * 4, bits, row * w * 4, w * 4);
            return bits;
        } finally {
            SelectObject(dc, old); DeleteObject(bmp); DeleteDC(dc); ReleaseDC(IntPtr.Zero, screen);
        }
    }
    // The number of pixels that differ between two images of ClientImage (-1
    // if they are not of the same size).
    public static int ImageDiff(byte[] a, byte[] b) {
        if (a == null || b == null || a.Length != b.Length) return -1;
        int n = 0;
        for (int i = 0; i < a.Length; i += 4)
            if (a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2]) n++;
        return n;
    }
    // As ImageDiff, of images of the given width, only left of x = right.
    public static int ImageDiffLeft(byte[] a, byte[] b, int width, int right) {
        if (a == null || b == null || a.Length != b.Length || width <= 0) return -1;
        int n = 0;
        for (int i = 0; i < a.Length; i += 4)
            if (i / 4 % width < right && (a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2])) n++;
        return n;
    }
    // The sum of the colors of an image of ClientImage of the given width within
    // r px of (x, y): smaller is darker.
    public static long ImageSum(byte[] a, int width, int x, int y, int r) {
        long n = 0;
        if (a == null || width <= 0) return n;
        int h = a.Length / 4 / width;
        for (int row = Math.Max(0, y - r); row <= Math.Min(h - 1, y + r); row++)
            for (int col = Math.Max(0, x - r); col <= Math.Min(width - 1, x + r); col++) {
                int i = (row * width + col) * 4;
                n += a[i] + a[i + 1] + a[i + 2];
            }
        return n;
    }
    // Whether the rows y0 to y1 - 1 of an image (ClientImage) of the given
    // width all have one color (nothing drawn there, such as below the last row
    // of a table). The left 2 px (border) and the right 24 px (a scroll bar
    // drawn in the table) are left out.
    public static bool BandPlain(byte[] bits, int width, int y0, int y1) {
        if (bits == null || width <= 26) return false;
        int h = bits.Length / 4 / width;
        y0 = Math.Max(0, y0); y1 = Math.Min(h, y1);
        if (y1 <= y0) return false;
        int first = (y0 * width + 2) * 4;
        for (int y = y0; y < y1; y++)
            for (int x = 2; x < width - 24; x++) {
                int i = (y * width + x) * 4;
                if (bits[i] != bits[first] || bits[i + 1] != bits[first + 1] || bits[i + 2] != bits[first + 2]) return false;
            }
        return true;
    }
    // Whether image b is image a moved up by dy rows below the row top (as a
    // table scrolled by dy px under its heading), comparing what both show.
    // The right 24 px (a scroll bar drawn in the table, whose thumb moves) and
    // the left 2 px and the bottom 3 px (borders) are left out.
    public static bool ShiftedUp(byte[] a, byte[] b, int width, int top, int dy) {
        if (a == null || b == null || a.Length != b.Length || width <= 26) return false;
        int h = a.Length / 4 / width;
        if (top + 4 + dy >= h - 3) return false;
        // From 4 px below top (the heading's height is known only roughly) to
        // 3 px above the bottom (a border).
        for (int y = top + 4; y < h - dy - 3; y++) {
            int ib = y * width * 4, ia = (y + dy) * width * 4;
            for (int x = 2 * 4; x < (width - 24) * 4; x += 4)
                if (a[ia + x] != b[ib + x] || a[ia + x + 1] != b[ib + x + 1] || a[ia + x + 2] != b[ib + x + 2]) return false;
        }
        return true;
    }
    // The width of the client area of a window.
    public static int ClientWidth(IntPtr h) { RECT r; GetClientRect(h, out r); return r.R - r.L; }
    // A key pressed on one window (WM_KEYDOWN / WM_KEYUP posted to it).
    public static void PostKey(IntPtr h, int vk) {
        PostMessage(h, 0x0100, (IntPtr)vk, (IntPtr)1);
        PostMessage(h, 0x0101, (IntPtr)vk, (IntPtr)unchecked((int)0xC0000001));
    }
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool GetKeyboardState(byte[] state);
    [DllImport("user32.dll")] static extern bool SetKeyboardState(byte[] state);
    // Ctrl+C sent to one window (a cell of a table that HomesKZ2 draws, such
    // as those of 「許容応力度計算　入力不備チェック」, which copies the selected
    // cell; docs/survey-results.md 26). The window reads Ctrl with GetKeyState,
    // which keys sent as messages do not change, so this thread joins the input
    // of the window's thread (AttachThreadInput), sets Ctrl down in the keyboard
    // state they then share, sends the keys (SendMessage: posted, they copied
    // only every other time on Ver.5.20), waits until the window is idle (at
    // most ms), and puts the state back. Nothing is sent to the desktop. False
    // if the input could not be joined.
    public static bool SendCopy(IntPtr h, int ms) {
        uint pid; uint target = GetWindowThreadProcessId(h, out pid), me = GetCurrentThreadId();
        if (target == 0 || !AttachThreadInput(me, target, true)) return false;
        var old = new byte[256];
        bool idle = true, set = false;
        try {
            if (!GetKeyboardState(old)) return false;   // the state could not be read: nothing set
            var ctrl = (byte[])old.Clone(); ctrl[0x11] = 0x80; ctrl[0xA2] = 0x80;   // VK_CONTROL, VK_LCONTROL
            SetKeyboardState(ctrl); set = true;
            // Each with a timeout (SMTO_ABORTIFHUNG): a busy HomesKZ2 does not hold this thread.
            IntPtr r; bool ok = true;
            ok &= SendMessageTimeout(h, 0x0100, (IntPtr)0x11, null, 0x0002, (uint)ms, out r) != IntPtr.Zero;   // WM_KEYDOWN Ctrl
            ok &= ok && SendMessageTimeout(h, 0x0100, (IntPtr)0x43, null, 0x0002, (uint)ms, out r) != IntPtr.Zero;   // 'C'
            SendMessageTimeout(h, 0x0101, (IntPtr)0x43, null, 0x0002, (uint)ms, out r);                          // WM_KEYUP
            SendMessageTimeout(h, 0x0101, (IntPtr)0x11, null, 0x0002, (uint)ms, out r);
            if (!ok) return false;
        } finally {
            // The keys handled (also after a timeout: they may still be queued)
            // before Ctrl is let go; only Ctrl is put back (other keys as they are now).
            // A key that timed out stays queued: up to 5 waits for it to be taken.
            if (set) {
                idle = false;
                for (int i = 0; i < 5 && !idle; i++) idle = Idle(h, ms);
                var now = new byte[256];
                if (GetKeyboardState(now)) { now[0x11] = old[0x11]; now[0xA2] = old[0xA2]; SetKeyboardState(now); }
                else SetKeyboardState(old);
            }
            AttachThreadInput(me, target, false);
        }
        return idle;   // the keys were handled, and HomesKZ2 answered after them
    }
    [DllImport("user32.dll", SetLastError=true)] static extern bool OpenClipboard(IntPtr owner);
    [DllImport("user32.dll")] static extern bool CloseClipboard();
    [DllImport("user32.dll")] static extern bool EmptyClipboard();
    [DllImport("user32.dll")] static extern IntPtr GetClipboardData(uint format);
    [DllImport("user32.dll")] static extern IntPtr SetClipboardData(uint format, IntPtr mem);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalAlloc(uint flags, UIntPtr bytes);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr mem);
    [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr mem);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalFree(IntPtr mem);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr CreateWindowEx(int exStyle, string cls, string name, int style, int x, int y, int w, int hgt, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    static IntPtr clipOwner = IntPtr.Zero;
    [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr h);
    // Destroys the owner window of the clipboard, after each use (this thread
    // does not answer its messages, which another app's EmptyClipboard would
    // wait for; the text put there stays).
    public static void ReleaseClipOwner() { if (clipOwner != IntPtr.Zero) { DestroyWindow(clipOwner); clipOwner = IntPtr.Zero; } }
    // The clipboard opened with an owner: a message-only window of this
    // process (with no owner, EmptyClipboard makes SetClipboardData fail).
    static bool OpenClip() {
        if (clipOwner == IntPtr.Zero || !IsWindow(clipOwner)) clipOwner = CreateWindowEx(0, "STATIC", "HomesKZ clipboard", 0, 0, 0, 0, 0, (IntPtr)(-3), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);   // HWND_MESSAGE
        for (int i = 0; i < 20; i++) { if (OpenClipboard(clipOwner)) return true; System.Threading.Thread.Sleep(50); }
        return false;
    }
    [DllImport("user32.dll")] static extern uint EnumClipboardFormats(uint format);
    // Whether the clipboard holds text (with, at most, registered formats
    // such as HTML Format that go with copied text) or nothing (1), something
    // else, such as an image or files (0), or could not be opened (-1).
    public static int ClipOnlyText() {
        if (!OpenClip()) return -1;
        try {
            bool text = false, other = false, registered = false;
            for (uint f = EnumClipboardFormats(0); f != 0; f = EnumClipboardFormats(f)) {
                if (f == 13) text = true;
                else if (f == 1 || f == 7 || f == 16) { }                // CF_TEXT, CF_OEMTEXT, CF_LOCALE
                else if (f >= 0xC000) registered = true;
                else other = true;
            }
            if (other || (registered && !text)) return 0;
            return 1;
        } finally { CloseClipboard(); ReleaseClipOwner(); }
    }
    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] static extern IntPtr GetClipboardOwner();
    // The process of the window that owns the clipboard (0: none).
    public static uint ClipOwnerPid() { IntPtr o = GetClipboardOwner(); return o == IntPtr.Zero ? 0 : Pid(o); }
    // The number that changes with each change of the clipboard.
    public static uint ClipSeq() { return GetClipboardSequenceNumber(); }
    // The text on the clipboard (CF_UNICODETEXT): "" if none, null if the
    // clipboard could not be opened.
    public static string ClipboardText() {
        if (!OpenClip()) return null;
        try {
            IntPtr m = GetClipboardData(13);
            if (m == IntPtr.Zero) return "";
            IntPtr p = GlobalLock(m);
            if (p == IntPtr.Zero) return "";
            try { return Marshal.PtrToStringUni(p) ?? ""; } finally { GlobalUnlock(m); }
        } finally { CloseClipboard(); ReleaseClipOwner(); }
    }
    // Puts the text on the clipboard (empties it for null or ""). False if the
    // clipboard could not be opened.
    public static bool SetClipboardText(string text) {
        if (!OpenClip()) return false;
        try {
            EmptyClipboard();
            if (string.IsNullOrEmpty(text)) return true;
            byte[] b = Encoding.Unicode.GetBytes(text + "\0");
            IntPtr m = GlobalAlloc(0x0002, (UIntPtr)b.Length);                    // GMEM_MOVEABLE
            if (m == IntPtr.Zero) return false;
            IntPtr p = GlobalLock(m);
            if (p == IntPtr.Zero) { GlobalFree(m); return false; }
            Marshal.Copy(b, 0, p, b.Length);
            GlobalUnlock(m);
            if (SetClipboardData(13, m) == IntPtr.Zero) { GlobalFree(m); return false; }
            return true;
        } finally { CloseClipboard(); ReleaseClipOwner(); }
    }
    // A turn of the mouse wheel on one window (WM_MOUSEWHEEL posted to it):
    // delta 120 per notch, negative to scroll down; the point is in screen coordinates.
    public static void PostWheel(IntPtr h, int delta, int screenX, int screenY) {
        IntPtr wp = (IntPtr)((delta & 0xFFFF) << 16);
        IntPtr lp = (IntPtr)(((screenY & 0xFFFF) << 16) | (screenX & 0xFFFF));
        PostMessage(h, 0x020A, wp, lp);
    }
    // Text typed into one window: WM_CHAR for each UTF-16 code unit, sent to it.
    // The Unicode SendMessageW: the default SendMessage above resolves to the
    // ANSI SendMessageA, which turns a character outside ASCII (Japanese) into
    // the code page's bytes, so the box shows other characters.
    [DllImport("user32.dll", EntryPoint="SendMessageW")] static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
    public static void SendChars(IntPtr h, string text) {
        foreach (char c in text) SendMessageW(h, 0x0102, (IntPtr)c, (IntPtr)1);
    }
    // List box items.
    public static string[] ListItems(IntPtr h) {
        int n = (int)SendMessage(h, 0x018B, IntPtr.Zero, IntPtr.Zero); // LB_GETCOUNT
        var r = new string[Math.Max(n, 0)];
        for (int i = 0; i < n; i++) {
            int len = (int)SendMessage(h, 0x018A, (IntPtr)i, IntPtr.Zero); // LB_GETTEXTLEN
            var s = new StringBuilder(Math.Max(len, 0) + 1); SendMessage(h, 0x0189, (IntPtr)i, s); r[i] = s.ToString(); // LB_GETTEXT
        }
        return r;
    }
    // Selects item i of a list box as a user would: LB_SETCURSEL, then
    // LBN_SELCHANGE to its parent (SelectedIndexChanged in WinForms).
    public static void ListSelect(IntPtr h, int i) {
        SendMessage(h, 0x0186, (IntPtr)i, IntPtr.Zero); // LB_SETCURSEL
        int id = GetDlgCtrlID(h);
        SendMessage(GetParent(h), 0x0111, (IntPtr)((1 << 16) | (id & 0xFFFF)), h); // WM_COMMAND, LBN_SELCHANGE
    }
    public static void SetText(IntPtr h, string text) { SendMessage(h, 0x000C, IntPtr.Zero, text); } // WM_SETTEXT

    // Combo box items, and selection with the notifications the owner listens to.
    public static string[] ComboItems(IntPtr h) {
        int n = (int)SendMessage(h, 0x0146, IntPtr.Zero, IntPtr.Zero); // CB_GETCOUNT
        var r = new string[Math.Max(n, 0)];
        for (int i = 0; i < n; i++) {
            int len = (int)SendMessage(h, 0x0149, (IntPtr)i, IntPtr.Zero); // CB_GETLBTEXTLEN
            var s = new StringBuilder(Math.Max(len, 0) + 1); SendMessage(h, 0x0148, (IntPtr)i, s); r[i] = s.ToString(); // CB_GETLBTEXT
        }
        return r;
    }
    public static int ComboCur(IntPtr h) { return (int)SendMessage(h, 0x0147, IntPtr.Zero, IntPtr.Zero); } // CB_GETCURSEL
    // The owner may answer a selection with a modal message box: wait at most ms.
    public static bool ComboSelectWithin(IntPtr h, int i, int ms) { return Within(() => ComboSelect(h, i), ms); }
    static void ComboSelect(IntPtr h, int i) {
        SendMessage(h, 0x014E, (IntPtr)i, IntPtr.Zero); // CB_SETCURSEL
        int id = GetDlgCtrlID(h);
        // As a selection by the user: CBN_SELCHANGE (SelectedIndexChanged in WinForms),
        // then CBN_SELENDOK (SelectionChangeCommitted in WinForms).
        SendMessage(GetParent(h), 0x0111, (IntPtr)((1 << 16) | (id & 0xFFFF)), h); // WM_COMMAND, CBN_SELCHANGE
        SendMessage(GetParent(h), 0x0111, (IntPtr)((9 << 16) | (id & 0xFFFF)), h); // WM_COMMAND, CBN_SELENDOK
    }

    // --- SysTabControl32 (64-bit target) ---
    const uint TCM_GETITEMCOUNT = 0x1304, TCM_GETCURSEL = 0x130B, TCM_SETCURSEL = 0x130C, TCM_SETCURFOCUS = 0x1330, TCM_GETITEMW = 0x133C;
    // Reads of the tabs wait 2 s at most (a busy UI thread would block SendMessage): throws then.
    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW")] static extern IntPtr SendMessageTimeoutP(IntPtr h, uint m, IntPtr w, IntPtr l, uint flags, uint ms, out IntPtr result);
    static IntPtr SendRead(IntPtr h, uint m, IntPtr w, IntPtr l) {
        IntPtr r;
        if (SendMessageTimeoutP(h, m, w, l, 0x0002, 2000, out r) == IntPtr.Zero) throw new Exception("the window did not answer within 2 s (message 0x" + m.ToString("x") + ")"); // SMTO_ABORTIFHUNG
        return r;
    }
    public static int TabCount(IntPtr tab) { return (int)SendRead(tab, TCM_GETITEMCOUNT, IntPtr.Zero, IntPtr.Zero); }
    public static int TabCur(IntPtr tab) { return (int)SendRead(tab, TCM_GETCURSEL, IntPtr.Zero, IntPtr.Zero); }
    // Memory in another process: fail rather than send it a bad pointer.
    static IntPtr Alloc(IntPtr hp, int size) {
        IntPtr mem = VirtualAllocEx(hp, IntPtr.Zero, (UIntPtr)size, 0x3000, 0x04);
        if (mem == IntPtr.Zero) { CloseHandle(hp); throw new Exception("VirtualAllocEx failed: " + Marshal.GetLastWin32Error()); }
        return mem;
    }
    static void Write(IntPtr hp, IntPtr at, byte[] b) {
        UIntPtr w;
        if (!WriteProcessMemory(hp, at, b, (UIntPtr)b.Length, out w) || (int)w != b.Length) throw new Exception("WriteProcessMemory failed: " + Marshal.GetLastWin32Error());
    }
    static void Read(IntPtr hp, IntPtr at, byte[] b) {
        UIntPtr r;
        if (!ReadProcessMemory(hp, at, b, (UIntPtr)b.Length, out r) || (int)r != b.Length) throw new Exception("ReadProcessMemory failed: " + Marshal.GetLastWin32Error());
    }
    // The tab headings, read through a TCITEM placed in the target process.
    public static string[] TabLabels(IntPtr tab) {
        int n = TabCount(tab); var res = new string[n];
        IntPtr hp = OpenProcess(0x0008 | 0x0010 | 0x0020 | 0x0400, false, Pid(tab)); // VM_OPERATION|VM_READ|VM_WRITE|QUERY_INFORMATION
        if (hp == IntPtr.Zero) throw new Exception("OpenProcess failed");
        const int STRUCT = 40, TEXTOFF = 64, CCH = 260, SIZE = TEXTOFF + CCH * 2;
        IntPtr mem = Alloc(hp, SIZE);
        try {
            for (int i = 0; i < n; i++) {
                var b = new byte[STRUCT];
                BitConverter.GetBytes((uint)0x0001).CopyTo(b, 0);                    // mask = TCIF_TEXT
                BitConverter.GetBytes((long)mem + TEXTOFF).CopyTo(b, 16);            // pszText
                BitConverter.GetBytes(CCH).CopyTo(b, 24);                            // cchTextMax
                Write(hp, mem, b);
                Write(hp, mem + TEXTOFF, new byte[CCH * 2]);
                // Blocking: a timed-out send would stay queued and write into the freed memory.
                // TabCount above already waited for an answer (2 s at most).
                SendMessage(tab, TCM_GETITEMW, (IntPtr)i, mem);
                var t = new byte[CCH * 2]; Read(hp, mem + TEXTOFF, t);
                var s = Encoding.Unicode.GetString(t); int z = s.IndexOf('\0'); res[i] = z >= 0 ? s.Substring(0, z) : s;
            }
        } finally { VirtualFreeEx(hp, mem, UIntPtr.Zero, 0x8000); CloseHandle(hp); }
        return res;
    }
    public static void TabFocus(IntPtr tab, int i) { SendMessage(tab, TCM_SETCURFOCUS, (IntPtr)i, IntPtr.Zero); }
    // Fallback: TCM_SETCURSEL + WM_NOTIFY(TCN_SELCHANGING, TCN_SELCHANGE) to the parent, NMHDR placed in the target process.
    public static void TabSelNotify(IntPtr tab, int i) {
        IntPtr parent = GetParent(tab); int id = GetDlgCtrlID(tab);
        IntPtr hp = OpenProcess(0x0008 | 0x0010 | 0x0020 | 0x0400, false, Pid(tab));
        if (hp == IntPtr.Zero) throw new Exception("OpenProcess failed");
        IntPtr mem = Alloc(hp, 24);
        try {
            foreach (int code in new int[] { -552, -551 }) { // TCN_SELCHANGING, TCN_SELCHANGE
                if (code == -551) SendMessage(tab, TCM_SETCURSEL, (IntPtr)i, IntPtr.Zero);
                var b = new byte[24];
                BitConverter.GetBytes((long)tab).CopyTo(b, 0); BitConverter.GetBytes((long)id).CopyTo(b, 8); BitConverter.GetBytes(code).CopyTo(b, 16);
                Write(hp, mem, b);
                SendMessage(parent, 0x004E, (IntPtr)id, mem);
            }
        } finally { VirtualFreeEx(hp, mem, UIntPtr.Zero, 0x8000); CloseHandle(hp); }
    }
}
}
