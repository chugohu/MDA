@echo off
chcp 65001 >nul
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0sync-mda-go-service.ps1" %*
set "exitCode=%ERRORLEVEL%"
echo.
if not "%exitCode%"=="0" (
  echo [ERROR] MDA go-service sync failed with exit code %exitCode%.
) else (
  echo [OK] MDA go-service sync finished.
)
echo.
pause
exit /b %exitCode%
