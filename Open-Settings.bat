@echo off
setlocal
cd /d "%~dp0"
start "" /b powershell.exe -STA -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0scripts\SettingsServer.ps1"
endlocal
