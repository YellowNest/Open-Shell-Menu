$ErrorActionPreference='Stop'
$roots=@('Z:\','\\host.lan\Shared\')
$local='C:\OEM\issue2365-upgrade-state.json'
$task='Issue2365Resume'
$state=[ordered]@{}
$prior=$null
if(Test-Path $local){$prior=Get-Content $local -Raw|ConvertFrom-Json}
function VersionInfo {
    $v=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    return @{Build=[int]$v.CurrentBuildNumber;UBR=[int]$v.UBR;DisplayVersion=$v.DisplayVersion}
}
function Publish([string]$stage) {
    $state.Stage=$stage
    $state.OS=VersionInfo
    $state.Updated=(Get-Date).ToString('o')
    $json=$state|ConvertTo-Json -Depth 5
    Set-Content $local $json -Encoding UTF8
    foreach($root in $roots){
        try{Set-Content ($root+'issue2365-upgrade.json') $json -Encoding UTF8;break}catch{}
    }
}
function Require([bool]$condition,[string]$message){if(-not $condition){throw $message}}
function GetPackage([string]$root,[string]$name,[string]$dir,[string]$sha) {
    New-Item -ItemType Directory -Path $dir -Force|Out-Null
    $dest=Join-Path $dir $name
    if(-not (Test-Path $dest)){Copy-Item ($root+'packages\'+$name) $dest}
    Require ((Get-FileHash $dest -Algorithm SHA1).Hash.ToLowerInvariant() -eq $sha) ('Package hash mismatch: '+$name)
    return $dest
}
function AddPackage([string]$path,[string]$label) {
    Publish ('INSTALLING_'+$label)
    $log='C:\OEM\'+$label+'-dism.log'
    $p=Start-Process dism.exe -ArgumentList ('/Online /Add-Package /PackagePath:"'+$path+'" /NoRestart /Quiet /LogPath:"'+$log+'"') -PassThru -Wait
    $state[$label+'Exit']=$p.ExitCode
    foreach($root in $roots){try{Copy-Item $log ($root+$label+'-dism.log') -Force;break}catch{}}
    Require ($p.ExitCode -in @(0,3010)) ('DISM failed for '+$label+': '+$p.ExitCode)
}
function Reboot([string]$stage) {
    Publish $stage
    Restart-Computer -Force
}
try{
    $state.PreviousStage=$prior.Stage
    Publish 'CHECKING_BUILD'
    $v=VersionInfo
    Require ($v.Build -in @(26100,26200,26300)) 'Unexpected Windows servicing family'
    $root=$null
    for($i=0;$i -lt 100;$i++){
        foreach($candidate in $roots){if(Test-Path ($candidate+'packages\ready.txt')){$root=$candidate;break}}
        if($root){break}
        Start-Sleep -Seconds 3
    }
    Require ([bool]$root) 'Update packages unavailable'
    # Resume in the same interactive desktop after the two servicing reboots.
    $account=[Security.Principal.WindowsIdentity]::GetCurrent().Name
    $action=New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\OEM\issue2365-upgrade.ps1'
    $trigger=New-ScheduledTaskTrigger -AtLogOn -User $account
    $principal=New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Principal $principal -Force|Out-Null
    if($v.UBR -lt 10075){
        Require ($prior.Stage -ne 'RESTART_AFTER_CU') 'KB5132057 did not advance the build after restart'
        Publish 'COPYING_CUMULATIVE_UPDATE'
        $dir='C:\OEM\packages\cumulative'
        $null=GetPackage $root 'windows11.0-kb5043080-x64_953449672073f8fb99badb4cc6d5d7849b9c83e8.msu' $dir '953449672073f8fb99badb4cc6d5d7849b9c83e8'
        $cu=GetPackage $root 'windows11.0-KB5132057-x64_ed1098ec42ade595190d4af1134f9ea60cd242ca.msu' $dir 'ed1098ec42ade595190d4af1134f9ea60cd242ca'
        AddPackage $cu 'KB5132057'
        Reboot 'RESTART_AFTER_CU'
        exit
    }
    if($v.Build -lt 26300){
        Require ($prior.Stage -ne 'RESTART_AFTER_ENABLEMENT') '26H2 enablement did not advance the build after restart'
        $ep=GetPackage $root 'Windows11.0-KB5121794-x64_5e20a3cce48d6611b16bdec42b07167f5456586a.msu' 'C:\OEM\packages\enablement' '5e20a3cce48d6611b16bdec42b07167f5456586a'
        AddPackage $ep 'KB5121794'
        Reboot 'RESTART_AFTER_ENABLEMENT'
        exit
    }
    Require ($v.Build -eq 26300 -and $v.UBR -ge 10075) 'Reported affected 26H2 servicing level not reached'
    Publish 'TARGET_BUILD_READY'
    Unregister-ScheduledTask -TaskName $task -Confirm:$false
    & C:\OEM\issue2365-guest.ps1
    exit $LASTEXITCODE
}catch{
    $state.Failure=$_.Exception.Message
    Publish 'UPGRADE_FAILED'
    $report=@{Stage='PROBE_FAILED';Terminal=$true;Failure=$state.Failure;OS=(VersionInfo)}|ConvertTo-Json -Depth 5
    foreach($root in $roots){
        try{Set-Content ($root+'issue2365-report.json') $report -Encoding UTF8;break}catch{}
    }
    exit 1
}
