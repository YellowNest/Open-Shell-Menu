@echo off
echo %DATE% %TIME% %USERNAME% %SESSIONNAME% > C:\OEM\guest-launch.txt
copy /y C:\OEM\guest-launch.txt \\host.lan\Data\guest-launch.txt >nul 2>&1
start "" /min powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "C:\OEM\issue2365-guest.ps1"
exit /b 0
