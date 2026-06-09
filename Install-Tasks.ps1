#requires -version 5.1
<#
.SYNOPSIS
    Register two Scheduled Tasks for WindowLayout.ps1:
      1. WindowLayout-AutoSave        - saves the layout every N minutes
                                        (the script itself skips RDP / disconnected sessions)
      2. WindowLayout-RestoreOnUnlock - restores the layout when you unlock the
                                        workstation (i.e. after coming back from RDP)

    Both tasks run as the CURRENT user with an INTERACTIVE logon type, which is
    required to enumerate and move that user's windows.

    Run this from an ELEVATED PowerShell (Run as Administrator).

.PARAMETER SaveIntervalMinutes
    How often AutoSave runs while you are on the local console. Default 2.

.PARAMETER RestoreDelaySeconds
    Delay before restoring on unlock, to let the monitor topology settle. Default 2.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File Install-Tasks.ps1
#>
[CmdletBinding()]
param(
    [int]$SaveIntervalMinutes  = 2,
    [int]$RestoreDelaySeconds  = 2
)

$ErrorActionPreference = 'Stop'

# --- must be elevated -------------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal] `
    [Security.Principal.WindowsIdentity]::GetCurrent()
).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Error "Please run this script from an elevated PowerShell (Run as Administrator)."
    return
}

$scriptDir  = $PSScriptRoot
$layoutPs1  = Join-Path $scriptDir 'WindowLayout.ps1'
if (-not (Test-Path $layoutPs1)) {
    Write-Error "WindowLayout.ps1 not found next to this installer ($layoutPs1)."
    return
}

$me        = "$env:USERDOMAIN\$env:USERNAME"
$psExe     = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$saveTask  = 'WindowLayout-AutoSave'
$rstTask   = 'WindowLayout-RestoreOnUnlock'

function New-Action([string]$extraArgs) {
    $arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$layoutPs1`" $extraArgs"
    New-ScheduledTaskAction -Execute $psExe -Argument $arg
}

$principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

# --- 1) AutoSave: at logon, repeating every N minutes -----------------------
$saveTrigger = New-ScheduledTaskTrigger -AtLogOn -User $me
$repeat = (New-ScheduledTaskTrigger -Once -At ([DateTime]::Today) `
    -RepetitionInterval (New-TimeSpan -Minutes $SaveIntervalMinutes) `
    -RepetitionDuration (New-TimeSpan -Days 3650)).Repetition
$saveTrigger.Repetition = $repeat

Register-ScheduledTask -TaskName $saveTask -Force `
    -Action    (New-Action '-Action save') `
    -Trigger   $saveTrigger `
    -Principal $principal `
    -Settings  $settings `
    -Description "Save window layout every $SaveIntervalMinutes min (local console only)." | Out-Null
Write-Host "Registered: $saveTask (every $SaveIntervalMinutes min)"

# --- 2) RestoreOnUnlock: on workstation unlock ------------------------------
# The unlock trigger has no New-ScheduledTaskTrigger switch, so build the CIM
# instance directly. StateChange = 8 = TASK_SESSION_STATE_CHANGE.SessionUnlock.
$stateChangeClass = Get-CimClass `
    -Namespace 'ROOT\Microsoft\Windows\TaskScheduler' `
    -ClassName 'MSFT_TaskSessionStateChangeTrigger'
$unlockTrigger = New-CimInstance -CimClass $stateChangeClass -ClientOnly
$unlockTrigger.Enabled     = $true
$unlockTrigger.StateChange = 8
$unlockTrigger.UserId      = $me

Register-ScheduledTask -TaskName $rstTask -Force `
    -Action    (New-Action "-Action restore -DelaySeconds $RestoreDelaySeconds") `
    -Trigger   $unlockTrigger `
    -Principal $principal `
    -Settings  $settings `
    -Description "Restore window layout when the workstation is unlocked." | Out-Null
Write-Host "Registered: $rstTask (on unlock, ${RestoreDelaySeconds}s delay)"

Write-Host ""
Write-Host "Done. Manage/inspect with:  Get-ScheduledTask WindowLayout-*"
Write-Host "Remove with:                .\Uninstall-Tasks.ps1"
