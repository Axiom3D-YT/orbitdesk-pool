@echo off
setlocal
cd /d "%~dp0"
<<<<<<< Updated upstream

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
=======
if not exist ".t3" mkdir ".t3"

powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$log = '.t3\sync-last.log'; " ^
  "'=== Sync started ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ===' | Out-File -FilePath $log -Encoding utf8; " ^
  "Write-Host '=== Syncing pool-main onto latest pingdotgg/t3code:main ==='; " ^
  "pnpm run sync:upstream 2>&1 | Tee-Object -FilePath $log -Append; " ^
  "if ($LASTEXITCODE -ne 0) { " ^
  "  Write-Host ''; " ^
  "  Write-Host '[!] Sync failed or paused on code conflicts. See .t3\sync-last.log'; " ^
  "  Write-Host '    Resolve any listed files, run git add, then: pnpm run sync:upstream -- --continue'; " ^
  "  exit 1 " ^
  "} " ^
  "Write-Host ''; " ^
  "Write-Host '=== Pushing updated main and pool-main to origin ==='; " ^
  "git push --force-with-lease origin main pool-main 2>&1 | Tee-Object -FilePath $log -Append; " ^
  "if ($LASTEXITCODE -ne 0) { " ^
  "  Write-Host ''; " ^
  "  Write-Host '[!] Push to origin failed. See .t3\sync-last.log'; " ^
  "  exit 1 " ^
  "} " ^
  "Write-Host ''; " ^
  "Write-Host '=== Done! Log saved to .t3\sync-last.log ==='"

echo.
>>>>>>> Stashed changes
pause
