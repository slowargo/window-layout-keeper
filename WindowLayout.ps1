#requires -version 5.1
<#
.SYNOPSIS
    Save and restore the position/size/state of all top-level windows.
    Built for the "RDP in -> local login -> layout scrambled" problem.

.NOTES
    - Uses GetWindowPlacement/SetWindowPlacement so positions are stored and
      restored in the SAME coordinate space (handles maximized + secondary
      monitor windows correctly).
    - When RDP toggles the monitor topology the window HANDLE does NOT change,
      so restore matches by handle first (fast + exact), then falls back to
      process-name + title for windows recreated after a reboot.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File WindowLayout.ps1 -Action save
    powershell -ExecutionPolicy Bypass -File WindowLayout.ps1 -Action restore
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('save', 'restore')]
    [string]$Action,
    [string]$ProfileName = 'default',
    # Allow saving even when NOT on the local console session (e.g. over RDP).
    # Off by default so we never overwrite a good layout with a scrambled one.
    [switch]$Force,
    # Wait this many seconds before acting. Used by the unlock trigger so the
    # monitor topology has settled before we restore.
    [int]$DelaySeconds = 0
)

$ErrorActionPreference = 'Stop'

$storeDir = Join-Path $env:LOCALAPPDATA 'WindowLayout'
if (-not (Test-Path $storeDir)) { New-Item -ItemType Directory -Path $storeDir | Out-Null }
$storeFile = Join-Path $storeDir "$ProfileName.json"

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
}

public static class WinLayout {
    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc cb, IntPtr p);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] private static extern int  GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] private static extern int  GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll")] private static extern bool GetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT p);
    [DllImport("user32.dll")] private static extern bool SetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT p);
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

    private const int GWL_EXSTYLE     = -20;
    private const int WS_EX_TOOLWINDOW = 0x00000080;
    private const int DWMWA_CLOAKED   = 14;   // hidden/virtual-desktop windows (UWP ghosts)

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

            list.Add(new WinInfo {
                Handle  = h.ToInt64(),
                Pid     = pid,
                Title   = sb.ToString(),
                ShowCmd = wp.showCmd,
                L = wp.rcNormalPosition.Left,  T = wp.rcNormalPosition.Top,
                R = wp.rcNormalPosition.Right, B = wp.rcNormalPosition.Bottom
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

    public static bool Restore(long handle, int showCmd, int l, int t, int r, int b) {
        IntPtr h = new IntPtr(handle);
        var wp = new WINDOWPLACEMENT(); wp.length = Marshal.SizeOf(wp);
        if (!GetWindowPlacement(h, ref wp)) return false;
        wp.showCmd = showCmd;
        wp.rcNormalPosition = new RECT { Left = l, Top = t, Right = r, Bottom = b };
        return SetWindowPlacement(h, ref wp);
    }
}
"@

# Map pid -> process name once (cheap, avoids per-window Get-Process calls).
function Get-PidNameMap {
    $map = @{}
    foreach ($p in Get-Process) { $map[[uint32]$p.Id] = $p.ProcessName }
    return $map
}

if ($DelaySeconds -gt 0) { Start-Sleep -Seconds $DelaySeconds }

if ($Action -eq 'save') {
    if (-not $Force) {
        $sid   = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
        $state = [WinLayout]::GetConnectState($sid)
        # Save only from the LOCAL console session while it is ACTIVE (state 0).
        # Over RDP: the RDP session has SESSIONNAME != Console; the console
        # session is Disconnected (state 4). Either way we skip and keep the
        # last good layout untouched.
        if ($env:SESSIONNAME -ne 'Console' -or $state -ne 0) {
            Write-Warning "Session not local+active (SESSIONNAME=$env:SESSIONNAME, ConnectState=$state). Skipping save. Use -Force to override."
            return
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
        }
    }
    $data | ConvertTo-Json -Depth 4 | Set-Content -Path $storeFile -Encoding UTF8
    Write-Host "Saved $($data.Count) windows -> $storeFile"
    return
}

# --- restore ---
if (-not (Test-Path $storeFile)) {
    Write-Warning "No saved layout at $storeFile. Run with -Action save first."
    return
}

$saved   = Get-Content $storeFile -Raw | ConvertFrom-Json
$procs   = Get-PidNameMap
$current = [WinLayout]::GetWindows()
$ok = 0; $miss = 0

foreach ($s in $saved) {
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

    if ($match) {
        if ([WinLayout]::Restore($match.Handle, $s.ShowCmd, $s.L, $s.T, $s.R, $s.B)) { $ok++ } else { $miss++ }
    } else {
        $miss++
    }
}

Write-Host "Restored $ok windows ($miss not matched) from $storeFile"
