# Converts only recognized Application log event-data layouts.
function Convert-ShellDoctorEventData {
    param([Parameter(Mandatory)][xml]$Xml,[int]$EventId,[string]$Provider)
    if (-not (($EventId -eq 1000 -and $Provider -ceq 'Application Error') -or
              ($EventId -eq 1002 -and $Provider -ceq 'Application Hang'))) { return }
    $ns=[System.Xml.XmlNamespaceManager]::new($Xml.NameTable)
    $ns.AddNamespace('e','http://schemas.microsoft.com/win/2004/08/events/event')
    $system=$Xml.SelectSingleNode('/e:Event/e:System',$ns)
    if (-not $system) { return }
    $channel=$system.SelectSingleNode('e:Channel',$ns)
    $source=$system.SelectSingleNode('e:Provider',$ns)
    $id=$system.SelectSingleNode('e:EventID',$ns)
    if (-not $channel -or -not $source -or -not $id -or
        $channel.InnerText -cne 'Application' -or
        $source.GetAttribute('Name') -cne $Provider -or
        $id.InnerText -ne [string]$EventId) { return }
    $nodes=@($Xml.SelectNodes('/e:Event/e:EventData/e:Data',$ns))
    if ($nodes.Count -eq 0) { return }
    $named=@{}
    $unnamed=0
    foreach ($node in $nodes) {
        $name=$node.GetAttribute('Name')
        if (-not $name) { $unnamed++; continue }
        if ($named.ContainsKey($name)) { return }
        $named[$name]=$node.InnerText
    }
    $app=$null; $module=$null; $exception=$null
    if ($unnamed -eq 0) {
        $app=$named['AppName']; if (-not $app) { $app=$named['FaultingApplicationName'] }
        if ($EventId -eq 1000) {
            $module=$named['ModuleName']; if (-not $module) { $module=$named['FaultingModuleName'] }
            $exception=$named['ExceptionCode']
        }
    } elseif ($unnamed -eq $nodes.Count -and -not $source.HasAttribute('Guid') -and $id.GetAttribute('Qualifiers') -eq '0') {
        # Classic provider layouts observed in Windows 10 Application logs.
        # Require the known field count and corroborating executable path.
        if ($EventId -eq 1000 -and $nodes.Count -eq 15) {
            $app=$nodes[0].InnerText
            if ($nodes[1].InnerText -notmatch '^\d+\.\d+\.\d+\.\d+$' -or
                ($nodes[10].InnerText -split '[\\/]')[-1] -ine 'explorer.exe') { return }
            $module=$nodes[3].InnerText
            $exception=$nodes[6].InnerText
        } elseif ($EventId -eq 1002 -and $nodes.Count -eq 10) {
            $app=$nodes[0].InnerText
            if ($nodes[1].InnerText -notmatch '^\d+\.\d+\.\d+\.\d+$' -or
                ($nodes[5].InnerText -split '[\\/]')[-1] -ine 'explorer.exe') { return }
        } else { return }
    } else { return }
    if (-not $app -or ($app -split '[\\/]')[-1] -ine 'explorer.exe') { return }
    if ($module) { $module=($module -split '[\\/]')[-1].Trim().ToLowerInvariant() }
    if ($module -notmatch '^[a-z0-9][a-z0-9 ._+()-]{0,127}\.(exe|dll|ocx|cpl|drv)$') { $module=$null }
    if ($exception -notmatch '^(0x)?[0-9a-f]{8}$') { $exception=$null }
    [pscustomobject]@{app='explorer.exe';module=$module;exceptionCode=$exception}
}
