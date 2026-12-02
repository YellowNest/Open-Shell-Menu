# Read-only collection from the local Windows Application event log.
[CmdletBinding()]
param([ValidateRange(1,90)][int]$Days=7,[ValidateRange(1,10000)][int]$MaxEvents=2000,[Parameter(Mandatory)][string]$OutputPath)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/event-data.ps1"
$filter=@{LogName='Application';Id=@(1000,1002);ProviderName=@('Application Error','Application Hang');StartTime=(Get-Date).AddDays(-$Days)}
try { $events=@(Get-WinEvent -FilterHashtable $filter -MaxEvents $MaxEvents -ErrorAction Stop) }
catch { if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { $events=@() } else { throw } }
$records=@(foreach($event in $events) {
    if (($event.Id -eq 1000 -and $event.ProviderName -ne 'Application Error') -or ($event.Id -eq 1002 -and $event.ProviderName -ne 'Application Hang')) { continue }
    [xml]$xml=$event.ToXml()
    $parsed=Convert-ShellDoctorEventData -Xml $xml -EventId $event.Id -Provider $event.ProviderName
    if (-not $parsed) { continue }
    [pscustomobject]@{eventId=[int]$event.Id;provider=$event.ProviderName;timestamp=$event.TimeCreated.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ',[Globalization.CultureInfo]::InvariantCulture);app=$parsed.app;module=$parsed.module;exceptionCode=$parsed.exceptionCode;recordId=[string]$event.RecordId}
})
if(Test-Path -LiteralPath $OutputPath) { throw 'Output file already exists; choose a new path.' }
$json=ConvertTo-Json -InputObject $records -Depth 4
$path=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
$stream=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try { $writer=[IO.StreamWriter]::new($stream,[Text.UTF8Encoding]::new($false)); try { $writer.Write($json) } finally { $writer.Dispose() } } finally { $stream.Dispose() }
if($events.Count -eq $MaxEvents) { Write-Warning 'Event cap reached; older matching events may be missing.' }
Write-Output ("Exported {0} Explorer events." -f $records.Count)
