@echo off
setlocal
cd /d "%~dp0.." || exit /b 1
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0orbitdesk.ps1" %*
if errorlevel 1 (
  echo.
  echo [!] OrbitDesk Pool failed. See .t3\orbitdesk-last.log
  pause
  exit /b 1
)
