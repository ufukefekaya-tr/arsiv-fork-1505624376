# Message-only OPEN of a project-tree node in AutoShop -- no real mouse, no keystrokes, no foreground steal.
#
# Why this exists: autoshop-open-node.ps1 opens a block by DOUBLE-CLICKING the node with real input
# (SetCursorPos + mouse_event) and it always calls SetForegroundWindow. Measured 2026-09-24 -- and
# confirmed by the user, whose cursor was being dragged around by it.
#
# How this one works:
#   1. the node is found by NAME with an MSAA accName sweep (the FIRST match wins = the topmost
#      occurrence, which is the user's rule for the two nodes called MAIN)
#   2. its rect comes from accLocation; if the row is scrolled out of the tree pane it is brought in
#      with WM_VSCROLL messages (message-only) -- a row that is not realized has no usable rect
#   3. the open itself is a POSTED double-click: WM_MOUSEMOVE, WM_LBUTTONDOWN, WM_LBUTTONUP,
#      WM_LBUTTONDBLCLK, WM_LBUTTONUP, all with client coordinates of the tree
#      (fallback: accDoDefaultAction, which is the accessibility default action)
#   4. success is verified against the MDI child / frame title, never against a return value
# KEEP THIS FILE PURE ASCII. No helper may be named 'LP' or 'Cls' (both are built-in aliases).
param(
  [Parameter(Mandatory = $true)][string]$Node,
  [ValidateSet('dblclick', 'default', 'auto')][string]$How = 'auto',
  [switch]$SelectOnly,
  [int]$WaitMs = 4000
)
$ErrorActionPreference = 'Stop'
$__ensure = Join-Path $PSScriptRoot 'autoshop-msg-ensure.ps1'
if (Test-Path -LiteralPath $__ensure) { . $__ensure; Ensure-AutoShopWindow }
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }

if (-not ('MO.U' -as [type])) {
Add-Type -Namespace MO -Name U -MemberDefinition @'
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
[DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="PostMessageW")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
'@
}
if (-not ('MO.A' -as [type])) {
Add-Type -Namespace MO -Name A -MemberDefinition @'
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] ref object acc);
'@
}
$WM_MOUSEMOVE = 0x0200; $WM_LBUTTONDOWN = 0x0201; $WM_LBUTTONUP = 0x0202; $WM_LBUTTONDBLCLK = 0x0203
$WM_VSCROLL = 0x0115
$SB_LINEUP = 0; $SB_LINEDOWN = 1; $SB_PAGEUP = 2; $SB_PAGEDOWN = 3

function ClassNameOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][MO.U]::GetClassNameW($h, $b, 256); $b.ToString().Trim() }
function TitleOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][MO.U]::GetWindowTextW($h, $b, 512); $b.ToString() }
function RectOf([IntPtr]$h) { $r = New-Object MO.U+RECT; [void][MO.U]::GetWindowRect($h, [ref]$r); return $r }
function MakeLParam([int]$x, [int]$y) { return [IntPtr]((($y -band 0xFFFF) -shl 16) -bor ($x -band 0xFFFF)) }

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
Write-Output ("main hwnd={0}  title='{1}'" -f $main, (TitleOf $main))
Write-Output 'NOTE: no real input is used anywhere in this script.'

# --- the LEFTMOST SysTreeView32 is the project tree ----------------------------------------------
$trees = New-Object System.Collections.ArrayList
$cbT = [MO.U+EnumProc]{ param($h, $p)
  if ((ClassNameOf $h) -eq 'SysTreeView32') { $r = RectOf $h; [void]$trees.Add([pscustomobject]@{ hwnd = $h; rect = $r }) }
  return $true }
[void][MO.U]::EnumChildWindows($main, $cbT, [IntPtr]::Zero)
if ($trees.Count -eq 0) { Write-Output 'ABORT: no SysTreeView32 found'; exit 1 }
$treeInfo = $trees | Sort-Object { $_.rect.L } | Select-Object -First 1
$tree = $treeInfo.hwnd
Write-Output ("tree hwnd={0} rect=[{1},{2} {3}x{4}]  (of {5} candidates)" -f $tree, $treeInfo.rect.L, $treeInfo.rect.T, ($treeInfo.rect.R - $treeInfo.rect.L), ($treeInfo.rect.B - $treeInfo.rect.T), $trees.Count)

