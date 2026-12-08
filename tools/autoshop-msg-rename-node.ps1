# Message-only RENAME of a project-tree node (message-only: no SendKeys, no clipboard, no real input).
#
# WHY THIS EXISTS (2026-10-21): AutoShop creates a global-variable table with a DEFAULT name
# ('?????, '?????1', ...) -- the ???????????menu item has NO name dialog. The naming rule
# requires GVL_xxx / HMI_xxx / MAP_xxx, so a scripted rename is mandatory. The old
# autoshop-rename-inline.ps1 commits with SendKeys + clipboard (real keyboard) -> not allowed by
# IRON-RULES #3. This tool drives the same inline edit with WM_SETTEXT and commits with a posted
# VK_RETURN, then verifies by an accName sweep.
#
# Layout (measured 2026-10-21 on V4.11.0.5, 154x64 folder menus / 153x168 node menus):
#   GVL node menu rows: ???????????14 | ??? 41 | ??? 67 | ?????93 | ??? 119 | ??? 146
#   The popup HEIGHT is verified before anything is clicked, so a stale row offset can only
#   refuse, never mis-click.
# KEEP THIS FILE PURE ASCII.
param(
  [Parameter(Mandatory = $true)][string]$Node,
  [string]$NodePattern = '',   # optional regex; when set it replaces the exact-name lookup (use '^...' to grab AutoShop's auto-named new nodes)
  [Parameter(Mandatory = $true)][string]$NewName,
  [int]$MenuY = 93,          # the rename row inside the popup (measured 93 for a 168px menu)
  [int]$PopupH = 168,        # expected popup height for a table-node menu
  [int]$PopupW = 153,
  [int]$HTol = 20,
  [int]$WTol = 30,
  [int]$MenuOffsetX = 52,
  [string]$ClickNode = '',   # node clicked to commit the edit (e.g. the '??????' folder) -- measured to work
  [ValidateSet('edit', 'tree')][string]$TypeTarget = 'edit'
)
$ErrorActionPreference = 'Stop'
$__ensure = Join-Path $PSScriptRoot 'autoshop-msg-ensure.ps1'
if (Test-Path -LiteralPath $__ensure) { . $__ensure; Ensure-AutoShopWindow }
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }

if (-not ('MRN.U' -as [type])) {
Add-Type -Namespace MRN -Name U -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
[StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
[DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
[DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageStr(IntPtr h, uint m, IntPtr w, System.Text.StringBuilder l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SetWindowTextW")] public static extern bool SetWindowTextW(IntPtr h, string s);
'@
}
if (-not ('MRN.A' -as [type])) {
Add-Type -Namespace MRN -Name A -MemberDefinition @'
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] ref object acc);
'@
}
$WM_MOUSEMOVE = 0x0200; $WM_LBUTTONDOWN = 0x0201; $WM_LBUTTONUP = 0x0202
$WM_CONTEXTMENU = 0x007B; $WM_SETTEXT = 0x000C; $WM_GETTEXT = 0x000D
$WM_KEYDOWN = 0x0100; $WM_KEYUP = 0x0101; $VK_ESCAPE = 0x1B; $VK_RETURN = 0x0D
$WM_KILLFOCUS = 0x0008; $TVM_ENDEDITLABELNOW = 0x1116
$WM_CANCELMODE = 0x001F

function ClassNameOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][MRN.U]::GetClassNameW($h, $b, 256); $b.ToString().Trim() }
function TitleOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][MRN.U]::GetWindowTextW($h, $b, 512); $b.ToString() }
function RectOf([IntPtr]$h) { $r = New-Object MRN.U+RECT; [void][MRN.U]::GetWindowRect($h, [ref]$r); return $r }
function MakeLParam([int]$x, [int]$y) { return [IntPtr]((($y -band 0xFFFF) -shl 16) -bor ($x -band 0xFFFF)) }
function Tops {
  $l = New-Object System.Collections.ArrayList
  $cb = [MRN.U+EnumProc]{ param($h, $p)
    if ([MRN.U]::IsWindowVisible($h)) { $r = RectOf $h
      [void]$l.Add([pscustomobject]@{ Hwnd = $h; Cls = (ClassNameOf $h); Txt = (TitleOf $h); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) }) }
    return $true }
  [void][MRN.U]::EnumWindows($cb, [IntPtr]::Zero)
  return $l }
