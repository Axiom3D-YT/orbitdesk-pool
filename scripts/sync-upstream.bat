@echo off
setlocal
cd /d "%~dp0.."

echo === Syncing pool-main onto latest pingdotgg/t3code:main ===
call pnpm run sync:upstream
if errorlevel 1 (
  echo.
  echo [!] Sync failed or paused on code conflicts.
  echo     Resolve any listed files, run `git add`, then `pnpm run sync:upstream -- --continue`.
  pause
  exit /b 1
)

echo.
echo === Pushing updated main and pool-main to origin ===
git push --force-with-lease origin main pool-main
if errorlevel 1 (
  echo.
  echo [!] Push to origin failed.
  pause
  exit /b 1
)

echo.
echo === Done! (Run `pnpm run build:desktop` if you want to rebuild the desktop app.) ===
pause
