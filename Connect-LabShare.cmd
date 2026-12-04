@echo off
:: Double-click on YOUR machine (not the lab VM): map the lab VM's C$ as L: over the lab tailnet.
:: Runs NOT elevated on purpose, so the drive shows in File Explorer.
:: Optional: set LABHOST, LABUSER, LABDRIVE first, or pass -LabHost / -User / -Drive / -Disconnect.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Connect-LabShare.ps1" %*
echo.
pause
