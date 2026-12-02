$ErrorActionPreference='Stop'
. "$PSScriptRoot/event-data.ps1"
$script:count=0
function Assert-True([bool]$Condition,[string]$Label) {
    if (-not $Condition) { throw "Fixture failed: $Label" }
    $script:count++
}
function New-Fixture([int]$Id,[string]$Provider,[string]$Data,[switch]$Classic,[string]$Channel='Application') {
    $attrs=if ($Classic) { 'Qualifiers="0"' } else { '' }
    $guid=if ($Classic) { '' } else { 'Guid="{00000000-0000-0000-0000-000000000001}"' }
    [xml]("<Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'><System><Provider Name='$Provider' $guid/><EventID $attrs>$Id</EventID><Channel>$Channel</Channel></System><EventData>$Data</EventData></Event>")
}
$named='<Data Name="AppName">Explorer.EXE</Data><Data Name="ModuleName">C:\fixture\example.dll</Data><Data Name="ExceptionCode">C0000005</Data><Data Name="AppPath">C:\private\explorer.exe</Data>'
$crash=Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' $named) 1000 'Application Error'
Assert-True ($crash.app -ceq 'explorer.exe') 'named crash'
Assert-True ($crash.module -ceq 'example.dll') 'module basename'
Assert-True ($crash.exceptionCode -eq 'c0000005') 'exception'
Assert-True ((ConvertTo-Json $crash) -notmatch 'private|fixture') 'no path disclosure'
$hang=Convert-ShellDoctorEventData (New-Fixture 1002 'Application Hang' $named) 1002 'Application Hang'
Assert-True ($hang.app -eq 'explorer.exe' -and $null -eq $hang.module -and $null -eq $hang.exceptionCode) 'named hang'
$legacyCrash='<Data>explorer.exe</Data><Data>10.0.19041.100</Data><Data>abcdef12</Data><Data>example.dll</Data><Data>1.0.0.0</Data><Data>12345678</Data><Data>c0000005</Data><Data>123</Data><Data>abcd</Data><Data>1234</Data><Data>C:\Windows\explorer.exe</Data><Data>C:\fixture\example.dll</Data><Data>synthetic</Data><Data/><Data/>'
$legacyHang='<Data>explorer.exe</Data><Data>10.0.19041.100</Data><Data>1234</Data><Data>abcdef</Data><Data>0</Data><Data>C:\Windows\explorer.exe</Data><Data>synthetic</Data><Data/><Data/><Data>Unknown</Data>'
$r=Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' $legacyCrash -Classic) 1000 'Application Error'
Assert-True ($r.module -eq 'example.dll' -and $r.exceptionCode -eq 'c0000005') 'classic crash'
$r=Convert-ShellDoctorEventData (New-Fixture 1002 'Application Hang' $legacyHang -Classic) 1002 'Application Hang'
Assert-True ($r.app -eq 'explorer.exe' -and $null -eq $r.module) 'classic hang'
Assert-True ($null -eq (Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' $legacyCrash) 1000 'Application Error')) 'reject nonclassic positional'
Assert-True ($null -eq (Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' ($legacyCrash+'<Data/>') -Classic) 1000 'Application Error')) 'reject unknown length'
Assert-True ($null -eq (Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' ($legacyCrash.Replace('C:\Windows\explorer.exe','C:\Windows\other.exe')) -Classic) 1000 'Application Error')) 'reject path mismatch'
Assert-True ($null -eq (Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' ($named+'<Data/>')) 1000 'Application Error')) 'reject mixed fields'
Assert-True ($null -eq (Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' ($named+'<Data Name="appname">other.exe</Data>')) 1000 'Application Error')) 'reject duplicate names'
Assert-True ($null -eq (Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' $named -Channel 'System') 1000 'Application Error')) 'reject wrong channel'
Assert-True ($null -eq (Convert-ShellDoctorEventData (New-Fixture 1000 'Application Hang' $named) 1000 'Application Error')) 'reject source mismatch'
Assert-True ($null -eq (Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' ($named.Replace('Explorer.EXE','other.exe'))) 1000 'Application Error')) 'reject other executable'
$r=Convert-ShellDoctorEventData (New-Fixture 1000 'Application Error' ($named.Replace('example.dll','bad-value').Replace('C0000005','bad'))) 1000 'Application Error'
Assert-True ($r.app -eq 'explorer.exe' -and $null -eq $r.module -and $null -eq $r.exceptionCode) 'sanitize invalid fields'
Write-Output "$script:count fixture assertions passed"
