@echo off
setlocal
title WinPulse - Windows Diagnostics
cd /d "%~dp0"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS%" (
  echo Windows PowerShell was not found.
  pause
  exit /b 1
)
"%PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Scan.ps1"
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (echo Done. Find the WinPulse_Report ZIP in this folder.) else (echo Scan or export failed. Exit code: %RC%)
pause
exit /b %RC%
