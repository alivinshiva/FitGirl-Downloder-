@echo off
setlocal
where pwsh >nul 2>nul
if errorlevel 1 (
  echo PowerShell 7 is required but "pwsh" was not found on PATH.
  echo Install it from https://aka.ms/powershell and try again.
  echo.
  pause
  exit /b 1
)
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Start-Download.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
pause
exit /b %RC%
