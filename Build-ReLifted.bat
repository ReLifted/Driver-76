@echo off
setlocal
title Driver '76 ReLifted - Setup ^& Build
cd /d "%~dp0"

echo ============================================================
echo   Driver '76 ReLifted - 1-Click Setup ^& Build (Windows x64)
echo ============================================================
echo.

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\setup_and_build.ps1" %*
set "EXIT_CODE=%ERRORLEVEL%"

echo.
if not "%EXIT_CODE%"=="0" (
    echo Setup/build stopped with exit code %EXIT_CODE%.
    echo Check the messages above for details.
    echo.
    pause
)
exit /b %EXIT_CODE%
