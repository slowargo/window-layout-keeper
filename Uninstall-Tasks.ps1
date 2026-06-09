#requires -version 5.1
# Remove the WindowLayout scheduled tasks. Run elevated.
[CmdletBinding()]
param()
$ErrorActionPreference = 'SilentlyContinue'
foreach ($name in 'WindowLayout-AutoSave', 'WindowLayout-RestoreOnUnlock') {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
        Write-Host "Removed: $name"
    } else {
        Write-Host "Not present: $name"
    }
}
