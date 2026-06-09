#requires -version 5.1
<#
.SYNOPSIS
    Foreground watcher that replaces the two scheduled tasks. Keep this window
    open (e.g. via shell:startup). No admin rights needed.

    It does two things in one polling loop:
      1. Auto-save  - every -SaveIntervalMinutes, but only while on the local
                      console session and active (same guard as the CLI).
      2. Auto-restore - when the session connect-state transitions from
                      Disconnected back to Active. That edge is exactly the
                      "RDP client disconnected -> back at the physical PC" case
                      that scrambles the layout.

.NOTES
    Restore fires on the Disconnected->Active edge (RDP return). A plain local
    lock/unlock does NOT change the connect-state and is intentionally ignored,
    because the layout is not disturbed in that case.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File Watch-Layout.ps1
    powershell -ExecutionPolicy Bypass -File Watch-Layout.ps1 -SaveIntervalMinutes 1 -PollSeconds 3
#>
[CmdletBinding()]
param(
    [string]$ProfileName        = 'default',
    [int]   $SaveIntervalMinutes = 2,
    [int]   $PollSeconds         = 5,
    # Pause before restoring after the active edge, so the monitor topology
    # has settled.
    [int]   $RestoreDelaySeconds = 2
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WindowLayout.Core.ps1')

function Write-Log {
    param([string]$Message)
    Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $Message)
}

Write-Host "WindowLayout watcher started." -ForegroundColor Cyan
Write-Host ("  profile=$ProfileName  save every ${SaveIntervalMinutes}m  poll ${PollSeconds}s  restore delay ${RestoreDelaySeconds}s")
Write-Host "  Press Ctrl+C to stop.`n"

# Seed state so we don't fire a restore on startup. Force the first save to be
# due immediately by backdating the timer.
$prevState = Get-CurrentConnectState
$lastSave  = (Get-Date).AddMinutes(-$SaveIntervalMinutes)

try {
    while ($true) {
        $state = Get-CurrentConnectState

        # --- restore on Disconnected(or other) -> Active edge ---------------
        # Guard on protocol type: this edge also fires when an RDP client
        # connects (Disconnected -> Active on RDP). We only want to restore
        # when the LOCAL console came back, i.e. protocol type 0.
        if ($prevState -ne 0 -and $state -eq 0 -and (Get-CurrentClientProtocol) -eq 0) {
            Write-Log "Local console became active (was state=$prevState). Restoring in ${RestoreDelaySeconds}s..."
            if ($RestoreDelaySeconds -gt 0) { Start-Sleep -Seconds $RestoreDelaySeconds }
            $r = Invoke-LayoutRestore -ProfileName $ProfileName
            if ($r.Missing) {
                Write-Log "Restore skipped: no saved layout at $($r.Path)."
            } else {
                Write-Log "Restored $($r.Ok) windows ($($r.Miss) not matched)."
            }
            # Avoid an immediate save snapshot racing the restore.
            $lastSave = Get-Date
        }
        $prevState = $state

        # --- periodic save while local + active -----------------------------
        if (((Get-Date) - $lastSave).TotalMinutes -ge $SaveIntervalMinutes) {
            $s = Invoke-LayoutSave -ProfileName $ProfileName
            if (-not $s.Skipped) {
                Write-Log "Saved $($s.Count) windows."
                $lastSave = Get-Date
            }
            # If skipped (RDP / disconnected), keep timer due so we retry next tick.
        }

        Start-Sleep -Seconds $PollSeconds
    }
}
finally {
    Write-Host "`nWindowLayout watcher stopped." -ForegroundColor Cyan
}
