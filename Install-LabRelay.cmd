@echo off
:: Double-click on the lab VM: install or update the LabRelay watcher.
:: Asks for elevation itself, then runs Install-LabRelay.ps1 from this folder.
net session >nul 2>&1
if errorlevel 1 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-LabRelay.ps1"
echo.
pause
