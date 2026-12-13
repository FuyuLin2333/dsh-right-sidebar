@echo off
setlocal
cd /d "%~dp0"
chcp 65001 >nul 2>&1
title DSH startup fix
echo.
echo   DSH startup fix - profile manifest BOM
echo   =====================================
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0fix-dsh-profile-bom.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
echo   ------------------------------------------------------------
if "%RC%"=="0" echo   DONE. Start DeepSeek Harness again.
if "%RC%"=="2" echo   A manifest is corrupted. Read the message above.
if "%RC%"=="3" echo   DeepSeek Harness is still running. Quit it (tray too), then rerun.
if "%RC%"=="4" echo   No profile found. Pass -ProfileDir or set DSH_HOME.
if "%RC%"=="5" echo   Fixed. DSH will start, but some plugins must be reinstalled.
echo   ------------------------------------------------------------
echo.
pause
exit /b %RC%
