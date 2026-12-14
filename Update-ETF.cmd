@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0etf-update.ps1" %*
set "ETF_EXIT=%ERRORLEVEL%"
echo.
pause
exit /b %ETF_EXIT%
