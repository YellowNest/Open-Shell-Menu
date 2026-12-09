param(
    [ValidateSet('standard','oldexplorer','oldexplorer-with-explorerpatcher','other')]
    [string]$Scenario = 'other',
    [string]$OutputPath = (Join-Path $PWD 'issue2365-layout.json')
)
$ErrorActionPreference = 'Stop'
# Read-only snapshot. No window captions, folder paths, registry writes or screenshots.
if (-not ('Issue2365.Layout' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
namespace Issue2365 {
    public static class Layout {
        public delegate bool EnumProc(IntPtr h, IntPtr data);
        [StructLayout(LayoutKind.Sequential)]
        public struct Rect { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc fn, IntPtr data);
        [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr h, EnumProc fn, IntPtr data);
        [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder name, int count);
        [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
        [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out Rect rect);
        [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out Rect rect);
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        public static string ClassName(IntPtr h) {
            var name = new StringBuilder(256);
            return GetClassName(h,name,name.Capacity)>0 ? name.ToString() : "";
        }
        public static IntPtr[] Roots() {
            var result = new List<IntPtr>();
            EnumWindows(delegate(IntPtr h, IntPtr d) {
                string name = ClassName(h);
                if (name == "CabinetWClass" || name == "ExploreWClass") result.Add(h);
                return true;
            },IntPtr.Zero);
            return result.ToArray();
        }
        public static IntPtr[] Children(IntPtr root) {
            var result = new List<IntPtr>();
            EnumChildWindows(root, delegate(IntPtr h, IntPtr d) {
                result.Add(h); return true;
            },IntPtr.Zero);
            return result.ToArray();
        }
        public static object Describe(IntPtr h) {
            uint pid; uint tid = GetWindowThreadProcessId(h,out pid);
            Rect r,c; bool valid = GetWindowRect(h,out r), clientValid = GetClientRect(h,out c);
            return new {
                Hwnd=h.ToInt64(), Parent=GetParent(h).ToInt64(), Class=ClassName(h),
                ProcessId=pid, ThreadId=tid, Visible=IsWindowVisible(h),
                RectValid=valid, Rect=new[]{r.Left,r.Top,r.Right,r.Bottom},
                ClientValid=clientValid, Client=new[]{c.Left,c.Top,c.Right,c.Bottom}
            };
        }
    }
}
'@
}
$windows = @(
    foreach ($root in [Issue2365.Layout]::Roots()) {
        if (-not [Issue2365.Layout]::IsWindowVisible($root)) { continue }
        $top = [Issue2365.Layout]::Describe($root)
        $children = @([Issue2365.Layout]::Children($root) | ForEach-Object { [Issue2365.Layout]::Describe($_) })
        $hosts = @($children | Where-Object Class -eq 'ShellTabWindowClass')
        $rebars = @($children | Where-Object Class -eq 'ReBarWindow32')
        $views = @($children | Where-Object Class -eq 'DUIViewWndClassName')
        $modules = @()
        $moduleStatus = 'complete'
        try {
            $process = Get-Process -Id $top.ProcessId -ErrorAction Stop
            $modules = @($process.Modules | Where-Object { $_.ModuleName -match 'ClassicExplorer|ExplorerPatcher|^ep_' } | ForEach-Object { $_.ModuleName } | Sort-Object -Unique)
        } catch { $moduleStatus = 'unavailable' }
        [ordered]@{
            Top=$top; Children=$children; TabHosts=$hosts; Rebars=$rebars; ContentViews=$views
            RelevantModules=$modules; ModuleStatus=$moduleStatus
            DirectTabContent=@($views | Where-Object { $_.Parent -in @($hosts | ForEach-Object Hwnd) })
        }
    }
)
$os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$report = [ordered]@{
    Schema=1; Scenario=$Scenario; UTC=[DateTime]::UtcNow.ToString('o')
    Build=$os.CurrentBuild; UBR=$os.UBR; DisplayVersion=$os.DisplayVersion
    WindowCount=$windows.Count; Windows=$windows
}
$report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputPath -Encoding UTF8
if ($windows.Count -eq 0) { Write-Warning 'No visible Explorer windows captured. Open a window in the specified scenario and rerun.' }
else { Write-Host "Captured $($windows.Count) visible Explorer window(s)." }
Write-Host "Saved $OutputPath"
