param([Parameter(Mandatory=$true)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
if (![Environment]::Is64BitProcess) { throw '64-bit PowerShell is required' }
$baseline=Get-Content -Raw (Join-Path $EvidenceRoot 'explorer-titlebar.json') | ConvertFrom-Json
if (@($baseline.Windows).Count -ne 1) { throw 'Expected exactly one Explorer window' }
$hwnd=[IntPtr][long]$baseline.Windows[0].Root
$log=Join-Path $env:TEMP 'OpenShellTitleBarPrototype.log'
if (Test-Path $log) { throw 'A prior probe log exists; use a fresh VM' }
$tap='C:\OEM\modern-titlebar-tap.dll'
if (!(Test-Path -LiteralPath $tap)) { throw 'Missing compiled TAP DLL' }
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class TitleBarMutation {
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern IntPtr LoadLibraryExW(string path,IntPtr file,uint flags);
    [DllImport("kernel32.dll",CharSet=CharSet.Ansi,ExactSpelling=true,SetLastError=true)]
    static extern IntPtr GetProcAddress(IntPtr module,string name);
    [UnmanagedFunctionPointer(CallingConvention.Winapi,CharSet=CharSet.Unicode)]
    delegate int Initialize(string endpoint,uint pid,string runtime,string tap,Guid clsid,string data);
    public static int Attach(string loader,string runtime,string tap,uint pid) {
        IntPtr dll=LoadLibraryExW(loader,IntPtr.Zero,0x1100);
        if(dll==IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        IntPtr address=GetProcAddress(dll,"InitializeXamlDiagnosticsEx");
        if(address==IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        var init=(Initialize)Marshal.GetDelegateForFunctionPointer(address,typeof(Initialize));
        var clsid=new Guid("A41E42D8-8E08-46D4-92C6-6C288887E55A");
        int notFound=unchecked((int)0x80070490);
        for(int i=1;i<=128;i++) {
            int result=init("WinUIVisualDiagConnection"+i,pid,runtime,tap,clsid,null);
            if(result!=notFound) return result;
        }
        return notFound;
    }
}
'@
[uint32]$explorerId=0
if (![TitleBarMutation]::GetWindowThreadProcessId($hwnd,[ref]$explorerId)) { throw 'Explorer HWND no longer exists' }
$process=Get-Process -Id $explorerId
if ($process.ProcessName -ne 'explorer') { throw 'Unexpected target process' }
$started=$process.StartTime
$report=[ordered]@{
  TargetPid=$explorerId
  TargetHwnd=$hwnd.ToInt64()
  Loader=$null; Runtime=$null; LoaderVersion=$null; RuntimeVersion=$null
  Before=$null; Hidden=$null; Restored=$null; AttachHResult=$null; Passed=$false
}
function Read-State {
  [uint32]$currentId=0
  if (![TitleBarMutation]::GetWindowThreadProcessId($hwnd,[ref]$currentId) -or $currentId -ne $explorerId) {
    throw 'Original Explorer window was replaced'
  }
  $current=Get-Process -Id $currentId
  if ($current.StartTime -ne $started) { throw 'Explorer process restarted' }
  $root=[System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
  if ($root.Current.ClassName -ne 'CabinetWClass') { throw 'Unexpected Explorer root class' }
  $result=[ordered]@{}
  foreach($id in @('FileExplorerSearchBox','PART_AutoSuggestBox','TabView','NavigationCommands','FileExplorerCommandBar')) {
    $condition=New-Object System.Windows.Automation.PropertyCondition -ArgumentList @([System.Windows.Automation.AutomationElement]::AutomationIdProperty,$id)
    $found=$root.FindAll([System.Windows.Automation.TreeScope]::Descendants,$condition)
    $visible=0
    foreach($element in $found) {
      $p=$element.Current
      if (!$p.IsOffscreen -and !$p.BoundingRectangle.IsEmpty -and $p.BoundingRectangle.Width -gt 0 -and $p.BoundingRectangle.Height -gt 0) { $visible++ }
    }
    $result[$id]=@{Count=$found.Count;Visible=$visible}
  }
  return $result
}
function Check-OtherControls($state) {
  foreach($id in @('PART_AutoSuggestBox','TabView','NavigationCommands','FileExplorerCommandBar')) {
    if ($state[$id].Visible -ne 1) { throw "Control unavailable or ambiguous: $id" }
  }
}
function Read-Log {
  if (Test-Path -LiteralPath $log) { return [string](Get-Content -Raw -LiteralPath $log) }
  return ''
}
try {
  # Inventory the actual provider process before choosing a diagnostic endpoint.
  $rootElement=[System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
  $searchCondition=New-Object System.Windows.Automation.PropertyCondition -ArgumentList @([System.Windows.Automation.AutomationElement]::AutomationIdProperty,'FileExplorerSearchBox')
  $searchElements=$rootElement.FindAll([System.Windows.Automation.TreeScope]::Descendants,$searchCondition)
  $providerIds=@(foreach($element in $searchElements){$element.Current.ProcessId})
  $report.ProviderPids=$providerIds
  $modules=@($process.Modules)
  $inventory=@(foreach($module in $modules){
    [ordered]@{Name=$module.ModuleName;Path=$module.FileName}
  })
  $inventory | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 (Join-Path $EvidenceRoot 'modern-titlebar-modules.json')
  if ($providerIds.Count -ne 1 -or $providerIds[0] -ne $explorerId) { throw 'Search box provider is not the selected Explorer process' }
  $loaders=@($modules | Where-Object { $_.ModuleName -in @('Microsoft.Internal.FrameworkUdk.dll','FrameworkUdk.dll') })
  $runtimes=@($modules | Where-Object { $_.ModuleName -eq 'Microsoft.UI.Xaml.dll' })
  $report.LoaderCandidates=@($loaders | ForEach-Object {$_.FileName})
  $report.RuntimeCandidates=@($runtimes | ForEach-Object {$_.FileName})
  if ($loaders.Count -ne 1) { throw "Expected one WinUI diagnostics loader; found $($loaders.Count)" }
  $loader=$loaders[0].FileName
  $report.Loader=$loader
  $report.LoaderVersion=$loaders[0].FileVersionInfo.FileVersion
  # The third InitializeXamlDiagnosticsEx argument is a diagnostics DLL
  # path, not the XAML runtime path. WinUI resolves its default with "".
  $runtime=''
  if ($runtimes.Count -eq 1) {
    $report.Runtime=$runtimes[0].FileName
    $report.RuntimeVersion=$runtimes[0].FileVersionInfo.FileVersion
  }
  $report.Before=Read-State
  Check-OtherControls $report.Before
  if ($report.Before['FileExplorerSearchBox'].Count -ne 1 -or $report.Before['FileExplorerSearchBox'].Visible -ne 1) { throw 'Search box not uniquely visible before test' }
  $hr=[TitleBarMutation]::Attach($loader,$runtime,$tap,$explorerId)
  $report.AttachHResult=('0x{0:X8}' -f $hr)
  if ($hr -ne 0) { throw "Diagnostics initialization failed: $($report.AttachHResult)" }
  $deadline=[DateTime]::UtcNow.AddSeconds(35)
  do {
    $trace=Read-Log
    if ($trace -match '(?m)^FAILED ') { throw 'TAP reported failure before hidden state' }
    if ($trace -match '(?m)^HIDDEN 0x00000000' -and $trace -notmatch '(?m)^RESTORED ') {
      $state=Read-State
      Check-OtherControls $state
      if ($state['FileExplorerSearchBox'].Visible -eq 0) { $report.Hidden=$state; break }
    }
    if ($trace -match '(?m)^RESTORED ') { break }
    Start-Sleep -Milliseconds 250
  } while ([DateTime]::UtcNow -lt $deadline)
  if (!$report.Hidden) { throw 'No independently observed hidden search box' }

  $deadline=[DateTime]::UtcNow.AddSeconds(40)
  do {
    $trace=Read-Log
    if ($trace -match '(?m)^FAILED ') { throw 'TAP reported rollback or cleanup failure' }
    if ($trace -match '(?m)^DONE 0x00000000') {
      $state=Read-State
      Check-OtherControls $state
      if ($state['FileExplorerSearchBox'].Count -eq 1 -and $state['FileExplorerSearchBox'].Visible -eq 1) {
        $report.Restored=$state; break
      }
    }
    Start-Sleep -Milliseconds 250
  } while ([DateTime]::UtcNow -lt $deadline)
  if (!$report.Restored) { throw 'No independently observed restored search box' }
  $report.Passed=$true
} catch {
  $report.Failure=$_.Exception.Message
  throw
} finally {
  $report | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 (Join-Path $EvidenceRoot 'modern-titlebar-mutation.json')
  if (Test-Path -LiteralPath $log) { Copy-Item -LiteralPath $log -Destination (Join-Path $EvidenceRoot 'modern-titlebar-mutation.log') -Force }
}
