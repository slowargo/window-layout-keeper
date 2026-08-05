#requires -version 5.1
<#
    WindowLayout core library — shared by WindowLayout.ps1 (CLI) and
    Watch-Layout.ps1 (foreground watcher). Dot-source this file; it only
    defines a type and functions, with no side effects of its own.
#>

# Define the native interop type once per session.
if (-not ('WinLayout' -as [type])) {
    Add-Type -ErrorAction Stop @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public class WinInfo {
    public long Handle;
    public uint  Pid;
    public string Title;
    public int   ShowCmd;
    public int   L, T, R, B;   // rcNormalPosition
    public string Monitor;     // device name of the screen the window is on
}

public static class WinLayout {
    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    private delegate bool MonitorEnumProc(IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr data);

    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc cb, IntPtr p);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] private static extern int  GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] private static extern int  GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll")] private static extern bool GetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT p);
    [DllImport("user32.dll")] private static extern bool SetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT p);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr h, int flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool GetMonitorInfo(IntPtr hMon, ref MONITORINFOEX mi);
    [DllImport("user32.dll")] private static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc cb, IntPtr data);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("dwmapi.dll")] private static extern int  DwmGetWindowAttribute(IntPtr h, int attr, out int val, int size);
    [DllImport("wtsapi32.dll")] private static extern bool WTSQuerySessionInformation(IntPtr server, int sessionId, int infoClass, out IntPtr buffer, out int bytes);
    [DllImport("wtsapi32.dll")] private static extern void WTSFreeMemory(IntPtr p);

    [StructLayout(LayoutKind.Sequential)] private struct RECT  { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)]
    private struct WINDOWPLACEMENT {
        public int length, flags, showCmd;
        public POINT ptMinPosition, ptMaxPosition;
        public RECT  rcNormalPosition;
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct MONITORINFOEX {
        public int  cbSize;
        public RECT rcMonitor, rcWork;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice;
    }

    private const int GWL_EXSTYLE     = -20;
    private const int WS_EX_TOOLWINDOW = 0x00000080;
    private const int DWMWA_CLOAKED   = 14;   // hidden/virtual-desktop windows (UWP ghosts)
    private const int MONITOR_DEFAULTTONEAREST = 2;
    private const int MONITORINFOF_PRIMARY     = 1;
    private const int  SW_SHOWMAXIMIZED = 3;
    private const int  SW_RESTORE       = 9;
    private const uint SWP_NOZORDER     = 0x0004;
    private const uint SWP_NOACTIVATE   = 0x0010;

    public static List<WinInfo> GetWindows() {
        var list = new List<WinInfo>();
        EnumWindows((h, p) => {
            if (!IsWindowVisible(h)) return true;
            int len = GetWindowTextLength(h);
            if (len == 0) return true;
            if ((GetWindowLong(h, GWL_EXSTYLE) & WS_EX_TOOLWINDOW) != 0) return true;
            int cloaked = 0;
            DwmGetWindowAttribute(h, DWMWA_CLOAKED, out cloaked, sizeof(int));
            if (cloaked != 0) return true;

            var sb = new StringBuilder(len + 1);
            GetWindowText(h, sb, sb.Capacity);
            uint pid; GetWindowThreadProcessId(h, out pid);
            var wp = new WINDOWPLACEMENT(); wp.length = Marshal.SizeOf(wp);
            if (!GetWindowPlacement(h, ref wp)) return true;

            string monitor = "";
            var mi = new MONITORINFOEX(); mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
            if (GetMonitorInfo(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), ref mi)) {
                monitor = mi.szDevice;
                if ((mi.dwFlags & MONITORINFOF_PRIMARY) != 0) monitor += " (primary)";
            }

            list.Add(new WinInfo {
                Handle  = h.ToInt64(),
                Pid     = pid,
                Title   = sb.ToString(),
                ShowCmd = wp.showCmd,
                L = wp.rcNormalPosition.Left,  T = wp.rcNormalPosition.Top,
                R = wp.rcNormalPosition.Right, B = wp.rcNormalPosition.Bottom,
                Monitor = monitor
            });
            return true;
        }, IntPtr.Zero);
        return list;
    }

    // WTSConnectState for a session. 0 = WTSActive, 4 = WTSDisconnected.
    // When an RDP client connects, the physical console session flips to
    // Disconnected, which is how we detect "do not save now".
    public static int GetConnectState(int sessionId) {
        IntPtr buf; int bytes;
        const int WTSConnectState = 8;
        if (WTSQuerySessionInformation(IntPtr.Zero, sessionId, WTSConnectState, out buf, out bytes) && buf != IntPtr.Zero) {
            int state = Marshal.ReadInt32(buf);
            WTSFreeMemory(buf);
            return state;
        }
        return -1;
    }

    // WTSClientProtocolType for a session. 0 = local console, 1 = legacy/ICA,
    // 2 = RDP. This is the LIVE protocol of the session, unlike the
    // %SESSIONNAME% env var which is frozen at logon: when an RDP client
    // reconnects the same user's console session, %SESSIONNAME% still reads
    // "Console" but this flips to 2. The returned value is a USHORT.
    public static int GetClientProtocolType(int sessionId) {
        IntPtr buf; int bytes;
        const int WTSClientProtocolType = 16;
        if (WTSQuerySessionInformation(IntPtr.Zero, sessionId, WTSClientProtocolType, out buf, out bytes) && buf != IntPtr.Zero) {
            int proto = Marshal.ReadInt16(buf);
            WTSFreeMemory(buf);
            return proto;
        }
        return -1;
    }

    // Collect device-name -> work-rect for every monitor (used to relocate
    // maximized windows onto the screen they were saved on).
    private static Dictionary<string, RECT> _monWork;
    private static bool CollectMonitor(IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr data) {
        var mi = new MONITORINFOEX(); mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
        if (GetMonitorInfo(hMon, ref mi)) _monWork[mi.szDevice] = mi.rcWork;
        return true;
    }
    private static Dictionary<string, RECT> GetMonitorWorkRects() {
        _monWork = new Dictionary<string, RECT>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, CollectMonitor, IntPtr.Zero);
        return _monWork;
    }

    // Park a (restored) window near the top-left of a monitor's work area.
    private static void PlaceIn(IntPtr h, RECT work) {
        int w  = Math.Min(900, work.Right  - work.Left - 40);
        int ht = Math.Min(650, work.Bottom - work.Top  - 40);
        SetWindowPos(h, IntPtr.Zero, work.Left + 20, work.Top + 20, w, ht, SWP_NOZORDER | SWP_NOACTIVATE);
    }

    public static bool Restore(long handle, int showCmd, int l, int t, int r, int b, string monitor) {
        IntPtr h = new IntPtr(handle);
        var wp = new WINDOWPLACEMENT(); wp.length = Marshal.SizeOf(wp);
        if (!GetWindowPlacement(h, ref wp)) return false;
        var normal = new RECT { Left = l, Top = t, Right = r, Bottom = b };

        // Strip a possible " (primary)" suffix written into older saves.
        if (!string.IsNullOrEmpty(monitor)) {
            int sp = monitor.IndexOf(' ');
            if (sp > 0) monitor = monitor.Substring(0, sp);
        }

        // Maximized windows: physically move the window ACROSS a monitor
        // boundary into the saved screen, then maximize. A real cross-boundary
        // move is what makes the shell re-home the taskbar button to that
        // monitor (mirrors the manual "drag to the other screen and back" fix).
        // SetWindowPlacement alone repaints the window on the right monitor but
        // leaves its taskbar button on the monitor it came from.
        if (showCmd == SW_SHOWMAXIMIZED && !string.IsNullOrEmpty(monitor)) {
            var rects = GetMonitorWorkRects();
            RECT target;
            if (rects.TryGetValue(monitor, out target)) {
                ShowWindow(h, SW_RESTORE);
                // Detour via any OTHER monitor first, so the final hop always
                // crosses into the target even if the window was already there.
                foreach (var kv in rects) {
                    if (kv.Key != monitor) { PlaceIn(h, kv.Value); break; }
                }
                PlaceIn(h, target);
                ShowWindow(h, SW_SHOWMAXIMIZED);
                return true;
            }
        }

        wp.showCmd = showCmd;
        wp.rcNormalPosition = normal;
        return SetWindowPlacement(h, ref wp);
    }
}
"@
}

