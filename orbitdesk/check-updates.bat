@echo off
call "%~dp0sync-upstream.bat" --dry-run
exit /b %errorlevel%