$iid = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'; $o = $null
$hr = [MO.A]::AccessibleObjectFromWindow($tree, [uint32]4294967292, [ref]$iid, [ref]$o)
if ($hr -ne 0) { Write-Output ("ABORT: AccessibleObjectFromWindow hr=0x{0:X}" -f $hr); exit 1 }
$acc = $o

$maxId = [int]$acc.accChildCount + 3000
function NodeRect([int]$nid) {
  try {
    $l = 0; $t = 0; $w = 0; $h = 0
    $acc.accLocation([ref]$l, [ref]$t, [ref]$w, [ref]$h, $nid)
    return [pscustomobject]@{ L = [int]$l; T = [int]$t; W = [int]$w; H = [int]$h }
  } catch { return $null } }
function Inside([object]$r) { return ($null -ne $r) -and ($r.W -gt 0) -and ($r.T -ge $treeInfo.rect.T) -and (($r.T + $r.H) -le $treeInfo.rect.B) }

# ★ MEASURED 2026-09-24: this project has TWO nodes called MAIN (a program under 程序块 and a
#   variable table). The user's rule is "the FIRST occurrence in the TREE" = the one drawn HIGHER,
#   and that is NOT the same as the first MSAA id (id order gave the variable table). So collect
#   every match and sort by screen y.
$cands = New-Object System.Collections.ArrayList
for ($i = 1; $i -le $maxId; $i++) {
  try { if ([string]$acc.accName($i) -eq $Node) { [void]$cands.Add([pscustomobject]@{ Id = $i; R = (NodeRect $i) }) } } catch { } }
if ($cands.Count -eq 0) { Write-Output ("ABORT: no node named '{0}' in the tree" -f $Node); exit 1 }
$ordered = @($cands | Sort-Object { if ($null -ne $_.R) { $_.R.T } else { [int]::MaxValue } })
Write-Output ("'{0}' -> {1} match(es), tree order (topmost first):" -f $Node, $cands.Count)
foreach ($c in $ordered) {
  if ($null -ne $c.R) { Write-Output ("   id={0,-5} y={1,-6} x={2,-5} size={3}x{4}" -f $c.Id, $c.R.T, $c.R.L, $c.R.W, $c.R.H) }
  else { Write-Output ("   id={0,-5} (no rect)" -f $c.Id) } }

function ScrollIntoView([int]$nid) {
  try { $acc.accSelect(3, $nid) } catch { }
  Start-Sleep -Milliseconds 250
  for ($k = 1; $k -le 60; $k++) {
    $r = NodeRect $nid
    if (Inside $r) { return $r }
    if ($null -eq $r -or $r.W -le 0) { [void][MO.U]::SendMessageW($tree, $WM_VSCROLL, [IntPtr]$SB_LINEDOWN, [IntPtr]::Zero) }
    elseif ($r.T -lt $treeInfo.rect.T) { [void][MO.U]::SendMessageW($tree, $WM_VSCROLL, [IntPtr]$SB_LINEUP, [IntPtr]::Zero) }
    else { [void][MO.U]::SendMessageW($tree, $WM_VSCROLL, [IntPtr]$SB_LINEDOWN, [IntPtr]::Zero) }
    Start-Sleep -Milliseconds 60 }
  return (NodeRect $nid) }
if (-not ('MO.T' -as [type])) {
Add-Type -Namespace MO -Name T -MemberDefinition '[DllImport("user32.dll")] public static extern IntPtr SendMessageTimeoutW(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint t, out IntPtr r);' }
function HasEditor {
  # a PROGRAM block view contains a Scintilla editor; a variable table does not. That is the measured
  # way to tell the two nodes called MAIN apart after one of them has been opened.
  $script:se = [IntPtr]::Zero
  $cb = [MO.U+EnumProc]{ param($h, $p) if ((ClassNameOf $h) -like 'Scintilla*') { $script:se = $h; return $false }; return $true }
  [void][MO.U]::EnumChildWindows($main, $cb, [IntPtr]::Zero)
  return ($script:se -ne [IntPtr]::Zero) }
function TitleShowsNode {
  $t = TitleOf $main
  return ($t -like ('*[' + $Node + ']*')) -or ($t -like ('*[' + $Node + '.*]*')) }
