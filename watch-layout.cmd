@echo off
REM Start the foreground window-layout watcher (no admin needed).
REM Keep this window open. Extra args pass through, e.g.:
REM   watch-layout.cmd -SaveIntervalMinutes 1 -PollSeconds 3
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Watch-Layout.ps1" %*
