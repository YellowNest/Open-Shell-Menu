@echo off
start "" /min powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "C:\OEM\issue2365-guest.ps1"
exit /b 0
