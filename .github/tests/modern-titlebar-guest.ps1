$ErrorActionPreference='Stop'
$root=$null
foreach($candidate in @('\\host.lan\Data\','Z:\')){if(Test-Path ($candidate+'packages\ready.txt')){$root=$candidate;break}}
if(!$root){throw 'Shared evidence directory unavailable'}
$v=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$r=@{Terminal=$true;Stage='PROBE_FAILED';OS=@{Build=[int]$v.CurrentBuildNumber;UBR=[int]$v.UBR}}
try {
 Start-Process explorer.exe -ArgumentList 'C:\Windows'
 Start-Sleep -Seconds 10
 & C:\OEM\modern-titlebar-probe.ps1 -OutputPath ($root+'explorer-titlebar.json')
 $r.Stage='MUTATION_FAILED'
 & C:\OEM\modern-titlebar-mutation.ps1 -EvidenceRoot $root
 $r.Stage='MUTATION_COMPLETE'
}catch{$r.Failure=$_.Exception.Message}
$r|ConvertTo-Json -Depth 5|Set-Content ($root+'issue2365-report.json') -Encoding UTF8
if($r.Stage -ne 'MUTATION_COMPLETE'){exit 1}
