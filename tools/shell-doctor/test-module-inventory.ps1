$ErrorActionPreference='Stop'
. "$PSScriptRoot/module-inventory.ps1"
$script:count=0
function Assert-True([bool]$Condition,[string]$Label) {
    if (-not $Condition) { throw "Module inventory test failed: $Label" }
    $script:count++
}
$r=Convert-ShellDoctorModuleNames -Names @('SHELL32.DLL','C:\private\EXAMPLE.dll','example.dll','a.exe','invalid','',123,$null)
Assert-True ($r.examinedCount -eq 8) 'examined'
Assert-True ($r.rejectedCount -eq 4) 'invalid'
Assert-True ($r.distinctNameCount -eq 3) 'unique names'
Assert-True (($r.moduleNames -join ',') -ceq 'a.exe,example.dll,shell32.dll') 'ordinal sort and normalization'
Assert-True ((ConvertTo-Json $r -Depth 4) -notmatch 'private') 'no path disclosure'
Assert-True (-not $r.truncated) 'small input'
$r=Convert-ShellDoctorModuleNames -Names @()
Assert-True ($r.moduleNames.Count -eq 0 -and $r.examinedCount -eq 0) 'empty array'
$atLimit=@(1..4096 | ForEach-Object { 'z.dll' })
Assert-True ($atLimit.Count -eq 4096) 'fixture at limit has 4096 entries'
$r=Convert-ShellDoctorModuleNames -Names $atLimit
Assert-True (-not $r.truncated -and $r.examinedCount -eq 4096 -and $r.distinctNameCount -eq 1 -and $r.rejectedCount -eq 0) 'exact module cap'
$overLimit=$atLimit+@('ignored.dll')
Assert-True ($overLimit.Count -eq 4097) 'fixture over limit has 4097 entries'
$r=Convert-ShellDoctorModuleNames -Names $overLimit
Assert-True ($r.truncated -and $r.examinedCount -eq 4096 -and $r.distinctNameCount -eq 1 -and $r.rejectedCount -eq 0 -and $r.moduleNames[0] -ceq 'z.dll') 'module cap'
$r=Convert-ShellDoctorModuleNames -Names @((('a'*1025)+'.dll'),'..\bad.ps1','x.dll:stream','CON.dll')
Assert-True ($r.rejectedCount -eq 3 -and $r.moduleNames.Count -eq 1) 'reject unsupported fields'
$current=Get-Process -Id $PID -ErrorAction Stop
$r=Read-ShellDoctorProcessModules -ProcessId $PID -ExpectedName 'not-the-current-process'
Assert-True ($r.status -eq 'unavailable' -and $r.reason -eq 'process_identity_changed' -and $r.moduleNames.Count -eq 0) 'identity check'
$r=Read-ShellDoctorProcessModules -ProcessId $PID -ExpectedName $current.ProcessName
Assert-True ($r.status -in @('observed','partial') -and $r.distinctNameCount -gt 0) 'real module enumeration of test process'
Assert-True ($r.moduleNames.Count -eq $r.distinctNameCount -and $r.examinedCount -ge $r.distinctNameCount) 'real count consistency'
Assert-True (($r.moduleNames | Where-Object { $_ -match '[\\/]' } | Measure-Object).Count -eq 0) 'real basenames only'
$report=Get-ShellDoctorExplorerModuleSnapshot
Assert-True ($report.schemaVersion -eq 1 -and $report.processes.Count -le $report.processLimit) 'Explorer snapshot envelope'
Assert-True ($report.observedProcessCount -ge $report.processes.Count) 'Explorer process count'
Assert-True (($report.processes | Where-Object { $_.status -notin @('observed','partial','unavailable') } | Measure-Object).Count -eq 0) 'Explorer statuses'
Write-Output "$script:count module inventory assertions passed"
