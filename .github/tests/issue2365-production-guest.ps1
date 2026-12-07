$ErrorActionPreference='Stop'
$state=[ordered]@{Stage='BOOT';Terminal=$false;Snapshots=@();Calls=@();NavigationTests=@();ResizeTests=@();ResizeSnapshots=@();TabTests=@();TabSnapshots=@();HistoryTests=@();ActivationTests=@()}
$roots=@('\\host.lan\Data\','Z:\')
$trace=Join-Path $env:TEMP 'OpenShell-ExplorerBand-2365.log'
function Publish([string]$stage,[bool]$terminal=$false) {
    $state.Stage=$stage
    $state.Terminal=$terminal
    $state.Updated=(Get-Date).ToString('o')
    $json=$state|ConvertTo-Json -Depth 10
    Set-Content C:\OEM\issue2365-report.json $json -Encoding UTF8
    foreach($root in $roots) {
        try {
            Set-Content ($root+'issue2365-report.json') $json -Encoding UTF8 -ErrorAction Stop
            # Publish bounded trace separately after activation, not on every checkpoint.
            return
        } catch {
            Add-Content C:\OEM\issue2365-share-errors.log $_.Exception.Message
        }
    }
}
# Read a bounded snapshot of the append-only native trace, never a live tail.
function ReadTrace {
    if(-not (Test-Path $trace)){return}
    $stream=[IO.File]::Open($trace,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $length=[int][Math]::Min($stream.Length,262144)
        $bytes=New-Object byte[] $length
        $offset=0
        while($offset -lt $length){
            $n=$stream.Read($bytes,$offset,$length-$offset)
            if($n -eq 0){break}
            $offset+=$n
        }
        [Text.Encoding]::ASCII.GetString($bytes,0,$offset) -split '\r?\n' | Where-Object {$_}
    } finally {$stream.Dispose()}
}
function Require([bool]$condition,[string]$message) {if(-not $condition){throw $message}}
function Snapshot($window,[string]$label,[bool]$resize=$false,[bool]$tab=$false) {
    $h=[IntPtr][long]$window.HWND
    $children=[System.Collections.Generic.List[object]]::new()
    $cb=[BandProbe+EnumProc]{
        param($child,$data)
        $name=[Text.StringBuilder]::new(256)
        [void][BandProbe]::GetClassName($child,$name,256)
        $rect=New-Object 'BandProbe+Rect'
        [void][BandProbe]::GetWindowRect($child,[ref]$rect)
        $children.Add(@{Class=$name.ToString();Handle=$child.ToInt64();Parent=[BandProbe]::GetParent($child).ToInt64();Visible=[BandProbe]::IsWindowVisible($child);Left=$rect.Left;Top=$rect.Top;Right=$rect.Right;Bottom=$rect.Bottom})
        return $true
    }
    [void][BandProbe]::EnumChildWindows($h,$cb,[IntPtr]::Zero)
    $procId=[uint32]0
    [void][BandProbe]::GetWindowThreadProcessId($h,[ref]$procId)
    $moduleNames=@()
    $moduleError=$null
    try {$moduleNames=@((Get-Process -Id $procId).Modules|Where-Object {$_.ModuleName -like '*ClassicExplorer*'}|ForEach-Object ModuleName)}
    catch {$moduleError=$_.Exception.Message}
    $list=@($children.ToArray())
    $observedHandles=@()
    foreach($line in @(ReadTrace)){
        if($line -match ('^pid='+$procId+' tid=\d+ (?:Band (?:GetWindow|GetBandInfo|ShowDW show|ShowDW hide|window created)|BHO alternate toolbar visible) hr=0x00000000 hwnd=([0-9A-Fa-f]+) ')){
            $observedHandles+=[Convert]::ToInt64($Matches[1],16)
        }
    }
    $wrappers=@($list|Where-Object {$_.Class -eq 'OpenShell.CBandWindow'})
    $rebars=@($list|Where-Object {$_.Class -eq 'ReBarWindow32' -and $wrappers.Handle -contains $_.Parent})
    $toolbars=@($list|Where-Object {$_.Class -eq 'ToolbarWindow32' -and $_.Handle -ne 0 -and
        ($wrappers.Handle -contains $_.Parent -or $rebars.Handle -contains $_.Parent) -and $moduleNames -contains 'ClassicExplorer64.dll'})
    $layout=@()
    foreach($toolbar in $toolbars){
        $rebar=$rebars|Where-Object {$_.Handle -eq $toolbar.Parent}|Select-Object -First 1
        $parent=if($rebar){$rebar.Parent}else{$toolbar.Parent}
        $wrapper=$wrappers|Where-Object {$_.Handle -eq $parent}|Select-Object -First 1
        if(-not $wrapper){continue}
        $hostWindow=$list|Where-Object {$_.Handle -eq $wrapper.Parent -and $_.Class -eq 'ShellTabWindowClass'}|Select-Object -First 1
        if(-not $hostWindow){continue}
        $view=$list|Where-Object {$_.Parent -eq $hostWindow.Handle -and $_.Class -eq 'DUIViewWndClassName' -and $_.Visible}|Select-Object -First 1
        $fits=($toolbar.Visible -and $wrapper.Visible -and $hostWindow.Visible -and $toolbar.Right -gt $toolbar.Left -and $toolbar.Bottom -gt $toolbar.Top -and $toolbar.Left -ge $hostWindow.Left -and $toolbar.Top -ge $hostWindow.Top -and $toolbar.Right -le $hostWindow.Right -and $toolbar.Bottom -le $hostWindow.Bottom)
        $separate=($null -ne $view -and $toolbar.Bottom -le $view.Top -and $view.Right -gt $view.Left -and $view.Bottom -gt $view.Top)
        $layout+=@{Toolbar=$toolbar;Wrapper=$wrapper;Rebar=$rebar;Host=$hostWindow;View=$view;FitsHost=$fits;SeparateFromContent=$separate}
    }
    $snapshot=@{AlternateLayout=$layout;Label=$label;Location=[string]$window.LocationURL;Hwnd=$h.ToInt64();ExplorerPid=$procId;ClassicExplorerModules=$moduleNames;ModuleError=$moduleError;BandWindows=@($list|Where-Object {$_.Class -eq 'OpenShell.CBandWindow'});ConfirmedToolbars=$toolbars;Children=$list}
    if($tab){$state.TabSnapshots+=@($snapshot)}elseif($resize){$state.ResizeSnapshots+=@($snapshot)}else{$state.Snapshots+=@($snapshot)}
}
# Explorer can open a folder without granting the caller foreground ownership.
# Transfer foreground ownership without clicking an unrelated window.
function ActivateTestExplorer([IntPtr]$top,[switch]$CaptionClick) {
    $record=[ordered]@{Target=$top.ToInt64();Before=[BandProbe]::GetForegroundWindow().ToInt64();Method='FOREGROUND_HANDOFF';Passed=$false}
    try {
        $cls=[Text.StringBuilder]::new(256)
        [void][BandProbe]::GetClassName($top,$cls,256)
        Require ($cls.ToString() -eq 'CabinetWClass' -and [BandProbe]::GetAncestor($top,2) -eq $top) 'Invalid Explorer activation target'
        if([BandProbe]::GetForegroundWindow() -ne $top){
            # ALT input releases the foreground lock in the isolated interactive guest.
            # No toolbar command is dispatched by this activation step.
            [BandProbe]::keybd_event(0x12,0,0,[UIntPtr]::Zero)
            [BandProbe]::keybd_event(0x12,0,2,[UIntPtr]::Zero)
            $record.SetForegroundResult=[BandProbe]::SetForegroundWindow($top)
            Start-Sleep -Milliseconds 500
        }
        if([BandProbe]::GetForegroundWindow() -ne $top){
            $record.Method='THREAD_INPUT_HANDOFF'
            $record.ThreadHandoff=[BandProbe]::ActivateWithInputQueue($top)
            Start-Sleep -Milliseconds 500
        }
        if($CaptionClick -and [BandProbe]::GetForegroundWindow() -ne $top){
            $bounds=New-Object 'BandProbe+Rect'
            Require ([BandProbe]::GetWindowRect($top,[ref]$bounds)) 'Cannot read Explorer bounds for foreground recovery'
            $record.Method='CAPTION_CLICK'
            foreach($offset in @(12,22,32)){
                $y=$bounds.Top+$offset
                foreach($fraction in @(0.5,0.65,0.35,0.8,0.2)){
                    $x=$bounds.Left+[int](($bounds.Right-$bounds.Left)*$fraction)
                    if([BandProbe]::Hit($x,$y) -ne $top -or [BandProbe]::NonClientHit($top,$x,$y) -ne 2){continue}
                    Require ([BandProbe]::SetCursorPos($x,$y)) 'Cannot move cursor to Explorer caption'
                    [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
                    [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
                    $record.CaptionPoint=@{X=$x;Y=$y}
                    Start-Sleep -Milliseconds 250
                    break
                }
                if([BandProbe]::GetForegroundWindow() -eq $top){break}
            }
        }
        $record.Passed=([BandProbe]::GetForegroundWindow() -eq $top)
        Require $record.Passed 'Selected Explorer window did not acquire foreground ownership'
    }finally{
        $record.After=[BandProbe]::GetForegroundWindow().ToInt64()
        $state.ActivationTests+=@($record)
    }
}
function TestUpButton($window,[string]$folder) {
    $record=[ordered]@{Folder=$folder;Expected='C:\';Passed=$false;InputMode='NOT_SENT';CommandDispatchPassed=$false}
    $raised=$false
    $top=[IntPtr]::Zero
    try {
        $sample=$state.Snapshots[-1]
        $layout=$sample.AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent}|Select-Object -First 1
        Require ($null -ne $layout) 'No verified alternate toolbar to click'
        $toolbar=[IntPtr][long]$layout.Toolbar.Handle
        $top=[IntPtr][long]$sample.Hwnd
        $record.ToolbarHwnd=$toolbar.ToInt64()
        $record.Before=[string]$window.Document.Folder.Self.Path
        Require ($record.Before -eq $folder) 'Unexpected source folder'
        # The first of three test buttons is command 1, bound to Up.
        Require ([BandProbe]::ToolbarQuery($toolbar,0x418,0) -eq 3) 'Expected exactly three test toolbar buttons'
        Require ([BandProbe]::ToolbarQuery($toolbar,0x409,1) -ne 0) 'Up button disabled'
        Require ([BandProbe]::ToolbarQuery($toolbar,0x419,1) -eq 0) 'Unexpected toolbar button index'
        $rect=[BandProbe]::ButtonRect($toolbar,0)
        $width=$rect.Right-$rect.Left
        $height=$rect.Bottom-$rect.Top
        Require ($width -gt 0 -and $height -gt 0 -and $width -le ($layout.Toolbar.Right-$layout.Toolbar.Left) -and $height -le ($layout.Toolbar.Bottom-$layout.Toolbar.Top)) 'Invalid button geometry'
        # FSIA may remain above the Explorer window in the unattended guest.
        # Raise only our test Explorer window, never hide or terminate system windows.
        Require ([BandProbe]::GetAncestor($toolbar,2) -eq $top) 'Toolbar belongs to another top-level window'
        ActivateTestExplorer $top
        $point=[BandProbe]::ScreenPoint($toolbar,[int][Math]::Floor(($rect.Left+$rect.Right)/2),[int][Math]::Floor(($rect.Top+$rect.Bottom)/2))
        $hit=[BandProbe]::Hit($point.X,$point.Y)
        $root=[BandProbe]::GetAncestor($hit,2)
        $rootName=[Text.StringBuilder]::new(256)
        [void][BandProbe]::GetClassName($root,$rootName,256)
        $rootPid=[uint32]0
        [void][BandProbe]::GetWindowThreadProcessId($root,[ref]$rootPid)
        $record.InitialHit=@{Hwnd=$hit.ToInt64();Root=$root.ToInt64();RootClass=$rootName.ToString();RootPid=$rootPid;ExplorerRoot=$top.ToInt64();Foreground=[BandProbe]::GetForegroundWindow().ToInt64()}
        if($rootPid){$record.InitialHit.Process=(Get-Process -Id $rootPid -ErrorAction SilentlyContinue).ProcessName}
        if($hit -ne $toolbar -and $root -ne $top -and $rootName.ToString() -eq 'FSIAWebControlHostClass'){
            $raised=[BandProbe]::SetWindowPos($top,[IntPtr](-1),0,0,0,0,0x0013)
            $record.TemporarilyRaised=$raised
            Start-Sleep -Milliseconds 500
        }
        ActivateTestExplorer $top
        $point=[BandProbe]::ScreenPoint($toolbar,[int][Math]::Floor(($rect.Left+$rect.Right)/2),[int][Math]::Floor(($rect.Top+$rect.Bottom)/2))
        $x=$point.X
        $y=$point.Y
        $hit=[BandProbe]::Hit($x,$y)
        $name=[Text.StringBuilder]::new(256)
        [void][BandProbe]::GetClassName($hit,$name,256)
        $record.Click=@{X=$x;Y=$y;Width=$width;Height=$height;HitHwnd=$hit.ToInt64();HitClass=$name.ToString();HitParent=[BandProbe]::GetParent($hit).ToInt64();Foreground=[BandProbe]::GetForegroundWindow().ToInt64()}
        Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer is not foreground before input'
        if($hit -eq $toolbar){
            Require ([BandProbe]::SetCursorPos($x,$y)) 'Cannot move test cursor'
            Start-Sleep -Milliseconds 200
            Require ([BandProbe]::Hit($x,$y) -eq $toolbar) 'Toolbar hit changed before input'
            [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
            [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
            $record.InputMode='MOUSE'
        }else{
            # Isolate the existing command handler from screen hit-testing. This
            # is not a successful click and must never satisfy the mouse test.
            $wrapper=[BandProbe]::GetParent($toolbar)
            Require ($wrapper.ToInt64() -eq $layout.Toolbar.Parent) 'Toolbar parent changed'
            [BandProbe]::DispatchUp($wrapper,$toolbar)
            $record.InputMode='COMMAND_ONLY'
        }
        for($i=0;$i -lt 20;$i++){
            Start-Sleep -Milliseconds 500
            $record.After=[string]$window.Document.Folder.Self.Path
            if($record.After -eq $record.Expected){break}
        }
        $record.CommandDispatchPassed=($record.InputMode -eq 'COMMAND_ONLY' -and $record.After -eq $record.Expected)
        $record.Passed=($record.InputMode -eq 'MOUSE' -and $record.After -eq $record.Expected)
        if(-not $record.Passed){$record.Error=if($record.InputMode -eq 'COMMAND_ONLY'){'Screen hit did not reach toolbar; command dispatch evaluated separately'}else{'Click did not navigate to the parent folder'}}
    }catch{$record.Error=$_.Exception.Message}
    finally {
        if($raised){$record.TopmostRestored=[BandProbe]::SetWindowPos($top,[IntPtr](-2),0,0,0,0,0x0013)}
    }
    $state.NavigationTests+=@($record)
    Publish 'NAVIGATION_TEST_RECORDED'
}
function TestResize($window,[string]$folder) {
    $record=[ordered]@{Folder=$folder;Passed=$false;Checks=@()}
    $top=[IntPtr]::Zero
    try {
        $baseline=$state.Snapshots[-1]
        $top=[IntPtr][long]$baseline.Hwnd
        $original=@($baseline.AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent})
        Require ($original.Count -eq 1) 'Expected exactly one initial toolbar'
        $originalWidth=$original[0].Host.Right-$original[0].Host.Left
        $record.OriginalHostWidth=$originalWidth
        $record.OriginalToolbar=$original[0].Toolbar.Handle
        foreach($mode in @('MAXIMIZED','RESTORED')){
            $cmd=if($mode -eq 'MAXIMIZED'){3}else{9}
            [void][BandProbe]::ShowWindow($top,$cmd)
            Start-Sleep -Seconds 3
            Snapshot $window ($folder+': '+$mode) $true
            $sample=$state.ResizeSnapshots[-1]
            $visible=@($sample.AlternateLayout|Where-Object {$_.Toolbar.Visible})
            $check=[ordered]@{Mode=$mode;Hwnd=$sample.Hwnd;VisibleToolbars=$visible.Count;Passed=$false}
            if($visible.Count -eq 1){
                $l=$visible[0]
                $check.Toolbar=$l.Toolbar.Handle
                $check.HostWidth=$l.Host.Right-$l.Host.Left
                $check.ToolbarWidth=$l.Toolbar.Right-$l.Toolbar.Left
                $check.FitsHost=$l.FitsHost
                $check.SeparateFromContent=$l.SeparateFromContent
                $check.ExpectedWidthChange=if($mode -eq 'MAXIMIZED'){$check.HostWidth -gt $originalWidth}else{$check.HostWidth -eq $originalWidth}
                $check.Passed=($sample.Hwnd -eq $baseline.Hwnd -and $check.Toolbar -eq $record.OriginalToolbar -and $check.FitsHost -and $check.SeparateFromContent -and $check.ToolbarWidth -eq $check.HostWidth -and $check.ExpectedWidthChange)
            }
            $record.Checks+=@($check)
        }
        $record.Passed=(@($record.Checks|Where-Object {$_.Passed}).Count -eq 2)
    }catch{$record.Error=$_.Exception.Message}
    finally{if($top -ne [IntPtr]::Zero){[void][BandProbe]::ShowWindow($top,9)}}
    $state.ResizeTests+=@($record)
    Publish 'RESIZE_TEST_RECORDED'
}
# Read the active address from the actual focused UI, not a possibly inactive
# Shell.Windows COM object that shares the same CabinetWClass HWND.
function ReadActiveTabPath($keys,[IntPtr]$top) {
    Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before address read'
    $keys.SendKeys('^l')
    try {
        for($i=0;$i -lt 10;$i++){
            Start-Sleep -Milliseconds 200
            Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground during address read'
            $element=[System.Windows.Automation.AutomationElement]::FocusedElement
            if($null -eq $element -or $element.Current.ControlType -ne [System.Windows.Automation.ControlType]::Edit){continue}
            $pattern=$null
            if($element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern,[ref]$pattern)){
                return [string]$pattern.Current.Value
            }
        }
        throw 'Active Explorer address edit did not expose a UI Automation value'
    }finally{$keys.SendKeys('{ESC}')}
}
function SetActiveTabPath($keys,[IntPtr]$top,[string]$path) {
    Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before address navigation'
    $keys.SendKeys('^l')
    Start-Sleep -Milliseconds 300
    $keys.SendKeys('^a')
    $keys.SendKeys($path)
    $keys.SendKeys('{ENTER}')
    Start-Sleep -Seconds 2
}
function CheckActiveTab($window,$keys,[IntPtr]$top,[string]$label,[string]$expected,[switch]$SingleWindow) {
    for($i=0;$i -lt 10;$i++){
        Start-Sleep -Milliseconds 500
        if($SingleWindow){$actual=[string]$window.Document.Folder.Self.Path}
        else{$actual=ReadActiveTabPath $keys $top}
        if($actual -eq $expected){break}
    }
    Snapshot $window ('TAB: '+$label) $false $true
    $sample=$state.TabSnapshots[-1]
    $visible=@($sample.AlternateLayout|Where-Object {$_.Toolbar.Visible})
    $wrappers=@($sample.BandWindows|Where-Object {$_.Visible})
    $hosts=@($sample.Children|Where-Object {$_.Class -eq 'ShellTabWindowClass' -and $_.Parent -eq $top.ToInt64() -and $_.Visible})
    $check=[ordered]@{Label=$label;Expected=$expected;Actual=$actual;Root=$sample.Hwnd;VisibleToolbars=$visible.Count;VisibleWrappers=$wrappers.Count;VisibleHosts=$hosts.Count;Passed=$false}
    # WS_VISIBLE does not imply an unobscured tab. Preserve the strict
    # assertion, but capture actual screen ownership before diagnosing it.
    $check.HostEvidence=@()
    foreach($h in $hosts){
        $e=[ordered]@{Host=$h;Layouts=@();ContentHits=@()}
        foreach($l in @($sample.AlternateLayout|Where-Object {$_.Host.Handle -eq $h.Handle})){
            $t=$l.Toolbar
            $x=[int]($t.Left+($t.Right-$t.Left)/2)
            $y=[int]($t.Top+($t.Bottom-$t.Top)/2)
            $hit=[BandProbe]::Hit($x,$y)
            $e.Layouts+=@{Toolbar=$t;Wrapper=$l.Wrapper;Rebar=$l.Rebar;View=$l.View;FitsHost=$l.FitsHost;Separate=$l.SeparateFromContent;Hit=$hit.ToInt64();HitParent=[BandProbe]::GetParent($hit).ToInt64()}
        }
        foreach($fraction in @(0.25,0.5,0.75)){
            $x=[int]($h.Left+($h.Right-$h.Left)*$fraction)
            $y=[int]($h.Top+($h.Bottom-$h.Top)*0.5)
            $hit=[BandProbe]::Hit($x,$y)
            $chain=@()
            for($ancestor=$hit;$ancestor -ne [IntPtr]::Zero -and $chain.Count -lt 20;$ancestor=[BandProbe]::GetParent($ancestor)){
                $chain+=@($ancestor.ToInt64())
            }
            $e.ContentHits+=@{X=$x;Y=$y;Hit=$hit.ToInt64();Ancestors=$chain;BelongsToHost=($chain -contains $h.Handle)}
        }
        $check.HostEvidence+=@($e)
    }
    # Each native tab retains WS_VISIBLE even when covered by its sibling.
    # Require one screen-owning host, one toolbar per host, and no exposed
    # inactive toolbar at any sampled position. Keep all raw counts.
    $active=@($check.HostEvidence|Where-Object {@($_.ContentHits|Where-Object {$_.BelongsToHost}).Count -eq 3})
    $check.ActiveHosts=$active.Count
    $check.HostLayoutValid=$true
    $check.ScreenToolbars=0
    foreach($e in $check.HostEvidence){
        $layouts=@($e.Layouts)
        $ownedWrappers=@($wrappers|Where-Object {$_.Parent -eq $e.Host.Handle})
        if($layouts.Count -ne 1 -or $ownedWrappers.Count -ne 1){$check.HostLayoutValid=$false;continue}
        $l=$layouts[0]
        $row=if($l.Rebar){$l.Rebar}else{$l.Toolbar}
        if(-not $l.FitsHost -or -not $l.Separate -or $l.Wrapper.Handle -ne $ownedWrappers[0].Handle -or ($row.Right-$row.Left) -ne ($e.Host.Right-$e.Host.Left)){$check.HostLayoutValid=$false}
        $hits=0
        foreach($fraction in @(0.03,0.25,0.5,0.75,0.97)){
            $x=[int]($l.Toolbar.Left+($l.Toolbar.Right-$l.Toolbar.Left)*$fraction)
            $y=[int](($l.Toolbar.Top+$l.Toolbar.Bottom)/2)
            if([BandProbe]::Hit($x,$y).ToInt64() -eq $l.Toolbar.Handle){$hits++}
        }
        $e.ToolbarOwnHits=$hits
        if($hits -gt 0){$check.ScreenToolbars++}
        $isActive=($active.Count -eq 1 -and $e.Host.Handle -eq $active[0].Host.Handle)
        if($isActive -and $hits -ne 5){$check.HostLayoutValid=$false}
        if(-not $isActive -and ($hits -ne 0 -or @($e.ContentHits|Where-Object {$_.BelongsToHost}).Count -ne 0)){$check.HostLayoutValid=$false}
    }
    if($active.Count -eq 1 -and $check.ScreenToolbars -eq 1 -and $check.HostLayoutValid -and $visible.Count -eq $hosts.Count -and $wrappers.Count -eq $hosts.Count){
        $l=$active[0].Layouts[0]
        $check.Host=$active[0].Host.Handle
        $check.Toolbar=$l.Toolbar.Handle
        $check.Wrapper=$l.Wrapper.Handle
        $check.Rebar=$l.Rebar
        $check.Passed=($actual -eq $expected -and $sample.Hwnd -eq $top.ToInt64())
    }
    return $check
}
function ClickTabUp([IntPtr]$top,$check,[uint32]$command=1) {
    $toolbar=[IntPtr][long]$check.Toolbar
    Require ([BandProbe]::GetAncestor($toolbar,2) -eq $top) 'Tab toolbar belongs to another window'
    Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before tab click'
    Require ([BandProbe]::ToolbarQuery($toolbar,0x418,0) -eq 3) 'Expected exactly three test toolbar buttons'
    Require ([BandProbe]::ToolbarQuery($toolbar,0x409,$command) -ne 0) ('Toolbar button disabled: '+$command)
    $index=[BandProbe]::ToolbarQuery($toolbar,0x419,$command)
    Require ($index -eq ($command-1)) 'Unexpected toolbar command index'
    $rect=[BandProbe]::ButtonRect($toolbar,[uint32]$index)
    Require ($rect.Right -gt $rect.Left -and $rect.Bottom -gt $rect.Top) 'Invalid toolbar button geometry'
    $point=[BandProbe]::ScreenPoint($toolbar,[int][Math]::Floor(($rect.Left+$rect.Right)/2),[int][Math]::Floor(($rect.Top+$rect.Bottom)/2))
    Require ([BandProbe]::SetCursorPos($point.X,$point.Y)) 'Cannot move cursor to tab toolbar'
    Start-Sleep -Milliseconds 200
    $hit=[BandProbe]::Hit($point.X,$point.Y)
    Require ($hit -eq $toolbar -and [BandProbe]::GetForegroundWindow() -eq $top) 'Tab mouse hit did not reach the active toolbar'
    [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
    [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
    return @{Mode='MOUSE';Command=$command;Index=$index;HitHwnd=$hit.ToInt64();Toolbar=$toolbar.ToInt64();X=$point.X;Y=$point.Y}
}
function TestHistory($window) {
    $record=[ordered]@{Passed=$false;Checks=@();Clicks=@()}
    try {
        Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
        $keys=New-Object -ComObject WScript.Shell
        $top=[IntPtr][long]$window.HWND
        ActivateTestExplorer $top
        SetActiveTabPath $keys $top 'C:\Windows'
        SetActiveTabPath $keys $top 'C:\Users'
        $check=CheckActiveTab $window $keys $top 'HISTORY_START' 'C:\Users'
        $record.Checks+=@($check)
        Require $check.Passed 'History starting layout or path invalid'
        $hostId=$check.Host
        $toolbarId=$check.Toolbar
        $record.Clicks+=@(ClickTabUp $top $check 2)
        $check=CheckActiveTab $window $keys $top 'BACK' 'C:\Windows'
        $record.Checks+=@($check)
        Require ($check.Passed -and $check.Host -eq $hostId -and $check.Toolbar -eq $toolbarId) 'Back did not navigate in the same tab'
        $record.Clicks+=@(ClickTabUp $top $check 3)
        $check=CheckActiveTab $window $keys $top 'FORWARD' 'C:\Users'
        $record.Checks+=@($check)
        Require ($check.Passed -and $check.Host -eq $hostId -and $check.Toolbar -eq $toolbarId) 'Forward did not navigate in the same tab'
        $record.Passed=$true
    }catch{$record.Error=$_.Exception.Message;$record.FailureLine=$_.InvocationInfo.ScriptLineNumber}
    $state.HistoryTests+=@($record)
    Publish 'HISTORY_TEST_RECORDED'
}
function TestTabs($window) {
    $record=[ordered]@{Passed=$false;Checks=@();Clicks=@();ClosedHandles=@()}
    try {
        Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
        $keys=New-Object -ComObject WScript.Shell
        $top=[IntPtr][long]$window.HWND
        ActivateTestExplorer $top
        SetActiveTabPath $keys $top 'C:\Windows\System32'
        $a=CheckActiveTab $window $keys $top 'FIRST' 'C:\Windows\System32'
        $record.Checks+=@($a)
        Require $a.Passed 'Initial tab failed path or layout verification'
        $keys.SendKeys('^t')
        Start-Sleep -Seconds 3
        SetActiveTabPath $keys $top 'C:\Users\Public'
        $b=CheckActiveTab $window $keys $top 'SECOND' 'C:\Users\Public'
        $record.Checks+=@($b)
        Require ($b.Passed -and $b.Host -ne $a.Host) 'Second tab not verified as a distinct active host'
        $keys.SendKeys('^{TAB}')
        Start-Sleep -Seconds 2
        $a2=CheckActiveTab $window $keys $top 'SWITCH_FIRST' 'C:\Windows\System32'
        $record.Checks+=@($a2)
        Require ($a2.Passed -and $a2.Host -eq $a.Host) 'First tab did not reactivate correctly'
        $record.Clicks+=@(ClickTabUp $top $a2)
        $a3=CheckActiveTab $window $keys $top 'FIRST_UP' 'C:\Windows'
        $record.Checks+=@($a3)
        Require ($a3.Passed -and $a3.Host -eq $a.Host) 'First tab Up click did not navigate correctly'
        $keys.SendKeys('^{TAB}')
        Start-Sleep -Seconds 2
        $b2=CheckActiveTab $window $keys $top 'SWITCH_SECOND' 'C:\Users\Public'
        $record.Checks+=@($b2)
        Require ($b2.Passed -and $b2.Host -eq $b.Host) 'Second tab path or host changed after first tab click'
        $record.Clicks+=@(ClickTabUp $top $b2)
        $b3=CheckActiveTab $window $keys $top 'SECOND_UP' 'C:\Users'
        $record.Checks+=@($b3)
        Require ($b3.Passed -and $b3.Host -eq $b.Host) 'Second tab Up click did not navigate correctly'
        $keys.SendKeys('^w')
        Start-Sleep -Seconds 2
        $a4=CheckActiveTab $window $keys $top 'CLOSE_SECOND' 'C:\Windows'
        $record.Checks+=@($a4)
        Require ($a4.Passed -and $a4.Host -eq $a.Host) 'First tab did not survive second tab close'
        foreach($handle in @($b3.Host,$b3.Toolbar,$b3.Wrapper)){
            for($i=0;$i -lt 20 -and [BandProbe]::IsWindow([IntPtr][long]$handle);$i++){Start-Sleep -Milliseconds 250}
            $record.ClosedHandles+=@{Handle=$handle;Destroyed=(-not [BandProbe]::IsWindow([IntPtr][long]$handle))}
        }
        Require (@($record.ClosedHandles|Where-Object {-not $_.Destroyed}).Count -eq 0) 'Closed tab retained a host or toolbar HWND'
        $keys.SendKeys('%{F4}')
        foreach($handle in @($top.ToInt64(),$a4.Host,$a4.Toolbar,$a4.Wrapper)){
            for($i=0;$i -lt 20 -and [BandProbe]::IsWindow([IntPtr][long]$handle);$i++){Start-Sleep -Milliseconds 250}
            $record.ClosedHandles+=@{Handle=$handle;Destroyed=(-not [BandProbe]::IsWindow([IntPtr][long]$handle))}
        }
        Require (@($record.ClosedHandles|Where-Object {-not $_.Destroyed}).Count -eq 0) 'Closed window retained a host or toolbar HWND'
        $record.Passed=$true
    }catch{$record.Error=$_.Exception.Message;$record.FailureLine=$_.InvocationInfo.ScriptLineNumber}
    $state.TabTests+=@($record)
    Publish 'TAB_TEST_RECORDED'
}

# Capture the transition itself, not only the settled layout. This is diagnostic:
# a non-reproduction is not evidence that the physical-machine report is fixed.
function FindFlickerFolderPoint([IntPtr]$top,[IntPtr]$tabHostHwnd) {
    $root=[System.Windows.Automation.AutomationElement]::FromHandle($top)
    $nameCondition=[System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty,'ChildFolder')
    $folderItems=$root.FindAll([System.Windows.Automation.TreeScope]::Descendants,$nameCondition)
    $view=[BandProbe]::FindWindowEx($tabHostHwnd,[IntPtr]::Zero,'DUIViewWndClassName',$null)
    foreach($item in $folderItems) {
        if($item.Current.IsOffscreen){continue}
        $r=$item.Current.BoundingRectangle
        if($r.Width -le 0 -or $r.Height -le 0){continue}
        $x=[int]($r.Left+$r.Width/2)
        $y=[int]($r.Top+$r.Height/2)
        $hit=[BandProbe]::Hit($x,$y)
        if($view -ne [IntPtr]::Zero -and ($hit -eq $view -or [BandProbe]::IsChild($view,$hit)) -and [BandProbe]::GetAncestor($hit,2) -eq $top) {
            return @{X=$x;Y=$y;Hit=$hit.ToInt64();View=$view.ToInt64()}
        }
    }
    throw 'ChildFolder is not a visible hit-tested Explorer content item'
}
function TestFlicker($window) {
    $record=[ordered]@{
        Completed=$false;Actions=@();
        Columns='start_ms,end_ms,foreground,toolbar_exists,toolbar_visible,wrapper_visible,view_hwnd,view_visible,view_rect,toolbar_rect,hit_hwnd,hit_kind';
        PixelColumns='start_ms,end_ms,foreground,distinct_valid_colors,pixels'
    }
    try {
        Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
        $keys=New-Object -ComObject WScript.Shell
        $top=[IntPtr][long]$window.HWND
        ActivateTestExplorer $top
        $parent='C:\Users\Public\Documents\Issue2365Flicker'
        $child=Join-Path $parent 'ChildFolder'
        New-Item -Path $child -ItemType Directory -Force|Out-Null
        SetActiveTabPath $keys $top $parent
        $check=CheckActiveTab $window $keys $top 'FLICKER_START' $parent
        Require $check.Passed 'Flicker probe starting layout invalid'
        $tabHostHwnd=[IntPtr][long]$check.Host
        $toolbar=[IntPtr][long]$check.Toolbar
        $record.Top=$top.ToInt64()
        $record.Host=$tabHostHwnd.ToInt64()
        $record.Toolbar=$toolbar.ToInt64()
        foreach($mode in @('IDLE','SELECT','OPEN','REFRESH')) {
            for($trial=1;$trial -le 3;$trial++){
            if($trial -gt 1){
                # Restore the input state before replaying a deficient sample.
                if($mode -eq 'OPEN'){SetActiveTabPath $keys $top $parent}
                elseif($mode -in @('IDLE','SELECT')){
                    SetActiveTabPath $keys $top $child
                    SetActiveTabPath $keys $top $parent
                }
            }
            $point=$null
            if($mode -ne 'REFRESH'){
                for($attempt=0;$attempt -lt 10;$attempt++){
                    try{$point=FindFlickerFolderPoint $top $tabHostHwnd;break}catch{if($attempt -eq 9){throw};Start-Sleep -Milliseconds 500}
                }
                Require ($null -ne $point) 'No verified content item'
            }
            $a=[ordered]@{Mode=$mode;Attempt=$trial;Point=$point;ClickMs=@();Samples=@()}
            Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before flicker sample'
            if($null -ne $point){Require ([BandProbe]::SetCursorPos($point.X,$point.Y)) 'Cannot move cursor to folder'}
            Start-Sleep -Milliseconds 250
            $sampler=[BandProbe+FlickerSampler]::new($top,$tabHostHwnd,$toolbar,3000)
            try {
                Start-Sleep -Milliseconds 500
                if($mode -eq 'REFRESH'){
                    Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before refresh'
                    $a.ClickMs+=@($sampler.Elapsed)
                    $keys.SendKeys('{F5}')
                }elseif($mode -ne 'IDLE'){
                    Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before folder click'
                    Require ([BandProbe]::Hit($point.X,$point.Y).ToInt64() -eq $point.Hit) 'Folder hit target changed before click'
                    $a.ClickMs+=@($sampler.Elapsed)
                    [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
                    [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
                    if($mode -eq 'OPEN'){
                        Start-Sleep -Milliseconds 90
                        $a.ClickMs+=@($sampler.Elapsed)
                        [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
                        [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
                    }
                }
            }finally{
                $a.Samples=@($sampler.Finish())
                $a.PixelSamples=@($sampler.FinishPixels())
                $a.PixelError=$sampler.PixelError
                $record.Actions+=@($a)
            }
            Require ($a.Samples.Count -ge 20) 'Insufficient independent geometry sampling'
            $expected=if($mode -in @('OPEN','REFRESH')){$child}else{$parent}
            $a.Expected=$expected
            $a.Actual=ReadActiveTabPath $keys $top
            Require ($a.Actual -eq $expected) ('Unexpected path after '+$mode+': '+$a.Actual)
            Publish ('FLICKER_'+$mode+'_RECORDED')
            # Keep all attempts. Only replay if coverage, not the action result,
            # is deficient. The host validator examines anomalies in every trial.
            $maxGap=0
            $lastStart=-1
            $foregroundCount=0
            foreach($sampleRow in $a.Samples){
                $fields=$sampleRow.Split(',')
                $sampleStart=[long]$fields[0]
                if($lastStart -ge 0){$maxGap=[Math]::Max($maxGap,($sampleStart-$lastStart))}
                $lastStart=$sampleStart
                if([long]$fields[2] -eq $top.ToInt64()){$foregroundCount++}
            }
            if($maxGap -le 50 -and $foregroundCount -eq $a.Samples.Count){break}
            }
        }
        $record.Completed=$true
    }catch{
        $record.Error=$_.Exception.Message
        $record.FailureLine=$_.InvocationInfo.ScriptLineNumber
    }
    $state.FlickerProbe=$record
    Publish 'FLICKER_PROBE_RECORDED'
}


# Reproduce the reported persistent duplicate toolbar with real non-client
# mouse resizing; keep raw images and actual HWND counts separately.
function CaptureResizeEvidence($window,[IntPtr]$top,[IntPtr]$toolbar,[string]$label,[string]$outDir) {
    Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground during resize'
    $rect=New-Object 'BandProbe+Rect'
    Require ([BandProbe]::GetWindowRect($toolbar,[ref]$rect)) 'Toolbar rectangle unavailable'
    $rowHeight=$rect.Bottom-$rect.Top
    $width=[Math]::Min(600,$rect.Right-$rect.Left)
    Require ($width -ge 200 -and $rowHeight -ge 12) 'Insufficient capture geometry'
    $height=3*$rowHeight
    $bmp=[System.Drawing.Bitmap]::new($width,$height,[System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $graphics=[System.Drawing.Graphics]::FromImage($bmp)
    $file='resize-'+$label+'.bmp'
    try {
        $graphics.CopyFromScreen($rect.Left,$rect.Top,0,0,$bmp.Size)
        $bmp.Save((Join-Path $outDir $file),[System.Drawing.Imaging.ImageFormat]::Bmp)
    }finally{$graphics.Dispose();$bmp.Dispose()}
    Snapshot $window ('RESIZE_VISUAL: '+$label) $true
    $sample=$state.ResizeSnapshots[-1]
    $visible=@($sample.AlternateLayout|Where-Object {$_.Toolbar.Visible})
    $wrappers=@($sample.BandWindows|Where-Object {$_.Visible})
    return @{Label=$label;File=$file;RowHeight=$rowHeight;Width=$width;Toolbar=$toolbar.ToInt64();VisibleToolbars=$visible.Count;VisibleWrappers=$wrappers.Count;Layouts=$visible}
}
function TestResizeVisual($window) {
    $record=[ordered]@{Completed=$false;Captures=@();Drags=@()}
    try {
        Add-Type -AssemblyName System.Drawing
        $keys=New-Object -ComObject WScript.Shell
        $top=[IntPtr][long]$window.HWND
        [void][BandProbe]::ShowWindow($top,9)
        ActivateTestExplorer $top
        $child='C:\Users\Public\Documents\Issue2365Flicker\ChildFolder'
        SetActiveTabPath $keys $top $child
        $check=CheckActiveTab $window $keys $top 'RESIZE_VISUAL_START' $child
        Require $check.Passed 'Invalid resize baseline'
        $toolbar=[IntPtr][long]$check.Toolbar
        $outDir=$null
        foreach($root in $roots) {if(Test-Path $root){$outDir=$root;break}}
        Require ($null -ne $outDir) 'Evidence share unavailable'
        $record.Captures+=@(CaptureResizeEvidence $window $top $toolbar 'baseline' $outDir)
        foreach($mode in @('shrink','grow','shrink2','grow2')){
            $before=New-Object 'BandProbe+Rect'
            Require ([BandProbe]::GetWindowRect($top,[ref]$before)) 'Explorer bounds unavailable'
            $x=0;$y=0;$found=$false
            foreach($offset in @(2,4,6,8)){
                $x=$before.Right-$offset;$y=$before.Bottom-$offset
                if([BandProbe]::NonClientHit($top,$x,$y) -eq 17){$found=$true;break}
            }
            Require $found 'No hit-tested bottom-right resize border'
            Require ([BandProbe]::SetCursorPos($x,$y)) 'Cannot position resize cursor'
            $delta=if($mode.StartsWith('shrink')){-96}else{96}
            [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
            try {
                for($step=1;$step -le 8;$step++){
                    $d=[int]($delta*$step/8)
                    Require ([BandProbe]::SetCursorPos($x+$d,$y+$d)) 'Cannot move resize cursor'
                    Start-Sleep -Milliseconds 70
                }
            }finally{[BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)}
            $after=New-Object 'BandProbe+Rect'
            Require ([BandProbe]::GetWindowRect($top,[ref]$after)) 'Explorer bounds unavailable after resize'
            $dx=($after.Right-$after.Left)-($before.Right-$before.Left)
            $dy=($after.Bottom-$after.Top)-($before.Bottom-$before.Top)
            $record.Drags+=@{Mode=$mode;WidthDelta=$dx;HeightDelta=$dy}
            Require (($dx*$delta -gt 0) -and ($dy*$delta -gt 0) -and [Math]::Abs($dx) -ge 30 -and [Math]::Abs($dy) -ge 30) 'Mouse drag did not change both dimensions'
            foreach($delay in @(0,250,1000)){
                if($delay){Start-Sleep -Milliseconds $delay}
                $record.Captures+=@(CaptureResizeEvidence $window $top $toolbar ($mode+'-'+$delay) $outDir)
            }
            $keys.SendKeys('{F5}')
            Start-Sleep -Milliseconds 1000
            $record.Captures+=@(CaptureResizeEvidence $window $top $toolbar ($mode+'-refresh') $outDir)
            Publish ('RESIZE_VISUAL_'+$mode)
        }
        $record.Completed=$true
    }catch{
        $record.Error=$_.Exception.Message
        $record.FailureLine=$_.InvocationInfo.ScriptLineNumber
    }
    $state.ResizeVisual=$record
    Publish 'RESIZE_VISUAL_RECORDED'
}


function TestAlternateLifecycle($window) {
    $record=[ordered]@{Completed=$false;Checks=@();ViewChanges=0}
    try {
        $keys=New-Object -ComObject WScript.Shell
        $top=[IntPtr][long]$window.HWND
        ActivateTestExplorer $top
        $parent='C:\Users\Public\Documents\Issue2365Flicker'
        $child=Join-Path $parent 'ChildFolder'
        $previousView=0
        foreach($path in @('C:\Windows','C:\Users',$parent,$child,'C:\','C:\Windows\System32',$parent,$child)){
            SetActiveTabPath $keys $top $path
            $check=CheckActiveTab $window $keys $top ('LIFECYCLE_'+$record.Checks.Count) $path
            $record.Checks+=@($check)
            Require ($check.Passed -and $check.VisibleHosts -eq 1) ('Invalid toolbar after navigation: '+$path)
            $active=@($check.HostEvidence|Where-Object {$_.Host.Handle -eq $check.Host})
            Require ($active.Count -eq 1 -and $active[0].Layouts.Count -eq 1) 'Ambiguous lifecycle view'
            $viewHandle=[long]$active[0].Layouts[0].View.Handle
            Require ($viewHandle -ne 0) 'Missing content HWND'
            if($previousView -ne 0 -and $viewHandle -ne $previousView){$record.ViewChanges++}
            $previousView=$viewHandle
        }
        [void][BandProbe]::ShowWindow($top,6)
        Start-Sleep -Milliseconds 750
        Require ([BandProbe]::IsIconic($top)) 'Minimize did not occur'
        [void][BandProbe]::ShowWindow($top,9)
        ActivateTestExplorer $top
        $check=CheckActiveTab $window $keys $top 'LIFECYCLE_RESTORE' $child
        $record.Checks+=@($check)
        Require ($check.Passed -and $check.VisibleHosts -eq 1) 'Invalid toolbar after restore'
        $record.Completed=$true
    }catch{
        $record.Error=$_.Exception.Message
        $record.FailureLine=$_.InvocationInfo.ScriptLineNumber
    }
    $state.AlternateLifecycle=$record
    Publish 'ALTERNATE_LIFECYCLE_RECORDED'
}


# Verify clipped commands through actual mouse and keyboard interaction.
function TestCustomToolbarWidth($shell,[string]$settings) {
    $record=[ordered]@{Completed=$false;Checks=@();Attempts=@();ClippedObserved=$false}
    $saved=$null
    $savedResize=$null
    $window=$null
    $folder=$null
    try {
        $saved=@((Get-ItemProperty -Path $settings -Name ToolbarItems -ErrorAction Stop).ToolbarItems)
        $savedResize=(Get-ItemProperty -Path $settings -Name ResizeableToolbar -ErrorAction SilentlyContinue).ResizeableToolbar
        $folder=Join-Path 'C:\Users\Public\Documents' ('Overflow-'+[Guid]::NewGuid().ToString('N'))
        New-Item -Path $folder -ItemType Directory -Force|Out-Null
        $names=@(1..12|ForEach-Object {'WidthItem'+$_})
        $items=@('Items='+($names -join ','))
        $targets=@()
        foreach($idx in 1..12){
            $name=$names[$idx-1]
            $target=Join-Path $folder ('Tool'+$idx)
            New-Item -Path $target -ItemType Directory|Out-Null
            $targets+=@($target)
            $items+=@(($name+'.Link='+$target),($name+'.Icon=,2'),($name+'.Label=Tool command '+$idx))
        }
        New-ItemProperty -Path $settings -Name ToolbarItems -PropertyType MultiString -Value ([string[]]$items) -Force|Out-Null
        New-ItemProperty -Path $settings -Name ResizeableToolbar -PropertyType DWord -Value 1 -Force|Out-Null
        $record.Fixture=@($items)
        # Explorer caches settings in process; reload only this disposable guest session.
        $sessionId=(Get-Process -Id $PID).SessionId
        Get-Process explorer -ErrorAction SilentlyContinue | Where-Object {$_.SessionId -eq $sessionId} | Stop-Process -Force
        Start-Process explorer.exe
        for($i=0;$i -lt 40;$i++){
            if([BandProbe]::FindWindow('Shell_TrayWnd',$null) -ne [IntPtr]::Zero){break}
            Start-Sleep -Seconds 2
        }
        Require ([BandProbe]::FindWindow('Shell_TrayWnd',$null) -ne [IntPtr]::Zero) 'CUSTOM_WIDTH_EXPLORER_RESTART_FAILED'
        $shell=New-Object -ComObject Shell.Application
        $window=WaitFolder $shell $folder
        $top=[IntPtr][long]$window.HWND
        [void][BandProbe]::ShowWindow($top,9)
        ActivateTestExplorer $top -CaptionClick
        $check=CheckActiveTab $window $null $top 'CUSTOM_WIDTH_START' $folder -SingleWindow
        Require ($check.Passed -and $check.VisibleHosts -eq 1) 'Expected a separate, single-tab Explorer window'
        $toolbar=[IntPtr][long]$check.Toolbar
        Require ([BandProbe]::ToolbarQuery($toolbar,0x418,0) -eq 12) 'CUSTOM_WIDTH_FIXTURE_NOT_LOADED'
        $original=New-Object 'BandProbe+Rect'
        Require ([BandProbe]::GetWindowRect($top,[ref]$original)) 'Cannot read initial Explorer bounds'
        $origHeight=$original.Bottom-$original.Top
        $outDir=$null
        foreach($root in $roots){if(Test-Path $root){$outDir=$root;break}}
        Require ($null -ne $outDir) 'Evidence share unavailable'
        foreach($targetWidth in @(420,640,960,1260)){
            Require ([BandProbe]::SetWindowPos($top,[IntPtr]::Zero,10,30,$targetWidth,$origHeight,0x0014)) 'Window width request failed'
            Start-Sleep -Milliseconds 750
            $record.ActiveWidth=$targetWidth
            ActivateTestExplorer $top -CaptionClick
            $check=CheckActiveTab $window $null $top ('CUSTOM_WIDTH_'+$targetWidth) $folder -SingleWindow
            Require ($check.Passed -and $check.VisibleHosts -eq 1) 'Custom toolbar no longer owns its reserved row in the test window'
            $toolbar=[IntPtr][long]$check.Toolbar
            $count=[BandProbe]::ToolbarQuery($toolbar,0x418,0)
            Require ($count -eq 12) 'Custom toolbar button count changed'
            $outer=New-Object 'BandProbe+Rect'
            $bounds=New-Object 'BandProbe+Rect'
            Require ([BandProbe]::GetWindowRect($top,[ref]$outer)) 'Explorer bounds unavailable'
            Require ([BandProbe]::GetWindowRect($toolbar,[ref]$bounds)) 'Toolbar bounds unavailable'
            $actualWidth=$outer.Right-$outer.Left
            $toolbarWidth=$bounds.Right-$bounds.Left
            $client=[BandProbe]::ScreenClientRect($toolbar)
            $visible=[BandProbe]::VisibleClientRect($toolbar,$top)
            Require ($visible.Right -gt $visible.Left -and $visible.Bottom -gt $visible.Top) 'Toolbar client area is fully clipped'
            $sample=[ordered]@{RequestedWidth=$targetWidth;ActualWidth=$actualWidth;ToolbarWidth=$toolbarWidth;ClientWidth=$client.Right-$client.Left;VisibleWidth=$visible.Right-$visible.Left;Toolbar=$toolbar.ToInt64();Buttons=@();Clipped=0;FullyVisible=0;HitMismatch=0}
            foreach($idx in 0..11){
                $rect=[BandProbe]::ButtonRect($toolbar,[uint32]$idx)
                Require ($rect.Right -gt $rect.Left -and $rect.Bottom -gt $rect.Top) 'Invalid button rectangle'
                $a=[BandProbe]::ScreenPoint($toolbar,$rect.Left,$rect.Top)
                $b=[BandProbe]::ScreenPoint($toolbar,$rect.Right,$rect.Bottom)
                $fits=($a.X -ge $visible.Left -and $a.Y -ge $visible.Top -and $b.X -le $visible.Right -and $b.Y -le $visible.Bottom)
                $hitOwner=$false
                $hits=@()
                if($fits){
                    $y=[int][Math]::Floor(($rect.Top+$rect.Bottom)/2)
                    foreach($x in @(($rect.Left+1),([int][Math]::Floor(($rect.Left+$rect.Right)/2)),($rect.Right-2))){
                        $pt=[BandProbe]::ScreenPoint($toolbar,$x,$y)
                        $owner=([BandProbe]::Hit($pt.X,$pt.Y) -eq $toolbar)
                        $native=[BandProbe]::ButtonHitTest($toolbar,$x,$y)
                        $hits+=@{X=$x;Y=$y;Owner=$owner;Index=$native}
                    }
                    $hitOwner=(@($hits|Where-Object {$_.Owner -and $_.Index -eq $idx}).Count -eq 3)
                }
                $sample.Buttons+=@{Index=$idx;Left=$rect.Left;Top=$rect.Top;Right=$rect.Right;Bottom=$rect.Bottom;Fits=$fits;HitOwner=$hitOwner;Hits=$hits}
                if($fits -and $hitOwner){$sample.FullyVisible++}
                if($fits -and -not $hitOwner){$sample.HitMismatch++}
                if(-not $fits){$sample.Clipped++}
            }
            if($sample.Clipped -gt 0){$record.ClippedObserved=$true}
            $file='custom-width-'+$record.Checks.Count+'.bmp'
            $bmp=[System.Drawing.Bitmap]::new($sample.VisibleWidth,3*($visible.Bottom-$visible.Top),[System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $graphics=[System.Drawing.Graphics]::FromImage($bmp)
            try {
                Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground during width capture'
                $graphics.CopyFromScreen($visible.Left,$visible.Top,0,0,$bmp.Size)
                $bmp.Save((Join-Path $outDir $file),[System.Drawing.Imaging.ImageFormat]::Bmp)
                $sample.Capture=@{File=$file;Width=$bmp.Width;Height=$bmp.Height}
            }finally{$graphics.Dispose();$bmp.Dispose()}
            Require ($null -ne $check.Rebar) 'Resizable toolbar does not have a rebar'
            if($targetWidth -in @(640,420) -and $sample.Clipped -gt 0){
                $rebar=[IntPtr][long]$check.Rebar.Handle
                $rebarClient=[BandProbe]::ScreenClientRect($rebar)
                $chevronX=[int][Math]::Floor(($visible.Right+$rebarClient.Right)/2)
                $chevronY=[int][Math]::Floor(($rebarClient.Top+$rebarClient.Bottom)/2)
                $keyboard=$targetWidth -eq 420
                $firstHidden=$sample.Buttons|Where-Object {-not $_.Fits}|Select-Object -First 1
                $expected=$targets[$firstHidden.Index]
                $expectedLabel='Tool command '+($firstHidden.Index+1)
                $attemptRecord=[ordered]@{
                    Input=if($keyboard){'Ctrl+Shift+F4'}else{'Mouse'}
                    Width=$targetWidth;Expected=$expected;ExpectedLabel=$expectedLabel;Actual=$null;MenuNames=@()
                }
                $record.Attempts+=@($attemptRecord)
                if($keyboard){
                    $attemptRecord.FocusBefore=[BandProbe]::GetFocusedWindow($toolbar).ToInt64()
                    $attemptRecord.Foreground=[BandProbe]::GetForegroundWindow().ToInt64()
                    Require ($attemptRecord.FocusBefore -ne 0 -and $attemptRecord.FocusBefore -ne $toolbar.ToInt64() -and $attemptRecord.Foreground -eq $top.ToInt64()) 'Expected foreground Explorer with focus outside the toolbar'
                    [BandProbe]::keybd_event(0x11,0,0,[UIntPtr]::Zero)
                    [BandProbe]::keybd_event(0x10,0,0,[UIntPtr]::Zero)
                    try{
                        [BandProbe]::keybd_event(0x73,0,0,[UIntPtr]::Zero)
                        [BandProbe]::keybd_event(0x73,0,2,[UIntPtr]::Zero)
                    }finally{
                        [BandProbe]::keybd_event(0x10,0,2,[UIntPtr]::Zero)
                        [BandProbe]::keybd_event(0x11,0,2,[UIntPtr]::Zero)
                    }
                }else{
                    Require ([BandProbe]::Hit($chevronX,$chevronY) -eq $rebar) 'Chevron click does not reach the rebar'
                    Require ([BandProbe]::SetCursorPos($chevronX,$chevronY)) 'Cannot move cursor to chevron'
                    [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
                    [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
                }
                $menu=[IntPtr]::Zero
                for($attempt=0;$attempt -lt 20;$attempt++){
                    $menu=[BandProbe]::FindPopupMenu($toolbar)
                    if($menu -ne [IntPtr]::Zero){break}
                    Start-Sleep -Milliseconds 100
                }
                $attemptRecord.FocusAfterInput=[BandProbe]::GetFocusedWindow($toolbar).ToInt64()
                Require ($menu -ne [IntPtr]::Zero) 'The overflow menu did not open'
                $menuBounds=[BandProbe]::ScreenClientRect($menu)
                $attemptRecord.MenuBounds=$menuBounds
                $menuBitmap=[System.Drawing.Bitmap]::new(($menuBounds.Right-$menuBounds.Left),($menuBounds.Bottom-$menuBounds.Top))
                $menuGraphics=[System.Drawing.Graphics]::FromImage($menuBitmap)
                try{
                    $menuGraphics.CopyFromScreen($menuBounds.Left,$menuBounds.Top,0,0,$menuBitmap.Size)
                    $menuBitmap.Save((Join-Path $outDir ('overflow-menu-'+$targetWidth+'.bmp')),[System.Drawing.Imaging.ImageFormat]::Bmp)
                }finally{$menuGraphics.Dispose();$menuBitmap.Dispose()}
                $menuUI=[System.Windows.Automation.AutomationElement]::FromHandle($menu)
                $menuItemCondition=[System.Windows.Automation.PropertyCondition]::new(
                    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
                    [System.Windows.Automation.ControlType]::MenuItem)
                $menuItems=$menuUI.FindAll([System.Windows.Automation.TreeScope]::Descendants,$menuItemCondition)
                $attemptRecord.MenuNames=@($menuItems|ForEach-Object {$_.Current.Name})
                Require ($attemptRecord.MenuNames.Count -gt 0 -and $attemptRecord.MenuNames[0] -eq $expectedLabel) 'The first menu item does not match the first clipped button'
                if($keyboard){
                    # The application selects nothing when it explicitly opens a popup.
                    # Move to the first selectable row with a physical Down key.
                    [BandProbe]::keybd_event(0x28,0,0,[UIntPtr]::Zero)
                    [BandProbe]::keybd_event(0x28,0,2,[UIntPtr]::Zero)
                    Start-Sleep -Milliseconds 150
                    [BandProbe]::keybd_event(0x0d,0,0,[UIntPtr]::Zero)
                    [BandProbe]::keybd_event(0x0d,0,2,[UIntPtr]::Zero)
                }else{
                    $point=$menuItems[0].GetClickablePoint()
                    Require ([BandProbe]::Hit([int]$point.X,[int]$point.Y) -eq $menu) 'Menu row is covered by another window'
                    Require ([BandProbe]::SetCursorPos([int]$point.X,[int]$point.Y)) 'Cannot move cursor to the first menu item'
                    [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
                    [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
                }
                for($attempt=0;$attempt -lt 20;$attempt++){
                    if([BandProbe]::FindPopupMenu($toolbar) -eq [IntPtr]::Zero){break}
                    Start-Sleep -Milliseconds 100
                }
                Require ([BandProbe]::FindPopupMenu($toolbar) -eq [IntPtr]::Zero) 'The menu stayed open after selection'
                for($attempt=0;$attempt -lt 10;$attempt++){
                    Start-Sleep -Milliseconds 500
                    $attemptRecord.Actual=[string]$window.Document.Folder.Self.Path
                    if($attemptRecord.Actual -eq $expected){break}
                }
                $sample.Overflow=$attemptRecord
                Require ($attemptRecord.Actual -eq $expected) 'The first clipped command did not navigate to its target'
                $window.Navigate2($folder)
                for($attempt=0;$attempt -lt 20;$attempt++){
                    if([string]$window.Document.Folder.Self.Path -eq $folder){break}
                    Start-Sleep -Milliseconds 250
                }
                Require ([string]$window.Document.Folder.Self.Path -eq $folder) 'Could not return to the test folder'
            }
            $record.Checks+=@($sample)
            Publish ('CUSTOM_WIDTH_'+$targetWidth)
        }
        $record.Completed=$true
    }catch{
        $record.Error=$_.Exception.Message
        $record.FailureLine=$_.InvocationInfo.ScriptLineNumber
    }finally{
        if($null -ne $window){try{$window.Quit()}catch{}}
        if($null -ne $saved){
            New-ItemProperty -Path $settings -Name ToolbarItems -PropertyType MultiString -Value ([string[]]$saved) -Force|Out-Null
        }
        if($null -eq $savedResize){
            Remove-ItemProperty -Path $settings -Name ResizeableToolbar -ErrorAction SilentlyContinue
        }else{
            New-ItemProperty -Path $settings -Name ResizeableToolbar -PropertyType DWord -Value $savedResize -Force|Out-Null
        }
        if($folder){Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue}
    }
    $state.CustomWidth=$record
    Publish 'CUSTOM_WIDTH_RECORDED'
}

function WaitFolder($shell,[string]$path) {
    Start-Process explorer.exe ('"'+$path+'"')
    for($i=0;$i -lt 40;$i++){
        Start-Sleep -Seconds 2
        foreach($w in @($shell.Windows())){
            try {
                if($w.Document.Folder.Self.Path -eq $path -and [long]$w.HWND -ne 0){return $w}
            }catch{}
        }
    }
    throw "Explorer did not expose folder $path through Shell.Windows"
}
try {
    Publish 'WAIT_DESKTOP'
    $state.ScriptSession=(Get-Process -Id $PID).SessionId
    $state.TracePath=$trace
    $state.PowerShellVersion=$PSVersionTable.PSVersion.ToString()
    Require ($state.ScriptSession -ne 0) 'Guest script is running outside the interactive desktop'
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class BandProbe {
    public delegate bool EnumProc(IntPtr hwnd,IntPtr lParam);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls,string title);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr hwnd,StringBuilder name,int size);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hwnd,EnumProc callback,IntPtr data);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left,Top,Right,Bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out Rect rect);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hwnd,out Rect rect);
    public static Rect ScreenClientRect(IntPtr hwnd) {
        Rect r;
        if(!GetClientRect(hwnd,out r)) throw new InvalidOperationException("GetClientRect failed");
        Point a=ScreenPoint(hwnd,r.Left,r.Top), b=ScreenPoint(hwnd,r.Right,r.Bottom);
        return new Rect {Left=a.X,Top=a.Y,Right=b.X,Bottom=b.Y};
    }
    public static Rect VisibleClientRect(IntPtr hwnd,IntPtr root) {
        Rect result=ScreenClientRect(hwnd);
        for(IntPtr parent=GetParent(hwnd);parent!=IntPtr.Zero;parent=GetParent(parent)) {
            Rect r=ScreenClientRect(parent);
            result.Left=Math.Max(result.Left,r.Left);result.Top=Math.Max(result.Top,r.Top);
            result.Right=Math.Min(result.Right,r.Right);result.Bottom=Math.Min(result.Bottom,r.Bottom);
            if(parent==root) return result;
        }
        throw new InvalidOperationException("Toolbar does not descend from expected Explorer window");
    }
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd,uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd,int command);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint processId);
    [StructLayout(LayoutKind.Sequential)] public struct Point {public int X,Y;}
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
    public static IntPtr Hit(int x,int y) {return WindowFromPoint(new Point {X=x,Y=y});}
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool IsProcessDPIAware();
    [DllImport("user32.dll",SetLastError=true)] static extern bool ClientToScreen(IntPtr hwnd,ref Point point);
    public static Point ScreenPoint(IntPtr hwnd,int x,int y) {
        Point p=new Point {X=x,Y=y};
        if(!ClientToScreen(hwnd,ref p)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        return p;
    }
    public static void DispatchUp(IntPtr wrapper,IntPtr toolbar) {
        UIntPtr result;
        if(SendMessageTimeout(wrapper,0x111,new UIntPtr(1),toolbar,2,2000,out result)==IntPtr.Zero)
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
    }
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd,IntPtr insertAfter,int x,int y,int cx,int cy,uint flags);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    public static long NonClientHit(IntPtr hwnd,int x,int y) {
        UIntPtr result;
        int packed=(x&0xffff)|((y&0xffff)<<16);
        if(SendMessageTimeout(hwnd,0x84,UIntPtr.Zero,new IntPtr(packed),2,1000,out result)==IntPtr.Zero)
            return -1;
        return unchecked((long)result.ToUInt64());
    }
    [StructLayout(LayoutKind.Sequential)] struct GuiThreadInfo {
        public uint Size, Flags;
        public IntPtr Active, Focus, Capture, MenuOwner, MoveSize, Caret;
        public Rect CaretRect;
    }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref GuiThreadInfo info);
    public static IntPtr GetFocusedWindow(IntPtr hwnd) {
        uint pid;
        uint thread=GetWindowThreadProcessId(hwnd,out pid);
        var info=new GuiThreadInfo {Size=(uint)Marshal.SizeOf(typeof(GuiThreadInfo))};
        return GetGUIThreadInfo(thread,ref info) ? info.Focus : IntPtr.Zero;
    }
    public static IntPtr FindPopupMenu(IntPtr hwnd) {
        uint pid;
        uint owner=GetWindowThreadProcessId(hwnd,out pid);
        for(IntPtr menu=IntPtr.Zero;(menu=FindWindowEx(IntPtr.Zero,menu,"#32768",null))!=IntPtr.Zero;) {
            uint menuPid;
            if(IsWindowVisible(menu) && GetWindowThreadProcessId(menu,out menuPid)==owner) return menu;
        }
        return IntPtr.Zero;
    }
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk,byte scan,uint flags,UIntPtr extra);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint from,uint to,bool attach);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr hwnd);
    public static bool ActivateWithInputQueue(IntPtr hwnd) {
        uint pid;
        uint self=GetCurrentThreadId();
        uint foreground=GetWindowThreadProcessId(GetForegroundWindow(),out pid);
        uint target=GetWindowThreadProcessId(hwnd,out pid);
        bool f=false,t=false;
        try {
            if(foreground!=0 && foreground!=self) f=AttachThreadInput(self,foreground,true);
            if(target!=0 && target!=self && target!=foreground) t=AttachThreadInput(self,target,true);
            BringWindowToTop(hwnd);
            return SetForegroundWindow(hwnd);
        } finally {
            if(t) AttachThreadInput(self,target,false);
            if(f) AttachThreadInput(self,foreground,false);
        }
    }
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags,uint dx,uint dy,uint data,UIntPtr extra);
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SendMessageTimeout(IntPtr hwnd,uint msg,UIntPtr wp,IntPtr lp,uint flags,uint timeout,out UIntPtr result);
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr OpenProcess(uint access,bool inherit,uint pid);
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr VirtualAllocEx(IntPtr process,IntPtr address,UIntPtr size,uint allocation,uint protect);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool VirtualFreeEx(IntPtr process,IntPtr address,UIntPtr size,uint freeType);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool ReadProcessMemory(IntPtr process,IntPtr address,out Rect buffer,UIntPtr size,out UIntPtr read);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool WriteProcessMemory(IntPtr process,IntPtr address,ref Point buffer,UIntPtr size,out UIntPtr written);
    public static int ButtonHitTest(IntPtr hwnd,int x,int y) {
        uint pid;
        GetWindowThreadProcessId(hwnd,out pid);
        IntPtr process=OpenProcess(0x0028,false,pid);
        if(process==IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        IntPtr remote=IntPtr.Zero;
        try {
            UIntPtr size=new UIntPtr(8),written,result;
            remote=VirtualAllocEx(process,IntPtr.Zero,size,0x3000,4);
            if(remote==IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            Point p=new Point {X=x,Y=y};
            if(!WriteProcessMemory(process,remote,ref p,size,out written)||written.ToUInt64()!=8)
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            if(SendMessageTimeout(hwnd,0x445,UIntPtr.Zero,remote,2,2000,out result)==IntPtr.Zero)
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            return unchecked((int)result.ToUInt64());
        } finally {
            if(remote!=IntPtr.Zero) VirtualFreeEx(process,remote,UIntPtr.Zero,0x8000);
            CloseHandle(process);
        }
    }
    public static Rect ButtonRect(IntPtr hwnd,uint index) {
        uint pid;
        GetWindowThreadProcessId(hwnd,out pid);
        IntPtr process=OpenProcess(0x0018,false,pid);
        if(process==IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        IntPtr remote=IntPtr.Zero;
        try {
            UIntPtr size=new UIntPtr(16);
            remote=VirtualAllocEx(process,IntPtr.Zero,size,0x3000,4);
            if(remote==IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            UIntPtr result,read;
            if(SendMessageTimeout(hwnd,0x41D,new UIntPtr(index),remote,2,2000,out result)==IntPtr.Zero || result==UIntPtr.Zero)
                throw new InvalidOperationException("TB_GETITEMRECT failed");
            Rect rect;
            if(!ReadProcessMemory(process,remote,out rect,size,out read) || read.ToUInt64()!=16)
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            return rect;
        } finally {
            if(remote!=IntPtr.Zero) VirtualFreeEx(process,remote,UIntPtr.Zero,0x8000);
            CloseHandle(process);
        }
    }

    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent,IntPtr after,string cls,string title);
    [DllImport("user32.dll")] public static extern bool IsChild(IntPtr parent,IntPtr child);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hwnd,IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr source);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc,IntPtr obj);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr dest,int dx,int dy,int width,int height,IntPtr source,int sx,int sy,uint op);
    [DllImport("gdi32.dll")] static extern bool PatBlt(IntPtr dc,int x,int y,int width,int height,uint op);
    [DllImport("gdi32.dll")] static extern bool GdiFlush();
    [StructLayout(LayoutKind.Sequential)] struct BitmapInfoHeader {
        public uint Size; public int Width,Height; public ushort Planes,BitCount;
        public uint Compression,SizeImage; public int XPelsPerMeter,YPelsPerMeter;
        public uint ClrUsed,ClrImportant;
    }
    [DllImport("gdi32.dll")] static extern IntPtr CreateDIBSection(IntPtr dc,ref BitmapInfoHeader info,uint usage,out IntPtr bits,IntPtr section,uint offset);
    sealed class CaptureStrip : IDisposable {
        public IntPtr DC;
        IntPtr bitmap,previous,bits;
        readonly int width,height;
        public CaptureStrip(IntPtr source,int width,int height) {
            this.width=width;this.height=height;
            try {
                if(width<=0 || height<=0) throw new ArgumentOutOfRangeException("capture dimensions");
                DC=CreateCompatibleDC(source);
                if(DC==IntPtr.Zero) throw new InvalidOperationException("CreateCompatibleDC failed");
                var info=new BitmapInfoHeader {Size=(uint)Marshal.SizeOf(typeof(BitmapInfoHeader)),Width=width,Height=-height,Planes=1,BitCount=32};
                bitmap=CreateDIBSection(DC,ref info,0,out bits,IntPtr.Zero,0);
                if(bitmap==IntPtr.Zero || bits==IntPtr.Zero) throw new InvalidOperationException("CreateDIBSection failed");
                previous=SelectObject(DC,bitmap);
                if(previous==IntPtr.Zero || previous==new IntPtr(-1)) throw new InvalidOperationException("SelectObject failed");
            } catch {Dispose();throw;}
        }
        public void Copy(IntPtr source,int x,int y) {
            if(!BitBlt(DC,0,0,width,height,source,x,y,0x00CC0020u) || !GdiFlush())
                throw new InvalidOperationException("Screen BitBlt/GdiFlush failed");
        }
        public uint Pixel(int x,int y) {
            if(x<0 || y<0 || x>=width || y>=height) throw new ArgumentOutOfRangeException("pixel coordinate");
            return unchecked((uint)Marshal.ReadInt32(bits,(y*width+x)*4)) & 0x00ffffffu;
        }
        public void Dispose() {
            if(DC!=IntPtr.Zero && previous!=IntPtr.Zero && previous!=new IntPtr(-1)) SelectObject(DC,previous);
            if(bitmap!=IntPtr.Zero) DeleteObject(bitmap);
            if(DC!=IntPtr.Zero) DeleteDC(DC);
            DC=bitmap=previous=bits=IntPtr.Zero;
        }
    }
    // Real GDI positive control: patterned memory bitmap, nonzero source offset,
    // top-down DIB and exact pixel values. No interactive runner desktop needed.
    public static bool VerifyStripCapture() {
        using(var src=new CaptureStrip(IntPtr.Zero,12,10))
        using(var dst=new CaptureStrip(IntPtr.Zero,6,6)) {
            if(!PatBlt(src.DC,0,0,12,10,0x00000042u) || !PatBlt(src.DC,4,3,3,3,0x00FF0062u))
                return false;
            dst.Copy(src.DC,2,1);
            return dst.Pixel(0,0)==0 && dst.Pixel(2,2)==0xffffffu && dst.Pixel(4,4)==0xffffffu && dst.Pixel(5,5)==0;
        }
    }
    public sealed class FlickerSampler {
        readonly IntPtr host,toolbar,wrapper;
        readonly int duration;
        readonly Point[] points;
        readonly Point hitPoint;
        readonly int left,topEdge,width,height;
        readonly System.Collections.Generic.List<string> rows = new System.Collections.Generic.List<string>();
        readonly System.Collections.Generic.List<string> pixelRows = new System.Collections.Generic.List<string>();
        readonly System.Diagnostics.Stopwatch clock = new System.Diagnostics.Stopwatch();
        readonly System.Threading.Thread geometryThread,pixelThread;
        readonly System.Threading.ManualResetEvent ready = new System.Threading.ManualResetEvent(false);
        Exception error,pixelError;
        public FlickerSampler(IntPtr top,IntPtr host,IntPtr toolbar,int duration) {
            this.host=host;this.toolbar=toolbar;this.wrapper=GetParent(toolbar);this.duration=duration;
            Rect tr;
            if(!GetWindowRect(toolbar,out tr) || !IsWindowVisible(toolbar)) throw new InvalidOperationException("No visible baseline toolbar");
            var list=new System.Collections.Generic.List<Point>();
            for(uint i=0;i<3;i++) {
                Rect r=ButtonRect(toolbar,i);
                for(int yy=1;yy<=3;yy++)
                    for(int xx=1;xx<=3;xx++)
                        list.Add(ScreenPoint(toolbar,r.Left+(r.Right-r.Left)*xx/4,r.Top+(r.Bottom-r.Top)*yy/4));
            }
            points=list.ToArray();
            int minX=points[0].X,maxX=minX,minY=points[0].Y,maxY=minY;
            foreach(Point q in points) {
                minX=Math.Min(minX,q.X);maxX=Math.Max(maxX,q.X);
                minY=Math.Min(minY,q.Y);maxY=Math.Max(maxY,q.Y);
            }
            left=minX;topEdge=minY;width=maxX-minX+1;height=maxY-minY+1;
            hitPoint=ScreenPoint(toolbar,(tr.Right-tr.Left)*3/4,(tr.Bottom-tr.Top)/2);
            if(Hit(hitPoint.X,hitPoint.Y)!=toolbar) throw new InvalidOperationException("Baseline toolbar hit failed");
            geometryThread=new System.Threading.Thread(RunGeometry);
            pixelThread=new System.Threading.Thread(RunPixels);
            geometryThread.IsBackground=true;pixelThread.IsBackground=true;
            clock.Start();
            geometryThread.Start();pixelThread.Start();
            if(!ready.WaitOne(5000)) throw new TimeoutException("Geometry sampler did not start");
        }
        public long Elapsed {get{return clock.ElapsedMilliseconds;}}
        static string Bounds(IntPtr h) {
            Rect r;
            return GetWindowRect(h,out r)?String.Format("{0}:{1}:{2}:{3}",r.Left,r.Top,r.Right,r.Bottom):"-";
        }
        void RunGeometry() {
            try {
                while(clock.ElapsedMilliseconds<duration) {
                    long start=clock.ElapsedMilliseconds;
                    IntPtr v=FindWindowEx(host,IntPtr.Zero,"DUIViewWndClassName",null);
                    IntPtr h=Hit(hitPoint.X,hitPoint.Y);
                    string hitKind=h==toolbar?"toolbar":(v!=IntPtr.Zero&&(h==v||IsChild(v,h))?"view":"other");
                    string foreground=GetForegroundWindow().ToInt64().ToString();
                    string exists=IsWindow(toolbar)?"1":"0",visible=IsWindowVisible(toolbar)?"1":"0",wrapperVisible=IsWindowVisible(wrapper)?"1":"0";
                    string viewVisible=IsWindowVisible(v)?"1":"0",viewBounds=Bounds(v),toolbarBounds=Bounds(toolbar);
                    rows.Add(String.Join(",",new string[]{
                        start.ToString(),clock.ElapsedMilliseconds.ToString(),foreground,exists,visible,wrapperVisible,
                        v.ToInt64().ToString(),viewVisible,viewBounds,toolbarBounds,h.ToInt64().ToString(),hitKind
                    }));
                    ready.Set();
                    System.Threading.Thread.Sleep(12);
                }
            }catch(Exception e){error=e;}
            finally{ready.Set();}
        }
        void RunPixels() {
            IntPtr dc=IntPtr.Zero;
            try {
                dc=GetDC(IntPtr.Zero);
                if(dc==IntPtr.Zero) throw new InvalidOperationException("Screen DC unavailable");
                using(var strip=new CaptureStrip(dc,width,height)) {
                    while(clock.ElapsedMilliseconds<duration) {
                        long start=clock.ElapsedMilliseconds;
                        string foreground=GetForegroundWindow().ToInt64().ToString();
                        strip.Copy(dc,left,topEdge);
                        long end=clock.ElapsedMilliseconds;
                        var colors=new System.Collections.Generic.HashSet<uint>();
                        var pixels=new StringBuilder();
                        foreach(Point q in points) {
                            uint color=strip.Pixel(q.X-left,q.Y-topEdge);
                            colors.Add(color);
                            if(pixels.Length>0) pixels.Append(':');
                            pixels.Append(color.ToString("X8"));
                        }
                        pixelRows.Add(String.Join(",",new string[]{start.ToString(),end.ToString(),foreground,colors.Count.ToString(),pixels.ToString()}));
                        System.Threading.Thread.Sleep(12);
                    }
                }
            }catch(Exception e){pixelError=e;}
            finally{if(dc!=IntPtr.Zero)ReleaseDC(IntPtr.Zero,dc);}
        }
        public string[] Finish() {
            if(!geometryThread.Join(duration+5000)) throw new TimeoutException("Geometry sampler did not finish");
            if(error!=null) throw new InvalidOperationException("Geometry sampler failed",error);
            return rows.ToArray();
        }
        public string[] FinishPixels() {
            if(!pixelThread.Join(duration+5000)) throw new TimeoutException("Pixel sampler did not finish");
            return pixelRows.ToArray();
        }
        public string PixelError {get{return pixelError==null?null:pixelError.ToString();}}
    }

    public static long ToolbarQuery(IntPtr hwnd,uint msg,uint wp) {
        UIntPtr result;
        if(SendMessageTimeout(hwnd,msg,new UIntPtr(wp),IntPtr.Zero,2,2000,out result)==IntPtr.Zero)
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        return unchecked((long)result.ToUInt64());
    }
}
'@
    [void][BandProbe]::SetProcessDPIAware()
    $state.DPIAware=[BandProbe]::IsProcessDPIAware()
    $reg=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $state.OS=@{ProductName=$reg.ProductName;DisplayVersion=$reg.DisplayVersion;Build=[int]$reg.CurrentBuildNumber;UBR=$reg.UBR;Edition=$reg.EditionID;Architecture=$env:PROCESSOR_ARCHITECTURE}
    $state.TargetBuildReached=($state.OS.Build -gt 26300 -or ($state.OS.Build -eq 26300 -and $state.OS.UBR -ge 10075))
    Publish 'OS_IDENTIFIED'
    Require ($state.OS.Build -ge 22000 -and $env:PROCESSOR_ARCHITECTURE -eq 'AMD64') 'Expected Windows 11 x64'
    for($i=0;$i -lt 90;$i++){
        $taskbar=[BandProbe]::FindWindow('Shell_TrayWnd',$null)
        if($taskbar -ne [IntPtr]::Zero -and [BandProbe]::IsWindowVisible($taskbar)){break}
        Start-Sleep -Seconds 3
    }
    Require ($taskbar -ne [IntPtr]::Zero -and [BandProbe]::IsWindowVisible($taskbar)) 'Taskbar unavailable'
    # A visible taskbar does not establish that first sign-in has completed.
    # Let Windows finish its own setup before restarting Explorer or injecting input.
    Publish 'WAIT_FIRST_LOGON_COMPLETE'
    $state.FirstLogonWait=@()
    $clearCount=0
    for($i=0;$i -lt 120;$i++){
        $overlay=[BandProbe]::FindWindow('FSIAWebControlHostClass',$null)
        $visible=($overlay -ne [IntPtr]::Zero -and [BandProbe]::IsWindowVisible($overlay))
        $animations=@(Get-Process FirstLogonAnim -ErrorAction SilentlyContinue | Where-Object {$_.SessionId -eq $state.ScriptSession})
        if($i % 6 -eq 0){
            $state.FirstLogonWait+=@{Seconds=$i*5;Overlay=$overlay.ToInt64();Visible=$visible;ProcessIds=@($animations|ForEach-Object {$_.Id})}
            Publish 'WAIT_FIRST_LOGON_COMPLETE'
        }
        if(-not $visible -and $animations.Count -eq 0){$clearCount++}else{$clearCount=0}
        if($clearCount -ge 3){break}
        Start-Sleep -Seconds 5
    }
    Require ($clearCount -ge 3) 'Guest first sign-in did not finish within ten minutes; interactive validation unavailable'
    Publish 'FIRST_LOGON_COMPLETE'
    $source=$null
    for($i=0;$i -lt 60 -and -not $source;$i++){
        foreach($root in $roots){if(Test-Path ($root+'setup.exe')){$source=$root;break}}
        if(-not $source){Start-Sleep -Seconds 2}
    }
    Require ([bool]$source) 'Installer unavailable'
    Copy-Item ($source+'setup.exe') C:\OEM\setup.exe -Force
    $state.InstallerSHA256=(Get-FileHash C:\OEM\setup.exe -Algorithm SHA256).Hash.ToLowerInvariant()
    Require ($state.InstallerSHA256 -eq (Get-Content ($source+'installer.sha256') -TotalCount 1).Trim()) 'Installer SHA256 mismatch'
    Require (-not (Test-Path $trace)) 'Diagnostic marker unexpectedly exists before installation'
    Publish 'INSTALLING'
    $proc=Start-Process C:\OEM\setup.exe -ArgumentList '/qn NOSTART=1 REBOOT=ReallySuppress /l*v "C:\OEM\issue2365-msi.log"' -PassThru
    Require ($proc.WaitForExit(300000)) 'Installer timeout'
    $state.InstallerExit=$proc.ExitCode
    Require ($proc.ExitCode -in @(0,3010)) 'Installation failed'
    $bandKey='HKLM:\SOFTWARE\Classes\CLSID\{553891B7-A0D5-4526-BE18-D3CE461D6310}\InprocServer32'
    $bhoKey='HKLM:\SOFTWARE\Classes\CLSID\{449D0D6E-2412-4E61-B68F-1CB625CD9E52}\InprocServer32'
    $state.RegisteredBand=Test-Path -LiteralPath $bandKey
    $state.RegisteredBHO=Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Browser Helper Objects\{449D0D6E-2412-4E61-B68F-1CB625CD9E52}'
    Publish 'CHECKING_COM_REGISTRATION'
    Require ($state.RegisteredBand -and $state.RegisteredBHO) 'Classic Explorer components not registered'
    $state.InstallFiles=@()
    foreach($key in @($bandKey,$bhoKey)){
        Require (Test-Path -LiteralPath $key) ('Missing COM server registration: '+$key)
        $raw=(Get-Item -LiteralPath $key).GetValue('')
        Require (-not [string]::IsNullOrWhiteSpace([string]$raw)) ('Empty COM server path: '+$key)
        $dllPath=[Environment]::ExpandEnvironmentVariables(([string]$raw).Trim('"'))
        Require (Test-Path -LiteralPath $dllPath -PathType Leaf) ('Registered COM server missing: '+$dllPath)
        $hash=(Get-FileHash -LiteralPath $dllPath -Algorithm SHA256).Hash
        $state.InstallFiles+=@{Registration=$key;Path=$dllPath;SHA256=$hash}
    }
    Publish 'COM_SERVERS_VERIFIED'
    $settings='HKCU:\Software\OpenShell\ClassicExplorer\Settings'
    New-Item -Path $settings -Force|Out-Null
    Remove-ItemProperty $settings -Name ShowedToolbar -ErrorAction SilentlyContinue
    $testItems=[string[]]@('Items=UpItem,BackItem,ForwardItem','UpItem.Command=up','UpItem.Tip=$Toolbar.GoUp','UpItem.Icon=,2','UpItem.IconDisabled=,3','BackItem.Command=back','BackItem.Icon=,2','BackItem.IconDisabled=,3','ForwardItem.Command=forward','ForwardItem.Icon=,2','ForwardItem.IconDisabled=,3')
    New-ItemProperty -Path $settings -Name ToolbarItems -PropertyType MultiString -Value $testItems -Force|Out-Null
    $state.TestToolbarItems=@($testItems)
    $since=Get-Date
    Publish 'RESTARTING_EXPLORER'
    $sessionId=(Get-Process -Id $PID).SessionId
    Get-Process explorer -ErrorAction SilentlyContinue | Where-Object {$_.SessionId -eq $sessionId} | Stop-Process -Force
    Start-Process explorer.exe
    for($i=0;$i -lt 40;$i++){
        if([BandProbe]::FindWindow('Shell_TrayWnd',$null) -ne [IntPtr]::Zero){break}
        Start-Sleep -Seconds 2
    }
    Publish 'OPENING_EXPLORER'
    $shell=New-Object -ComObject Shell.Application
    foreach($folder in @('C:\Windows','C:\Users')){
        $window=WaitFolder $shell $folder
        Start-Sleep -Seconds 12
        Snapshot $window ($folder+': before explicit ShowBrowserBar')
        Publish 'BEFORE_EXPLICIT_ACTIVATION'
        $call=[ordered]@{Folder=$folder;Succeeded=$false;HResultSource='Automation exception only; native BHO HRESULT in trace'}
        try{
            $result=$window.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$true,$null)
            $call.Succeeded=$true
        }catch{
            $call.Error=$_.Exception.Message
            $call.HResult=('{0:X8}' -f $_.Exception.HResult)
        }
        $state.Calls+=@($call)
        Publish 'EXPLICIT_ACTIVATION_RETURNED'
        Start-Sleep -Seconds 12
        Snapshot $window ($folder+': after explicit ShowBrowserBar')
        Publish 'AFTER_EXPLICIT_ACTIVATION'
        TestUpButton $window $folder
        TestResize $window $folder
    }
    TestHistory $window
    TestTabs $window
    # TestTabs explicitly closes its window to verify destruction of all seven HWNDs.
    # Acquire a fresh COM window and toolbar before sampling transitions.
    $flickerRoot='C:\Users\Public\Documents\Issue2365Flicker'
    New-Item -Path (Join-Path $flickerRoot 'ChildFolder') -ItemType Directory -Force|Out-Null
    $flickerWindow=WaitFolder $shell $flickerRoot
    Start-Sleep -Seconds 12
    Require ([BandProbe]::IsWindow([IntPtr][long]$flickerWindow.HWND)) 'Fresh flicker Explorer window unavailable'
    TestFlicker $flickerWindow
    TestResizeVisual $flickerWindow
    TestCustomToolbarWidth $shell $settings
    Publish 'READING_TRACE'
    $state.Trace=@(ReadTrace)
    Publish 'TRACE_CAPTURED'
    $state.VisibleBandWrappers=@($state.Snapshots|ForEach-Object {$_.BandWindows}|Where-Object {$_.Visible}).Count
    $state.VisibleBands=@($state.Snapshots|ForEach-Object {$_.ConfirmedToolbars}|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top}).Count
    $state.TargetBuildReached=($state.OS.Build -gt 26300 -or ($state.OS.Build -eq 26300 -and $state.OS.UBR -ge 10075))
    $state.Observation=if($state.VisibleBands -gt 0){'BAND_VISIBLE'}elseif(@($state.Snapshots|ForEach-Object {$_.ConfirmedToolbars}).Count -gt 0){'BAND_FOUND_NOT_VISIBLE'}else{'BAND_VISIBILITY_UNCONFIRMED'}
    $state.VisibleSeparateLayouts=@($state.Snapshots|ForEach-Object {$_.AlternateLayout}|Where-Object {$_.FitsHost -and $_.SeparateFromContent}).Count
    $state.CrashEvents=@()
    try {
        $state.CrashEvents=@(Get-WinEvent -FilterHashtable @{LogName='Application';Id=1000,1001,1002;StartTime=$since} -ErrorAction Stop | Where-Object {$_.Message -match '(?i)explorer\.exe|ClassicExplorer(?:32|64)?\.dll'} | ForEach-Object {@{Id=$_.Id;Time=$_.TimeCreated.ToString('o');Message=$_.Message}})
        $state.CrashQueryStatus='COMPLETE'
    }catch{
        if($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*'){$state.CrashQueryStatus='COMPLETE'}
        else{$state.CrashQueryStatus='FAILED';$state.CrashQueryError=$_.Exception.Message}
    }
    $state.MarkerAbsent=(-not (Test-Path $trace))
    Require $state.MarkerAbsent 'Diagnostic marker unexpectedly exists after tests'
    Publish 'PROBE_COMPLETE' $true
}catch{
    $state.Failure=$_.Exception.Message
    $state.FailureLine=$_.InvocationInfo.ScriptLineNumber
    $state.FailurePosition=$_.InvocationInfo.PositionMessage
    $state.FailureStack=$_.ScriptStackTrace
    $state.FailureId=$_.FullyQualifiedErrorId
    try{if(Test-Path $trace){$state.Trace=@(ReadTrace)}}catch{}
    Publish 'PROBE_FAILED' $true
    exit 1
}
