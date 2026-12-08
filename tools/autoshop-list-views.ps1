# List the AutoShop MDI child views (the opened block / variable-table / struct tabs).
#
# WHY THIS EXISTS: several scripts here counted "open views" with EnumChildWindows on the MDIClient
# WITHOUT filtering by parent, and EnumChildWindows returns ALL DESCENDANTS -- so every view's
# Scintilla, toolbars and the toolbox tree were counted as extra "views" (a real run reported
# "views open before: 20" when only 2 were open). This script filters with
# GetParent(h) -eq mdi, so the number it prints is the number of real MDI children.
#
# It is READ-ONLY: it never activates, clicks, saves or closes anything.
# KEEP PURE ASCII.

param(
  [switch]$Quiet,
  [switch]$AsJson
)
$ErrorActionPreference = 'Stop'
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }

if (-not ('LV.U' -as [type])) {
Add-Type -Namespace LV -Name U -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
public struct RECT { public int Left, Top, Right, Bottom; }
'@
}
function LVCls([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][LV.U]::GetClassNameW($h,$b,256); $b.ToString().Trim() }
function LVTxt([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][LV.U]::GetWindowTextW($h,$b,512); $b.ToString() }

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
if ($main -eq [IntPtr]::Zero) { throw 'AutoShop main window not found' }

$mdi = [IntPtr]::Zero
$cb = [LV.U+EnumProc]{ param($h,$p) if ((LVCls $h) -eq 'MDIClient') { $script:lvMdi = $h; return $false }; return $true }
[void][LV.U]::EnumChildWindows($main, $cb, [IntPtr]::Zero)
$mdi = $script:lvMdi

$list = New-Object System.Collections.ArrayList
if ($mdi -ne [IntPtr]::Zero) {
  $cb2 = [LV.U+EnumProc]{ param($h,$p)
    if (([LV.U]::GetParent($h)) -ne $mdi) { return $true }          # DIRECT children only
    if (-not [LV.U]::IsWindowVisible($h)) { return $true }
    $r = New-Object LV.U+RECT; [void][LV.U]::GetWindowRect($h, [ref]$r)
    $title = LVTxt $h
    $scint = 0; $grid = ''
    $cb3 = [LV.U+EnumProc]{ param($k,$q)
      $c = LVCls $k
      if ($c -like 'Scintilla*') { $script:lvScint++ }
      if ($c -like 'VSFlexGrid*' -and [LV.U]::IsWindowVisible($k)) {
        $rr = New-Object LV.U+RECT; [void][LV.U]::GetWindowRect($k, [ref]$rr)
        if (($rr.Right-$rr.Left) -gt 50) { $script:lvGrid = ('{0}x{1}' -f ($rr.Right-$rr.Left), ($rr.Bottom-$rr.Top)) } }
      return $true }
    $script:lvScint = 0; $script:lvGrid = ''
    [void][LV.U]::EnumChildWindows($h, $cb3, [IntPtr]::Zero)
    [void]$list.Add([pscustomobject]@{ hwnd=[int64]$h; title=$title; x=$r.Left; y=$r.Top
      w=($r.Right-$r.Left); h=($r.Bottom-$r.Top); scintilla=$script:lvScint; grid=$script:lvGrid })
    return $true }
  [void][LV.U]::EnumChildWindows($mdi, $cb2, [IntPtr]::Zero)
}

if ($AsJson) {
  Write-Output (@{ mdi=[int64]$mdi; count=$list.Count; views=$list } | ConvertTo-Json -Depth 5)
} else {
  Write-Output ("main hwnd={0}  pid={1}" -f $main, $proc.Id)
  Write-Output ("mdi client hwnd={0}" -f $mdi)
  Write-Output ("open views (DIRECT MDI children, visible): {0}" -f $list.Count)
  foreach ($v in $list) {
    Write-Output ("  hwnd={0,-10} scintilla={1} grid={2,-9} rect={{ {3},{4} {5}x{6} }}  title='{7}'" -f `
      $v.hwnd, $v.scintilla, ($(if ($v.grid -eq '') { '-' } else { $v.grid })), $v.x, $v.y, $v.w, $v.h, $v.title)
  }
}