function Get-LayoutStorePath {
    param([string]$ProfileName = 'default')
    $dir = Join-Path $env:LOCALAPPDATA 'WindowLayout'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    return (Join-Path $dir "$ProfileName.json")
}

# Map pid -> process name once (cheap, avoids per-window Get-Process calls).
function Get-PidNameMap {
    $map = @{}
    foreach ($p in Get-Process) { $map[[uint32]$p.Id] = $p.ProcessName }
    return $map
}

# WTSConnectState of the current process's session (0 = Active, 4 = Disconnected).
function Get-CurrentConnectState {
    $sid = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
    return [WinLayout]::GetConnectState($sid)
}

# WTSClientProtocolType of the current process's session
# (0 = local console, 1 = ICA, 2 = RDP).
function Get-CurrentClientProtocol {
    $sid = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
    return [WinLayout]::GetClientProtocolType($sid)
}

# One snapshot of the session signals plus the derived verdict. Callers must
# use this instead of querying the two values separately: the reads are NOT
# atomic, and during an RDP disconnect/reconnect there is a window where the
# client protocol info is already cleared (reads 0 = console) while the session
# is still flagged Active (reads 0), so two independent queries can disagree
# with each other and fabricate a "local console" verdict. Taking one snapshot
# at least guarantees the logged values are the ones the decision was made on.
function Get-SessionState {
    $proto = Get-CurrentClientProtocol
    $state = Get-CurrentConnectState
    return [pscustomobject]@{
        Protocol      = $proto
        ConnectState  = $state
        IsLocalActive = ($proto -eq 0 -and $state -eq 0)
        Detail        = "Protocol=$proto [0=console,2=RDP], ConnectState=$state"
    }
}