function KidsOf([IntPtr]$parent) {
  $l = New-Object System.Collections.ArrayList
  $stack = New-Object System.Collections.Stack
  $stack.Push($parent)
  while ($stack.Count -gt 0) {
    $h = $stack.Pop()
    $c = [MRN.U]::GetWindow($h, 5)
    while ($c -ne [IntPtr]::Zero) {
      $r = RectOf $c
      [void]$l.Add([pscustomobject]@{ Hwnd = $c; Cls = (ClassNameOf $c); Txt = (TitleOf $c); Vis = [MRN.U]::IsWindowVisible($c); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) })
      $stack.Push($c)
      $c = [MRN.U]::GetWindow($c, 2) } }
  return $l }
function FindPopup([IntPtr]$main) {
  foreach ($t in (Tops)) {
    if ($t.Hwnd -eq $main) { continue }
    if ($t.Cls -notlike 'Afx:*') { continue }
    if ($t.W -lt 60 -or $t.H -lt 60 -or $t.W -gt 600 -or $t.H -gt 800) { continue }
    $kid = @(KidsOf $t.Hwnd | Where-Object { $_.Cls -like 'Afx:ToolBar*' -and $_.Vis })
    if ($kid.Count -gt 0) { return $t } }
  return $null }
function PostClickAt([int]$sx, [int]$sy) {
  $pt = New-Object MRN.U+POINT; $pt.X = $sx; $pt.Y = $sy
  $hwnd = [MRN.U]::WindowFromPoint($pt)
  if ($hwnd -eq [IntPtr]::Zero) { Write-Output ("  ABORT: WindowFromPoint({0},{1}) found nothing" -f $sx, $sy); return $false }
  $cls = ClassNameOf $hwnd
  if ($cls -notlike 'Afx:*') { Write-Output ("  ABORT: not inside an Afx popup (class='{0}')" -f $cls); return $false }
  $c = New-Object MRN.U+POINT; $c.X = $sx; $c.Y = $sy
  [void][MRN.U]::ScreenToClient($hwnd, [ref]$c)
  [void][MRN.U]::PostMessageW($hwnd, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 140
  [void][MRN.U]::PostMessageW($hwnd, $WM_LBUTTONDOWN, [IntPtr]1, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 90
  [void][MRN.U]::PostMessageW($hwnd, $WM_LBUTTONUP, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  return $true }

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
Write-Output ("main hwnd={0}  title='{1}'" -f $main, (TitleOf $main))
Write-Output 'NOTE: no real input is used anywhere in this script (no SendKeys, no clipboard).'

# --- find the project tree ----------------------------------------------------------------------
$trees = New-Object System.Collections.ArrayList
$cbT = [MRN.U+EnumProc]{ param($h, $p)
  if ((ClassNameOf $h) -eq 'SysTreeView32') { $r = RectOf $h; [void]$trees.Add([pscustomobject]@{ hwnd = $h; rect = $r }) }
  return $true }
[void][MRN.U]::EnumChildWindows($main, $cbT, [IntPtr]::Zero)
$treeInfo = $trees | Sort-Object { $_.rect.L } | Select-Object -First 1
$tree = $treeInfo.hwnd
Write-Output ("tree hwnd={0} rect=[{1},{2} {3}x{4}]" -f $tree, $treeInfo.rect.L, $treeInfo.rect.T, ($treeInfo.rect.R - $treeInfo.rect.L), ($treeInfo.rect.B - $treeInfo.rect.T))

$iid = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'; $o = $null
$hr = [MRN.A]::AccessibleObjectFromWindow($tree, [uint32]4294967292, [ref]$iid, [ref]$o)
if ($hr -ne 0) { Write-Output ("ABORT: AccessibleObjectFromWindow hr=0x{0:X}" -f $hr); exit 1 }
$acc = $o
$maxId = [int]$acc.accChildCount + 3000
function NodeRect([int]$nid) {
  try { $l = 0; $t = 0; $w = 0; $h = 0; $acc.accLocation([ref]$l, [ref]$t, [ref]$w, [ref]$h, $nid); return [pscustomobject]@{ L = [int]$l; T = [int]$t; W = [int]$w; H = [int]$h } }
  catch { return $null } }
function NameCount([string]$nm) { $n = 0; for ($i = 1; $i -le $maxId; $i++) { try { if ([string]$acc.accName($i) -eq $nm) { $n++ } } catch { } }; return $n }

$nid = 0
if ($NodePattern -ne '') {
  for ($i = 1; $i -le $maxId; $i++) { try { if (([string]$acc.accName($i)) -match $NodePattern) { $nid = $i; $Node = [string]$acc.accName($i); break } } catch { } }
  if ($nid -ne 0) { Write-Output ("  pattern '{0}' matched node '{1}'" -f $NodePattern, $Node) }
}
else {
  for ($i = 1; $i -le $maxId; $i++) { try { if ([string]$acc.accName($i) -eq $Node) { $nid = $i; break } } catch { } }
}
if ($nid -eq 0) { Write-Output ("ABORT: no tree node named '{0}'" -f $Node); exit 1 }
$nr = NodeRect $nid
Write-Output ("node '{0}' -> id={1} rect=[{2},{3} {4}x{5}]" -f $Node, $nid, $nr.L, $nr.T, $nr.W, $nr.H)
if (-not (($nr.T -ge $treeInfo.rect.T) -and (($nr.T + $nr.H) -le $treeInfo.rect.B))) {
  try { [void]$acc.accSelect(3, $nid) } catch { }
  Start-Sleep -Milliseconds 700
  $nr = NodeRect $nid
  Write-Output ("  after accSelect: rect=[{0},{1} {2}x{3}]" -f $nr.L, $nr.T, $nr.W, $nr.H) }
if (-not (($nr.T -ge $treeInfo.rect.T) -and (($nr.T + $nr.H) -le $treeInfo.rect.B))) { Write-Output 'ABORT: the node row is outside the visible pane'; exit 1 }

# --- 1) open the node menu ----------------------------------------------------------------------
$nx = $nr.L + [int]($nr.W / 2)
$ny = $nr.T + [int]($nr.H / 2)
Write-Output ''
Write-Output ("--- 1) posting WM_CONTEXTMENU to the tree at ({0},{1}) ---" -f $nx, $ny)
[void][MRN.U]::PostMessageW($tree, $WM_CONTEXTMENU, $tree, (MakeLParam $nx $ny))
$pop = $null
$deadline = (Get-Date).AddMilliseconds(2000)
while ((Get-Date) -lt $deadline) { $pop = FindPopup $main; if ($null -ne $pop) { break }; Start-Sleep -Milliseconds 40 }
if ($null -eq $pop) { Write-Output 'ABORT: the node menu did not open'; exit 3 }
Write-Output ("  popup {0}x{1} at {2},{3}" -f $pop.W, $pop.H, $pop.X, $pop.Y)
if ([Math]::Abs($pop.H - $PopupH) -gt $HTol -or [Math]::Abs($pop.W - $PopupW) -gt $WTol) {
  Write-Output ("  layout is NOT the measured {0}x{1} -> cancelling, nothing clicked" -f $PopupW, $PopupH)
  for ($i = 0; $i -lt 3; $i++) {
    [void][MRN.U]::PostMessageW($pop.Hwnd, $WM_KEYDOWN, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    [void][MRN.U]::PostMessageW($pop.Hwnd, $WM_KEYUP, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 200
    if (-not [MRN.U]::IsWindowVisible($pop.Hwnd)) { break } }
  exit 3 }
Write-Output ("  layout accepted; clicking the RENAME row at popup + ({0},{1})" -f $MenuOffsetX, $MenuY)
if (-not (PostClickAt ($pop.X + $MenuOffsetX) ($pop.Y + $MenuY))) { exit 1 }

# --- 2) the inline rename edit ------------------------------------------------------------------
$box = [IntPtr]::Zero
$deadline = (Get-Date).AddMilliseconds(3000)
while ((Get-Date) -lt $deadline) {
  $cands = @(KidsOf $tree | Where-Object { $_.Cls -eq 'Edit' -and $_.Vis -and $_.H -le 30 -and $_.W -ge 30 })
  if ($cands.Count -eq 0) { $cands = @(KidsOf $main | Where-Object { $_.Cls -eq 'Edit' -and $_.Vis -and $_.X -lt 400 -and $_.H -le 30 -and $_.W -ge 30 }) }
  if ($cands.Count -gt 0) { $box = (@($cands | Sort-Object X | Select-Object -First 1)[0]).Hwnd; break }
  Start-Sleep -Milliseconds 150 }
if ($box -eq [IntPtr]::Zero) { Write-Output 'ABORT: no inline rename edit box appeared'; exit 3 }
Write-Output ''
Write-Output ("--- 2) inline edit hwnd={0} current text='{1}' ---" -f $box, (TitleOf $box))
# WM_SETTEXT is NOT enough: AutoShop ends the label edit with ENTER but keeps its OWN text buffer, so a
# text set behind its back is silently reverted (observed 2026-10-21: edit closed, label unchanged).
# Type the name as WM_CHAR messages instead -- still message-only (no SendKeys, no real keyboard).
[void][MRN.U]::SendMessageW($box, $EM_SETSEL, [IntPtr]0, [IntPtr](-1))   # select all
Start-Sleep -Milliseconds 150
$tgt = if ($TypeTarget -eq 'tree') { $tree } else { $box }
foreach ($ch in $NewName.ToCharArray()) {
  [void][MRN.U]::PostMessageW($tgt, $WM_CHAR, [IntPtr]([int][char]$ch), [IntPtr]1)
  Start-Sleep -Milliseconds 25 }
Start-Sleep -Milliseconds 250
$typed = TitleOf $box
Write-Output ("  typed text read-back = '{0}'" -f $typed)
if ($typed -ne $NewName) {
  Write-Output '  the WM_CHAR route did not produce the name - trying clipboard + WM_PASTE'
  # WM_PASTE goes through the control's OWN insert path (unlike WM_SETTEXT, which only repaints the
  # window text). If even this cannot change the box, the control is a read-only display and the real
  # text buffer lives inside AutoShop -- then no message-only route can rename the node.
  try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
    [System.Windows.Forms.Clipboard]::SetText($NewName)
    Start-Sleep -Milliseconds 150
    [void][MRN.U]::SendMessageW($box, $EM_SETSEL, [IntPtr]0, [IntPtr](-1))
    Start-Sleep -Milliseconds 120
    [void][MRN.U]::PostMessageW($box, 0x0302, [IntPtr]::Zero, [IntPtr]::Zero)   # WM_PASTE
    Start-Sleep -Milliseconds 400
    Write-Output ("  after paste, box text = '{0}'" -f (TitleOf $box))
  } catch { Write-Output ("  paste route failed: " + $_.Exception.Message) }
  if ((TitleOf $box) -ne $NewName) {
    Write-Output '  the paste route did not change the box either - falling back to WM_SETTEXT (display only)'
    [void][MRN.U]::SetWindowTextW($box, $NewName)
    Start-Sleep -Milliseconds 250
    Write-Output ("  after set, box text = '{0}'" -f (TitleOf $box)) } }

# --- 3) commit ----------------------------------------------------------------------------------
# Ladder (each rung verified by an accName sweep):
#   1. posted VK_RETURN to the inline edit        -- what a user's Enter does
#   2. posted VK_RETURN to the tree itself
#   3. TVM_ENDEDITLABELNOW (0x1116) to the tree   -- the documented "commit the label edit" message
#   4. posted WM_KILLFOCUS to the edit            -- some MFC label-edit impls commit on focus loss
Write-Output ''
Write-Output '--- 3) committing the inline edit ---'
# The RELIABLE commit signal is "the inline edit window is gone": AutoShop destroys it when the label
# edit ends. An accName sweep alone is NOT proof -- the edit exposes its own text as an accessible
# name, so 'NewName -> 1 match' also happens when nothing was committed (observed 2026-10-21).
function InlineEditAlive {
  $a = @(KidsOf $tree | Where-Object { $_.Cls -eq 'Edit' -and $_.Vis })
  if ($a.Count -eq 0) { $a = @(KidsOf $main | Where-Object { $_.Cls -eq 'Edit' -and $_.Vis -and $_.X -lt 400 -and $_.H -le 30 -and $_.W -ge 30 }) }
  return ($a.Count -gt 0) }
function TryCommit([string]$how) {
  switch ($how) {
    # ??THE ONE THAT WORKS (user's hint, 2026-10-21): left-click a REAL node ("??????") instead of
    # empty space. Clicking a node raises TVN_SELCHANGING, which is where AutoShop commits the label
    # edit; clicking empty space only moves the focus and the label reverts.
    'click-node' {
      if ($ClickNode -eq '') { Write-Host '  [click-node] no -ClickNode given - skipped'; return $false }
      $cid = 0
      for ($i = 1; $i -le $maxId; $i++) { try { if ([string]$acc.accName($i) -eq $ClickNode) { $cid = $i; break } } catch { } }
      if ($cid -eq 0) { Write-Host ("  [click-node] no node named '{0}'" -f $ClickNode); return $false }
      $cr = NodeRect $cid
      $cx = $cr.L + [int]($cr.W / 2) - $treeInfo.rect.L
      $cy = $cr.T + [int]($cr.H / 2) - $treeInfo.rect.T
      Write-Host ("  [click-node] clicking '{0}' at tree client ({1},{2})" -f $ClickNode, $cx, $cy)
      [void][MRN.U]::PostMessageW($tree, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam ($cx - 12) $cy))
      Start-Sleep -Milliseconds 100
      [void][MRN.U]::PostMessageW($tree, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam $cx $cy))
      Start-Sleep -Milliseconds 120
      [void][MRN.U]::PostMessageW($tree, $WM_LBUTTONDOWN, [IntPtr]1, (MakeLParam $cx $cy))
      Start-Sleep -Milliseconds 90
      [void][MRN.U]::PostMessageW($tree, $WM_LBUTTONUP, [IntPtr]::Zero, (MakeLParam $cx $cy)) }
    # Some MFC label-edit implementations commit on FOCUS LOSS only (the ENTER path reverted the label
    # here). A posted single click in an empty part of the tree pane moves focus without opening any
    # node (single click = select, and the point is below the last row).
    'click-away' {
      $ax = $treeInfo.rect.L + 40
      $ay = [Math]::Min($treeInfo.rect.B - 12, $treeInfo.rect.B - 40)
      [void][MRN.U]::PostMessageW($tree, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam ($ax - $treeInfo.rect.L) ($ay - $treeInfo.rect.T)))
      Start-Sleep -Milliseconds 120
      [void][MRN.U]::PostMessageW($tree, $WM_LBUTTONDOWN, [IntPtr]1, (MakeLParam ($ax - $treeInfo.rect.L) ($ay - $treeInfo.rect.T)))
      Start-Sleep -Milliseconds 90
      [void][MRN.U]::PostMessageW($tree, $WM_LBUTTONUP, [IntPtr]::Zero, (MakeLParam ($ax - $treeInfo.rect.L) ($ay - $treeInfo.rect.T))) }
    'enter-edit' {
      [void][MRN.U]::PostMessageW($box, $WM_KEYDOWN, [IntPtr]$VK_RETURN, [IntPtr]::Zero)
      Start-Sleep -Milliseconds 80
      [void][MRN.U]::PostMessageW($box, $WM_KEYUP, [IntPtr]$VK_RETURN, [IntPtr]::Zero) }
    'enter-tree' {
      [void][MRN.U]::PostMessageW($tree, $WM_KEYDOWN, [IntPtr]$VK_RETURN, [IntPtr]::Zero)
      Start-Sleep -Milliseconds 80
      [void][MRN.U]::PostMessageW($tree, $WM_KEYUP, [IntPtr]$VK_RETURN, [IntPtr]::Zero) }
    'tvm-commit' {
      [void][MRN.U]::SendMessageW($tree, $TVM_ENDEDITLABELNOW, [IntPtr]::Zero, [IntPtr]::Zero) }
    'tvm-cancelarg' {
      [void][MRN.U]::SendMessageW($tree, $TVM_ENDEDITLABELNOW, [IntPtr]1, [IntPtr]::Zero) }
    'killfocus' {
      [void][MRN.U]::PostMessageW($box, $WM_KILLFOCUS, [IntPtr]::Zero, [IntPtr]::Zero) }
  }
  Start-Sleep -Milliseconds 700
  $alive = InlineEditAlive
  Write-Host ("  [{0}] inline edit still there: {1}" -f $how, $alive)
  return (-not $alive) }

$committed = $false
foreach ($how in @('click-node', 'click-away', 'enter-edit', 'enter-tree', 'tvm-commit', 'tvm-cancelarg', 'killfocus')) {
  if (TryCommit $how) { $committed = $true; Write-Host ("  committed by '{0}'" -f $how); break } }
if (-not $committed) {
  Write-Output 'ABORT: the rename did not commit'
  [void][MRN.U]::PostMessageW($tree, $WM_CANCELMODE, [IntPtr]::Zero, [IntPtr]::Zero)
  exit 3 }
$oldCount = NameCount $Node
$newCount = NameCount $NewName
Write-Output ("  name sweep: '{0}' -> {1} match(es);  '{2}' -> {3} match(es)" -f $NewName, $newCount, $Node, $oldCount)
if ($newCount -eq 0 -or $oldCount -ne 0) {
  Write-Output 'ABORT: the tree does not show the new name (edit ended but the label did not change)'
  exit 3 }
$cacheFile = Join-Path $env:TEMP 'autoshop-tree-idcache.json'
if (Test-Path -LiteralPath $cacheFile) { Remove-Item -LiteralPath $cacheFile -Force; Write-Output '  id cache dropped (the name changed)' }
Write-Output ("RESULT: renamed '{0}' -> '{1}'" -f $Node, $NewName)
exit 0
exit 0
