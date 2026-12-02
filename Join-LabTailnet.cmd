@echo off
:: Double-click on the lab VM (A-GUI) to join the lab tailnet and enable RDP.
:: Uses Join-LabTailnet.ps1 next to this file, or downloads it from GitHub if it is not here.
:: Prompts for elevation, then for the Tailscale auth key.

net session >nul 2>&1
if errorlevel 1 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

if exist "%~dp0Join-LabTailnet.ps1" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Join-LabTailnet.ps1"
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://raw.githubusercontent.com/Don-Paterson/Lab-Tailnet/main/Join-LabTailnet.ps1 | iex"
)
echo.
pause
