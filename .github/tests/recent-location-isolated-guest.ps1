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
    $epModules=@()
    try{$epModules=@((Get-Process -Id $procId).Modules | Where-Object {$_.FileName -eq (Join-Path $env:WINDIR 'dxgi.dll') -or $_.FileName -like ((Join-Path $env:ProgramFiles 'ExplorerPatcher')+'\*')}|ForEach-Object {$_.ModuleName})}catch{}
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
    $snapshot=@{AlternateLayout=$layout;Label=$label;Location=[string]$window.LocationURL;Hwnd=$h.ToInt64();ExplorerPid=$procId;ClassicExplorerModules=$moduleNames;ExplorerPatcherModules=$epModules;ModuleError=$moduleError;BandWindows=@($list|Where-Object {$_.Class -eq 'OpenShell.CBandWindow'});ConfirmedToolbars=$toolbars;Children=$list}
    if($tab){$state.TabSnapshots+=@($snapshot)}elseif($resize){$state.ResizeSnapshots+=@($snapshot)}else{$state.Snapshots+=@($snapshot)}
}
# Explorer can open a folder without granting the caller foreground ownership.
# Transfer foreground ownership without clicking an unrelated window.
function ActivateTestExplorer([IntPtr]$top) {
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
        $record.Passed=([BandProbe]::GetForegroundWindow() -eq $top)
        Require $record.Passed 'Selected Explorer window did not acquire foreground ownership'
    }finally{
        $record.After=[BandProbe]::GetForegroundWindow().ToInt64()
        $state.ActivationTests+=@($record)
    }
}
# Use a generated JPEG and the actual Explorer Details pane. A successful
# property write through a separate API would not establish UI compatibility.
function TestLegacyDetailsPane($window,$shell) {
    $record=[ordered]@{Passed=$false;Stage='SETUP';Elements=@();After=$null}
    try {
        Add-Type -AssemblyName System.Drawing
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        $dir='C:\OEM\Issue2365Metadata'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $file=Join-Path $dir 'metadata-probe.jpg'
        $bitmap=New-Object Drawing.Bitmap 64,64
        try{$bitmap.Save($file,[Drawing.Imaging.ImageFormat]::Jpeg)}finally{$bitmap.Dispose()}
        $top=[IntPtr][long]$window.HWND
        $window.Navigate($dir)
        for($i=0;$i -lt 40;$i++){
            Start-Sleep -Milliseconds 250
            if([string]$window.Document.Folder.Self.Path -eq $dir){break}
        }
        Require ([string]$window.Document.Folder.Self.Path -eq $dir) 'Metadata folder navigation failed'
        Require ([IntPtr][long]$window.HWND -eq $top) 'Legacy window changed'
        [void][BandProbe]::ShowWindow($top,3)
        ActivateTestExplorer $top
        $item=$window.Document.Folder.ParseName('metadata-probe.jpg')
        Require ($null -ne $item) 'Fixture absent in Explorer'
        $record.BeforeHash=(Get-FileHash $file -Algorithm SHA256).Hash
        $record.Before=[string]$item.ExtendedProperty('System.Title')
        Require ([string]::IsNullOrEmpty($record.Before)) 'Fixture title not blank'
        $window.Document.SelectItem($item,29)
        $keys=New-Object -ComObject WScript.Shell
        $record.Stage='OPEN_DETAILS'
        Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer not foreground'
        $keys.SendKeys('%+p')
        Start-Sleep -Seconds 3
        $root=[Windows.Automation.AutomationElement]::FromHandle($top)
        $condition=[Windows.Automation.Condition]::TrueCondition
        $scope=[Windows.Automation.TreeScope]::Descendants
        $elements=$root.FindAll($scope,$condition)
        $candidates=@()
        foreach($element in $elements){
            try{
                $c=$element.Current
                if($c.IsOffscreen){continue}
                $record.Elements+=@{Name=$c.Name;Type=$c.ControlType.ProgrammaticName;Class=$c.ClassName;Id=$c.AutomationId}
                if($c.Name -eq 'Title' -and $c.AutomationId -eq 'PreviewMetadataControlEditable' -and $c.ClassName -eq 'MetadataDisplayElement' -and $c.ControlType -eq [Windows.Automation.ControlType]::Edit -and $c.IsEnabled -and -not $c.BoundingRectangle.IsEmpty){
                    $candidates+=@($element)
                }
            }catch{}
        }
        $record.Stage='LOCATE_TITLE'
        Require ($candidates.Count -eq 1) 'Expected exactly one editable Title field in the Details pane'
        $record.TitleField=@{Name=$candidates[0].Current.Name;Id=$candidates[0].Current.AutomationId;Class=$candidates[0].Current.ClassName}
        $target=$candidates[0]
        $record.Stage='ACTIVATE_TITLE'
        # DirectUI exposes the display element as Edit but creates the real
        # input box only when clicked. The screenshot confirms that this
        # occurs even if the UIA focused element remains the outer pane.
        $rect=$target.Current.BoundingRectangle
        $x=[int]($rect.X+$rect.Width/2)
        $y=[int]($rect.Y+$rect.Height/2)
        $record.TitlePoint=@{X=$x;Y=$y}
        Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground'
        Require ([BandProbe]::GetAncestor([BandProbe]::Hit($x,$y),2) -eq $top) 'Title point belongs to another window'
        [void][BandProbe]::SetCursorPos($x,$y)
        [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
        [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
        Start-Sleep -Milliseconds 700
        # The previous capture shows the title editor and Save/Cancel on
        # screen even though DirectUI omits Save from the accessibility tree.
        # Do not require Save before entering the value.
        $record.Stage='EDIT_TITLE'
        $value='OpenShell Metadata Regression'
        $record.Expected=$value
        Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before input'
        $keys.SendKeys($value)
        Start-Sleep -Milliseconds 700
        $record.Stage='LOCATE_SAVE'
        $saveButtons=@()
        $record.SaveCandidates=@()
        # Windows exposes the actual Save control as a CCPushButton Pane,
        # not as ControlType.Button. Match its observed automation identity.
        for($attempt=0;$attempt -lt 15;$attempt++){
            $freshRoot=[Windows.Automation.AutomationElement]::FromHandle($top)
            $saveButtons=@()
            foreach($element in $freshRoot.FindAll($scope,$condition)){
                try{
                    $c=$element.Current
                    if($c.AutomationId -ne 'PreviewSaveMetadata' -or $c.ClassName -ne 'CCPushButton' -or $c.Name -ne 'Save'){continue}
                    $record.SaveCandidates+=@{Name=$c.Name;Type=$c.ControlType.ProgrammaticName;Class=$c.ClassName;Id=$c.AutomationId;Enabled=$c.IsEnabled;Offscreen=$c.IsOffscreen;Rect=$c.BoundingRectangle.ToString()}
                    if($c.IsEnabled -and -not $c.IsOffscreen -and -not $c.BoundingRectangle.IsEmpty){$saveButtons+=@($element)}
                }catch{}
            }
            if($saveButtons.Count -gt 0){break}
            Start-Sleep -Milliseconds 200
        }
        Require ($saveButtons.Count -eq 1) 'Expected exactly one enabled metadata Save control'
        $save=$saveButtons[0].Current.BoundingRectangle
        $sx=[int]($save.X+$save.Width/2)
        $sy=[int]($save.Y+$save.Height/2)
        $record.SaveMethod='UIA'
        $record.SavePoint=@{X=$sx;Y=$sy}
        $record.Stage='CLICK_SAVE'
        Require ([BandProbe]::GetForegroundWindow() -eq $top) 'Explorer lost foreground before save'
        Require ([BandProbe]::GetAncestor([BandProbe]::Hit($sx,$sy),2) -eq $top) 'Save point belongs to another window'
        [void][BandProbe]::SetCursorPos($sx,$sy)
        [BandProbe]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
        [BandProbe]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
        $record.Stage='VERIFY_DISK_PROPERTY'
        for($i=0;$i -lt 20;$i++){
            Start-Sleep -Milliseconds 500
            $fresh=$shell.NameSpace($dir).ParseName('metadata-probe.jpg')
            $record.After=[string]$fresh.ExtendedProperty('System.Title')
            if($record.After -eq $value){break}
        }
        Require ($record.After -eq $value) 'Edited Title was not persisted'
        $record.AfterHash=(Get-FileHash $file -Algorithm SHA256).Hash
        Require ($record.AfterHash -ne $record.BeforeHash) 'File bytes did not change'
        $copy=Join-Path 'C:\OEM' ('metadata-readback-'+[Guid]::NewGuid().ToString('N')+'.jpg')
        Copy-Item $file $copy
        $record.CopyTitle=[string]$shell.NameSpace('C:\OEM').ParseName([IO.Path]::GetFileName($copy)).ExtendedProperty('System.Title')
        Require ($record.CopyTitle -eq $value) 'Fresh file copy did not contain persisted title'
        Snapshot $window 'legacy: metadata edited' $true
        $layout=@($state.ResizeSnapshots[-1].AlternateLayout|Where-Object {$_.FitsHost -and $_.SeparateFromContent -and $_.Toolbar.Visible})
        Require ($layout.Count -eq 1) 'Toolbar layout lost during metadata editing'
        $record.Passed=$true
        $record.Stage='COMPLETE'
    }catch{$record.Error=$_.Exception.Message}
    finally {
        try {
            $r=New-Object 'BandProbe+Rect'
            if([BandProbe]::GetWindowRect([IntPtr][long]$window.HWND,[ref]$r)){
                $img=New-Object Drawing.Bitmap ($r.Right-$r.Left),($r.Bottom-$r.Top)
                $g=[Drawing.Graphics]::FromImage($img)
                try{
                    $g.CopyFromScreen($r.Left,$r.Top,0,0,$img.Size)
                    foreach($share in $roots){try{$img.Save(($share+'metadata-pane.png'),[Drawing.Imaging.ImageFormat]::Png);break}catch{}}
                }finally{$g.Dispose();$img.Dispose()}
            }
        }catch{}
    }
    $state.MetadataTest=$record
    Publish 'METADATA_TEST_RECORDED'
}
function TestRecentDocumentLocation {
    $record=[ordered]@{Passed=$false;Cases=@()}
    $link=$null
    try {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class RecentLocationProbe {
    [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
    static extern IntPtr ILCreateFromPath(string path);
    [DllImport("shell32.dll")]
    static extern void ILFree(IntPtr pidl);
    [DllImport("shell32.dll")]
    static extern int SHOpenFolderAndSelectItems(IntPtr pidl, uint count, IntPtr children, uint flags);
    [DllImport("shell32.dll",CharSet=CharSet.Unicode)]
    public static extern void SHAddToRecentDocs(uint flags,[MarshalAs(UnmanagedType.LPWStr)] string path);
    [DllImport("shell32.dll")]
    static extern int SHGetNameFromIDList(IntPtr pidl,uint sigdn,out IntPtr text);
    public static string DisplayName(string path) {
        IntPtr pidl=ILCreateFromPath(path);
        if(pidl==IntPtr.Zero) throw new InvalidOperationException("Failed to parse link");
        IntPtr name=IntPtr.Zero;
        try {
            int hr=SHGetNameFromIDList(pidl,0,out name);
            if(hr!=0) Marshal.ThrowExceptionForHR(hr);
            return Marshal.PtrToStringUni(name);
        } finally { if(name!=IntPtr.Zero) Marshal.FreeCoTaskMem(name); ILFree(pidl); }
    }
    public static int Open(string path) {
        IntPtr pidl=ILCreateFromPath(path);
        if(pidl==IntPtr.Zero) throw new InvalidOperationException("Failed to parse test path");
        try { return SHOpenFolderAndSelectItems(pidl,0,IntPtr.Zero,0); }
        finally { ILFree(pidl); }
    }
}
'@
        $id=[Guid]::NewGuid().ToString('N')
        $dir=Join-Path 'C:\OEM' ('RecentLocation-'+$id)
        New-Item -ItemType Directory -Path $dir -Force|Out-Null
        $file=Join-Path $dir ('document-probe-'+$id+'.txt')
        Set-Content -LiteralPath $file -Value 'Recent document location regression fixture' -Encoding UTF8
        $recent=[Environment]::GetFolderPath('Recent')
        Require (Test-Path -LiteralPath $recent -PathType Container) 'Recent folder missing'
        $wsh=New-Object -ComObject WScript.Shell
        $link=$null
        [RecentLocationProbe]::SHAddToRecentDocs(3,$file)
        for($i=0;$i -lt 40 -and -not $link;$i++){
            Start-Sleep -Milliseconds 250
            foreach($candidate in Get-ChildItem -LiteralPath $recent -Filter '*.lnk' -Force){
                try{if($wsh.CreateShortcut($candidate.FullName).TargetPath -eq $file){$link=$candidate.FullName;break}}catch{}
            }
        }
        Require ([bool]$link) 'Native shell did not register the API probe document'
        Require ($wsh.CreateShortcut($link).TargetPath -eq $file) 'Recent link target mismatch'
        $record.Fixture=@{Recent=$recent;Link=$link;Target=$file}
        $shell=New-Object -ComObject Shell.Application
        foreach($kind in @('SHORTCUT_PIDL','TARGET_PIDL')){
            $inputPath=if($kind -eq 'SHORTCUT_PIDL'){$link}else{$file}
            $expectDir=if($kind -eq 'SHORTCUT_PIDL'){$recent}else{$dir}
            $expectFile=if($kind -eq 'SHORTCUT_PIDL'){$link}else{$file}
            $existing=@($shell.Windows()|ForEach-Object {[long]$_.HWND})
            $selected=$null
            $observed=@()
            $attempts=@()
            for($i=0;$i -lt 120;$i++){
                if($i % 40 -eq 0){
                    $result=[RecentLocationProbe]::Open($inputPath)
                    $attempts+=@{Poll=$i;HResult=$result}
                    Require ($result -eq 0) ('Shell selection API failed: '+$result)
                }
                Start-Sleep -Milliseconds 250
                $observed=@()
                foreach($window in $shell.Windows()){
                    try{
                        $path=[string]$window.Document.Folder.Self.Path
                        $items=@($window.Document.SelectedItems()|ForEach-Object {[string]$_.Path})
                        $observed+=@{Hwnd=[long]$window.HWND;Folder=$path;Selected=$items}
                        if($path -eq $expectDir -and $items -contains $expectFile){$selected=$window;break}
                    }catch{}
                }
                if($null -ne $selected){break}
            }
            $record.Cases+=@{Input=$kind;ExpectedFolder=$expectDir;ExpectedSelected=$expectFile;Observed=$observed;Attempts=$attempts;Passed=($null -ne $selected)}
            if($null -ne $selected -and [long]$selected.HWND -notin $existing){$selected.Quit()}
            Publish 'RECENT_LOCATION_CASE_RECORDED'
        }
        # Register a real recent document using the same shell mechanism as
        # applications, rather than fabricating the shortcut for the menu.
        $id=[Guid]::NewGuid().ToString('N').Substring(0,8)
        $dir=Join-Path ([Environment]::GetFolderPath('MyDocuments')) ('RecentUI-'+$id)
        New-Item -ItemType Directory -Path $dir -Force|Out-Null
        $name='OSRecent-'+$id
        $file=Join-Path $dir ($name+'.txt')
        Set-Content -LiteralPath $file -Value 'Independent UI selection fixture'
        Remove-Item -LiteralPath $link -Force
        $link=$null
        [RecentLocationProbe]::SHAddToRecentDocs(3,$file)
        for($i=0;$i -lt 40 -and -not $link;$i++){
            Start-Sleep -Milliseconds 250
            foreach($candidate in Get-ChildItem -LiteralPath $recent -Filter '*.lnk' -Force){
                try{if($wsh.CreateShortcut($candidate.FullName).TargetPath -eq $file){$link=$candidate.FullName;break}}catch{}
            }
        }
        Require ([bool]$link) 'SHAddToRecentDocs did not create a shortcut for the test document'
        $display=[RecentLocationProbe]::DisplayName($link)
        $record.UIFixture=@{Link=$link;Target=$file;ShellDisplayName=$display;LinkAttributes=[string](Get-Item -LiteralPath $link -Force).Attributes;FileAttributes=[string](Get-Item -LiteralPath $file).Attributes;Source='SHAddToRecentDocs'}
        $state.RecentLocationTest=$record
        Publish 'NATIVE_RECENT_FIXTURE_CREATED'
        Require ([IO.Path]::GetExtension($display) -ne '.lnk') 'Shell displays .lnk extension; Open-Shell filters this entry'
        foreach($w in $shell.Windows()){
            try{Require ([string]$w.Document.Folder.Self.Path -ne $dir) 'UI fixture folder already open'}catch{if($_.Exception.Message -eq 'UI fixture folder already open'){throw}}
        }
        $settings='HKCU:\Software\OpenShell\StartMenu\Settings'
        New-Item -Path $settings -Force|Out-Null
        foreach($setting in @{MenuStyle=0;Documents=2;MaxRecentDocuments=15;EnableExplorer=1;LogCategories=5;MainMenuAnimation=0;SubMenuAnimation=0}.GetEnumerator()){
            New-ItemProperty -Path $settings -Name $setting.Key -Value $setting.Value -PropertyType DWord -Force|Out-Null
        }
        $exe=Join-Path $env:ProgramFiles 'Open-Shell\StartMenu.exe'
        Require (Test-Path $exe) 'Start menu executable missing'
        Start-Process $exe -ArgumentList '-reloadsettings'
        Start-Sleep -Seconds 3
        Start-Process $exe -ArgumentList '-open'
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        $root=[System.Windows.Automation.AutomationElement]::RootElement
        $children=[System.Windows.Automation.TreeScope]::Children
        $descendants=[System.Windows.Automation.TreeScope]::Descendants
        $any=[System.Windows.Automation.Condition]::TrueCondition
        # The settings dialog uses IDOK (Src/Lib/Settings.cpp), while
        # CMenuContainer exposes virtual children through IAccessible.
        Add-Type -AssemblyName Accessibility
        Add-Type -ReferencedAssemblies @('Accessibility.dll','System.dll') -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Accessibility;
public static class RecentMenuNative {
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr hwnd,int id);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback,IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr hwnd,EnumProc callback,IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumThreadWindows(uint tid,EnumProc callback,IntPtr data);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll")] static extern IntPtr GetTopWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr hwnd,uint cmd);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd,out Rect r);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromPoint(Point point,[MarshalAs(UnmanagedType.Interface)] out IAccessible acc,[MarshalAs(UnmanagedType.Struct)] out object child);
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left,Top,Right,Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct Point { public int X,Y; public Point(int x,int y){X=x;Y=y;} }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint tid,ref GuiThreadInfo info);
    [StructLayout(LayoutKind.Sequential)] struct GuiThreadInfo {
        public uint Size,Flags;
        public IntPtr Active,Focus,Capture,MenuOwner,MoveSize,Caret;
        public Rect CaretRect;
    }
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SendMessageTimeout(IntPtr hwnd,uint msg,UIntPtr wp,IntPtr lp,uint flags,uint timeout,out UIntPtr result);
    [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetMenuString(IntPtr menu,uint index,System.Text.StringBuilder text,int max,uint flags);
    [DllImport("user32.dll")] static extern bool GetMenuItemRect(IntPtr hwnd,IntPtr menu,uint index,out Rect rect);
    public static string[] LastScan;
    public static string[] LastPopupScan;
    public static long[] Submenus(long main) {
        uint pid;
        uint thread=GetWindowThreadProcessId(new IntPtr(main),out pid);
        var result=new List<long>();
        foreach(IntPtr h in Windows("OpenShell.CMenuContainer")){
            uint p;
            if(h.ToInt64()!=main && GetWindowThreadProcessId(h,out p)==thread && p==pid)
                result.Add(h.ToInt64());
        }
        return result.ToArray();
    }
    public static long Focus(long hwnd) {
        uint pid;uint tid=GetWindowThreadProcessId(new IntPtr(hwnd),out pid);
        GuiThreadInfo info=new GuiThreadInfo();
        info.Size=(uint)Marshal.SizeOf(typeof(GuiThreadInfo));
        return GetGUIThreadInfo(tid,ref info)?info.Focus.ToInt64():0;
    }
    public static Item PopupCommand(string[] names) {
        var report=new List<string>();
        Item match=null;
        foreach(IntPtr hwnd in Windows("#32768")) {
            UIntPtr result;
            if(SendMessageTimeout(hwnd,0x01E1,UIntPtr.Zero,IntPtr.Zero,2,1000,out result)==IntPtr.Zero) continue;
            IntPtr menu=new IntPtr(unchecked((long)result.ToUInt64()));
            if(menu==IntPtr.Zero) continue;
            int count=GetMenuItemCount(menu);
            for(int i=0;i<count;i++){
                var text=new System.Text.StringBuilder(512);
                GetMenuString(menu,(uint)i,text,text.Capacity,0x400);
                string label=text.ToString().Replace("&","").Split('\t')[0].Trim();
                report.Add(String.Format("hwnd={0} item={1} label={2}",hwnd,i,label));
                foreach(string name in names){
                    if(!String.Equals(name,label,StringComparison.OrdinalIgnoreCase)) continue;
                    Rect rect;
                    if(!GetMenuItemRect(hwnd,menu,(uint)i,out rect) || rect.Right<=rect.Left || rect.Bottom<=rect.Top) continue;
                    if(match!=null){LastPopupScan=report.ToArray();return null;}
                    match=new Item{Hwnd=hwnd.ToInt64(),Name=label,Child=-1,X=rect.Left,Y=rect.Top,Width=rect.Right-rect.Left,Height=rect.Bottom-rect.Top};
                }
            }
        }
        LastPopupScan=report.ToArray();
        return match;
    }
    static List<IntPtr> Windows(string cls) {
        var all=new HashSet<IntPtr>();
        EnumProc add=delegate(IntPtr h,IntPtr d){all.Add(h);return true;};
        EnumWindows(add,IntPtr.Zero);
        var zseen=new HashSet<IntPtr>();
        for(IntPtr h=GetTopWindow(IntPtr.Zero);h!=IntPtr.Zero&&zseen.Add(h);h=GetWindow(h,2)) all.Add(h);
        foreach(IntPtr h in new List<IntPtr>(all)){
            EnumChildWindows(h,add,IntPtr.Zero);
        }
        var threads=new HashSet<uint>();
        foreach(IntPtr h in new List<IntPtr>(all)){
            var n=new System.Text.StringBuilder(256);GetClassName(h,n,n.Capacity);
            if(n.ToString()!=cls) continue;
            uint pid;uint tid=GetWindowThreadProcessId(h,out pid);
            if(tid!=0 && threads.Add(tid)) EnumThreadWindows(tid,add,IntPtr.Zero);
        }
        var result=new List<IntPtr>();
        foreach(IntPtr h in all){
            var n=new System.Text.StringBuilder(256);GetClassName(h,n,n.Capacity);
            if(n.ToString()==cls && IsWindowVisible(h)) result.Add(h);
        }
        return result;
    }
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd,System.Text.StringBuilder name,int n);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr hwnd,uint id,ref Guid iid,[MarshalAs(UnmanagedType.Interface)] out IAccessible acc);
    delegate bool EnumProc(IntPtr hwnd,IntPtr data);
    public class Item {
        public long Hwnd; public string Name; public int Child,X,Y,Width,Height;
    }
    public static bool Act(Item item,bool context) {
        IntPtr hwnd=new IntPtr(item.Hwnd);
        if(!IsWindowVisible(hwnd)) return false;
        IAccessible acc=null;
        try {
            Guid iid=new Guid("618736E0-3C3D-11CF-810C-00AA00389B71");
            if(AccessibleObjectFromWindow(hwnd,0xFFFFFFFC,ref iid,out acc)!=0 || acc==null) return false;
            if(acc.get_accName(item.Child)!=item.Name) return false;
            if((Convert.ToInt32(acc.get_accState(item.Child))&0x18000)!=0) return false;
            if(context) {
                // Select the real menu child; WM_CONTEXTMENU with -1 is the
                // documented keyboard context-menu route in CMenuContainer.
                acc.accSelect(1,item.Child);
                if(!IsWindowVisible(hwnd)) return false;
                return PostMessage(hwnd,0x007B,hwnd,new IntPtr(-1));
            }
            acc.accDoDefaultAction(item.Child);
            return true;
        } catch { return false; }
        finally { if(acc!=null && Marshal.IsComObject(acc)) Marshal.ReleaseComObject(acc); }
    }
    public static Item[] Items(string cls) {
        var items=new List<Item>();
        var report=new List<string>();
        // Collect handles first. Do not make cross-process COM calls from
        // inside the enumeration callback.
        foreach(IntPtr hwnd in Windows(cls)) {
            IAccessible acc=null;
            Rect bounds;GetWindowRect(hwnd,out bounds);
            try {
                Guid iid=new Guid("618736E0-3C3D-11CF-810C-00AA00389B71");
                int hr=AccessibleObjectFromWindow(hwnd,0xFFFFFFFC,ref iid,out acc);
                report.Add(String.Format("hwnd={0} rect={1},{2},{3},{4} hr={5:X8}",hwnd,bounds.Left,bounds.Top,bounds.Right,bounds.Bottom,hr));
                if(hr!=0 || acc==null) continue;
                int count=acc.accChildCount;
                report.Add("children="+count);
                for(int k=1;k<=count;k++) {
                    try {
                        string label=acc.get_accName(k);
                        int state=Convert.ToInt32(acc.get_accState(k));
                        int x,y,w,h; acc.accLocation(out x,out y,out w,out h,k);
                        report.Add(String.Format("child={0} label={1} state={2:X8} rect={3},{4},{5},{6}",k,label,state,x,y,w,h));
                        if(!String.IsNullOrEmpty(label)&&(state&0x18000)==0&&w>0&&h>0)
                            items.Add(new Item{Hwnd=hwnd.ToInt64(),Name=label,Child=k,X=x,Y=y,Width=w,Height=h});
                    } catch(Exception e) {report.Add("child error: "+e.Message);}
                }
            } catch(Exception e) {report.Add("window error: "+e.Message);}
            finally { if(acc!=null && Marshal.IsComObject(acc)) Marshal.ReleaseComObject(acc); }
        }
        LastScan=report.ToArray();
        return items.ToArray();
    }
    public static Item FindAtPoint(string cls,string[] names) {
        foreach(IntPtr hwnd in Windows(cls)){
            Rect r;if(!GetWindowRect(hwnd,out r)) continue;
            int x=r.Left+Math.Max(1,(r.Right-r.Left)/2);
            for(int y=r.Top+4;y<r.Bottom-2;y+=8){
                var p=new Point(x,y);
                if(WindowFromPoint(p)!=hwnd) continue;
                IAccessible acc=null;
                try {
                    object child;
                    if(AccessibleObjectFromPoint(p,out acc,out child)!=0||acc==null) continue;
                    string label=acc.get_accName(child);
                    if(String.IsNullOrEmpty(label)) continue;
                    foreach(string name in names) {
                        if(!String.Equals(label.Replace("&",""),name,StringComparison.OrdinalIgnoreCase)) continue;
                        int ax,ay,w,h;acc.accLocation(out ax,out ay,out w,out h,child);
                        if(w<=0||h<=0) continue;
                        return new Item{Hwnd=hwnd.ToInt64(),Name=label,Child=-1,X=ax,Y=ay,Width=w,Height=h};
                    }
                } catch {} finally {if(acc!=null&&Marshal.IsComObject(acc))Marshal.ReleaseComObject(acc);}
            }
        }
        return null;
    }
}
'@
        $record.UIStage='FIRST_RUN_SETTINGS'
        $record.SetupDialogHandled=$false
        for($attempt=0;$attempt -lt 40;$attempt++){
            Start-Sleep -Milliseconds 250
            $settingsWindows=@($root.FindAll($children,$any)|Where-Object {$_.Current.Name -like 'Settings for Open-Shell Menu*' -and -not $_.Current.IsOffscreen})
            if($settingsWindows.Count -eq 1){
                $dialog=$settingsWindows[0]
                $dialogHwnd=[IntPtr][long]$dialog.Current.NativeWindowHandle
                $ok=[RecentMenuNative]::GetDlgItem($dialogHwnd,1)
                $record.SetupDialog=@{Hwnd=$dialogHwnd.ToInt64();OK=$ok.ToInt64();Visible=[RecentMenuNative]::IsWindowVisible($ok);Enabled=[RecentMenuNative]::IsWindowEnabled($ok)}
                Require ($ok -ne [IntPtr]::Zero -and $record.SetupDialog.Enabled) 'Settings IDOK control absent or disabled'
                Require ([RecentMenuNative]::PostMessage($dialogHwnd,0x111,[IntPtr]1,$ok)) 'Could not submit settings IDOK'
                for($j=0;$j -lt 40;$j++){
                    Start-Sleep -Milliseconds 250
                    $remaining=@($root.FindAll($children,$any)|Where-Object {$_.Current.Name -like 'Settings for Open-Shell Menu*' -and -not $_.Current.IsOffscreen})
                    if($remaining.Count -eq 0){break}
                }
                Require ($remaining.Count -eq 0) 'First-run settings dialog did not close'
                $record.SetupDialogHandled=$true
                New-ItemProperty -Path $settings -Name LogCategories -PropertyType DWord -Value 5 -Force|Out-Null
                Start-Process $exe -ArgumentList '-reloadsettings'
                Start-Sleep -Seconds 2
                Start-Process $exe -ArgumentList '-open'
                break
            }
            if(@($root.FindAll($children,$any)|Where-Object {$_.Current.ClassName -eq 'OpenShell.CMenuContainer' -and -not $_.Current.IsOffscreen}).Count -gt 0){break}
        }
        $record.TopWindows=@($root.FindAll($children,$any)|ForEach-Object {try{@{Name=$_.Current.Name;Class=$_.Current.ClassName;Offscreen=$_.Current.IsOffscreen;ProcessId=$_.Current.ProcessId}}catch{}})
        $record.SettingsAfterDialog=@{Documents=(Get-ItemProperty $settings -ErrorAction SilentlyContinue).Documents;MaxRecentDocuments=(Get-ItemProperty $settings -ErrorAction SilentlyContinue).MaxRecentDocuments;MenuStyle=(Get-ItemProperty $settings -ErrorAction SilentlyContinue).MenuStyle}
        $state.RecentLocationTest=$record
        Publish 'START_MENU_INITIALIZED'
        function FindMenuItem([string[]]$names,[string]$className) {
            $seen=@()
            for($i=0;$i -lt 30;$i++){
                Start-Sleep -Milliseconds 250
                foreach($native in [RecentMenuNative]::Items($className)){
                    $seen+=@($native.Name)
                    if($native.Name.Replace('&','') -in $names -and [RecentMenuNative]::IsWindowVisible([IntPtr]$native.Hwnd)){return $native}
                }
                $record.LastNativeScan=@([RecentMenuNative]::LastScan)
                if($i -eq 1 -or $i -eq 10){
                    $pointItem=[RecentMenuNative]::FindAtPoint($className,$names)
                    if($null -ne $pointItem){return $pointItem}
                }
                foreach($window in $root.FindAll($children,$any)){
                    try{
                        if($window.Current.ClassName -ne $className){continue}
                        foreach($el in $window.FindAll($descendants,$any)){
                            try{if(-not $el.Current.IsOffscreen){$seen+=@($el.Current.Name);if($el.Current.Name.Replace('&','') -in $names -and -not $el.Current.BoundingRectangle.IsEmpty){return $el}}}catch{}
                        }
                    }catch{}
                }
            }
            $record.VisibleMenuItems=@($seen|Sort-Object -Unique)
            throw ('Menu item not found: '+($names -join ', ')+' in '+$className)
        }
        function MenuMouse($element,[int]$down,[int]$up){
            if($element -is [RecentMenuNative+Item]){
                $x=[int]($element.X+$element.Width/2);$y=[int]($element.Y+$element.Height/2)
                $hit=[BandProbe]::Hit($x,$y)
                $hitClass=[Text.StringBuilder]::new(256)
                [void][BandProbe]::GetClassName($hit,$hitClass,256)
                $record.LastMouseHit=@{Expected=$element.Hwnd;Actual=$hit.ToInt64();Class=$hitClass.ToString();X=$x;Y=$y;Visible=[RecentMenuNative]::IsWindowVisible([IntPtr]$element.Hwnd)}
                Require ($hit -eq [IntPtr]$element.Hwnd -or [BandProbe]::GetAncestor($hit,2) -eq [IntPtr]$element.Hwnd) 'Native menu item is occluded'
            }else{
                $r=$element.Current.BoundingRectangle
                $x=[int]($r.X+$r.Width/2);$y=[int]($r.Y+$r.Height/2)
            }
            Require ([BandProbe]::SetCursorPos($x,$y)) 'Cannot move pointer to menu item'
            if($down){
                [BandProbe]::mouse_event($down,0,0,0,[UIntPtr]::Zero)
                [BandProbe]::mouse_event($up,0,0,0,[UIntPtr]::Zero)
            }
        }
        $record.UIStage='DOCUMENTS_MENU'
        # The classic one-column default puts fixed destinations first
        # (ITEMS_FIRST), then recent documents. Use a single actual document
        # fixture so End selects the uniquely identified last document.
        $recentDocuments=@()
        foreach($candidate in Get-ChildItem -LiteralPath $recent -Filter '*.lnk' -Force){
            try{
                $target=$wsh.CreateShortcut($candidate.FullName).TargetPath
                if($target -and (Test-Path -LiteralPath $target -PathType Leaf)){
                    $recentDocuments+=@{Link=$candidate.FullName;Target=$target;Display=[RecentLocationProbe]::DisplayName($candidate.FullName)}
                }
            }catch{}
        }
        $record.RecentDocumentCandidates=$recentDocuments
        Require ($recentDocuments.Count -eq 1 -and $recentDocuments[0].Link -eq $link -and $recentDocuments[0].Target -eq $file) 'Expected exactly one registered recent document'
        $main=0L
        $sub=0L
        $record.MenuAttempts=@()
        for($attempt=0;$attempt -lt 4 -and $sub -eq 0;$attempt++){
            try{
                if(@([RecentMenuNative]::Items('OpenShell.CMenuContainer')).Count -eq 0){
                    Start-Process $exe -ArgumentList '-open'
                }
                $documents=FindMenuItem 'Documents' 'OpenShell.CMenuContainer'
                Require ($documents -is [RecentMenuNative+Item] -and $documents.Child -gt 0) 'Expected native Documents menu child'
                $main=$documents.Hwnd
                $opened=[RecentMenuNative]::Act($documents,$false)
                Require $opened 'Documents accessibility action did not execute'
                for($p=0;$p -lt 25;$p++){
                    Start-Sleep -Milliseconds 100
                    $subs=@([RecentMenuNative]::Submenus($main))
                    if($subs.Count -eq 1){$sub=$subs[0];break}
                }
                $record.MenuAttempts+=@{Attempt=$attempt;Main=$main;Submenu=$sub;Opened=$opened}
            }catch{
                $record.MenuAttempts+=@{Attempt=$attempt;Error=$_.Exception.Message}
                Start-Sleep -Seconds 1
            }
        }
        Require ($sub -ne 0) 'Expected exactly one live Documents submenu'
        $record.UIStage='RECENT_ITEM'
        $record.RecentSubmenu=@{Hwnd=$sub;Focus=[RecentMenuNative]::Focus($sub);Foreground=[BandProbe]::GetForegroundWindow().ToInt64()}
        Publish 'DOCUMENTS_SUBMENU_VERIFIED'
        # The submenu's accessibility proxy consistently returns
        # RPC_E_WRONG_THREAD on both builds. Drive its actual key handler.
        # End selects the last item in the default classic Documents layout.
        $record.ContextInput='KEYBOARD_END_CONTEXT'
        $subHwnd=[IntPtr]$sub
        if([RecentMenuNative]::Focus($sub) -eq $sub -and [BandProbe]::GetForegroundWindow().ToInt64() -eq $sub){
            [BandProbe]::keybd_event(0x23,0,1,[UIntPtr]::Zero)
            [BandProbe]::keybd_event(0x23,0,3,[UIntPtr]::Zero)
            $record.KeyboardMode='PHYSICAL_END'
        }else{
            Require ([RecentMenuNative]::PostMessage($subHwnd,0x100,[IntPtr]0x23,[IntPtr]0x014F0001)) 'Cannot dispatch End to submenu'
            Require ([RecentMenuNative]::PostMessage($subHwnd,0x101,[IntPtr]0x23,[IntPtr][long]0xC14F0001L)) 'Cannot dispatch End key release'
            $record.KeyboardMode='TARGETED_END'
        }
        Start-Sleep -Milliseconds 250
        Require ([RecentMenuNative]::IsWindowVisible($subHwnd)) 'Documents submenu closed before context invocation'
        Require ([RecentMenuNative]::PostMessage($subHwnd,0x007B,$subHwnd,[IntPtr](-1))) 'Cannot dispatch keyboard context-menu command'
        $record.UIStage='CONTEXT_MENU'
        Publish 'RECENT_CONTEXT_MENU_REQUESTED'
        $location=$null
        for($i=0;$i -lt 40;$i++){
            Start-Sleep -Milliseconds 150
            $location=[RecentMenuNative]::PopupCommand(@('Open Location','Open file location'))
            $record.PopupScan=@([RecentMenuNative]::LastPopupScan)
            if($null -ne $location){break}
        }
        if($null -eq $location){$location=FindMenuItem @('Open Location','Open file location') '#32768'}
        Require ($null -ne $location) 'Open Location command unavailable in actual context menu'
        $record.ContextCommand='Open Location'
        MenuMouse $location 2 4
        $record.UIStage='SELECTION'
        Publish 'OPEN_LOCATION_CLICKED'
        $record.UIObserved=@()
        $record.UIPassed=$false
        $record.WrongShortcutSelected=$false
        for($i=0;$i -lt 50;$i++){
            Start-Sleep -Milliseconds 250
            foreach($window in $shell.Windows()){
                try{
                    $path=[string]$window.Document.Folder.Self.Path
                    $items=@($window.Document.SelectedItems()|ForEach-Object {[string]$_.Path})
                    $record.UIObserved+=@{Folder=$path;Selected=$items}
                    if($path -eq $recent -and $items -contains $link){$record.WrongShortcutSelected=$true}
                    if($path -eq $dir -and $items -contains $file){$record.UIPassed=$true;break}
                }catch{}
            }
            if($record.UIPassed){break}
        }
        $record.ExpectedSelection=$state.ExpectedSelection
        if($state.ExpectedSelection -eq 'target'){
            Require ($record.UIPassed -and -not $record.WrongShortcutSelected) 'Patched menu did not select only the original document'
        }else{
            Require ($record.WrongShortcutSelected -and -not $record.UIPassed) 'Unpatched menu did not reproduce wrong shortcut selection'
        }
        $record.UIStage='COMPLETE'
        $record.Passed=(@($record.Cases|Where-Object {$_.Passed}).Count -eq 2)
        try{
            Add-Type -AssemblyName System.Drawing
            Add-Type -AssemblyName System.Windows.Forms
            $bounds=[Windows.Forms.Screen]::PrimaryScreen.Bounds
            $bmp=New-Object Drawing.Bitmap $bounds.Width,$bounds.Height
            $g=[Drawing.Graphics]::FromImage($bmp)
            try{
                $g.CopyFromScreen($bounds.Location,[Drawing.Point]::Empty,$bounds.Size)
                $bmp.Save('C:\OEM\recent-location-success.png',[Drawing.Imaging.ImageFormat]::Png)
                foreach($r in $roots){try{Copy-Item 'C:\OEM\recent-location-success.png' ($r+'recent-location-success.png') -Force -ErrorAction Stop;break}catch{}}
            }finally{$g.Dispose();$bmp.Dispose()}
        }catch{$record.ScreenshotError=$_.Exception.Message}
    }catch{
        $record.Error=$_.Exception.Message
        try{
            Add-Type -AssemblyName System.Drawing
            Add-Type -AssemblyName System.Windows.Forms
            $bounds=[Windows.Forms.Screen]::PrimaryScreen.Bounds
            $bmp=New-Object Drawing.Bitmap $bounds.Width,$bounds.Height
            $g=[Drawing.Graphics]::FromImage($bmp)
            try{
                $g.CopyFromScreen($bounds.Location,[Drawing.Point]::Empty,$bounds.Size)
                $bmp.Save('C:\OEM\recent-location-ui.png',[Drawing.Imaging.ImageFormat]::Png)
                foreach($r in $roots){try{Copy-Item 'C:\OEM\recent-location-ui.png' ($r+'recent-location-ui.png') -Force -ErrorAction Stop;break}catch{}}
            }finally{$g.Dispose();$bmp.Dispose()}
        }catch{}
    }
    finally{
        try{
            $menuLog=Join-Path $env:LOCALAPPDATA 'OpenShell\StartMenuLog.txt'
            if(Test-Path -LiteralPath $menuLog){
                # The CRT logger denies concurrent reads while the menu is
                # open. Close the menu before reading, never reopen it.
                $record.NativeLogMenuClose=@()
                try{
                    $wsh.SendKeys('{ESC}')
                    Start-Sleep -Milliseconds 400
                    $wsh.SendKeys('{ESC}')
                }catch{}
                Start-Sleep -Milliseconds 500
                $logBytes=$null
                for($attempt=0;$attempt -lt 30 -and $null -eq $logBytes;$attempt++){
                    try{$logBytes=[IO.File]::ReadAllBytes($menuLog)}
                    catch{
                        $record.NativeLogMenuClose+=@{Attempt=$attempt;Error=$_.Exception.Message}
                        if($attempt -eq 5){
                            $menuExe=Join-Path $env:ProgramFiles 'Open-Shell\StartMenu.exe'
                            Start-Process $menuExe -ArgumentList '-exit'
                        }
                        Start-Sleep -Milliseconds 300
                    }
                }
                if($null -eq $logBytes){
                    # The diagnostic guest is disposable; restart its shell
                    # only after the actual test observation has been captured.
                    $sessionId=(Get-Process -Id $PID).SessionId
                    Get-Process explorer -ErrorAction SilentlyContinue|Where-Object {$_.SessionId -eq $sessionId}|Stop-Process -Force
                    Start-Sleep -Seconds 2
                    $logBytes=[IO.File]::ReadAllBytes($menuLog)
                }
                $record.NativeMenuLog=@([Text.Encoding]::Unicode.GetString($logBytes).TrimStart([char]0xFEFF) -split '\r?\n' | Select-Object -Last 220)
                foreach($r in $roots){try{[IO.File]::WriteAllBytes(($r+'StartMenuLog.txt'),$logBytes);break}catch{}}
            }
        }catch{$record.NativeMenuLogError=$_.Exception.Message}
        if($link -and (Test-Path -LiteralPath $link)){Remove-Item -LiteralPath $link -Force}
    }
    $state.RecentLocationTest=$record
    Publish 'RECENT_LOCATION_RECORDED'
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
            $point=$null
            if($mode -ne 'REFRESH'){
                for($attempt=0;$attempt -lt 10;$attempt++){
                    try{$point=FindFlickerFolderPoint $top $tabHostHwnd;break}catch{if($attempt -eq 9){throw};Start-Sleep -Milliseconds 500}
                }
                Require ($null -ne $point) 'No verified content item'
            }
            $a=[ordered]@{Mode=$mode;Point=$point;ClickMs=@();Samples=@()}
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
    $state.TargetBuildReached=($state.OS.Build -gt 26300 -or ($state.OS.Build -eq 26300 -and $state.OS.UBR -ge 10248))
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
    Require (Test-Path (Join-Path $env:ProgramFiles 'Open-Shell\StartMenu.exe')) 'Start menu installation missing'
    Publish 'RESTARTING_EXPLORER'
    $sessionId=(Get-Process -Id $PID).SessionId
    Get-Process explorer -ErrorAction SilentlyContinue|Where-Object {$_.SessionId -eq $sessionId}|Stop-Process -Force
    Start-Process explorer.exe
    for($i=0;$i -lt 40;$i++){
        if([BandProbe]::FindWindow('Shell_TrayWnd',$null) -ne [IntPtr]::Zero){break}
        Start-Sleep -Seconds 2
    }
    $state.ExpectedSelection=(Get-Content ($source+'expected-selection.txt') -TotalCount 1).Trim()
    Require ($state.ExpectedSelection -in @('target','shortcut')) 'Invalid expected selection mode'
    TestRecentDocumentLocation
    Require $state.RecentLocationTest.Passed 'Recent Documents UI regression failed'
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
