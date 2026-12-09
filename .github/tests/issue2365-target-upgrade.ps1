$ErrorActionPreference='Stop'
$roots=@('\\host.lan\Data\','Z:\')
$local='C:\OEM\issue2365-upgrade-state.json'
$task='Issue2365TargetResume'
$startup=Join-Path ([Environment]::GetFolderPath('Startup')) 'Issue2365TargetResume.cmd'
$bootTask='Issue2365BootObservation'
$state=[ordered]@{}
$prior=$null
$boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('o')
function VersionInfo {
    $v=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    @{Build=[int]$v.CurrentBuildNumber;UBR=[int]$v.UBR;DisplayVersion=$v.DisplayVersion}
}
function Publish([string]$stage) {
    $state.Stage=$stage
    $state.OS=VersionInfo
    $state.Boot=$boot
    $state.Updated=(Get-Date).ToString('o')
    $json=$state|ConvertTo-Json -Depth 5
    Set-Content $local $json -Encoding UTF8
    foreach($root in $roots){try{Set-Content ($root+'issue2365-upgrade.json') $json -Encoding UTF8 -ErrorAction Stop;break}catch{}}
}
function Require([bool]$condition,[string]$message){if(-not $condition){throw $message}}
function GetPackage([string]$root,[string]$name,[string]$sha) {
    $dir='C:\OEM\packages'
    New-Item -ItemType Directory -Path $dir -Force|Out-Null
    $dest=Join-Path $dir $name
    if(-not (Test-Path $dest)){Copy-Item ($root+'packages\'+$name) $dest}
    Require ((Get-FileHash $dest -Algorithm SHA1).Hash.ToLowerInvariant() -eq $sha) ('Package hash mismatch: '+$name)
    $dest
}
$mutex=New-Object System.Threading.Mutex($false,'Local\Issue2365TargetUpgrade')
if(-not $mutex.WaitOne(0)){exit 0}
try{
    if(Test-Path $local){$prior=Get-Content $local -Raw|ConvertFrom-Json}
    if($prior.Stage -in @('PROBE_RETURNED','UPGRADE_FAILED')){exit 0}
    if($prior.Stage -eq 'TARGET_BUILD_READY' -and (Test-Path 'C:\OEM\issue2365-report.json')){
        $previousReport=Get-Content 'C:\OEM\issue2365-report.json' -Raw|ConvertFrom-Json
        if($previousReport.Terminal){exit 0}
    }
    $v=VersionInfo
    Require ($v.Build -eq 26300) 'Clean 26H2 installation did not reach expected build family'
    if($prior.Stage -eq 'RESTART_AFTER_CU' -and $prior.Boot -eq $boot){exit 0}
    $state.PreviousStage=$prior.Stage
    Publish 'CHECKING_BUILD'
    if($v.Build -eq 26300 -and $v.UBR -lt 10248){
        Require ($prior.Stage -ne 'RESTART_AFTER_CU') 'Cumulative update did not advance 26H2 after reboot'
        $account=[Security.Principal.WindowsIdentity]::GetCurrent().Name
        $action=New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -STA -ExecutionPolicy Bypass -File C:\OEM\issue2365-target-upgrade.ps1'
        $logon=New-ScheduledTaskTrigger -AtLogOn -User $account
        $repeat=New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 2) -RepetitionDuration (New-TimeSpan -Hours 2)
        $principal=New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Highest
        $taskSettings=New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 2) -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName $task -Action $action -Trigger @($logon,$repeat) -Principal $principal -Settings $taskSettings -Force|Out-Null
        # A separate interactive startup entry provides a second launch path.
        # The existing mutex serializes both paths. No logon policy is changed.
        Set-Content -LiteralPath $startup -Encoding Ascii -Value '@echo off','start "" /min powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File C:\OEM\issue2365-target-upgrade.ps1'
        # Record whether Windows reaches Task Scheduler after servicing even
        # if the interactive session never starts.
        $observer=@'
$ErrorActionPreference='Continue'
for($i=0;$i -lt 20;$i++){
    try {
        $os=Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $v=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        $t=Get-ScheduledTask -TaskName Issue2365TargetResume -ErrorAction SilentlyContinue
        $info=Get-ScheduledTaskInfo -TaskName Issue2365TargetResume -ErrorAction SilentlyContinue
        $record=@{Stage='POST_REBOOT_OBSERVATION';Boot=$os.LastBootUpTime.ToString('o');Build=$v.CurrentBuildNumber;UBR=$v.UBR;ExplorerProcesses=@(Get-Process explorer -ErrorAction SilentlyContinue).Count;TaskState=[string]$t.State;LastTaskResult=$info.LastTaskResult;Updated=(Get-Date).ToString('o')}|ConvertTo-Json
        Set-Content C:\OEM\issue2365-boot-observation.json $record -Encoding UTF8
        Set-Content '\\host.lan\Data\issue2365-boot-observation.json' $record -Encoding UTF8 -ErrorAction Stop
    }catch{}
    Start-Sleep -Seconds 30
}
'@
        Set-Content C:\OEM\issue2365-boot-observation.ps1 $observer -Encoding UTF8
        $obsAction=New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\OEM\issue2365-boot-observation.ps1'
        $obsPrincipal=New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        Register-ScheduledTask -TaskName $bootTask -Action $obsAction -Trigger (New-ScheduledTaskTrigger -AtStartup) -Principal $obsPrincipal -Force|Out-Null
        $root=$null
        for($i=0;$i -lt 100;$i++){
            foreach($candidate in $roots){if(Test-Path ($candidate+'packages\ready.txt')){$root=$candidate;break}}
            if($root){break}
            Start-Sleep -Seconds 3
        }
        Require ([bool]$root) 'Update packages unavailable'
        $null=GetPackage $root 'windows11.0-kb5043080-x64_953449672073f8fb99badb4cc6d5d7849b9c83e8.msu' '953449672073f8fb99badb4cc6d5d7849b9c83e8'
        $cu=GetPackage $root 'windows11.0-kb5135566-x64_3252a3d27b5f97cc344b68f79473bc2e82cac65d.msu' '3252a3d27b5f97cc344b68f79473bc2e82cac65d'
        Publish 'INSTALLING_CU_ON_26H2'
        $log='C:\OEM\KB5135566-dism.log'
        $p=Start-Process dism.exe -ArgumentList ('/Online /Add-Package /PackagePath:"'+$cu+'" /NoRestart /Quiet /LogPath:"'+$log+'"') -PassThru -Wait
        $state.CUExit=$p.ExitCode
        foreach($candidate in $roots){try{Copy-Item $log ($candidate+'KB5135566-dism.log') -Force -ErrorAction Stop;break}catch{}}
        Require ($p.ExitCode -in @(0,3010)) ('DISM failed: '+$p.ExitCode)
        Publish 'RESTART_AFTER_CU'
        Restart-Computer -Force
        exit
    }
    Require ($v.Build -eq 26300 -and $v.UBR -eq 10248) 'Affected build not reached'
    Publish 'TARGET_BUILD_READY'
    Start-Sleep -Seconds 15
    & C:\OEM\issue2365-guest.ps1
    $guestExit=$LASTEXITCODE
    Require (Test-Path 'C:\OEM\issue2365-report.json') 'Guest probe returned without a local report'
    $report=Get-Content 'C:\OEM\issue2365-report.json' -Raw|ConvertFrom-Json
    Require ($report.Terminal -eq $true) 'Guest probe returned without a terminal report'
    Publish 'PROBE_RETURNED'
    Remove-Item -LiteralPath $startup -ErrorAction SilentlyContinue
    foreach($name in @($task,$bootTask)){
        if(Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue){Unregister-ScheduledTask -TaskName $name -Confirm:$false}
    }
    exit $guestExit
}catch{
    $state.Failure=$_.Exception.Message
    Publish 'UPGRADE_FAILED'
    $report=@{Stage='PROBE_FAILED';Terminal=$true;Failure=$state.Failure;OS=(VersionInfo)}|ConvertTo-Json -Depth 5
    foreach($root in $roots){try{Set-Content ($root+'issue2365-report.json') $report -Encoding UTF8 -ErrorAction Stop;break}catch{}}
    exit 1
}finally{$mutex.ReleaseMutex();$mutex.Dispose()}
