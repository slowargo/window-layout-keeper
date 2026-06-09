#requires -version 5.1
<#
.SYNOPSIS
    Foreground watcher that replaces the two scheduled tasks. Keep this window
    open (e.g. via shell:startup). No admin rights needed.

    It does two things in one polling loop:
      1. Auto-save  - every -SaveIntervalMinutes, but only while on the local
                      console session and active (same guard as the CLI).
      2. Auto-restore - when the local console becomes active again. This is
                      the rising edge of the SAME "local + active" signal the
                      save guard uses, so it catches every RDP return: both a
                      disconnected console reconnecting AND an RDP session
                      handed back to the console (where the connect-state may
                      stay Active the whole time).

.NOTES
    Restore fires on the rising edge of "local console + active". Using the
    same signal as the save guard avoids the failure where the watcher misses
    the return and then saves the scrambled layout over the good one. A plain
    local lock/unlock does NOT change this signal and is intentionally ignored,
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
# due immediately by backdating the timer. We track "local console active"
# (the same signal the save guard uses) rather than raw connect-state, so the
# restore trigger can't disagree with the save guard and miss an RDP return.
$prevLocal  = Test-LocalActiveSession
$lastSave   = (Get-Date).AddMinutes(-$SaveIntervalMinutes)
# Tracks whether we've already logged the "save paused" edge, so we don't spam
# the message on every poll while sitting on an RDP / disconnected session.
$savePaused = $false

try {
    while ($true) {
        # Isolate each iteration: a transient failure (corrupt save file, a
        # locked file, a flaky window/WTS call) must not tear down the whole
        # watcher. Log it and keep polling.
        try {
            $local = Test-LocalActiveSession

            # --- restore when the local console becomes active again --------
            # Rising edge of "local console + active". Using the SAME signal as
            # the save guard covers BOTH return paths:
            #   * a disconnected console reconnecting (connect-state 4 -> 0), and
            #   * an RDP session handed back to the console (protocol 2 -> 0,
            #     where the connect-state may stay Active the whole time).
            # The old connect-state-only edge missed the second case entirely,
            # so the next save could persist the scrambled layout.
            $restoreEdge = (-not $prevLocal -and $local)
            # Consume the edge BEFORE acting, so a failed restore (e.g. corrupt
            # save file) doesn't leave the edge armed and re-fire every poll.
            $prevLocal = $local
            if ($restoreEdge) {
                Write-Log "Local console became active. Restoring in ${RestoreDelaySeconds}s..."
                if ($RestoreDelaySeconds -gt 0) { Start-Sleep -Seconds $RestoreDelaySeconds }
                $r = Invoke-LayoutRestore -ProfileName $ProfileName
                if ($r.Missing) {
                    Write-Log "Restore skipped: no saved layout at $($r.Path)."
                } elseif ($r.Skipped) {
                    Write-Log "Restore skipped: $($r.Reason)."
                } else {
                    Write-Log "Restored $($r.Ok) windows ($($r.Miss) not matched)."
                }
                # Avoid an immediate save snapshot racing the restore.
                $lastSave = Get-Date
            }

            # --- periodic save while local + active -------------------------
            if (((Get-Date) - $lastSave).TotalMinutes -ge $SaveIntervalMinutes) {
                $s = Invoke-LayoutSave -ProfileName $ProfileName
                if (-not $s.Skipped) {
                    if ($savePaused) { Write-Log "Save resumed (local console active)."; $savePaused = $false }
                    Write-Log "Saved $($s.Count) windows."
                    $lastSave = Get-Date
                } elseif (-not $savePaused) {
                    # Edge-triggered: this branch fires every poll on RDP, so log
                    # the pause once and keep the timer due to retry silently.
                    Write-Log "Save paused: $($s.Reason)."
                    $savePaused = $true
                }
            }
        }
        catch {
            Write-Log "Iteration error (continuing): $($_.Exception.Message)"
        }

        Start-Sleep -Seconds $PollSeconds
    }
}
finally {
    Write-Host "`nWindowLayout watcher stopped." -ForegroundColor Cyan
}
