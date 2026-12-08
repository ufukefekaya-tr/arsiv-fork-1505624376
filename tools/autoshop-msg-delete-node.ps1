# Message-only DELETE of a project-tree node in AutoShop -- 0 real mouse events, 0 keystrokes.
#
# Same safety design as autoshop-delete-node.ps1 (which uses real clicks), but every interaction is a
# window message:
#   1. the node is resolved by NAME through MSAA (accName sweep) and its rect by accLocation
#   2. the context menu is OPENED by posting WM_CONTEXTMENU to the tree (fallback: posted RBUTTONDOWN/UP)
#   3. the popup is identified as a visible top-level Afx window owning an Afx:ToolBar child, and its
#      SIZE is verified against the measured table before anything is clicked
#   4. the 'delete' row is clicked by POSTED mouse messages at popup + (52, DeleteOffsetY)
#   5. a confirmation box is only answered when its static text really is the delete prompt; otherwise
#      the tool cancels and aborts (never guesses)
#   6. the node's absence is verified by another accName sweep, and the id cache is dropped
#
# Measured node-menu layouts (2026-09-24, this build):
#   program : popup 178x272  -> delete at +93
#   FB      : popup 122x246  -> delete at +119
#   struct  : popup 105x142  -> delete at +15
#   row pitch 26px, x offset 52 always
# KEEP THIS FILE PURE ASCII. No helper may be named 'LP' or 'Cls' (both are built-in aliases).
param(
  [Parameter(Mandatory = $true)][string]$Node,
  [int]$Id = 0,                     # optional MSAA id: when given, use it directly (name is still verified)
  [ValidateSet('program', 'fb', 'struct', 'gvl', 'enum', 'auto')][string]$Kind = 'auto',
  [int]$DeleteOffsetY = -1,        # -1 = take it from the table for the observed popup height
  [int]$MenuOffsetX = 52,
  [int]$HTol = 20,
  [int]$WTol = 25,
  [switch]$KeepOpen               # do not press the confirmation button (dry run of the menu route)
)
$ErrorActionPreference = 'Stop'
$__ensure = Join-Path $PSScriptRoot 'autoshop-msg-ensure.ps1'
if (Test-Path -LiteralPath $__ensure) { . $__ensure; Ensure-AutoShopWindow }
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }

if (-not ('MG.U' -as [type])) {
Add-Type -Namespace MG -Name U -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
[StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);
[DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
[DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="PostMessageW")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
'@
}
if (-not ('MG.A' -as [type])) {
Add-Type -Namespace MG -Name A -MemberDefinition @'
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] ref object acc);
'@
}
$WM_MOUSEMOVE = 0x0200; $WM_LBUTTONDOWN = 0x0201; $WM_LBUTTONUP = 0x0202
$WM_RBUTTONDOWN = 0x0204; $WM_RBUTTONUP = 0x0205; $WM_CONTEXTMENU = 0x007B
$WM_KEYDOWN = 0x0100; $WM_KEYUP = 0x0101; $WM_CANCELMODE = 0x001F; $WM_COMMAND = 0x0111
$VK_ESCAPE = 0x1B

function ClassNameOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][MG.U]::GetClassNameW($h, $b, 256); $b.ToString().Trim() }
function TitleOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][MG.U]::GetWindowTextW($h, $b, 512); $b.ToString() }
function RectOf([IntPtr]$h) { $r = New-Object MG.U+RECT; [void][MG.U]::GetWindowRect($h, [ref]$r); return $r }
function MakeLParam([int]$x, [int]$y) { return [IntPtr]((($y -band 0xFFFF) -shl 16) -bor ($x -band 0xFFFF)) }
function Tops {
  $l = New-Object System.Collections.ArrayList
  $cb = [MG.U+EnumProc]{ param($h, $p)
    if ([MG.U]::IsWindowVisible($h)) { $r = RectOf $h
      [void]$l.Add([pscustomobject]@{ Hwnd = $h; Cls = (ClassNameOf $h); Txt = (TitleOf $h); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) }) }
    return $true }
  [void][MG.U]::EnumWindows($cb, [IntPtr]::Zero)
  return $l }
