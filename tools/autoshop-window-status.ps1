# Lightweight AutoShop window status -- run BEFORE every automated action (user rule 2026-09-24:
# e.g.  14520|C:\Users\Administrator\Desktop\MyProject|0,1,1287,1144|pane=345
#
#     <pid>|<project path>|x,y,w,h|pane=<px>
#
# e.g.  14520|C:\Users\Administrator\Desktop\MyProject|0,1,1287,1144|pane=345
# or    NONE|||pane=0                       when AutoShop is not running
#
# Why it exists: every AutoShop restart comes back MAXIMISED with a ~198px tree pane, and switching
# projects re-lays the tree out. Offset-based clicks then land wrong, so the caller normalises first.
# The project path is taken WITHOUT the ' - [block]' suffix, because that suffix changes whenever a
# block view opens or closes (using the raw title made the caller re-normalise constantly).
# KEEP THIS FILE PURE ASCII.
$ErrorActionPreference = 'SilentlyContinue'

if (-not ('W.S' -as [type])) {
Add-Type -Namespace W -Name S -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
'@
}

$p = Get-Process -Name AutoShop | Select-Object -First 1
if ($null -eq $p) { Write-Output 'NONE|||pane=0'; exit 0 }

$h = $p.MainWindowHandle
if ($h -eq [IntPtr]::Zero) { Write-Output ('{0}|||pane=0' -f $p.Id); exit 0 }

$r = New-Object W.S+RECT
[void][W.S]::GetWindowRect($h, [ref]$r)
$geom = '{0},{1},{2},{3}' -f $r.Left, $r.Top, ($r.Right - $r.Left), ($r.Bottom - $r.Top)

# the project tree pane = the widest visible SysTreeView32 child of the main frame
$best = 0; $bestH = [IntPtr]::Zero
$cb = [W.S+EnumProc]{ param($c,$x)
  if (-not [W.S]::IsWindowVisible($c)) { return $true }
  $sb = New-Object System.Text.StringBuilder 128
  [void][W.S]::GetClassNameW($c, $sb, 128)
  if ($sb.ToString() -eq 'SysTreeView32') {
    $rr = New-Object W.S+RECT
    [void][W.S]::GetWindowRect($c, [ref]$rr)
    $w = $rr.Right - $rr.Left
    if ($w -gt $script:best) { $script:best = $w }
  }
  return $true }
$script:best = 0
[void][W.S]::EnumChildWindows($h, $cb, [IntPtr]::Zero)

$title = $p.MainWindowTitle
$proj = $title
$m = [regex]::Match($title, '^\s*AutoShop\s+\S+\s+(?<p>.+?)(\s+-\s+\[.*\])?\s*$')
if ($m.Success) { $proj = $m.Groups['p'].Value.Trim() }

# Screen-fit baseline from the SAME source the message tools use (autoshop-version.ps1), so the
# MCP server judges geometry against what THIS screen allows instead of a hardcoded 1287x1144
# calibration from another machine (which never matches on a 1080p screen -> endless re-normalise).
$base = '0,1,1287,1144'
try {
  . (Join-Path $PSScriptRoot 'autoshop-version.ps1')
  $bl = Get-AutoShopBaseline
  $base = '{0},{1},{2},{3}' -f $bl.X, $bl.Y, $bl.W, $bl.H
} catch { }

Write-Output ('{0}|{1}|{2}|pane={3}|base={4}' -f $p.Id, $proj, $geom, $script:best, $base)
exit 0
