@echo off
setlocal
cd /d "%~dp0"

for /f "usebackq delims=" %%P in (`powershell -NoProfile -Command "$p = 13873; while ($true) { try { $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $p); $l.Start(); $l.Stop(); Write-Output $p; break } catch { $p++ } }"`) do set "PORT=%%P"

set "T3CODE_HOME=%~dp0.t3\pool"
set "T3CODE_USER_DATA_DIR=%~dp0.t3\pool\desktop-userdata"
set "T3CODE_DESKTOP_APP_USER_MODEL_ID=com.t3tools.t3code.pool"
set "T3CODE_PORT=%PORT%"

echo Starting T3 Code Pool Desktop on port %PORT% (home: %T3CODE_HOME%)...
call pnpm run start:desktop
if errorlevel 1 (
  echo.
  echo [!] Failed to start. If you haven't built yet, run: pnpm run build:desktop
  pause
  exit /b 1
)
