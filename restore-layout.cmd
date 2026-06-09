@echo off
REM Manually restore the last saved window layout.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0WindowLayout.ps1" -Action restore
echo.
pause
