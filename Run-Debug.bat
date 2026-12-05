@echo off
cd /d "%~dp0"
echo Running Wi-Fi Guard with a visible console. Errors will show here.
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0WiFiGuard.ps1"
echo.
echo Wi-Fi Guard stopped. Press any key to close.
pause >nul
