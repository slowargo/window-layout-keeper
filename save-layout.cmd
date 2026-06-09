@echo off
REM Manually save the current window layout (overrides the local-session guard).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0WindowLayout.ps1" -Action save -Force
echo.
pause