function KidsOf([IntPtr]$parent) {
  $l = New-Object System.Collections.ArrayList
  $c = [MG.U]::GetWindow($parent, 5)
  while ($c -ne [IntPtr]::Zero) {
    $r = RectOf $c
    [void]$l.Add([pscustomobject]@{ Hwnd = $c; Cls = (ClassNameOf $c); Txt = (TitleOf $c); Vis = [MG.U]::IsWindowVisible($c); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) })
    $c = [MG.U]::GetWindow($c, 2) }
  return $l }
function FindPopup([IntPtr]$main) {
  foreach ($t in (Tops)) {
    if ($t.Hwnd -eq $main) { continue }
    if ($t.Cls -notlike 'Afx:*') { continue }
    if ($t.W -lt 60 -or $t.H -lt 60 -or $t.W -gt 600 -or $t.H -gt 800) { continue }
    $kid = @(KidsOf $t.Hwnd | Where-Object { $_.Cls -like 'Afx:ToolBar*' -and $_.Vis })
    if ($kid.Count -gt 0) { return [pscustomobject]@{ Popup = $t; Bar = $kid[0] } } }
  return $null }
function PostClickAt([int]$sx, [int]$sy) {
  $pt = New-Object MG.U+POINT; $pt.X = $sx; $pt.Y = $sy
  $hwnd = [MG.U]::WindowFromPoint($pt)
  if ($hwnd -eq [IntPtr]::Zero) { Write-Output ("  ABORT: WindowFromPoint({0},{1}) found nothing" -f $sx, $sy); return $false }
  $cls = ClassNameOf $hwnd
  Write-Output ("  WindowFromPoint({0},{1}) -> hwnd={2} class='{3}'" -f $sx, $sy, $hwnd, $cls)
  if ($cls -notlike 'Afx:*') { Write-Output '  ABORT: that point is not inside an Afx popup - refusing to click'; return $false }
  $c = New-Object MG.U+POINT; $c.X = $sx; $c.Y = $sy
  [void][MG.U]::ScreenToClient($hwnd, [ref]$c)
  [void][MG.U]::PostMessageW($hwnd, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 140
  [void][MG.U]::PostMessageW($hwnd, $WM_LBUTTONDOWN, [IntPtr]1, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 90
  [void][MG.U]::PostMessageW($hwnd, $WM_LBUTTONUP, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  return $true }
function CancelPopup($p) {
  for ($i = 0; $i -lt 3; $i++) {
    [void][MG.U]::PostMessageW($p.Popup.Hwnd, $WM_KEYDOWN, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    [void][MG.U]::PostMessageW($p.Popup.Hwnd, $WM_KEYUP, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 200
    if (-not [MG.U]::IsWindowVisible($p.Popup.Hwnd)) { return }
  }
  [void][MG.U]::SendMessageW($p.Popup.Hwnd, $WM_CANCELMODE, [IntPtr]::Zero, [IntPtr]::Zero)
  Start-Sleep -Milliseconds 200 }

$S_CONFIRM = ([string][char]0x786E + [char]0x8BA4 + [char]0x5220 + [char]0x9664 + [char]0x6587 + [char]0x4EF6)   # confirm-delete-file
$S_OK = ([string][char]0x786E + [char]0x5B9A)                                                                  # OK
$S_YES = ([string][char]0x662F)                                                                                # yes

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
Write-Output ("main hwnd={0}  title='{1}'" -f $main, (TitleOf $main))
Write-Output 'NOTE: this tool never moves the real cursor and never sends a keystroke.'

# --- the LEFTMOST SysTreeView32 is the project tree ---------------------------------------------
$trees = New-Object System.Collections.ArrayList
$cbT = [MG.U+EnumProc]{ param($h, $p)
  if ((ClassNameOf $h) -eq 'SysTreeView32') { $r = RectOf $h; [void]$trees.Add([pscustomobject]@{ hwnd = $h; rect = $r }) }
  return $true }
[void][MG.U]::EnumChildWindows($main, $cbT, [IntPtr]::Zero)
if ($trees.Count -eq 0) { Write-Output 'ABORT: no SysTreeView32 found'; exit 1 }
$treeInfo = $trees | Sort-Object { $_.rect.L } | Select-Object -First 1
$tree = $treeInfo.hwnd
Write-Output ("tree hwnd={0} rect=[{1},{2} {3}x{4}]  (of {5} candidates)" -f $tree, $treeInfo.rect.L, $treeInfo.rect.T, ($treeInfo.rect.R - $treeInfo.rect.L), ($treeInfo.rect.B - $treeInfo.rect.T), $trees.Count)

$iid = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'; $o = $null
$hr = [MG.A]::AccessibleObjectFromWindow($tree, [uint32]4294967292, [ref]$iid, [ref]$o)
if ($hr -ne 0) { Write-Output ("ABORT: AccessibleObjectFromWindow hr=0x{0:X}" -f $hr); exit 1 }
$acc = $o

$maxId = [int]$acc.accChildCount + 3000
$id = 0
if ($Id -gt 0) {
  $nm = ''
  try { $nm = [string]$acc.accName($Id) } catch { }
  if ($nm -eq $Node) { $id = $Id } else { Write-Output ("ABORT: id {0} is named '{1}', not '{2}'" -f $Id, $nm, $Node); exit 1 }
} else {
  $matches = New-Object System.Collections.ArrayList
  for ($i = 1; $i -le $maxId; $i++) { try { if ([string]$acc.accName($i) -eq $Node) { [void]$matches.Add($i) } } catch { } }
  if ($matches.Count -eq 0) { $id = 0 }
  else {
    $id = [int]$matches[$matches.Count - 1]
    if ($matches.Count -gt 1) { Write-Output ("NOTE: {0} match(es) for '{1}' ({2}) - using the LAST one (id={3})" -f $matches.Count, $Node, ($matches -join ','), $id) }
  }
}
if ($id -eq 0) { Write-Output ("ABORT: no node named '{0}' in the tree" -f $Node); exit 1 }
Write-Output ("resolved '{0}' -> MSAA id={1}" -f $Node, $id)

function NodeRect([int]$nid) {
  try {
    $l = 0; $t = 0; $w = 0; $h = 0
    $acc.accLocation([ref]$l, [ref]$t, [ref]$w, [ref]$h, $nid)
    return [pscustomobject]@{ L = [int]$l; T = [int]$t; W = [int]$w; H = [int]$h }
  } catch { return $null } }
$nr = NodeRect $id
if ($null -eq $nr -or $nr.W -le 0) {
  Write-Output '  accLocation gave nothing - realizing the row with accSelect and retrying'
  try { $acc.accSelect(3, $id) } catch { }
  Start-Sleep -Milliseconds 400
  $nr = NodeRect $id }
if ($null -eq $nr -or $nr.W -le 0) { Write-Output 'ABORT: the node has no on-screen rect (scroll it into view first)'; exit 1 }
$inside = ($nr.T -ge $treeInfo.rect.T) -and (($nr.T + $nr.H) -le $treeInfo.rect.B)
Write-Output ("node rect=[{0},{1} {2}x{3}]  inside the tree pane={4}" -f $nr.L, $nr.T, $nr.W, $nr.H, $inside)
if (-not $inside) { Write-Output 'ABORT: the node is scrolled out of the tree pane - refusing to click blind'; exit 1 }

$cx = $nr.L + [int]($nr.W / 2)
$cy = $nr.T + [int]($nr.H / 2)
$before = @((Tops) | ForEach-Object { $_.Hwnd })
try { $acc.accSelect(3, $id) } catch { }
Start-Sleep -Milliseconds 300
Write-Output ''
Write-Output ("--- 1) opening the node menu for '{0}' (selected first, posted WM_CONTEXTMENU at {1},{2}) ---" -f $Node, $cx, $cy)
[void][MG.U]::PostMessageW($tree, $WM_CONTEXTMENU, $tree, (MakeLParam $cx $cy))
$p = $null
$deadline = (Get-Date).AddMilliseconds(1800)
while ((Get-Date) -lt $deadline) { $p = FindPopup $main; if ($null -ne $p) { break }; Start-Sleep -Milliseconds 40 }
if ($null -eq $p) {
  Write-Output '  no popup from WM_CONTEXTMENU - falling back to posted RBUTTONDOWN/RBUTTONUP'
  $cp = New-Object MG.U+POINT; $cp.X = $cx; $cp.Y = $cy
  [void][MG.U]::ScreenToClient($tree, [ref]$cp)
  [void][MG.U]::PostMessageW($tree, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam $cp.X $cp.Y))
  Start-Sleep -Milliseconds 120
  [void][MG.U]::PostMessageW($tree, $WM_RBUTTONDOWN, [IntPtr]2, (MakeLParam $cp.X $cp.Y))
  Start-Sleep -Milliseconds 120
  [void][MG.U]::PostMessageW($tree, $WM_RBUTTONUP, [IntPtr]::Zero, (MakeLParam $cp.X $cp.Y))
  $deadline = (Get-Date).AddMilliseconds(1800)
  while ((Get-Date) -lt $deadline) { $p = FindPopup $main; if ($null -ne $p) { break }; Start-Sleep -Milliseconds 40 } }
if ($null -eq $p) {
  Write-Output '  still no popup - sending the MENU key (VK_APPS) to the tree with the node selected'
  [void][MG.U]::PostMessageW($tree, $WM_KEYDOWN, [IntPtr]0x5D, [IntPtr]::Zero)
  Start-Sleep -Milliseconds 120
  [void][MG.U]::PostMessageW($tree, $WM_KEYUP, [IntPtr]0x5D, [IntPtr]::Zero)
  $deadline = (Get-Date).AddMilliseconds(1800)
  while ((Get-Date) -lt $deadline) { $p = FindPopup $main; if ($null -ne $p) { break }; Start-Sleep -Milliseconds 40 } }
if ($null -eq $p) { Write-Output 'ABORT: the node menu did not open from posted messages'; exit 3 }
Write-Output ("  POPUP hwnd={0} class='{1}' size={2}x{3} at {4},{5}" -f $p.Popup.Hwnd, $p.Popup.Cls, $p.Popup.W, $p.Popup.H, $p.Popup.X, $p.Popup.Y)

# --- verify the layout against the measured table before clicking --------------------------------
$table = @(
  [pscustomobject]@{ Kind = 'program'; W = 178; H = 272; Y = 93 },
  [pscustomobject]@{ Kind = 'fb';      W = 122; H = 246; Y = 119 },
  [pscustomobject]@{ Kind = 'struct';  W = 105; H = 142; Y = 15 },
  [pscustomobject]@{ Kind = 'gvl';     W = 153; H = 168; Y = 44 })
$match = $null
foreach ($t in $table) {
  if ([Math]::Abs($p.Popup.H - $t.H) -le $HTol -and [Math]::Abs($p.Popup.W - $t.W) -le $WTol) { $match = $t; break } }
if ($null -eq $match) {
  Write-Output ("  layout {0}x{1} is NOT in the measured table -> cancelling, nothing was clicked" -f $p.Popup.W, $p.Popup.H)
  CancelPopup $p
  exit 3 }
if ($Kind -ne 'auto' -and $match.Kind -ne $Kind) {
  Write-Output ("  the popup looks like a '{0}' menu but -Kind says '{1}' -> cancelling" -f $match.Kind, $Kind)
  CancelPopup $p
  exit 3 }
$dy = if ($DeleteOffsetY -ge 0) { $DeleteOffsetY } else { $match.Y }
Write-Output ("  layout matched '{0}' ({1}x{2}) -> delete row at popup + ({3},{4})" -f $match.Kind, $match.W, $match.H, $MenuOffsetX, $dy)

Write-Output ''
Write-Output '--- 2) posting the click on the delete row ---'
$tx = $p.Popup.X + $MenuOffsetX
$ty = $p.Popup.Y + $dy
if (-not (PostClickAt $tx $ty)) { CancelPopup $p; exit 1 }
Start-Sleep -Milliseconds 700

$dlg = $null
$deadline = (Get-Date).AddMilliseconds(3000)
while ((Get-Date) -lt $deadline -and $null -eq $dlg) {
  foreach ($d in (Tops)) { if ($d.Cls -eq '#32770') { $dlg = $d; break } }
  if ($null -eq $dlg) { Start-Sleep -Milliseconds 50 } }
if ($null -eq $dlg) { Write-Output '  no dialog appeared - the delete may have been silent'; } else {
  $statics = @(KidsOf $dlg.Hwnd | Where-Object { $_.Cls -eq 'Static' -and $_.Txt -ne '' } | ForEach-Object { $_.Txt })
  $joined = ($statics -join ' | ')
  Write-Output ("  dialog '{0}' statics='{1}'" -f $dlg.Txt, $joined)
  if ($joined -notlike ('*' + $S_CONFIRM + '*')) {
    Write-Output '  that is NOT the delete prompt -> cancelling it and aborting'
    [void][MG.U]::PostMessageW($dlg.Hwnd, $WM_KEYDOWN, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    [void][MG.U]::PostMessageW($dlg.Hwnd, $WM_KEYUP, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    exit 3 }
  $btns = @(KidsOf $dlg.Hwnd | Where-Object { $_.Cls -eq 'Button' -and $_.Vis -and $_.W -gt 0 -and $_.H -gt 0 })
  $pick = $null
  foreach ($b in $btns) { if ($b.Txt -like ('*' + $S_OK + '*') -or $b.Txt -like ('*' + $S_YES + '*')) { $pick = $b; break } }
  if ($null -eq $pick) { Write-Output '  no OK/Yes button found - leaving the box alone'; exit 3 }
  if ($KeepOpen) { Write-Output ("  -KeepOpen: would press '{0}' (id={1})" -f $pick.Txt, [MG.U]::GetDlgCtrlID($pick.Hwnd)); exit 0 }
  Write-Output ("--- 3) pressing '{0}' (id={1}) with WM_COMMAND ---" -f $pick.Txt, [MG.U]::GetDlgCtrlID($pick.Hwnd))
  [void][MG.U]::SendMessageW($dlg.Hwnd, $WM_COMMAND, [IntPtr][MG.U]::GetDlgCtrlID($pick.Hwnd), $pick.Hwnd)
  Start-Sleep -Milliseconds 400 }

# --- verify ---------------------------------------------------------------------------------------
$left = 0
for ($i = 1; $i -le $maxId; $i++) { try { if ([string]$acc.accName($i) -eq $Node) { $left++ } } catch { } }
Write-Output ''
if ($left -eq 0) {
  Write-Output ("RESULT: '{0}' is GONE from the tree (0 matches) - deleted" -f $Node)
  $cacheFile = Join-Path $env:TEMP 'autoshop-tree-idcache.json'
  if (Test-Path -LiteralPath $cacheFile) { Remove-Item -LiteralPath $cacheFile -Force; Write-Output '  id cache dropped (deleting renumbers every id below the node)' }
  exit 0 }
Write-Output ("RESULT: '{0}' is STILL in the tree ({1} match(es)) - nothing was deleted" -f $Node, $left)
exit 3
