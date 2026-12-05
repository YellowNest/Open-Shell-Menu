param([string]$OutputPath = "$env:TEMP\explorer-titlebar.json")
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class ExplorerTitleProbe {
 public delegate bool EnumProc(IntPtr hwnd, IntPtr data);
 [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr data);
 [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hwnd, EnumProc cb, IntPtr data);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder s, int n);
 [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hwnd);
 [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
 [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
 [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
 public static string ClassName(IntPtr hwnd) { var s=new StringBuilder(256); GetClassName(hwnd,s,s.Capacity); return s.ToString(); }
 public static IntPtr[] Roots() { var a=new List<IntPtr>(); EnumWindows((h,d)=>{if(ClassName(h)=="CabinetWClass" && IsWindowVisible(h)) a.Add(h); return true;},IntPtr.Zero); return a.ToArray(); }
 public static IntPtr[] Children(IntPtr root) { var a=new List<IntPtr>(); EnumChildWindows(root,(h,d)=>{a.Add(h);return true;},IntPtr.Zero);return a.ToArray(); }
}
'@
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
$roots = @([ExplorerTitleProbe]::Roots())
if (!$roots.Count) { throw 'No visible Explorer window; open a folder in the interactive desktop first.' }
$report = foreach ($root in $roots) {
 $native = foreach ($h in @($root)+@([ExplorerTitleProbe]::Children($root))) {
  $rect = New-Object ExplorerTitleProbe+Rect
  $valid = [ExplorerTitleProbe]::GetWindowRect($h,[ref]$rect)
  [pscustomobject]@{ Handle=$h.ToInt64(); Parent=[ExplorerTitleProbe]::GetParent($h).ToInt64(); Class=[ExplorerTitleProbe]::ClassName($h); Visible=[ExplorerTitleProbe]::IsWindowVisible($h); RectValid=$valid; Rect=@($rect.Left,$rect.Top,$rect.Right,$rect.Bottom) }
 }
 $automation = @()
 $uiaError = $null
 $truncated = $false
 try {
  $element = [System.Windows.Automation.AutomationElement]::FromHandle($root)
  $walker = [System.Windows.Automation.TreeWalker]::RawViewWalker
  $queue = New-Object 'System.Collections.Generic.Queue[object]'
  $queue.Enqueue(@{Element=$element;Depth=0})
  while ($queue.Count -gt 0 -and $automation.Count -lt 2000) {
   $entry=$queue.Dequeue(); $e=$entry.Element; $c=$e.Current
   $automation += [pscustomobject]@{Depth=$entry.Depth; Class=$c.ClassName; AutomationId=$c.AutomationId; Type=$c.ControlType.ProgrammaticName; Framework=$c.FrameworkId; Patterns=@($e.GetSupportedPatterns() | ForEach-Object {$_.ProgrammaticName}); NativeHandle=$c.NativeWindowHandle; Offscreen=$c.IsOffscreen; Rect=$(if ($c.BoundingRectangle.IsEmpty) { $null } else { @($c.BoundingRectangle.X,$c.BoundingRectangle.Y,$c.BoundingRectangle.Width,$c.BoundingRectangle.Height) })}
   if ($entry.Depth -ge 20) { if ($null -ne $walker.GetFirstChild($e)) { $truncated=$true } }
   if ($entry.Depth -lt 20) {
    $child=$walker.GetFirstChild($e)
    while ($null -ne $child -and $queue.Count -lt 2000) { $queue.Enqueue(@{Element=$child;Depth=($entry.Depth+1)}); $child=$walker.GetNextSibling($child) }
    if ($null -ne $child) { $truncated=$true }
   }
  }
   if ($queue.Count -gt 0) { $truncated=$true }
 } catch { $uiaError=$_.Exception.Message }
 [pscustomobject]@{Root=$root.ToInt64(); Native=@($native); Automation=@($automation); AutomationError=$uiaError; Truncated=$truncated}
}
[pscustomobject]@{OS=[Environment]::OSVersion.Version.ToString(); Windows=@($report)} | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputPath -Encoding UTF8
Write-Output "Explorer title bar diagnostics: $OutputPath"
if (@($report | Where-Object { $_.AutomationError -or $_.Truncated -or !$_.Automation.Count }).Count) { throw 'Incomplete UI Automation capture; inspect diagnostic report.' }