# True only on the local console session while it is active.
# We probe the LIVE protocol type rather than $env:SESSIONNAME: when an RDP
# client takes over the same user's console session, the env var is still
# frozen at "Console" from logon, so it would wrongly report local. Protocol
# type flips to 2 (RDP) in that case and is the reliable signal.
#
# NOTE: this is an INSTANTANEOUS probe and can therefore be fooled by the
# transition glitch described in Get-SessionState. Long-running callers that
# poll should debounce it (see Watch-Layout.ps1 -StableSamples) instead of
# acting on a single sample.
function Test-LocalActiveSession {
    return (Get-SessionState).IsLocalActive
}

# Save the current layout. Returns an object describing the outcome.
function Invoke-LayoutSave {
    param([string]$ProfileName = 'default', [switch]$Force)

    # Single snapshot: the reason string must report the very values the guard
    # decided on, not fresh reads taken after the fact.
    $sess = Get-SessionState
    if (-not $Force -and -not $sess.IsLocalActive) {
        return [pscustomobject]@{
            Action = 'save'; Skipped = $true; Count = 0
            Reason = "session not local+active ($($sess.Detail))"
        }
    }

    $procs = Get-PidNameMap
    $wins  = [WinLayout]::GetWindows()
    $data  = foreach ($w in $wins) {
        [pscustomobject]@{
            Handle  = $w.Handle
            Pid     = $w.Pid
            Proc    = $procs[[uint32]$w.Pid]
            Title   = $w.Title
            ShowCmd = $w.ShowCmd
            L = $w.L; T = $w.T; R = $w.R; B = $w.B
            Monitor = $w.Monitor
        }
    }
    $file = Get-LayoutStorePath $ProfileName
    $data | ConvertTo-Json -Depth 4 | Set-Content -Path $file -Encoding UTF8
    return [pscustomobject]@{ Action = 'save'; Skipped = $false; Count = $data.Count; Path = $file; Windows = @($data) }
}

# Restore the last saved layout. Returns an object describing the outcome.
# Guarded the same way as save: by default it only applies on the local
# console session while active, so unlocking/reconnecting inside an RDP session
# never scrambles the remote layout with the locally-saved one. -Force overrides
# (used by the manual restore command).
function Invoke-LayoutRestore {
    param([string]$ProfileName = 'default', [switch]$Force)

    $sess = Get-SessionState
    if (-not $Force -and -not $sess.IsLocalActive) {
        return [pscustomobject]@{
            Action = 'restore'; Skipped = $true; Ok = 0; Miss = 0
            Reason = "session not local+active ($($sess.Detail))"
        }
    }

    $file = Get-LayoutStorePath $ProfileName
    if (-not (Test-Path $file)) {
        return [pscustomobject]@{ Action = 'restore'; Missing = $true; Ok = 0; Miss = 0; Path = $file }
    }

    $saved   = Get-Content $file -Raw | ConvertFrom-Json
    $procs   = Get-PidNameMap
    $current = [WinLayout]::GetWindows()
    $ok = 0; $miss = 0

    $results = foreach ($s in $saved) {
        $match = $null
        # 1) Exact handle match (same session, RDP toggle case). Verify the handle
        #    was not recycled by a different process.
        $byHandle = $current | Where-Object { $_.Handle -eq $s.Handle } | Select-Object -First 1
        if ($byHandle -and $procs[[uint32]$byHandle.Pid] -eq $s.Proc) {
            $match = $byHandle
        }
        # 2) Fallback: same process name + same title (post-reboot recreated window).
        if (-not $match) {
            $match = $current |
                Where-Object { $procs[[uint32]$_.Pid] -eq $s.Proc -and $_.Title -eq $s.Title } |
                Select-Object -First 1
        }

        $restored = ($match -and [WinLayout]::Restore($match.Handle, $s.ShowCmd, $s.L, $s.T, $s.R, $s.B, $s.Monitor))
        if ($restored) { $ok++ } else { $miss++ }
        [pscustomobject]@{
            Proc = $s.Proc; Title = $s.Title; ShowCmd = $s.ShowCmd
            Monitor = $s.Monitor; Matched = [bool]$restored
        }
    }
    return [pscustomobject]@{ Action = 'restore'; Missing = $false; Ok = $ok; Miss = $miss; Path = $file; Windows = @($results) }
}
