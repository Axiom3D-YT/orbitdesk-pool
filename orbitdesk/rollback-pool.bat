@echo off
call "%~dp0sync-upstream.bat" --rollback
exit /b %errorlevel%
