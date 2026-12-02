# Read-only process module snapshots. No module paths or executable contents are exported.
function Convert-ShellDoctorModuleNames {
    param([AllowEmptyCollection()][object[]]$Names=@())
    $limit=4096
    $seen=[System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $invalid=0
    $observed=[Math]::Min($Names.Count,$limit)
    for($i=0;$i -lt $observed;$i++) {
        $raw=$Names[$i]
        if ($raw -isnot [string] -or $raw.Length -gt 1024) { $invalid++; continue }
        $name=($raw.Trim() -split '[\\/]')[-1].ToLowerInvariant()
        if ($name -cnotmatch '^[a-z0-9][a-z0-9 ._+()-]{0,127}\.(exe|dll|ocx|cpl|drv)$') { $invalid++; continue }
        [void]$seen.Add($name)
    }
    $sorted=[string[]]@($seen)
    [Array]::Sort($sorted,[StringComparer]::Ordinal)
    [pscustomobject]@{
        moduleNames=$sorted
        examinedCount=$observed
        rejectedCount=$invalid
        distinctNameCount=$sorted.Count
        truncated=($Names.Count -gt $limit)
    }
}

function Read-ShellDoctorProcessModules {
    param([Parameter(Mandatory)][int]$ProcessId,[Parameter(Mandatory)][string]$ExpectedName)
    $snapshot=[ordered]@{
        processId=$ProcessId
        sessionId=$null
        capturedAtUtc=[DateTime]::UtcNow.ToString('o',[Globalization.CultureInfo]::InvariantCulture)
        status='unavailable'
        reason='process_or_modules_unavailable'
        moduleNames=@()
        examinedCount=0
        rejectedCount=0
        distinctNameCount=0
        truncated=$false
    }
    try {
        $before=Get-Process -Id $ProcessId -ErrorAction Stop
        if ($before.ProcessName -ine $ExpectedName) {
            $snapshot.reason='process_identity_changed'
            return [pscustomobject]$snapshot
        }
        $started=$before.StartTime.ToUniversalTime().Ticks
        $snapshot.sessionId=$before.SessionId
        $modules=@(Get-Process -Id $ProcessId -Module -ErrorAction Stop)
        $after=Get-Process -Id $ProcessId -ErrorAction Stop
        if ($after.ProcessName -ine $ExpectedName -or $after.StartTime.ToUniversalTime().Ticks -ne $started) {
            $snapshot.reason='process_identity_changed'
            return [pscustomobject]$snapshot
        }
        if ($modules.Count -eq 0) {
            $snapshot.reason='no_modules_returned'
            return [pscustomobject]$snapshot
        }
        $names=@(foreach($module in $modules) { $module.ModuleName })
        $summary=Convert-ShellDoctorModuleNames -Names $names
        foreach($key in @('moduleNames','examinedCount','rejectedCount','distinctNameCount','truncated')) {
            $snapshot[$key]=$summary.$key
        }
        $snapshot.status='observed'
        $snapshot.reason=$null
        if($summary.truncated -or $summary.rejectedCount -gt 0) {
            $snapshot.status='partial'
            $snapshot.reason='bounded_or_unrecognized_names'
        }
    } catch {
        # Exception messages can contain file paths and local account information.
        # Report a fixed reason rather than exporting exception text.
        $snapshot.status='unavailable'
        $snapshot.reason='process_or_modules_unavailable'
        $snapshot.moduleNames=@()
        $snapshot.examinedCount=0
        $snapshot.rejectedCount=0
        $snapshot.distinctNameCount=0
        $snapshot.truncated=$false
    }
    [pscustomobject]$snapshot
}

function Get-ShellDoctorExplorerModuleSnapshot {
    $processLimit=32
    $processes=@(Get-Process -ErrorAction Stop | Where-Object { $_.ProcessName -ieq 'explorer' } | Sort-Object -Property Id)
    $snapshots=@(foreach($process in ($processes | Select-Object -First $processLimit)) {
        Read-ShellDoctorProcessModules -ProcessId $process.Id -ExpectedName 'explorer'
    })
    [pscustomobject]@{
        schemaVersion=1
        capturedAtUtc=[DateTime]::UtcNow.ToString('o',[Globalization.CultureInfo]::InvariantCulture)
        scope='Local Explorer process module name observations'
        interpretation='A loaded module name is not proof of a fault, vendor, signature, or causal relationship. Snapshots are not atomic.'
        observedProcessCount=$processes.Count
        processLimit=$processLimit
        truncated=($processes.Count -gt $processLimit)
        processes=$snapshots
    }
}
