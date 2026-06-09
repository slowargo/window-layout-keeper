@echo off
REM Manually restore the last saved window layout (overrides the local-session guard).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0WindowLayout.ps1" -Action restore -Force
echo.
pause
