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
    $toolbars=@($list|Where-Object {$_.Class -eq 'ToolbarWindow32' -and $_.Handle -ne 0 -and $wrappers.Handle -contains $_.Parent -and $moduleNames -contains 'ClassicExplorer64.dll'})
    $layout=@()
    foreach($toolbar in $toolbars){
        $wrapper=$list|Where-Object {$_.Handle -eq $toolbar.Parent -and $_.Class -eq 'OpenShell.CBandWindow'}|Select-Object -First 1
        if(-not $wrapper){continue}
        $hostWindow=$list|Where-Object {$_.Handle -eq $wrapper.Parent -and $_.Class -eq 'ShellTabWindowClass'}|Select-Object -First 1
        if(-not $hostWindow){continue}
        $view=$list|Where-Object {$_.Parent -eq $hostWindow.Handle -and $_.Class -eq 'DUIViewWndClassName' -and $_.Visible}|Select-Object -First 1
        $fits=($toolbar.Visible -and $wrapper.Visible -and $hostWindow.Visible -and $toolbar.Right -gt $toolbar.Left -and $toolbar.Bottom -gt $toolbar.Top -and $toolbar.Left -ge $hostWindow.Left -and $toolbar.Top -ge $hostWindow.Top -and $toolbar.Right -le $hostWindow.Right -and $toolbar.Bottom -le $hostWindow.Bottom)
        $separate=($null -ne $view -and $toolbar.Bottom -le $view.Top -and $view.Right -gt $view.Left -and $view.Bottom -gt $view.Top)
        $layout+=@{Toolbar=$toolbar;Host=$hostWindow;View=$view;FitsHost=$fits;SeparateFromContent=$separate}
    }
    $rebarCounts=@(foreach($hostEntry in $list | Where-Object {$_.Class -eq 'ReBarWindow32'}){
        @{Handle=$hostEntry.Handle;BandCount=[BandProbe]::ReadRebarCount([IntPtr][long]$hostEntry.Handle)}
    })
    $rebarChildren=@(foreach($hostEntry in $list | Where-Object {$_.Class -eq 'ReBarWindow32'}){
        @{Handle=$hostEntry.Handle;Children=@($list|Where-Object {$_.Parent -eq $hostEntry.Handle})}
    })
    # A deskband toolbar may be reparented directly into the native rebar.
    # Record matching button fingerprints without claiming they prove ownership.
    $nativeCandidates=@()
    foreach($rebarEntry in $rebarChildren){
        foreach($child in @($rebarEntry.Children|Where-Object {$_.Class -eq 'ToolbarWindow32'})){
            $hwnd=[IntPtr][long]$child.Handle
            $count=[BandProbe]::ToolbarQuery($hwnd,0x418,0)
            $indices=@(1..3|ForEach-Object {[BandProbe]::ToolbarQuery($hwnd,0x419,[uint32]$_)})
            $nativeCandidates+=@{Handle=$child.Handle;Parent=$child.Parent;Visible=$child.Visible;Width=$child.Right-$child.Left;Height=$child.Bottom-$child.Top;ButtonCount=$count;Indices=$indices;MatchesFixture=($count -eq $state.ExpectedButtonCount -and ($indices -join ',') -eq '0,1,2')}
        }
    }
    $owned=@(foreach($child in $list|Where-Object {$_.Class -eq 'ToolbarWindow32'}){
        $hwnd=[IntPtr][long]$child.Handle
        $ownership=[BandProbe]::GetProp($hwnd,'OpenShell.NativeBand25H2').ToInt64()
        if($ownership -in @(1,2)){
            $child.NativeOwnership=$ownership
            $child.FallbackReason=[BandProbe]::GetProp($hwnd,'OpenShell.NativeBand25H2.FallbackReason').ToInt64()
            $child.ReservationMode=[BandProbe]::GetProp($hwnd,'OpenShell.NativeBand25H2.Reservation').ToInt64()
            $child.NativeState=[BandProbe]::GetProp($hwnd,'OpenShell.NativeBand25H2.State').ToInt64()
            $chain=@()
            $ancestor=$hwnd
            for($i=0;$i -lt 12 -and $ancestor -ne [IntPtr]::Zero;$i++){
                $class=[Text.StringBuilder]::new(256)
                [void][BandProbe]::GetClassName($ancestor,$class,256)
                $bounds=New-Object 'BandProbe+Rect'
                [void][BandProbe]::GetWindowRect($ancestor,[ref]$bounds)
                $chain+=@{Handle=$ancestor.ToInt64();Class=$class.ToString();Visible=[BandProbe]::IsWindowVisible($ancestor);Width=$bounds.Right-$bounds.Left;Height=$bounds.Bottom-$bounds.Top}
                if($ancestor -eq $h){break}
                $ancestor=[BandProbe]::GetParent($ancestor)
            }
            $child.NativeAncestors=$chain
            $child
        }
    })
    $snapshot=@{NativeOwnedToolbars=$owned;NativeToolbarCandidates=$nativeCandidates;RebarChildren=$rebarChildren;RebarCounts=$rebarCounts;AlternateLayout=$layout;Label=$label;Location=[string]$window.LocationURL;Hwnd=$h.ToInt64();ExplorerPid=$procId;ClassicExplorerModules=$moduleNames;ModuleError=$moduleError;BandWindows=@($list|Where-Object {$_.Class -eq 'OpenShell.CBandWindow'});ConfirmedToolbars=$toolbars;Children=$list}
    if($tab){$state.TabSnapshots+=@($snapshot)}elseif($resize){$state.ResizeSnapshots+=@($snapshot)}else{$state.Snapshots+=@($snapshot)}
}
# Explorer can open a folder without granting the caller foreground ownership.
# Transfer foreground ownership without clicking an unrelated window.
# Resolve only the guest's Start menu, using the ordinary Escape gesture.
# Never send input to an unknown foreground window.
function CloseGuestStartMenu {
    $foreground=[BandProbe]::GetForegroundWindow()
    if($foreground -eq [IntPtr]::Zero){return $false}
    $name=[Text.StringBuilder]::new(256)
    [void][BandProbe]::GetClassName($foreground,$name,256)
    if($name.ToString() -ne 'Windows.UI.Core.CoreWindow'){return $false}
    $owner=[uint32]0
    [void][BandProbe]::GetWindowThreadProcessId($foreground,[ref]$owner)
    if(-not $owner){return $false}
    $process=Get-Process -Id $owner -ErrorAction SilentlyContinue
    if($null -eq $process -or $process.ProcessName -ne 'StartMenuExperienceHost' -or $process.SessionId -ne $state.ScriptSession){return $false}
    if([BandProbe]::GetForegroundWindow() -ne $foreground){return $false}
    $keys=New-Object -ComObject WScript.Shell
    $keys.SendKeys('{ESC}')
    Start-Sleep -Milliseconds 750
    if(-not $state.Contains('StartMenuDismissals')){$state.StartMenuDismissals=@()}
    $state.StartMenuDismissals+=@{Before=$foreground.ToInt64();PID=$owner;After=[BandProbe]::GetForegroundWindow().ToInt64()}
    return $true
}
function ActivateTestExplorer([IntPtr]$top) {
    $record=[ordered]@{Target=$top.ToInt64();Before=[BandProbe]::GetForegroundWindow().ToInt64();Method='FOREGROUND_HANDOFF';Passed=$false;Attempts=@()}
    try {
        $cls=[Text.StringBuilder]::new(256)
        [void][BandProbe]::GetClassName($top,$cls,256)
        Require ($cls.ToString() -eq 'CabinetWClass' -and [BandProbe]::GetAncestor($top,2) -eq $top) 'Invalid Explorer activation target'
        for($attempt=0;$attempt -lt 8 -and [BandProbe]::GetForegroundWindow() -ne $top;$attempt++){
            Require ([BandProbe]::IsWindow($top) -and [BandProbe]::IsWindowVisible($top)) 'Explorer activation target disappeared'
            $step=[ordered]@{Attempt=$attempt+1;Before=[BandProbe]::GetForegroundWindow().ToInt64()}
            $step.StartMenuDismissed=CloseGuestStartMenu
            $step.SetForegroundResult=[BandProbe]::SetForegroundWindow($top)
            Start-Sleep -Milliseconds 500
            if([BandProbe]::GetForegroundWindow() -ne $top){
                $step.ThreadHandoff=[BandProbe]::ActivateWithInputQueue($top)
                Start-Sleep -Milliseconds 500
            }
            # Try real user input only on an unobstructed non-client area of
            # the selected test window. Never dismiss or manipulate another app.
            if([BandProbe]::GetForegroundWindow() -ne $top){
                $bounds=New-Object 'BandProbe+Rect'
                if([BandProbe]::GetWindowRect($top,[ref]$bounds)){
                    foreach($offset in @(40,80,120,160)){
                        $px=$bounds.Left+$offset
                        $py=$bounds.Top+16
                        $hit=[BandProbe]::Hit($px,$py)
                        if($hit -eq [IntPtr]::Zero -or [BandProbe]::GetAncestor($hit,2) -ne $top){continue}
                        if([BandProbe]::NonClientHit($top,$px,$py) -ne 2){continue}
                        if([BandProbe]::SetCursorPos($px,$py) -and [BandProbe]::Hit($px,$py) -eq $hit){
                            [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
                            [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
                            $step.CaptionClick=@{X=$px;Y=$py;Hit=$hit.ToInt64()}
                            Start-Sleep -Milliseconds 500
                            break
                        }
                    }
                }
            }
            $foreground=[BandProbe]::GetForegroundWindow()
            $name=[Text.StringBuilder]::new(256)
            [void][BandProbe]::GetClassName($foreground,$name,256)
            $step.After=$foreground.ToInt64()
            $step.AfterClass=$name.ToString()
            $record.Attempts+=@($step)
        }
        $record.Passed=([BandProbe]::GetForegroundWindow() -eq $top)
        Require $record.Passed 'Selected Explorer window did not acquire foreground ownership'
    }finally{
        $record.After=[BandProbe]::GetForegroundWindow().ToInt64()
        $state.ActivationTests+=@($record)
    }
}
function CheckToolbarAlignment($layout,[string]$label) {
    $toolbar=[IntPtr][long]$layout.Toolbar.Handle
    $width=$layout.Toolbar.Right-$layout.Toolbar.Left
    $count=[BandProbe]::ToolbarQuery($toolbar,0x418,0)
    Require ($count -eq $state.ExpectedButtonCount) ('Unexpected customized toolbar button count: '+$count)
    $rects=@()
    for($i=0;$i -lt $count;$i++){
        $r=[BandProbe]::ButtonRect($toolbar,[uint32]$i)
        $rects+=@{Left=$r.Left;Right=$r.Right;Top=$r.Top;Bottom=$r.Bottom}
    }
    $first=$rects[0]
    $last=$rects[-1]
    $fits=(@($rects|Where-Object {$_.Right -le $width -and $_.Left -ge 0 -and $_.Right -gt $_.Left}).Count -eq $count)
    $grip=[BandProbe]::GetDlgItem($toolbar,0x6E01)
    if($state.Movable){
        Require ($grip -ne [IntPtr]::Zero -and [BandProbe]::IsWindowVisible($grip)) 'Movable toolbar has no visible grip'
        $g=New-Object 'BandProbe+Rect'
        Require ([BandProbe]::GetWindowRect($grip,[ref]$g)) 'Cannot read grip rectangle'
        $gw=$g.Right-$g.Left
        Require ($gw -gt 0 -and $g.Right -eq ($layout.Toolbar.Left+$first.Left)) 'Grip is not immediately before buttons'
        $free=$width-($last.Right-$first.Left)-$gw
        $expected=$gw+[Math]::Round($free*$state.ExpectedPosition/1000)
        $edge=[Math]::Abs($first.Left-$expected)
    }else{
        Require ($grip -eq [IntPtr]::Zero) 'Grip exists despite positioning being disabled'
        $edge=if($state.RightAlign){$width-$last.Right}else{$first.Left}
    }
    $passed=($fits -and $edge -ge 0 -and $edge -le 3)
    $state.AlignmentTests+=@{Label=$label;RightAlign=$state.RightAlign;ToolbarWidth=$width;EdgeGap=$edge;Rects=$rects;ButtonCount=$count;Passed=$passed}
    Publish 'ALIGNMENT_RECORDED'
    Require $passed ('Unexpected toolbar button alignment: '+$label)
}
function TestToolbarDivider($layout,[IntPtr]$top,[string]$label) {
    ActivateTestExplorer $top
    $toolbar=[IntPtr][long]$layout.Toolbar.Handle
    $wrapper=[BandProbe]::GetParent($toolbar)
    $bounds=New-Object 'BandProbe+Rect'
    Require ([BandProbe]::GetWindowRect($wrapper,[ref]$bounds)) 'Cannot read divider bounds'
    Require ($bounds.Bottom-1 -eq $layout.Toolbar.Bottom) 'Unexpected divider row'
    $theme=Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction SilentlyContinue
    $dark=($null -ne $theme -and $theme.AppsUseLightTheme -eq 0)
    Require ($dark -eq $state.Dark) 'Unexpected configured Windows theme'
    $expected=if($dark){0x003A3A3A}else{[BandProbe]::GetSysColor(22)}
    $pixels=@()
    foreach($fraction in @(0.25,0.5,0.75)){
        $x=$bounds.Left+[int][Math]::Floor(($bounds.Right-$bounds.Left)*$fraction)
        $pixels+=@([BandProbe]::ScreenPixel($x,($bounds.Bottom-1)))
    }
    $passed=(@($pixels|Where-Object {$_ -ne $expected}).Count -eq 0)
    $dpi=[BandProbe]::GetDpiForWindow($toolbar)
    Require ($dpi -eq $state.ExpectedDPI) ('Unexpected toolbar DPI: '+$dpi)
    $state.DividerTests+=@{Label=$label;Dark=$dark;DPI=$dpi;Expected=$expected;Pixels=$pixels;Passed=$passed}
    Publish 'DIVIDER_RECORDED'
    Require $passed ('Unexpected divider pixels: '+$label)
}
function TestToolbarDrag($layout,[IntPtr]$top,[int]$position,[switch]$Cancel) {
    $toolbar=[IntPtr][long]$layout.Toolbar.Handle
    $grip=[BandProbe]::GetDlgItem($toolbar,0x6E01)
    Require ($grip -ne [IntPtr]::Zero) 'Drag handle absent'
    ActivateTestExplorer $top
    $g=New-Object 'BandProbe+Rect'
    Require ([BandProbe]::GetWindowRect($grip,[ref]$g)) 'Cannot read drag handle'
    $first=[BandProbe]::ButtonRect($toolbar,0)
    $last=[BandProbe]::ButtonRect($toolbar,[uint32]($state.ExpectedButtonCount-1))
    $gw=$g.Right-$g.Left
    $free=($layout.Toolbar.Right-$layout.Toolbar.Left)-($last.Right-$first.Left)-$gw
    Require ($free -gt 100) 'Insufficient space for drag fixture'
    $grab=[int][Math]::Floor($gw/2)
    $x=$g.Left+$grab
    $y=[int][Math]::Floor(($g.Top+$g.Bottom)/2)
    $target=$layout.Toolbar.Left+$grab+[int][Math]::Round($free*$position/1000)
    $savedBefore=$state.ExpectedPosition
    Require ([BandProbe]::Hit($x,$y) -eq $grip) 'Grip is occluded'
    Require ([BandProbe]::SetCursorPos($x,$y)) 'Cannot position pointer at grip'
    Start-Sleep -Milliseconds 150
    [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
    try{
        Start-Sleep -Milliseconds 150
        for($step=1;$step -le 8;$step++){
            $next=$x+[int][Math]::Round(($target-$x)*$step/8)
            Require ([BandProbe]::SetCursorPos($next,$y)) 'Cannot move drag pointer'
            Start-Sleep -Milliseconds 70
        }
        if($Cancel){
            $during=New-Object 'BandProbe+Rect'
            Require ([BandProbe]::GetWindowRect($grip,[ref]$during)) 'Cannot read grip during cancelled drag'
            Require ([Math]::Abs($during.Left-($target-$grab)) -le 3) 'Grip did not move before cancellation'
            Require ([Math]::Abs($during.Left-$g.Left) -gt 10) 'Cancellation fixture did not change position'
            # Cancel the capture while the physical mouse button is still down.
            [void][BandProbe]::ToolbarQuery($grip,0x001F,0)
        }
    }finally{[BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)}
    Start-Sleep -Milliseconds 500
    # Runtime layout state uses GetSettingsRegPath(), which is the component
    # root; configurable settings themselves are stored in its Settings child.
    $saved=$null
    for($i=0;$i -lt 20;$i++){
        $stored=Get-ItemProperty 'HKCU:\Software\OpenShell\ClassicExplorer' -Name AlternateToolbarPosition -ErrorAction SilentlyContinue
        if($null -ne $stored){$saved=$stored.AlternateToolbarPosition;break}
        Start-Sleep -Milliseconds 100
    }
    $after=New-Object 'BandProbe+Rect'
    [void][BandProbe]::GetWindowRect($grip,[ref]$after)
    $state.DragObservation=@{Target=$position;Saved=$saved;BeforeLeft=$g.Left;AfterLeft=$after.Left;ExpectedLeft=($target-$grab);Grip=$grip.ToInt64()}
    Publish 'DRAG_POSITION_OBSERVED'
    if($Cancel){
        $buttonAfter=[BandProbe]::ButtonRect($toolbar,0)
        $state.DragCancellation=@{BeforeLeft=$g.Left;DuringLeft=$during.Left;AfterLeft=$after.Left;SavedBefore=$savedBefore;SavedAfter=$saved;ButtonBefore=$first.Left;ButtonAfter=$buttonAfter.Left;Passed=$false}
        Publish 'DRAG_CANCEL_OBSERVED'
        Require ($null -ne $saved -and $saved -eq $savedBefore) 'Cancelled drag changed persisted position'
        Require ([Math]::Abs($after.Left-$g.Left) -le 3) 'Cancelled drag did not restore grip position'
        Require ([Math]::Abs($buttonAfter.Left-$first.Left) -le 3) 'Cancelled drag did not restore toolbar buttons'
        $state.DragCancellation.Passed=$true
        Publish 'DRAG_CANCEL_PASS'
        return
    }
    Require ($null -ne $saved) 'Mouse drag did not persist AlternateToolbarPosition at the component root'
    Require ([Math]::Abs($after.Left-($target-$grab)) -le 3) 'Actual grip did not move to the requested screen position'
    Require ([Math]::Abs($saved-$position) -le 4) 'Drag position was not persisted'
    $state.ExpectedPosition=$saved
    CheckToolbarAlignment $layout ('DRAG '+$position)
    $state.DragTests+=@{Target=$position;Saved=$saved;Passed=$true;InputMode='MOUSE';Grip=$grip.ToInt64()}
    Publish 'DRAG_RECORDED'
}
function TestCustomizedDropdown($layout,[IntPtr]$top) {
    $toolbar=[IntPtr][long]$layout.Toolbar.Handle
    $record=[ordered]@{Passed=$false;Toolbar=$toolbar.ToInt64();ExplorerRoot=$top.ToInt64();MenuOpened=$false;MenuDismissed=$false}
    $state.DropdownTests=@($record)
    $menuActive=$false
    try {
        ActivateTestExplorer $top
        $count=[BandProbe]::ToolbarQuery($toolbar,0x418,0)
        Require ($count -eq $state.ExpectedButtonCount) 'Unexpected dropdown fixture button count'
        $button=[BandProbe]::ButtonRect($toolbar,[uint32]($count-1))
        $first=[BandProbe]::ButtonRect($toolbar,0)
        $record.Before=@{First=$first.Left;Last=$button.Right}
        $gui=[BandProbe]::ReadGUI($toolbar)
        Require (($gui.Flags -band 0x1C) -eq 0) 'Menu already active before dropdown click'
        $point=[BandProbe]::ScreenPoint($toolbar,($button.Right-5),[int][Math]::Floor(($button.Top+$button.Bottom)/2))
        $hit=[BandProbe]::Hit($point.X,$point.Y)
        $record.MouseHit=$hit.ToInt64()
        Require ($hit -eq $toolbar -and [BandProbe]::GetForegroundWindow() -eq $top) 'Dropdown arrow is not exposed for mouse input'
        Require ([BandProbe]::SetCursorPos($point.X,$point.Y)) 'Cannot move cursor to dropdown arrow'
        Start-Sleep -Milliseconds 150
        Require ([BandProbe]::Hit($point.X,$point.Y) -eq $toolbar) 'Dropdown arrow became occluded'
        [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
        [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
        for($i=0;$i -lt 30;$i++){
            $gui=[BandProbe]::ReadGUI($toolbar)
            $menuActive=(($gui.Flags -band 0x1C) -ne 0)
            if($menuActive -and $gui.MenuOwner -ne [IntPtr]::Zero){break}
            Start-Sleep -Milliseconds 200
        }
        $record.MenuFlags=$gui.Flags
        $record.MenuOwner=$gui.MenuOwner.ToInt64()
        $record.OwnerRoot=[BandProbe]::GetAncestor($gui.MenuOwner,2).ToInt64()
        $record.MenuOpened=($menuActive -and $record.OwnerRoot -eq $top.ToInt64())
        Publish 'DROPDOWN_MENU_OBSERVED'
        Require $record.MenuOpened 'Actual click did not open an Explorer-owned dropdown menu'
        [BandProbe]::keybd_event(0x1B,0,0,[UIntPtr]::Zero)
        [BandProbe]::keybd_event(0x1B,0,2,[UIntPtr]::Zero)
        for($i=0;$i -lt 30;$i++){
            $gui=[BandProbe]::ReadGUI($toolbar)
            $menuActive=(($gui.Flags -band 0x1C) -ne 0)
            if(-not $menuActive){break}
            Start-Sleep -Milliseconds 200
        }
        $record.MenuDismissed=(-not $menuActive)
        Require $record.MenuDismissed 'Dropdown did not dismiss on Escape'
        $afterFirst=[BandProbe]::ButtonRect($toolbar,0)
        $afterLast=[BandProbe]::ButtonRect($toolbar,[uint32]($count-1))
        $record.After=@{First=$afterFirst.Left;Last=$afterLast.Right}
        Require ($record.Before.First -eq $record.After.First -and $record.Before.Last -eq $record.After.Last) 'Dropdown interaction changed toolbar alignment'
        $record.Passed=$true
        Publish 'NATIVE_DROPDOWN_OPEN_DISMISS_PASS'
    }finally{
        if($menuActive){
            [BandProbe]::keybd_event(0x1B,0,0,[UIntPtr]::Zero)
            [BandProbe]::keybd_event(0x1B,0,2,[UIntPtr]::Zero)
        }
    }
}
function TestUpButton($window,[string]$folder) {
    $record=[ordered]@{Folder=$folder;Expected='C:\';Passed=$false;InputMode='NOT_SENT';CommandDispatchPassed=$false}
    $raised=$false
    $top=[IntPtr]::Zero
    try {
        $sample=$state.Snapshots[-1]
        $layout=$sample.AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent}|Select-Object -First 1
        if($state.OS.Build -eq 26200){
            $owned=@($sample.NativeOwnedToolbars|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top})
            Require ($owned.Count -eq 1) 'Expected exactly one visible marked native toolbar'
            $layout=@{Toolbar=$owned[0]}
        }
        Require ($null -ne $layout) 'No verified toolbar to click'
        $toolbar=[IntPtr][long]$layout.Toolbar.Handle
        $top=[IntPtr][long]$sample.Hwnd
        $record.ToolbarHwnd=$toolbar.ToInt64()
        $record.Before=[string]$window.Document.Folder.Self.Path
        Require ($record.Before -eq $folder) 'Unexpected source folder'
        # The first of three test buttons is command 1, bound to Up.
        Require ([BandProbe]::ToolbarQuery($toolbar,0x418,0) -eq $state.ExpectedButtonCount) 'Unexpected customized toolbar button count'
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
        if($hit -ne $toolbar -and $root -ne $top -and $record.InitialHit.Process -eq 'StartMenuExperienceHost'){
            # Wait for the shell overlay to leave this point, without counting
            # any synthetic command dispatch as a successful physical click.
            $record.StartOverlayWait=@()
            for($i=0;$i -lt 12;$i++){
                $dismissed=CloseGuestStartMenu
                Start-Sleep -Milliseconds 500
                $hit=[BandProbe]::Hit($point.X,$point.Y)
                $record.StartOverlayWait+=@{Attempt=$i+1;Dismissed=$dismissed;Hit=$hit.ToInt64()}
                if($hit -eq $toolbar){break}
            }
        }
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
        $record.ScreenWidth=[BandProbe]::GetSystemMetrics(0)
        $record.InitialMaximized=[BandProbe]::IsZoomed($top)
        Require (-not $record.InitialMaximized) 'Explorer fixture must initially be restored'
        $record.WidthSaturated=($state.ExpectedDPI -eq 192 -and [Math]::Abs($originalWidth-$record.ScreenWidth) -le 3)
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
                CheckToolbarAlignment $l ($folder+': '+$mode)
                TestToolbarDivider $l $top ($folder+': '+$mode+' DIVIDER')
                $check.Toolbar=$l.Toolbar.Handle
                $check.HostWidth=$l.Host.Right-$l.Host.Left
                $check.ToolbarWidth=$l.Toolbar.Right-$l.Toolbar.Left
                $check.FitsHost=$l.FitsHost
                $check.SeparateFromContent=$l.SeparateFromContent
                $check.ActualMaximized=[BandProbe]::IsZoomed($top)
                $check.WindowStateCorrect=($check.ActualMaximized -eq ($mode -eq 'MAXIMIZED'))
                # At 200% DPI a restored window may already span the entire
                # physical display. Still require real maximize/restore state,
                # exact screen-width evidence and preserved toolbar geometry.
                $check.ExpectedWidthChange=if($mode -eq 'MAXIMIZED'){
                    ($check.HostWidth -gt $originalWidth -or ($record.WidthSaturated -and $check.HostWidth -eq $originalWidth))
                }else{$check.HostWidth -eq $originalWidth}
                $check.WidthIncreased=($check.HostWidth -gt $originalWidth)
                $check.Passed=($sample.Hwnd -eq $baseline.Hwnd -and $check.Toolbar -eq $record.OriginalToolbar -and $check.FitsHost -and $check.SeparateFromContent -and $check.ToolbarWidth -eq $check.HostWidth -and $check.ExpectedWidthChange -and $check.WindowStateCorrect)
            }
            $record.Checks+=@($check)
        }
        $record.Passed=(@($record.Checks|Where-Object {$_.Passed}).Count -eq 2)
    }catch{$record.Error=$_.Exception.Message}
    finally{if($top -ne [IntPtr]::Zero){[void][BandProbe]::ShowWindow($top,9)}}
    $state.ResizeTests+=@($record)
    Publish 'RESIZE_TEST_RECORDED'
}
function TestNarrowToolbar($window) {
    $record=[ordered]@{Passed=$false;Checks=@()}
    $state.NarrowToolbar=$record
    $top=[IntPtr][long]$window.HWND
    ActivateTestExplorer $top
    $outer=New-Object 'BandProbe+Rect'
    Require ([BandProbe]::GetWindowRect($top,[ref]$outer)) 'Cannot read original window dimensions'
    $width=$outer.Right-$outer.Left
    $height=$outer.Bottom-$outer.Top
    $original=@($state.Snapshots[-1].AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent})
    Require ($original.Count -eq 1) 'Expected one toolbar before narrowing'
    $initialWidth=$original[0].Toolbar.Right-$original[0].Toolbar.Left
    $toolbar=$original[0].Toolbar.Handle
    $root='HKCU:\Software\OpenShell\ClassicExplorer'
    $record.Before=(Get-ItemProperty $root -Name AlternateToolbarPosition).AlternateToolbarPosition
    Require ($record.Before -eq $state.ExpectedPosition) 'Unexpected position before narrowing'
    try {
        $target=[int][Math]::Floor($width*0.70)
        Require ([BandProbe]::SetWindowPos($top,[IntPtr]::Zero,0,0,$target,$height,0x0016)) 'Cannot narrow Explorer window'
        Start-Sleep -Seconds 3
        Snapshot $window 'NARROW WINDOW' $true
        $layout=@($state.ResizeSnapshots[-1].AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent})
        Require ($layout.Count -eq 1 -and $layout[0].Toolbar.Handle -eq $toolbar) 'Toolbar lost or recreated during narrowing'
        $narrowWidth=$layout[0].Toolbar.Right-$layout[0].Toolbar.Left
        Require ($narrowWidth -lt $initialWidth) 'Explorer did not actually become narrower'
        CheckToolbarAlignment $layout[0] 'NARROW WINDOW'
        $record.Checks+=@{Label='NARROW';Width=$narrowWidth;Toolbar=$toolbar;Passed=$true}
    }finally{
        Require ([BandProbe]::SetWindowPos($top,[IntPtr]::Zero,0,0,$width,$height,0x0016)) 'Cannot restore original Explorer dimensions'
        Start-Sleep -Seconds 3
    }
    Snapshot $window 'NARROW RESTORED' $true
    $layout=@($state.ResizeSnapshots[-1].AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent})
    Require ($layout.Count -eq 1 -and $layout[0].Toolbar.Handle -eq $toolbar) 'Toolbar lost after restoring narrow window'
    $restoredWidth=$layout[0].Toolbar.Right-$layout[0].Toolbar.Left
    Require ($restoredWidth -eq $initialWidth) 'Toolbar width not restored'
    CheckToolbarAlignment $layout[0] 'NARROW RESTORED'
    $record.Checks+=@{Label='RESTORED';Width=$restoredWidth;Toolbar=$toolbar;Passed=$true}
    $record.After=(Get-ItemProperty $root -Name AlternateToolbarPosition).AlternateToolbarPosition
    Require ($record.Before -eq $record.After) 'Narrow resize changed saved position'
    $record.Passed=$true
    Publish 'NARROW_TOOLBAR_PASS'
}
# Read the active address from the actual focused UI, not a possibly inactive
# Shell.Windows COM object that shares the same CabinetWClass HWND.
function FocusExplorerAddress($keys,[IntPtr]$top,[string]$operation) {
    $observations=@()
    $rootPID=[uint32]0
    [void][BandProbe]::GetWindowThreadProcessId($top,[ref]$rootPID)
    Require ($rootPID -ne 0) 'Cannot identify Explorer address owner'
    foreach($shortcut in @('^l','%d','^l')){
        Require ([BandProbe]::GetForegroundWindow() -eq $top) ('Explorer lost foreground before '+$operation)
        $keys.SendKeys($shortcut)
        for($i=0;$i -lt 15;$i++){
            Start-Sleep -Milliseconds 200
            Require ([BandProbe]::GetForegroundWindow() -eq $top) ('Explorer lost foreground during '+$operation)
            try{
                $element=[System.Windows.Automation.AutomationElement]::FocusedElement
                if($null -eq $element){continue}
                $current=$element.Current
                $observations+=@{Shortcut=$shortcut;Type=$current.ControlType.ProgrammaticName;Class=$current.ClassName;PID=$current.ProcessId;Handle=$current.NativeWindowHandle;Name=$current.Name}
                if($current.ProcessId -ne $rootPID -or $current.ControlType -ne [System.Windows.Automation.ControlType]::Edit){continue}
                $pattern=$null
                if($element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern,[ref]$pattern)){
                    $state.AddressFocusLast=@{Operation=$operation;Shortcut=$shortcut;Attempts=$observations;Passed=$true}
                    return $pattern
                }
            }catch [System.Windows.Automation.ElementNotAvailableException] {
                $observations+=@{Shortcut=$shortcut;Error='UI Automation element replaced'}
            }
        }
        $keys.SendKeys('{ESC}')
    }
    $state.AddressFocusLast=@{Operation=$operation;Attempts=$observations;Passed=$false}
    Publish 'ADDRESS_FOCUS_FAILED'
    throw ('Active Explorer address edit did not expose a UI Automation value: '+$operation)
}
function ReadActiveTabPath($keys,[IntPtr]$top) {
    try {
        $pattern=FocusExplorerAddress $keys $top 'READ'
        return [string]$pattern.Current.Value
    }finally{
        if([BandProbe]::GetForegroundWindow() -eq $top){$keys.SendKeys('{ESC}')}
    }
}
function SetActiveTabPath($keys,[IntPtr]$top,[string]$path) {
    # Never type a path into Explorer unless its own address edit has focus.
    $pattern=FocusExplorerAddress $keys $top 'NAVIGATE'
    Require (-not $pattern.Current.IsReadOnly) 'Explorer address edit is read-only'
    Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before address input'
    $keys.SendKeys('^a')
    $keys.SendKeys($path)
    $keys.SendKeys('{ENTER}')
    Start-Sleep -Seconds 2
}
function CheckActiveTab($window,$keys,[IntPtr]$top,[string]$label,[string]$expected) {
    for($i=0;$i -lt 10;$i++){
        Start-Sleep -Milliseconds 500
        $actual=ReadActiveTabPath $keys $top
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
            $e.Layouts+=@{Toolbar=$t;View=$l.View;FitsHost=$l.FitsHost;Separate=$l.SeparateFromContent;Hit=$hit.ToInt64();HitParent=[BandProbe]::GetParent($hit).ToInt64()}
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
        if(-not $l.FitsHost -or -not $l.Separate -or $l.Toolbar.Parent -ne $ownedWrappers[0].Handle -or ($l.Toolbar.Right-$l.Toolbar.Left) -ne ($e.Host.Right-$e.Host.Left)){$check.HostLayoutValid=$false}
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
        $check.Wrapper=$l.Toolbar.Parent
        $check.Passed=($actual -eq $expected -and $sample.Hwnd -eq $top.ToInt64())
    }
    return $check
}
function ClickTabUp([IntPtr]$top,$check,[uint32]$command=1) {
    $toolbar=[IntPtr][long]$check.Toolbar
    Require ([BandProbe]::GetAncestor($toolbar,2) -eq $top) 'Tab toolbar belongs to another window'
    Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before tab click'
    Require ([BandProbe]::ToolbarQuery($toolbar,0x418,0) -eq $state.ExpectedButtonCount) 'Unexpected customized toolbar button count'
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
function TestPositionAfterExplorerRestart {
    $record=[ordered]@{Passed=$false;Expected=$state.ExpectedPosition;OldShellPID=0;NewShellPID=0}
    $state.RestartPosition=$record
    $path='HKCU:\Software\OpenShell\ClassicExplorer'
    $saved=(Get-ItemProperty $path -Name AlternateToolbarPosition).AlternateToolbarPosition
    Require ($saved -eq $record.Expected) 'Unexpected position before Explorer restart'
    $record.Before=$saved
    $tray=[BandProbe]::FindWindow('Shell_TrayWnd',$null)
    $oldPid=[uint32]0
    [void][BandProbe]::GetWindowThreadProcessId($tray,[ref]$oldPid)
    Require ($oldPid -ne 0) 'Cannot identify Explorer shell before restart'
    $record.OldShellPID=$oldPid
    $sessionId=(Get-Process -Id $PID).SessionId
    $old=@(Get-Process explorer -ErrorAction SilentlyContinue | Where-Object {$_.SessionId -eq $sessionId})
    Require ($old.Count -gt 0) 'No Explorer process to restart'
    $old | Stop-Process -Force
    foreach($process in $old){Require ($process.WaitForExit(10000)) 'Previous Explorer process survived restart'}
    Start-Process explorer.exe
    $newPid=[uint32]0
    for($i=0;$i -lt 40;$i++){
        $tray=[BandProbe]::FindWindow('Shell_TrayWnd',$null)
        if($tray -ne [IntPtr]::Zero){
            [void][BandProbe]::GetWindowThreadProcessId($tray,[ref]$newPid)
            if($newPid -ne 0 -and $newPid -ne $oldPid){break}
        }
        Start-Sleep -Seconds 2
    }
    Require ($newPid -ne 0 -and $newPid -ne $oldPid) 'New Explorer shell was not verified'
    $record.NewShellPID=$newPid
    $newShell=New-Object -ComObject Shell.Application
    $reopened=WaitFolder $newShell 'C:\Windows'
    Start-Sleep -Seconds 12
    try{[void]$reopened.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$true,$null)}catch{}
    Start-Sleep -Seconds 12
    Snapshot $reopened 'RESTART POSITION' $true
    $sample=$state.ResizeSnapshots[-1]
    Require ($old.Id -notcontains $sample.ExplorerPid) 'Reopened folder belongs to a previous Explorer process'
    $layout=@($sample.AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent})
    Require ($layout.Count -eq 1) 'Expected one alternate toolbar after restart'
    CheckToolbarAlignment $layout[0] 'RESTART POSITION'
    $record.FolderPID=$sample.ExplorerPid
    $record.After=(Get-ItemProperty $path -Name AlternateToolbarPosition).AlternateToolbarPosition
    Require ($record.After -eq $record.Before) 'Restart modified persisted position'
    $record.Passed=$true
    Publish 'RESTART_POSITION_PASS'
}
# Screen ownership, not WS_VISIBLE alone, identifies the active tab.
function CheckNativeTab($window,$keys,[IntPtr]$top,[string]$label,[string]$expected) {
    $record=[ordered]@{Label=$label;Expected=$expected;Passed=$false;HostEvidence=@()}
    try {
        $record.Actual=ReadActiveTabPath $keys $top
        Snapshot $window ('NATIVE TAB '+$label) $false $true
        $sample=$state.TabSnapshots[-1]
        $tabHosts=@($sample.Children|Where-Object {$_.Class -eq 'ShellTabWindowClass' -and $_.Parent -eq $top.ToInt64() -and $_.Visible})
        $activeHosts=@()
        $screenToolbars=@()
        foreach($th in $tabHosts){
            $views=@($sample.Children|Where-Object {$_.Class -eq 'DUIViewWndClassName' -and $_.Parent -eq $th.Handle -and $_.Visible})
            $ev=[ordered]@{Host=$th;Views=$views;ContentHits=@();ToolbarHits=@()}
            if($views.Count -eq 1){
                $v=$views[0]
                foreach($fraction in @(0.25,0.5,0.75)){
                    $x=[int]($v.Left+($v.Right-$v.Left)*$fraction)
                    $y=[int](($v.Top+$v.Bottom)/2)
                    $hit=[BandProbe]::Hit($x,$y)
                    $chain=@()
                    for($cur=$hit;$cur -ne [IntPtr]::Zero -and $chain.Count -lt 24;$cur=[BandProbe]::GetParent($cur)){
                        $chain+=@($cur.ToInt64())
                    }
                    $ev.ContentHits+=@{Hit=$hit.ToInt64();Owned=($chain -contains $th.Handle)}
                }
                if(@($ev.ContentHits|Where-Object {$_.Owned}).Count -eq 3){$activeHosts+=@($th)}
            }
            $owned=@($sample.NativeOwnedToolbars|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top -and $_.NativeAncestors.Handle -contains $th.Handle})
            foreach($t in $owned){
                $rect=[BandProbe]::ButtonRect([IntPtr][long]$t.Handle,0)
                $point=[BandProbe]::ScreenPoint([IntPtr][long]$t.Handle,[int](($rect.Left+$rect.Right)/2),[int](($rect.Top+$rect.Bottom)/2))
                $hit=[BandProbe]::Hit($point.X,$point.Y)
                $ev.ToolbarHits+=@{Toolbar=$t;Hit=$hit.ToInt64()}
                if($hit.ToInt64() -eq $t.Handle){$screenToolbars+=@(@{Toolbar=$t;Host=$th;Views=$views})}
            }
            $record.HostEvidence+=@($ev)
        }
        Require ($record.Actual -eq $expected) 'Unexpected active tab path'
        Require ($activeHosts.Count -eq 1) 'No unique screen-owning content host'
        Require ($screenToolbars.Count -eq 1) 'No unique screen-owning native toolbar'
        $selected=$screenToolbars[0];$t=$selected.Toolbar
        Require ($selected.Host.Handle -eq $activeHosts[0].Handle -and $selected.Views.Count -eq 1) 'Toolbar belongs to inactive tab'
        $v=$selected.Views[0]
        Require ($t.Top -ge $selected.Host.Top -and $t.Bottom -le $v.Top -and $t.Left -ge $selected.Host.Left -and $t.Right -le $selected.Host.Right) 'Active toolbar overlaps content or escapes host'
        if($t.NativeOwnership -eq 2){
            $layout=@($sample.AlternateLayout|Where-Object {$_.Toolbar.Handle -eq $t.Handle -and $_.FitsHost -and $_.SeparateFromContent})
            Require ($layout.Count -eq 1 -and $t.ReservationMode -in @(1,2)) 'Invalid fallback geometry'
        }
        $record.Host=$selected.Host.Handle
        $record.Toolbar=$t.Handle
        $record.Wrapper=$t.Parent
        $record.Ownership=$t.NativeOwnership
        $record.Passed=$true
    }catch{$record.Error=$_.Exception.Message}
    return $record
}
# Observe delayed native band creation without forcing ShowBrowserBar or changing
# selection. Keep the initial failure and every subsequent observation.
function WaitNativeTab($window,$keys,[IntPtr]$top,[string]$label,[string]$expected) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $attempts=@()
    do {
        $check=CheckNativeTab $window $keys $top $label $expected
        $attempts+=@([ordered]@{ElapsedMs=$clock.ElapsedMilliseconds;Observation=$check})
        if($check.Passed){break}
        if($clock.ElapsedMilliseconds -ge 10000){break}
        Start-Sleep -Milliseconds 500
    }while($true)
    if(-not $state.Contains('NativeTabReadiness')){$state.NativeTabReadiness=@()}
    $state.NativeTabReadiness+=@([ordered]@{Label=$label;Expected=$expected;Attempts=$attempts;Passed=$check.Passed})
    Publish 'NATIVE_TAB_READINESS_RECORDED'
    return $check
}
function TestNativeVisibleResize($window) {
    $record=[ordered]@{Passed=$false;Checks=@();Clicks=@();FallbackChecks=0}
    $state.Extended=$record
    $top=[IntPtr][long]$window.HWND
    try {
        Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
        $keys=New-Object -ComObject WScript.Shell
        ActivateTestExplorer $top
        SetActiveTabPath $keys $top 'C:\Windows'
        [void]$window.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$false,$null)
        Start-Sleep -Seconds 3
        [void][BandProbe]::ShowWindow($top,3)
        Start-Sleep -Seconds 3
        [void]$window.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$true,$null)
        Start-Sleep -Seconds 5
        # Leave the toolbar shown throughout subsequent resize transitions.
        foreach($mode in @('MAXIMIZED','RESTORED','MAXIMIZED','RESTORED')){
            $cmd=if($mode -eq 'MAXIMIZED'){3}else{9}
            [void][BandProbe]::ShowWindow($top,$cmd)
            Start-Sleep -Seconds 5
            $check=CheckNativeTab $window $keys $top ('VISIBLE_RESIZE_'+$mode) 'C:\Windows'
            $check.Mode=$mode
            $check.Zoomed=[BandProbe]::IsZoomed($top)
            $record.Checks+=@($check)
            Require ($check.Passed -and $check.Zoomed -eq ($mode -eq 'MAXIMIZED')) ('Visible resize failed: '+$mode)
            if($check.Ownership -eq 2){$record.FallbackChecks++}
            # Compare the live content bottom edge with the earlier hidden
            # baseline at this same window state; do not infer it from toolbar height.
            $sample=$state.TabSnapshots[-1]
            $view=@($sample.Children|Where-Object {$_.Class -eq 'DUIViewWndClassName' -and $_.Parent -eq $check.Host -and $_.Visible})
            $baseline=@($state.ReservedRowCycles|Where-Object {$_.Mode -eq $mode})[0]
            Require ($view.Count -eq 1 -and $view[0].Bottom -eq $baseline.Baseline.Bottom -and $view[0].Left -eq $baseline.Baseline.Left -and $view[0].Right -eq $baseline.Baseline.Right) 'Visible resize changed content edge'
            $status=@($sample.Children|Where-Object {$_.Class -eq 'msctls_statusbar32' -and $_.Parent -eq $check.Host -and $_.Visible})
            Require ($status.Count -eq $baseline.BaselineStatus.Count) 'Visible resize changed status bar count'
            if($status.Count -eq 1){$st=$status[0];$old=$baseline.BaselineStatus[0];Require ($st.Top -eq $old.Top -and $st.Bottom -eq $old.Bottom -and $st.Left -eq $old.Left -and $st.Right -eq $old.Right) 'Visible resize changed status bar geometry'}
            Publish 'VISIBLE_RESIZE_RECORDED'
        }
        $record.Clicks+=@(ClickTabUp $top $record.Checks[-1])
        Start-Sleep -Seconds 3
        $after=CheckNativeTab $window $keys $top 'VISIBLE_RESIZE_UP' 'C:\'
        $record.After=$after
        Require $after.Passed 'Up after visible resize failed'
        # Native recovery is a valid result; report fallback coverage separately.
        $record.FallbackCovered=($record.FallbackChecks -gt 0)
        $record.NativeRecovered=($record.FallbackChecks -eq 0)
        $record.Passed=$true
    }catch{$record.Error=$_.Exception.Message;$record.FailureLine=$_.InvocationInfo.ScriptLineNumber}
    Publish 'EXTENDED_RESIZE_RECORDED'
}
function SelectNativeTab($window,$keys,[IntPtr]$top,[int]$index,[string]$expected,[long]$expectedHost) {
    ActivateTestExplorer $top
    $keys.SendKeys('{ESC}')
    Start-Sleep -Milliseconds 500
    $condition=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::TabItem)
    $record=[ordered]@{Index=$index;Count=0;Names=@();Passed=$false;Discovery=@();Method='UIA';Expected=$expected;ExpectedHost=$expectedHost}
    try {
        # The XAML accessibility tree can be rebuilt after address navigation.
        # Reacquire elements on each observation, preserving the exact-two check.
        for($attempt=0;$attempt -lt 20;$attempt++){
            Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground during tab discovery'
            try{
                $root=[System.Windows.Automation.AutomationElement]::FromHandle($top)
                $tabs=@($root.FindAll([System.Windows.Automation.TreeScope]::Descendants,$condition)|Where-Object {-not $_.Current.IsOffscreen -and $_.Current.IsEnabled}|Sort-Object {$_.Current.BoundingRectangle.Left})
                $record.Count=$tabs.Count
                $record.Names=@($tabs|ForEach-Object {$_.Current.Name})
                $record.Discovery+=@(@{Attempt=$attempt+1;Count=$record.Count;Names=$record.Names})
                if($tabs.Count -eq 2){break}
            }catch [System.Windows.Automation.ElementNotAvailableException] {
                $tabs=@()
                $record.Discovery+=@(@{Attempt=$attempt+1;Error='UI Automation element replaced'})
            }
            Start-Sleep -Milliseconds 500
        }
        if($tabs.Count -ne 2){
            # Explorer may not expose both TabItems through UIA at high DPI.
            # Exercise the documented keyboard tab-switch operation instead.
            # No direct navigation or toolbar activation is permitted here.
            $record.Method='KEYBOARD'
            Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before tab switch'
            $shortcut=if($index -eq 0){'^+{TAB}'}else{'^{TAB}'}
            $record.Shortcut=$shortcut
            $keys.SendKeys($shortcut)
            Start-Sleep -Seconds 2
            $observed=WaitNativeTab $window $keys $top ('KEYBOARD_SELECTION_'+$index) $expected
            $record.ObservedPath=$observed.Actual
            $record.ObservedHost=$observed.Host
            $record.Passed=($observed.Passed -and $observed.Host -eq $expectedHost -and [BandProbe]::GetForegroundWindow() -eq $top)
            Require $record.Passed 'Keyboard selection did not restore the expected tab and screen-owning toolbar'
            return
        }
        $item=$tabs[$index]
        $selection=$null
        Require ($item.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern,[ref]$selection)) 'Tab selection pattern missing'
        $record.Before=$selection.Current.IsSelected
        $selection.Select()
        for($i=0;$i -lt 20;$i++){
            Start-Sleep -Milliseconds 250
            if($selection.Current.IsSelected){break}
        }
        $record.Passed=$selection.Current.IsSelected
        Require ($record.Passed -and [BandProbe]::GetForegroundWindow() -eq $top) 'Explorer did not select the requested tab'
    }finally{
        if(-not $state.Contains('TabSelections')){$state.TabSelections=@()}
        $state.TabSelections+=@($record)
        Publish 'TAB_SELECTION_RECORDED'
    }
}
function TestNativeTabs($window) {
    $record=[ordered]@{Passed=$false;Checks=@();Clicks=@();ClosedHandles=@()}
    $state.Extended=$record
    try {
        Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
        $keys=New-Object -ComObject WScript.Shell
        $top=[IntPtr][long]$window.HWND
        ActivateTestExplorer $top
        # A restored Explorer can expose a clipped XAML tab strip at 200%.
        # Test the maximized high-DPI layout independently of the restored
        # resize cases; record the actual viewport and verify maximization.
        $before=New-Object 'BandProbe+Rect'
        [void][BandProbe]::GetWindowRect($top,[ref]$before)
        $record.TabViewport=@{DPI=$state.SessionDPI;Before=@($before.Left,$before.Top,$before.Right,$before.Bottom);Screen=@([BandProbe]::GetSystemMetrics(0),[BandProbe]::GetSystemMetrics(1));Maximized=$false}
        if($state.SessionDPI -eq 192){
            [void][BandProbe]::ShowWindow($top,3)
            Start-Sleep -Seconds 3
            ActivateTestExplorer $top
            Require ([BandProbe]::IsZoomed($top)) 'High-DPI tab viewport did not maximize'
        }
        $after=New-Object 'BandProbe+Rect'
        [void][BandProbe]::GetWindowRect($top,[ref]$after)
        $record.TabViewport.After=@($after.Left,$after.Top,$after.Right,$after.Bottom)
        $record.TabViewport.Maximized=[BandProbe]::IsZoomed($top)
        Publish 'TAB_VIEWPORT_RECORDED'
        SetActiveTabPath $keys $top 'C:\Windows\System32'
        $a=CheckNativeTab $window $keys $top 'FIRST' 'C:\Windows\System32'
        $record.Checks+=@($a)
        Require $a.Passed 'First tab layout or path invalid'
        $keys.SendKeys('^t')
        Start-Sleep -Seconds 3
        SetActiveTabPath $keys $top 'C:\Users\Public'
        $b=WaitNativeTab $window $keys $top 'SECOND' 'C:\Users\Public'
        $record.Checks+=@($b)
        Require ($b.Passed -and $b.Host -ne $a.Host) 'New tab did not expose a distinct toolbar'
        SelectNativeTab $window $keys $top 0 'C:\Windows\System32' $a.Host
        Start-Sleep -Seconds 3
        $a2=CheckNativeTab $window $keys $top 'FIRST_AGAIN' 'C:\Windows\System32'
        $record.Checks+=@($a2)
        Require ($a2.Passed -and $a2.Host -eq $a.Host) 'First tab did not recover its toolbar'
        $record.Clicks+=@(ClickTabUp $top $a2)
        Start-Sleep -Seconds 3
        $a3=CheckNativeTab $window $keys $top 'FIRST_UP' 'C:\Windows'
        $record.Checks+=@($a3)
        Require ($a3.Passed -and $a3.Host -eq $a.Host) 'First tab Up failed'
        SelectNativeTab $window $keys $top 1 'C:\Users\Public' $b.Host
        Start-Sleep -Seconds 3
        $b2=CheckNativeTab $window $keys $top 'SECOND_AGAIN' 'C:\Users\Public'
        $record.Checks+=@($b2)
        Require ($b2.Passed -and $b2.Host -eq $b.Host) 'Second tab changed after first tab click'
        $record.Clicks+=@(ClickTabUp $top $b2)
        Start-Sleep -Seconds 3
        $b3=CheckNativeTab $window $keys $top 'SECOND_UP' 'C:\Users'
        $record.Checks+=@($b3)
        Require ($b3.Passed -and $b3.Host -eq $b.Host) 'Second tab Up failed'
        $record.Clicks+=@(ClickTabUp $top $b3 2)
        Start-Sleep -Seconds 3
        $b4=CheckNativeTab $window $keys $top 'SECOND_BACK' 'C:\Users\Public'
        $record.Checks+=@($b4)
        Require ($b4.Passed -and $b4.Host -eq $b.Host) 'Second tab Back failed'
        $record.Clicks+=@(ClickTabUp $top $b4 3)
        Start-Sleep -Seconds 3
        $b5=CheckNativeTab $window $keys $top 'SECOND_FORWARD' 'C:\Users'
        $record.Checks+=@($b5)
        Require ($b5.Passed -and $b5.Host -eq $b.Host) 'Second tab Forward failed'
        $keys.SendKeys('^w')
        Start-Sleep -Seconds 3
        $a4=CheckNativeTab $window $keys $top 'CLOSE_SECOND' 'C:\Windows'
        $record.Checks+=@($a4)
        Require ($a4.Passed -and $a4.Host -eq $a.Host) 'First tab did not survive second tab close'
        foreach($handle in @($b5.Host,$b5.Toolbar,$b5.Wrapper)){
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
    Publish 'EXTENDED_TABS_RECORDED'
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
    $state.DpiResumeMarkerPresent=Test-Path 'C:\OEM\issue2365-dpi-restart.txt'
    $state.ScriptSession=(Get-Process -Id $PID).SessionId
    Publish 'WAIT_DESKTOP'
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
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hwnd);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr GetProp(IntPtr hwnd,string name);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd,uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd,int command);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint processId);
    [StructLayout(LayoutKind.Sequential)] public struct Point {public int X,Y;}
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
    public static IntPtr Hit(int x,int y) {return WindowFromPoint(new Point {X=x,Y=y});}
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern uint GetDpiForSystem();
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr hwnd);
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
    [StructLayout(LayoutKind.Sequential)] public struct GuiThreadInfo {
        public uint Size, Flags;
        public IntPtr Active, Focus, Capture, MenuOwner, MoveSize, Caret;
        public Rect CaretRect;
    }
    [DllImport("user32.dll",SetLastError=true)] static extern bool GetGUIThreadInfo(uint threadId,ref GuiThreadInfo info);
    public static GuiThreadInfo ReadGUI(IntPtr hwnd) {
        uint pid;
        uint thread=GetWindowThreadProcessId(hwnd,out pid);
        GuiThreadInfo info=new GuiThreadInfo();
        info.Size=(uint)Marshal.SizeOf(typeof(GuiThreadInfo));
        if(thread==0 || !GetGUIThreadInfo(thread,ref info))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        return info;
    }
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr hwnd,int id);
    [DllImport("user32.dll")] public static extern uint GetSysColor(int index);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hwnd,IntPtr dc);
    [DllImport("gdi32.dll")] static extern uint GetPixel(IntPtr dc,int x,int y);
    public static uint ScreenPixel(int x,int y) {
        IntPtr dc=GetDC(IntPtr.Zero);
        if(dc==IntPtr.Zero) throw new InvalidOperationException("Screen DC unavailable");
        try {
            uint pixel=GetPixel(dc,x,y);
            if(pixel==0xFFFFFFFFu) throw new InvalidOperationException("Screen pixel unavailable");
            return pixel;
        } finally { ReleaseDC(IntPtr.Zero,dc); }
    }
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags,uint dx,uint dy,uint data,UIntPtr extra);
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SendMessageTimeout(IntPtr hwnd,uint msg,UIntPtr wp,IntPtr lp,uint flags,uint timeout,out UIntPtr result);
    public static long ReadRebarCount(IntPtr hwnd) {
        UIntPtr result;
        if(SendMessageTimeout(hwnd,0x40C,UIntPtr.Zero,IntPtr.Zero,2,2000,out result)==IntPtr.Zero) return -1;
        return (long)result.ToUInt64();
    }
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr OpenProcess(uint access,bool inherit,uint pid);
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr VirtualAllocEx(IntPtr process,IntPtr address,UIntPtr size,uint allocation,uint protect);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool VirtualFreeEx(IntPtr process,IntPtr address,UIntPtr size,uint freeType);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool ReadProcessMemory(IntPtr process,IntPtr address,out Rect buffer,UIntPtr size,out UIntPtr read);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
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
    $expectedOS=(Get-Content ($source+'os.txt') -TotalCount 1).Trim()
    if($expectedOS -eq '25H2'){
        Require ($state.OS.Build -eq 26200 -and $state.OS.UBR -in @(6584,8037) -and $state.OS.DisplayVersion -eq '25H2') 'Unexpected Windows 25H2 servicing revision'
    }else{
        Require ($expectedOS -eq '26H2' -and $state.OS.Build -eq 26300 -and $state.OS.UBR -eq 9457 -and $state.OS.DisplayVersion -eq '26H2') 'Unexpected Windows 26H2 servicing revision'
    }
    $state.ExpectedDPI=[int](Get-Content ($source+'dpi.txt') -TotalCount 1).Trim()
    Require ($state.ExpectedDPI -in @(96,120,144,192)) 'Unsupported DPI fixture'
    $state.SessionDPI=[BandProbe]::GetDpiForSystem()
    $dpiMarker='C:\OEM\issue2365-dpi-restart.txt'
    if($state.SessionDPI -ne $state.ExpectedDPI){
        Require (-not (Test-Path $dpiMarker)) ('DPI fixture did not take effect after restart: '+$state.SessionDPI)
        $desktop='HKCU:\Control Panel\Desktop'
        New-ItemProperty -Path $desktop -Name Win8DpiScaling -PropertyType DWord -Value 1 -Force|Out-Null
        New-ItemProperty -Path $desktop -Name LogPixels -PropertyType DWord -Value $state.ExpectedDPI -Force|Out-Null
        # Apply the requested scale in a fresh interactive logon, before installing
        # the candidate or collecting any measurements. A marker prevents loops.
        # Resume in the same interactive account using a logon trigger rather than
        # RunOnce, which can be consumed before the test process starts.
        $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
        $principal=New-Object Security.Principal.WindowsPrincipal($identity)
        $level=if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){'Highest'}else{'Limited'}
        $taskName='OpenShellDpiRegression'
        $action=New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') -Argument '-NoProfile -STA -WindowStyle Minimized -ExecutionPolicy Bypass -File C:\OEM\issue2365-guest.ps1'
        $trigger=New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
        $taskPrincipal=New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType Interactive -RunLevel $level
        $taskSettings=New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $taskPrincipal -Settings $taskSettings -Force|Out-Null
        $registered=Get-ScheduledTask -TaskName $taskName
        $state.DpiResumeTask=@{Name=$registered.TaskName;User=$registered.Principal.UserId;LogonType=[string]$registered.Principal.LogonType;RunLevel=[string]$registered.Principal.RunLevel;State=[string]$registered.State}
        $state.ExpectedDPI | Set-Content $dpiMarker -Encoding ASCII
        # Reboot can return QEMU to the installation DVD instead of the
        # installed system. A fresh interactive sign-in is sufficient for DPI.
        # Only use logoff when the disposable guest already has auto-logon.
        $winlogon='HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
        $auto=Get-ItemProperty $winlogon -ErrorAction Stop
        if([string]$auto.AutoAdminLogon -eq '1' -and [string]$auto.DefaultUserName -eq $env:USERNAME){
            $priorProperty=$auto.PSObject.Properties['ForceAutoLogon']
            $prior=if($null -ne $priorProperty){$priorProperty.Value}else{$null}
            @{Present=($null -ne $priorProperty);Value=$prior} | ConvertTo-Json -Compress | Set-Content C:\OEM\issue2365-logon-restore.json -Encoding UTF8
            New-ItemProperty -Path $winlogon -Name ForceAutoLogon -Value '1' -PropertyType String -Force|Out-Null
            Require ((Get-ItemProperty -Path $winlogon -Name ForceAutoLogon).ForceAutoLogon -eq '1') 'Guest logon setting was not applied'
            Publish 'SIGNING_OUT_FOR_DPI'
            & shutdown.exe /l
        }else{
            Publish 'RESTARTING_FOR_DPI'
            Restart-Computer -Force
        }
        exit
    }
    if(Test-Path $dpiMarker){
        $restore='C:\OEM\issue2365-logon-restore.json'
        if(Test-Path $restore){
            $saved=Get-Content $restore -Raw|ConvertFrom-Json
            $winlogon='HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
            if($saved.Present){New-ItemProperty -Path $winlogon -Name ForceAutoLogon -Value ([string]$saved.Value) -PropertyType String -Force|Out-Null}
            else{Remove-ItemProperty $winlogon -Name ForceAutoLogon -ErrorAction SilentlyContinue}
            Remove-Item $restore
        }
        $resumeTask=Get-ScheduledTask -TaskName 'OpenShellDpiRegression' -ErrorAction SilentlyContinue
        Require ($null -ne $resumeTask) 'DPI resume task missing after restart'
        $resumeInfo=Get-ScheduledTaskInfo -TaskName 'OpenShellDpiRegression'
        $state.DpiResumeTask=@{Name=$resumeTask.TaskName;State=[string]$resumeTask.State;LastRunTime=$resumeInfo.LastRunTime.ToString('o');LastTaskResult=$resumeInfo.LastTaskResult}
        Unregister-ScheduledTask -TaskName 'OpenShellDpiRegression' -Confirm:$false
    }
    Publish 'SESSION_DPI_VERIFIED'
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
    # Registry New-Item -Force can replace an existing key and its children.
    # Create the parent first, and never recreate existing component keys.
    $componentRoot='HKCU:\Software\OpenShell\ClassicExplorer'
    if(-not (Test-Path -LiteralPath $componentRoot)){New-Item -Path $componentRoot -Force|Out-Null}
    $settings=Join-Path $componentRoot 'Settings'
    if(-not (Test-Path -LiteralPath $settings)){New-Item -Path $settings|Out-Null}
    Require ((Test-Path -LiteralPath $componentRoot) -and (Test-Path -LiteralPath $settings)) 'Component settings key unavailable'
    # ShowedToolbar is stored at the component root, not its Settings child.
    Remove-ItemProperty $componentRoot -Name ShowedToolbar -ErrorAction SilentlyContinue
    Remove-ItemProperty $settings -Name ShowedToolbar -ErrorAction SilentlyContinue
    Require ($null -eq (Get-ItemProperty $componentRoot -Name ShowedToolbar -ErrorAction SilentlyContinue)) 'Auto activation marker was not cleared'
    $testItems=[string[]]@('Items=UpItem,BackItem,ForwardItem','UpItem.Command=up','UpItem.Tip=$Toolbar.GoUp','UpItem.Icon=,2','UpItem.IconDisabled=,3','BackItem.Command=back','BackItem.Icon=,2','BackItem.IconDisabled=,3','ForwardItem.Command=forward','ForwardItem.Icon=,2','ForwardItem.IconDisabled=,3')
    $state.Variant=(Get-Content ($source+'variant.txt') -TotalCount 1).Trim()
    $state.NoInitialToolbar=([int](Get-Content ($source+'noinitial.txt') -TotalCount 1).Trim() -eq 1)
    New-ItemProperty -Path $settings -Name NoInitialToolbar -PropertyType DWord -Value ([int]$state.NoInitialToolbar) -Force|Out-Null
    $state.ToolbarProfile=(Get-Content ($source+'profile.txt') -TotalCount 1).Trim()
    $state.ExpectedButtonCount=3
    $testItems=@($testItems)
    if($state.ToolbarProfile -in @('labels','mixed')){
        $testItems+=@('UpItem.Label=Up','BackItem.Label=Back','ForwardItem.Label=Forward')
    }
    if($state.ToolbarProfile -in @('separator','mixed')){
        $testItems[0]+=',SEPARATOR,SettingsItem'
        $testItems+=@('SettingsItem.Command=settings','SettingsItem.Icon=,1')
        $state.ExpectedButtonCount+=2
    }
    if($state.ToolbarProfile -in @('dropdown','mixed')){
        $testItems[0]+=',FolderOptionsItem'
        $testItems+=@('FolderOptionsItem.Command=folderoptions','FolderOptionsItem.Icon=imageres.dll,166','FolderOptionsItem.Items=ShowExtensionsItem,HiddenFilesItem','ShowExtensionsItem.Command=show_extensions','ShowExtensionsItem.Label=Show extensions','ShowExtensionsItem.Icon=none','HiddenFilesItem.Command=hidden_files','HiddenFilesItem.Label=Hidden files','HiddenFilesItem.Icon=none')
        $state.ExpectedButtonCount++
    }
    Require ($state.ToolbarProfile -in @('separator','labels','dropdown','mixed')) 'Unknown custom toolbar profile'
    $testItems=[string[]]$testItems
    New-ItemProperty -Path $settings -Name SameSizeButtons -PropertyType DWord -Value 0 -Force|Out-Null
    New-ItemProperty -Path $settings -Name ToolbarItems -PropertyType MultiString -Value $testItems -Force|Out-Null
    $state.TestToolbarItems=@($testItems)
    $state.RightAlign=([int](Get-Content ($source+'alignment.txt') -TotalCount 1).Trim() -eq 1)
    $state.AlignmentTests=@()
    $state.DragTests=@()
    $state.DividerTests=@()
    $state.Movable=([int](Get-Content ($source+'movable.txt') -TotalCount 1).Trim() -eq 1)
    $state.Dark=([int](Get-Content ($source+'dark.txt') -TotalCount 1).Trim() -eq 1)
    $state.ExpectedPosition=if($state.RightAlign){1000}else{0}
    $personalize='HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    New-Item -Path $personalize -Force|Out-Null
    New-ItemProperty -Path $personalize -Name AppsUseLightTheme -PropertyType DWord -Value ([int](-not $state.Dark)) -Force|Out-Null
    New-ItemProperty -Path $personalize -Name SystemUsesLightTheme -PropertyType DWord -Value ([int](-not $state.Dark)) -Force|Out-Null
    New-ItemProperty -Path $settings -Name MovableAlternateToolbar -PropertyType DWord -Value ([int]$state.Movable) -Force|Out-Null
    Remove-ItemProperty -Path 'HKCU:\Software\OpenShell\ClassicExplorer' -Name AlternateToolbarPosition -ErrorAction SilentlyContinue
    New-ItemProperty -Path $settings -Name RightAlignAlternateToolbar -PropertyType DWord -Value ([int]$state.RightAlign) -Force|Out-Null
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
    $state.CallbackEvidence=@()
    foreach($folder in @('C:\Windows','C:\Users')){
        $window=WaitFolder $shell $folder
        Start-Sleep -Seconds 12
        $top=[IntPtr][long]$window.HWND
        [void][BandProbe]::ShowWindow($top,9)
        Start-Sleep -Seconds 2
        Require (-not [BandProbe]::IsZoomed($top)) 'Cannot restore Explorer before baseline snapshot'
        # Isolate foreground ownership as a variable before invoking the shell API.
        # Do not toggle NoInitialToolbar or substitute a synthetic toolbar.
        ActivateTestExplorer $top
        Snapshot $window ($folder+': before explicit ShowBrowserBar')
        Publish 'BEFORE_EXPLICIT_ACTIVATION'
        $beforeCallbacks=@(ReadTrace)
        $foreground=[BandProbe]::GetForegroundWindow()
        Require ($foreground -eq $top) 'Explorer lost foreground before explicit ShowBrowserBar'
        $call=[ordered]@{Folder=$folder;Succeeded=$false;HResultSource='Automation exception only; native BHO HRESULT in trace';ExplorerRoot=$top.ToInt64();ForegroundBefore=$foreground.ToInt64()}
        try{
            $result=$window.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$true,$null)
            $call.Succeeded=$true
        }catch{
            $call.Error=$_.Exception.Message
            $call.HResult=('{0:X8}' -f $_.Exception.HResult)
        }
        $call.ForegroundAfter=[BandProbe]::GetForegroundWindow().ToInt64()
        $state.Calls+=@($call)
        Publish 'EXPLICIT_ACTIVATION_RETURNED'
        Start-Sleep -Seconds 12
        Snapshot $window ($folder+': after explicit ShowBrowserBar')
        Publish 'AFTER_EXPLICIT_ACTIVATION'
        $afterCallbacks=@(ReadTrace)
        $delta=@()
        if($afterCallbacks.Count -gt $beforeCallbacks.Count){$delta=@($afterCallbacks[$beforeCallbacks.Count..($afterCallbacks.Count-1)])}
        $state.CallbackEvidence+=@{Folder=$folder;BeforeCount=$beforeCallbacks.Count;AfterCount=$afterCallbacks.Count;NewCallbacks=$delta}
        Publish 'CALLBACK_EVIDENCE_RECORDED'
        $sample=$state.Snapshots[-1]
        $visible=@($sample.ConfirmedToolbars|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top})
        $independent=@($sample.AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent})
        if(-not $state.Contains('LayoutObservations')){$state.LayoutObservations=@()}
        $nativeVisible=@($sample.NativeOwnedToolbars|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top})
        $fallbacks=@($nativeVisible|Where-Object {$_.NativeOwnership -eq 2})
        $validFallbacks=@($sample.AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent -and $fallbacks.Handle -contains $_.Toolbar.Handle})
        $state.LayoutObservations+=@{Folder=$folder;VisibleCount=$visible.Count;IndependentCount=$independent.Count;NativeVisibleCount=$nativeVisible.Count;FallbackCount=$fallbacks.Count;ValidFallbackCount=$validFallbacks.Count;BorrowedCount=@($fallbacks|Where-Object {$_.ReservationMode -eq 1}).Count;NativeOwnedToolbars=$sample.NativeOwnedToolbars;BandWindows=$sample.BandWindows;Modules=$sample.ClassicExplorerModules}
        Publish 'LAYOUT_OBSERVATION_RECORDED'
        # Preserve the original four observations. Capture a separate, bounded
        # series only when the initial independent toolbar is absent.
        if($independent.Count -ne 1 -and $nativeVisible.Count -ne 1){
            if(-not $state.Contains('DelayedLayoutObservations')){$state.DelayedLayoutObservations=@()}
            foreach($delay in @(5,10,15)){
                Start-Sleep -Seconds $delay
                Snapshot $window ($folder+': delayed visibility diagnostic')
                $delayed=$state.Snapshots[-1]
                $state.Snapshots=@($state.Snapshots[0..($state.Snapshots.Count-2)])
                $state.DelayedLayoutObservations+=@{Folder=$folder;WaitSeconds=$delay;Snapshot=$delayed}
                Publish 'DELAYED_LAYOUT_OBSERVATION_RECORDED'
            }
        }
        TestUpButton $window $folder
    }
    # This focused comparison records the raw activation calls, the first
    # window's automatic state and physical navigation. Do not repair a
    # missing band by changing NoInitialToolbar during the test.
    $state.Trace=@(ReadTrace)
    $state.ExtendedMode='activation'
    Publish 'LAYOUT_OBSERVATION_COMPLETE' $true
    return
    # Explicitly exercise the public native toolbar show/hide lifecycle in one
    # fresh folder. Keep the four baseline observations separate.
    $state.NativeToggleObservations=@()
    $toggleWindow=WaitFolder $shell 'C:\Windows'
    foreach($show in @($false,$true,$false,$true)){
        $result=[ordered]@{Show=$show;Succeeded=$false}
        try{
            [void]$toggleWindow.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$show,$null)
            $result.Succeeded=$true
        }catch{
            $result.Error=$_.Exception.Message
            $result.HResult=('{0:X8}' -f $_.Exception.HResult)
        }
        Start-Sleep -Seconds 5
        Snapshot $toggleWindow ('NATIVE TOGGLE '+$show)
        $sample=$state.Snapshots[-1]
        $state.Snapshots=@($state.Snapshots[0..($state.Snapshots.Count-2)])
        $result.Snapshot=$sample
        $result.VisibleCount=@($sample.ConfirmedToolbars|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top}).Count
        $result.NativeVisibleCount=@($sample.NativeOwnedToolbars|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top}).Count
        $result.WrapperCount=@($sample.BandWindows).Count
        $state.NativeToggleObservations+=@($result)
        Publish 'NATIVE_TOGGLE_OBSERVED'
    }
    if($state.OS.Build -eq 26200){
    # Keep one test window throughout the resize / show / hide sequence.
    # Record the content geometry with the toolbar hidden at each window size.
    $state.ReservedRowCycles=@()
    $top=[IntPtr][long]$toggleWindow.HWND
    ActivateTestExplorer $top
    foreach($mode in @('RESTORED','MAXIMIZED','RESTORED')){
        $command=if($mode -eq 'MAXIMIZED'){3}else{9}
        [void]$toggleWindow.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$false,$null)
        Start-Sleep -Seconds 3
        [void][BandProbe]::ShowWindow($top,$command)
        Start-Sleep -Seconds 3
        Snapshot $toggleWindow ('CYCLE BASELINE '+$mode) $true
        $baseline=$state.ResizeSnapshots[-1]
        $tabHost=@($baseline.Children|Where-Object {$_.Class -eq 'ShellTabWindowClass' -and $_.Visible})
        $record=[ordered]@{Mode=$mode;Zoomed=[BandProbe]::IsZoomed($top);Passed=$false;Borrowed=$false}
        try{
            Require ($tabHost.Count -eq 1) 'Expected one active tab host'
            $view=@($baseline.Children|Where-Object {$_.Class -eq 'DUIViewWndClassName' -and $_.Parent -eq $tabHost[0].Handle -and $_.Visible})
            Require ($view.Count -eq 1) 'Expected one direct content view'
            $record.Baseline=$view[0]
            $baselineStatus=@($baseline.Children|Where-Object {$_.Class -eq 'msctls_statusbar32' -and $_.Parent -eq $tabHost[0].Handle -and $_.Visible})
            Require ($baselineStatus.Count -le 1) 'Ambiguous status bar'
            $record.BaselineStatus=$baselineStatus
            Require (@($baseline.NativeOwnedToolbars|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top}).Count -eq 0) 'Toolbar visible before explicit show'
            [void]$toggleWindow.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$true,$null)
            Start-Sleep -Seconds 5
            Snapshot $toggleWindow ('CYCLE SHOW '+$mode) $true
            $shown=$state.ResizeSnapshots[-1]
            $owned=@($shown.NativeOwnedToolbars|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top})
            $record.Owned=$owned
            $record.AllOwned=$shown.NativeOwnedToolbars
            $record.HostGeometry=@($shown.Children|Where-Object {$_.Class -in @('ShellTabWindowClass','DUIViewWndClassName','WorkerW','ReBarWindow32')})
            Require ($owned.Count -eq 1) 'Expected exactly one visible owned toolbar'
            $record.Borrowed=($owned[0].NativeOwnership -eq 2 -and $owned[0].ReservationMode -eq 1)
            $record.SelfReserved=($owned[0].NativeOwnership -eq 2 -and $owned[0].ReservationMode -eq 2)
            $shownView=@($shown.Children|Where-Object {$_.Handle -eq $view[0].Handle -and $_.Visible})
            Require ($shownView.Count -eq 1) 'Content view changed during show'
            $record.ShownView=$shownView[0]
            $record.ShownStatus=@($shown.Children|Where-Object {$_.Class -eq 'msctls_statusbar32' -and $_.Parent -eq $tabHost[0].Handle -and $_.Visible})
            Require ($shownView[0].Top -ge $owned[0].Bottom) 'Toolbar overlaps content'
            Require ($shownView[0].Bottom -eq $view[0].Bottom) 'Content bottom edge changed'
            Require ($record.ShownStatus.Count -eq $baselineStatus.Count) 'Status bar visibility changed'
            if($baselineStatus.Count -eq 1){
                $st=$record.ShownStatus[0];$old=$baselineStatus[0]
                Require ($st.Handle -eq $old.Handle -and $st.Top -eq $old.Top -and $st.Bottom -eq $old.Bottom -and $st.Left -eq $old.Left -and $st.Right -eq $old.Right) 'Status bar rectangle changed'
            }
            if($owned[0].NativeOwnership -eq 2){
                $layout=@($shown.AlternateLayout|Where-Object {$_.Toolbar.Handle -eq $owned[0].Handle -and $_.FitsHost -and $_.SeparateFromContent})
                Require ($layout.Count -eq 1) 'Fallback geometry invalid'
                Require ($owned[0].ReservationMode -in @(1,2)) 'Reservation ownership missing'
                if($record.Borrowed -or $record.SelfReserved){
                    $delta=$shownView[0].Top-$view[0].Top
                    $record.RowHeight=$owned[0].Bottom-$owned[0].Top
                    Require ($delta -ge $record.RowHeight -and $delta -le $record.RowHeight+8) 'Fallback row displaced content more than one toolbar height'
                }
            }
            $record.ShowPassed=$true
        }catch{$record.ShowError=$_.Exception.Message}
        # Always collect the hide result, including after a failed show.
        try{
            [void]$toggleWindow.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$false,$null)
            Start-Sleep -Seconds 5
            Snapshot $toggleWindow ('CYCLE HIDE '+$mode) $true
            $hidden=$state.ResizeSnapshots[-1]
            $record.HiddenOwned=@($hidden.NativeOwnedToolbars|Where-Object {$_.Visible -and $_.Right -gt $_.Left -and $_.Bottom -gt $_.Top})
            Require ($record.HiddenOwned.Count -eq 0) 'Owned toolbar survived hide'
            $hiddenView=@($hidden.Children|Where-Object {$_.Handle -eq $view[0].Handle -and $_.Visible})
            Require ($hiddenView.Count -eq 1) 'Content view changed during hide'
            $record.HiddenView=$hiddenView[0]
            Require ($hiddenView[0].Top -eq $view[0].Top -and $hiddenView[0].Bottom -eq $view[0].Bottom -and $hiddenView[0].Left -eq $view[0].Left -and $hiddenView[0].Right -eq $view[0].Right) 'Content rectangle not restored'
            $record.HiddenStatus=@($hidden.Children|Where-Object {$_.Class -eq 'msctls_statusbar32' -and $_.Parent -eq $tabHost[0].Handle -and $_.Visible})
            Require ($record.HiddenStatus.Count -eq $baselineStatus.Count) 'Status bar visibility not restored'
            if($baselineStatus.Count -eq 1){
                $st=$record.HiddenStatus[0];$old=$baselineStatus[0]
                Require ($st.Handle -eq $old.Handle -and $st.Top -eq $old.Top -and $st.Bottom -eq $old.Bottom -and $st.Left -eq $old.Left -and $st.Right -eq $old.Right) 'Status bar rectangle not restored'
            }
            $record.HidePassed=$true
        }catch{$record.HideError=$_.Exception.Message}
        $record.Passed=($record.ShowPassed -eq $true -and $record.HidePassed -eq $true)
        $state.ReservedRowCycles+=@($record)
        Publish 'RESERVED_ROW_CYCLE_RECORDED'
    }
    [void]$toggleWindow.ShowBrowserBar('{553891B7-A0D5-4526-BE18-D3CE461D6310}',$true,$null)
    Start-Sleep -Seconds 5
    Snapshot $toggleWindow 'AFTER RESERVED ROW CYCLES'
    TestUpButton $toggleWindow 'C:\Windows'
    $state.PostCycleNavigation=$state.NavigationTests[-1]
    $state.NavigationTests=@($state.NavigationTests[0..($state.NavigationTests.Count-2)])
    $state.Snapshots=@($state.Snapshots[0..($state.Snapshots.Count-2)])
    }
    $state.ExtendedMode=(Get-Content 'C:\OEM\extended-mode.txt' -ErrorAction SilentlyContinue)
    if(-not $state.ExtendedMode){
        foreach($root in $roots){
            if(Test-Path ($root+'extended-mode.txt')){$state.ExtendedMode=(Get-Content ($root+'extended-mode.txt') -Raw).Trim();break}
        }
    }
    Require ($state.ExtendedMode -in @('resize','tabs')) 'Missing extended test mode'
    if($state.OS.Build -eq 26300){
        # The independent 26H2 band has different ownership semantics from
        # the 25H2 native deskband. Exercise its existing layout-specific tests.
        if($state.ExtendedMode -eq 'resize'){
            $w=WaitFolder $shell 'C:\Windows'
            $top=[IntPtr][long]$w.HWND
            [void][BandProbe]::ShowWindow($top,9)
            Start-Sleep -Seconds 3
            Snapshot $w '26H2 RESIZE BASELINE'
            TestResize $w 'C:\Windows'
            $state.Snapshots=@($state.Snapshots[0..($state.Snapshots.Count-2)])
        }else{
            TestTabs $toggleWindow
        }
    }elseif($state.ExtendedMode -eq 'resize'){TestNativeVisibleResize $toggleWindow}else{TestNativeTabs $toggleWindow}
    $state.Trace=@(ReadTrace)
    Publish 'LAYOUT_OBSERVATION_COMPLETE' $true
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
