@echo off
echo OEM started %DATE% %TIME% > C:\OEM\issue2365-oem.log
start "" /min powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -Command "& 'C:\OEM\issue2365-guest.ps1' *> 'C:\OEM\issue2365-powershell.log'"
exit /b 0
