$ErrorActionPreference='Stop'
$roots=@('\\host.lan\Data\','Z:\')
$local='C:\OEM\issue2365-upgrade-state.json'
$task='Issue2365TargetResume'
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
    if($prior.Stage -in @('TARGET_BUILD_READY','UPGRADE_FAILED')){exit 0}
    $v=VersionInfo
    Require ($v.Build -eq 26300 -or $v.Build -gt 26300) 'Clean 26H2 installation did not reach expected build family'
    if($prior.Stage -in @('RESTART_AFTER_CU','RESTART_AFTER_DECEMBER_CU') -and $prior.Boot -eq $boot){exit 0}
    $state.PreviousStage=$prior.Stage
    Publish 'CHECKING_BUILD'
    if($v.Build -eq 26300 -and $v.UBR -lt 10075){
        Require ($prior.Stage -ne 'RESTART_AFTER_CU') 'Cumulative update did not advance 26H2 after reboot'
        $account=[Security.Principal.WindowsIdentity]::GetCurrent().Name
        $action=New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -STA -ExecutionPolicy Bypass -File C:\OEM\issue2365-target-upgrade.ps1'
        $logon=New-ScheduledTaskTrigger -AtLogOn -User $account
        $repeat=New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 2) -RepetitionDuration (New-TimeSpan -Hours 2)
        $principal=New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Highest
        Register-ScheduledTask -TaskName $task -Action $action -Trigger @($logon,$repeat) -Principal $principal -Force|Out-Null
        $root=$null
        for($i=0;$i -lt 100;$i++){
            foreach($candidate in $roots){if(Test-Path ($candidate+'packages\ready.txt')){$root=$candidate;break}}
            if($root){break}
            Start-Sleep -Seconds 3
        }
        Require ([bool]$root) 'Update packages unavailable'
        $null=GetPackage $root 'windows11.0-kb5043080-x64_953449672073f8fb99badb4cc6d5d7849b9c83e8.msu' '953449672073f8fb99badb4cc6d5d7849b9c83e8'
        $cu=GetPackage $root 'windows11.0-KB5132057-x64_ed1098ec42ade595190d4af1134f9ea60cd242ca.msu' 'ed1098ec42ade595190d4af1134f9ea60cd242ca'
        Publish 'INSTALLING_CU_ON_26H2'
        $log='C:\OEM\KB5132057-dism.log'
        $p=Start-Process dism.exe -ArgumentList ('/Online /Add-Package /PackagePath:"'+$cu+'" /NoRestart /Quiet /LogPath:"'+$log+'"') -PassThru -Wait
        $state.CUExit=$p.ExitCode
        foreach($candidate in $roots){try{Copy-Item $log ($candidate+'KB5132057-dism.log') -Force -ErrorAction Stop;break}catch{}}
        Require ($p.ExitCode -in @(0,3010)) ('DISM failed: '+$p.ExitCode)
        Publish 'RESTART_AFTER_CU'
        Restart-Computer -Force
        exit
    }
    Require ($v.Build -eq 26300 -and $v.UBR -ge 10075) 'Baseline build not reached'
    if($v.UBR -lt 10248){
        Require ($prior.Stage -ne 'RESTART_AFTER_DECEMBER_CU') 'December cumulative update did not advance build after reboot'
        Publish 'SEARCHING_DECEMBER_CU'
        $session=New-Object -ComObject Microsoft.Update.Session
        $searcher=$session.CreateUpdateSearcher()
        $searcher.ServerSelection=2
        $searcher.Online=$true
        $search=$searcher.Search("IsInstalled=0 and Type='Software' and IsHidden=0")
        $matches=@(foreach($update in $search.Updates){if(@($update.KBArticleIDs) -contains '5135566'){$update}})
        $state.OfferedUpdates=@(foreach($update in $search.Updates){@{Title=$update.Title;KB=@($update.KBArticleIDs)}})
        Require ($matches.Count -eq 1) 'Expected exactly one applicable KB5135566 update from Windows Update'
        $update=$matches[0]
        if(-not $update.EulaAccepted){$update.AcceptEula()}
        $collection=New-Object -ComObject Microsoft.Update.UpdateColl
        [void]$collection.Add($update)
        $downloader=$session.CreateUpdateDownloader()
        $downloader.Updates=$collection
        Publish 'DOWNLOADING_DECEMBER_CU'
        $download=$downloader.Download()
        $state.DownloadResult=[int]$download.ResultCode
        Require ($download.ResultCode -eq 2 -and $update.IsDownloaded) 'December update download failed'
        $installer=$session.CreateUpdateInstaller()
        $installer.Updates=$collection
        Publish 'INSTALLING_DECEMBER_CU'
        $result=$installer.Install()
        $state.DecemberResult=[int]$result.ResultCode
        $state.DecemberHResult=$result.HResult
        Require ($result.ResultCode -eq 2) 'December update installation failed'
        Publish 'RESTART_AFTER_DECEMBER_CU'
        Restart-Computer -Force
        exit
    }
    Require ($v.UBR -eq 10248) 'Exact December build not reached'
    Publish 'TARGET_BUILD_READY'
    if(Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue){Unregister-ScheduledTask -TaskName $task -Confirm:$false}
    Start-Sleep -Seconds 15
    & C:\OEM\issue2365-guest.ps1
    exit $LASTEXITCODE
}catch{
    $state.Failure=$_.Exception.Message
    Publish 'UPGRADE_FAILED'
    $report=@{Stage='PROBE_FAILED';Terminal=$true;Failure=$state.Failure;OS=(VersionInfo)}|ConvertTo-Json -Depth 5
    foreach($root in $roots){try{Set-Content ($root+'issue2365-report.json') $report -Encoding UTF8 -ErrorAction Stop;break}catch{}}
    exit 1
}finally{$mutex.ReleaseMutex();$mutex.Dispose()}
