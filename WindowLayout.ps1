#requires -version 5.1
<#
.SYNOPSIS
    Save and restore the position/size/state of all top-level windows.
    Built for the "RDP in -> local login -> layout scrambled" problem.

    This is a thin CLI wrapper; the actual logic lives in WindowLayout.Core.ps1
    so the foreground watcher (Watch-Layout.ps1) can reuse it without forking.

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
    # Allow saving/restoring even when NOT on the local console session (e.g.
    # over RDP). Off by default so we never overwrite a good layout with a
    # scrambled one, nor scramble an RDP layout with the locally-saved one.
    [switch]$Force,
    # Wait this many seconds before acting. Used by the unlock trigger so the
    # monitor topology has settled before we restore.
    [int]$DelaySeconds = 0
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WindowLayout.Core.ps1')

# Print the window list grouped by the screen each window lives on. Used only
# by these manual CLI runs; the watcher logs counts to avoid spamming.
function Write-LayoutList {
    param($Windows, [switch]$ShowMatch)
    $state = @{ 1 = 'normal'; 2 = 'min'; 3 = 'max' }
    $groups = $Windows |
        Group-Object { if ($_.Monitor) { $_.Monitor } else { '(unknown screen)' } } |
        Sort-Object Name
    foreach ($g in $groups) {
        Write-Host "  $($g.Name)" -ForegroundColor Cyan
        foreach ($w in $g.Group) {
            $st    = if ($state.ContainsKey([int]$w.ShowCmd)) { $state[[int]$w.ShowCmd] } else { "show$($w.ShowCmd)" }
            $title = if ($w.Title.Length -gt 70) { $w.Title.Substring(0, 67) + '...' } else { $w.Title }
            $mark  = if ($ShowMatch) { if ($w.Matched) { '[ok]   ' } else { '[miss] ' } } else { '' }
            Write-Host ("    {0}{1,-16} {2,-7} {3}" -f $mark, $w.Proc, $st, $title)
        }
    }
}

if ($DelaySeconds -gt 0) { Start-Sleep -Seconds $DelaySeconds }

if ($Action -eq 'save') {
    $r = Invoke-LayoutSave -ProfileName $ProfileName -Force:$Force
    if ($r.Skipped) {
        Write-Warning "Skipping save: $($r.Reason). Use -Force to override."
    } else {
        Write-Host "Saved $($r.Count) windows -> $($r.Path)"
        Write-LayoutList -Windows $r.Windows
    }
    return
}

$r = Invoke-LayoutRestore -ProfileName $ProfileName -Force:$Force
if ($r.Missing) {
    Write-Warning "No saved layout at $($r.Path). Run with -Action save first."
} elseif ($r.Skipped) {
    Write-Warning "Skipping restore: $($r.Reason). Use -Force to override."
} else {
    Write-Host "Restored $($r.Ok) windows ($($r.Miss) not matched) from $($r.Path)"
    Write-LayoutList -Windows $r.Windows -ShowMatch
}
