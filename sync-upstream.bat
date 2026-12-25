@echo off
setlocal
cd /d "%~dp0" || exit /b 1
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\sync-upstream.ps1" %*
set "result=%errorlevel%"
echo.
pause
exit /b %result%
