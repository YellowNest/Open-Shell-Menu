$ErrorActionPreference='Stop'
$root=$null
foreach($candidate in @('\\host.lan\Data\','Z:\')){if(Test-Path ($candidate+'packages\ready.txt')){$root=$candidate;break}}
if(!$root){throw 'Shared evidence directory unavailable'}
$v=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$r=[ordered]@{Terminal=$true;Stage='TOPOLOGY_FAILED';OS=@{Build=[int]$v.CurrentBuildNumber;UBR=[int]$v.UBR}}
function Windows { @($shell.Windows() | Where-Object { $_.FullName -match '\\explorer\.exe$' }) }
function WaitNew($before,[string]$url) {
 for($i=0;$i -lt 80;$i++){
  foreach($window in (Windows)){
   if([long]$window.HWND -notin $before -and $window.LocationURL.TrimEnd('/') -ieq $url.TrimEnd('/')){return $window}
  }
  Start-Sleep -Milliseconds 250
 }
 throw ('New Explorer window not found: '+$url)
}
try{
 $shell=New-Object -ComObject Shell.Application
 $before=@(Windows | ForEach-Object {[long]$_.HWND})
 Start-Process explorer.exe -ArgumentList '/n,C:\Windows'
 $modern=WaitNew $before 'file:///C:/Windows'
 $r.ModernHwnd=[long]$modern.HWND
 Start-Sleep -Seconds 5
 & C:\OEM\modern-titlebar-probe.ps1 -OutputPath ($root+'modern-topology.json')
 $before=@(Windows | ForEach-Object {[long]$_.HWND})
 $psi=New-Object System.Diagnostics.ProcessStartInfo
 $psi.FileName='shell:::{26EE0668-A00A-44D7-9371-BEB064C98683}\0\::{4336A54D-038B-4685-AB02-99BB52D3FB8B}'
 $psi.UseShellExecute=$true
 $psi.Verb='open'
 [void][Diagnostics.Process]::Start($psi)
 $classic=WaitNew $before ('file:///'+$env:PUBLIC.Replace('\','/'))
 $r.ClassicHwnd=[long]$classic.HWND
 $classic.Navigate('C:\Windows')
 for($i=0;$i -lt 80 -and $classic.LocationURL -ine 'file:///C:/Windows';$i++){Start-Sleep -Milliseconds 250}
 if($classic.LocationURL -ine 'file:///C:/Windows'){throw 'Classic navigation did not complete'}
 Start-Sleep -Seconds 5
 & C:\OEM\modern-titlebar-probe.ps1 -OutputPath ($root+'classic-topology.json')
 $r.Stage='TOPOLOGY_COMPLETE'
}catch{$r.Failure=$_.Exception.Message}
$r|ConvertTo-Json -Depth 5|Set-Content ($root+'issue2365-report.json') -Encoding UTF8
if($r.Stage -ne 'TOPOLOGY_COMPLETE'){exit 1}
