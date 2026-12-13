@echo off
rem Double-click entry for the dsh-right-sidebar desktop installer.
rem Keep this file pure ASCII: cmd.exe misreads non-ASCII in unknown code pages.
setlocal
set "SCRIPT=%~dp0install-desktop.ps1"
if not exist "%SCRIPT%" (
  echo [ERR] install-desktop.ps1 not found next to this file.
  pause
  exit /b 4
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
set "CODE=%ERRORLEVEL%"
echo.
if "%CODE%"=="0" (
  echo Done. Fully quit DeepSeek Harness ^(including the tray icon^) and open it again.
) else (
  echo Installer exited with code %CODE%. See the messages above.
)
if "%~1"=="" pause
exit /b %CODE%