function CloseActiveView {
  $mdi = [IntPtr]::Zero
  $c = [MO.U]::GetWindow($main, 5)
  while ($c -ne [IntPtr]::Zero) { if ((ClassNameOf $c) -eq 'MDIClient') { $mdi = $c; break }; $c = [MO.U]::GetWindow($c, 2) }
  if ($mdi -eq [IntPtr]::Zero) { return }
  $child = [MO.U]::SendMessageW($mdi, 0x0229, [IntPtr]::Zero, [IntPtr]::Zero)
  if ($child -eq [IntPtr]::Zero) { return }
  $r = [IntPtr]::Zero
  [void][MO.U]::PostMessageW($child, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) }

$attempt = 0
foreach ($cand in $ordered) {
  $attempt++
  $id = $cand.Id
  Write-Output ''
  Write-Output ("--- attempt {0}/{1}: node id={2} ---" -f $attempt, $ordered.Count, $id)
  $nr = NodeRect $id
  if (-not (Inside $nr)) {
    Write-Output '  the row is not in the pane - scrolling it in with WM_VSCROLL (message-only)'
    $nr = ScrollIntoView $id }
  Write-Output ("  rect=[{0},{1} {2}x{3}]  inside={4}" -f $(if ($nr) { $nr.L } else { 0 }), $(if ($nr) { $nr.T } else { 0 }), $(if ($nr) { $nr.W } else { 0 }), $(if ($nr) { $nr.H } else { 0 }), (Inside $nr))
  if (-not (Inside $nr)) { Write-Output '  still outside the pane - skipping this candidate'; continue }
  if ($SelectOnly) {
    try { $acc.accSelect(3, $id) } catch { }
    Write-Output 'SelectOnly: the node is selected, nothing was opened'; exit 0 }
  $cp = New-Object MO.U+POINT
  $cp.X = $nr.L + [int]($nr.W / 2)
  $cp.Y = $nr.T + [int]($nr.H / 2)
  [void][MO.U]::ScreenToClient($tree, [ref]$cp)
  try { $acc.accSelect(3, $id) } catch { }
  Start-Sleep -Milliseconds 200
  if ($How -eq 'dblclick' -or $How -eq 'auto') {
    Write-Output ("  posting to tree hwnd={0} client ({1},{2}): MOUSEMOVE, LBUTTONDOWN, LBUTTONUP, LBUTTONDBLCLK, LBUTTONUP" -f $tree, $cp.X, $cp.Y)
    [void][MO.U]::PostMessageW($tree, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam $cp.X $cp.Y))
    Start-Sleep -Milliseconds 90
    [void][MO.U]::PostMessageW($tree, $WM_LBUTTONDOWN, [IntPtr]1, (MakeLParam $cp.X $cp.Y))
    Start-Sleep -Milliseconds 40
    [void][MO.U]::PostMessageW($tree, $WM_LBUTTONUP, [IntPtr]::Zero, (MakeLParam $cp.X $cp.Y))
    Start-Sleep -Milliseconds 60
    [void][MO.U]::PostMessageW($tree, $WM_LBUTTONDBLCLK, [IntPtr]1, (MakeLParam $cp.X $cp.Y))
    Start-Sleep -Milliseconds 40
    [void][MO.U]::PostMessageW($tree, $WM_LBUTTONUP, [IntPtr]::Zero, (MakeLParam $cp.X $cp.Y)) }
  if ($How -eq 'default' -or ($How -eq 'auto' -and $attempt -gt 1)) {
    try { $acc.accDoDefaultAction($id); Write-Output '  accDoDefaultAction sent' } catch { Write-Output ('  accDoDefaultAction failed: ' + $_.Exception.Message) } }
  $deadline = (Get-Date).AddMilliseconds($WaitMs)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 150
    if (TitleShowsNode) { break } }
  if (-not (TitleShowsNode)) { Write-Output ("  it did not open (title '{0}')" -f (TitleOf $main)); continue }
  Write-Output ("  opened: title is now '{0}'" -f (TitleOf $main))
  if ($ordered.Count -gt 1) {
    if (HasEditor) { Write-Output '  verified: the opened view contains a Scintilla editor (a real code block)'; exit 0 }
    Write-Output '  this view has NO Scintilla editor -> it is the other node of that name; closing it and trying the next'
    CloseActiveView
    Start-Sleep -Milliseconds 500
    continue }
  exit 0 }

Write-Output ''
Write-Output ("RESULT: could not open '{0}' (title '{1}')" -f $Node, (TitleOf $main))
exit 3

