# DELETE a PROJECT-TREE node in AutoShop (block / subprogram / struct / whatever the tree allows).
#
# WHY IT LOOKS LIKE THIS (all measured on this machine, 2026-09-21; see the autoshop-uia skill):
#   * The tree node is located by MSAA id, never by walking rows: a node scrolled out of view is NOT
#     realized, accLocation then returns nonsense (measured y=-1712) and a click lands on a NEIGHBOUR
#     row. Deleting the wrong block is not a recoverable mistake, so the row is verified twice:
#     accSelect first, then accLocation again, then a bounds check against the tree pane, then
#     accFocus must equal the target name. Any mismatch = refuse to click.
#   * The node context menu is an MFC popup (class 'Afx:00400000:800:...', NOT '#32768'), UIA exposes
#     no items, so the row is clicked by OFFSET. Measured on this build (skill 42):
#         popup 105x142 at the right-click point, rows every 26 px:
#         删除 +15 | 打开 +41 | 重命名 +67 | 复制 +93 | 粘贴 +121        x = popup.X + 52
#     The popup height is checked before clicking (a different menu => different layout => refuse),
#     which is what makes a hard-coded offset safe here.
#   * Deleting renumbers the MSAA ids of everything below the deleted node, so the id cache
#     (%TEMP%\autoshop-tree-idcache.json) MUST be dropped afterwards -- otherwise the next open_node
#     would "hit" a stale id and open the wrong block. This script deletes it on success.
#
# It NEVER invents a confirmation: -ConfirmDelete must be passed explicitly to answer a prompt that
# the deletion itself raised. Any button it presses is printed with its text.
# KEEP PURE ASCII.
param(
  [Parameter(Mandatory=$true)][string]$Node,
  [int]$NodeId = 0,                    # MSAA id (from the cache) -- then the name is only re-verified
  [int]$MenuOffsetX = 52,
  [int]$DeleteOffsetY = 0,             # 0 = look the row up in the measured table below
  [int]$ExpectedMenuH = 0,             # 0 = accept any height that is in the table
  [int]$MenuHTolerance = 20,
  [switch]$ConfirmDelete,
  [int]$MaxId = 0,
  [string]$Shot = ''
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$swAll = [System.Diagnostics.Stopwatch]::StartNew()
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }

if (-not ('DL.U' -as [type])) {
Add-Type -Namespace DL -Name U -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, int e);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr h);
[DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr h, IntPtr dc);
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
[DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleDC(IntPtr dc);
[DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
[DllImport("gdi32.dll")] public static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
[DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr o);
[DllImport("gdi32.dll")] public static extern bool DeleteDC(IntPtr dc);
public struct RECT { public int Left, Top, Right, Bottom; }
'@
}
if (-not ('DL.A' -as [type])) {
Add-Type -Namespace DL -Name A -MemberDefinition @'
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] ref object acc);
'@
}
$LD = 0x02; $LU = 0x04; $RD = 0x08; $RU = 0x10
function ClsOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][DL.U]::GetClassNameW($h,$b,256); $b.ToString().Trim() }
function TxtOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][DL.U]::GetWindowTextW($h,$b,512); $b.ToString() }
function RectOf([IntPtr]$h) { $r = New-Object DL.U+RECT; [void][DL.U]::GetWindowRect($h, [ref]$r); return $r }
function ClickRaw([int]$x,[int]$y,[uint32]$down,$up) {
  [void][DL.U]::SetCursorPos($x,$y); Start-Sleep -Milliseconds 150
  [DL.U]::mouse_event($down,0,0,0,0); Start-Sleep -Milliseconds 70; [DL.U]::mouse_event($up,0,0,0,0) }
function TopWindows {
  $l = New-Object System.Collections.ArrayList
  $cb = [DL.U+EnumProc]{ param($h,$p) if ([DL.U]::IsWindowVisible($h)) { $r = RectOf $h
      [void]$l.Add([pscustomobject]@{ Hwnd=$h; Cls=(ClsOf $h); X=$r.Left; Y=$r.Top; W=($r.Right-$r.Left); H=($r.Bottom-$r.Top); Text=(TxtOf $h) }) }
    return $true }
  [void][DL.U]::EnumWindows($cb, [IntPtr]::Zero); return $l }
function Dialogs { return @((TopWindows) | Where-Object { $_.Cls -eq '#32770' }) }
function Wait-Until([scriptblock]$Cond,[int]$MaxMs,[int]$StepMs=80,[string]$What='the condition') {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($true) {
    $ok = $false
    try { $ok = [bool](& $Cond) } catch { $ok = $false }
    if ($ok) { Write-Output ("    waited {0} ms for {1}" -f $sw.ElapsedMilliseconds, $What); return }
    if ($sw.ElapsedMilliseconds -ge $MaxMs) {
      Write-Output ("    TIMEOUT after {0} ms waiting for {1} (cap {2} ms)" -f $sw.ElapsedMilliseconds, $What, $MaxMs); return
    }
    Start-Sleep -Milliseconds $StepMs
  }
}
function SavePng([IntPtr]$hwnd,[int]$w,[int]$h,[string]$path) {
  $hs=[DL.U]::GetDC([IntPtr]::Zero); $hm=[DL.U]::CreateCompatibleDC($hs); $hb=[DL.U]::CreateCompatibleBitmap($hs,$w,$h)
  $ho=[DL.U]::SelectObject($hm,$hb); $ok=[DL.U]::PrintWindow($hwnd,$hm,2); if(-not $ok){$ok=[DL.U]::PrintWindow($hwnd,$hm,0)}
  $img=[System.Drawing.Image]::FromHbitmap($hb); $img.Save($path,[System.Drawing.Imaging.ImageFormat]::Png); $img.Dispose()
  [void][DL.U]::SelectObject($hm,$ho); [void][DL.U]::DeleteObject($hb); [void][DL.U]::DeleteDC($hm); [void][DL.U]::ReleaseDC([IntPtr]::Zero,$hs)
  return $ok }

# --- main window + project tree (the LEFTMOST SysTreeView32) ------------------------------------
$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
Write-Output ("main hwnd={0}  title='{1}'" -f $main, (TxtOf $main))
[void][DL.U]::SetCursorPos(1500, 900); Start-Sleep -Milliseconds 200

$trees = New-Object System.Collections.ArrayList
$cbT = [DL.U+EnumProc]{ param($h,$p)
  if ((ClsOf $h) -eq 'SysTreeView32') { $r = RectOf $h; [void]$trees.Add([pscustomobject]@{ hwnd=$h; rect=$r }) }
  return $true }
[void][DL.U]::EnumChildWindows($main, $cbT, [IntPtr]::Zero)
if ($trees.Count -eq 0) { throw 'no SysTreeView32 found' }
$treeInfo = $trees | Sort-Object { $_.rect.Left } | Select-Object -First 1
$tree = $treeInfo.hwnd
Write-Output ("tree hwnd={0} rect={{ {1},{2} {3}x{4} }}  (of {5} candidates)" -f $tree, $treeInfo.rect.Left, $treeInfo.rect.Top, ($treeInfo.rect.Right-$treeInfo.rect.Left), ($treeInfo.rect.Bottom-$treeInfo.rect.Top), $trees.Count)

$OBJID_CLIENT = [uint32]4294967292
$iid = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'; $o = $null
$hr = [DL.A]::AccessibleObjectFromWindow($tree, $OBJID_CLIENT, [ref]$iid, [ref]$o)
if ($hr -ne 0) { throw ("AccessibleObjectFromWindow failed hr=0x{0:X}" -f $hr) }
$acc = $o
# ★ MEASURED 2026-09-21: accName(1) is NOT always readable. Switching the open project inside the same
#   AutoShop process RENUMBERS the tree's children (in this project the first node is id=288), and
#   accName(1) then throws "Value does not fall within the expected range" -- which used to kill the whole
#   script from what was only meant to be a sanity print. Probe a few ids and carry on regardless.
$__live = ''
foreach ($__i in @(1, 100, 200, 288, 300, 400)) {
  try { $__n = [string]$acc.accName($__i); if ($__n -ne '') { $__live = ("accName({0})='{1}'" -f $__i, $__n); break } } catch { }
}
if ($__live -eq '') { $__live = '(no readable id among the probes; harmless)' }
Write-Output ("MSAA live: {0}" -f $__live)

function Count-NodeName {
  $n = 0
  $sweepMax = $MaxId
  if ($sweepMax -le 0) { $sweepMax = [int]$acc.accChildCount + 3000 }
  for ($i = 1; $i -le $sweepMax; $i++) {
    try { if ([string]$acc.accName($i) -eq $Node) { $n++ } } catch { }
  }
  return $n
}

# --- resolve the node ---------------------------------------------------------------------------
$maxId = $MaxId
if ($maxId -le 0) { $maxId = [int]$acc.accChildCount + 3000 }
$id = -1
$cacheFile = Join-Path $env:TEMP 'autoshop-tree-idcache.json'
if ($NodeId -gt 0) {
  $nmGiven = ''
  try { $nmGiven = [string]$acc.accName($NodeId) } catch { }
  if ($nmGiven -ne $Node) { throw ("id {0} holds '{1}', expected '{2}' - refusing" -f $NodeId, $nmGiven, $Node) }
  $id = $NodeId
  Write-Output ("id given by the caller: {0} -> '{1}'" -f $NodeId, $nmGiven)
}
if ($id -lt 0 -and (Test-Path -LiteralPath $cacheFile)) {
  try {
    $cj = [System.IO.File]::ReadAllText($cacheFile, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
    if ([IntPtr]$cj.tree -eq $tree) {
      $cid = [int]$cj.names.$Node
      if ($cid -gt 0) {
        $nm = ''
        try { $nm = [string]$acc.accName($cid) } catch { }
        if ($nm -eq $Node) { $id = $cid; Write-Output ("id cache HIT: '{0}' -> id={1}  (sweep of {2} ids skipped)" -f $Node, $cid, $maxId) }
        else { Write-Output ("id cache stale: id={0} holds '{1}' -> full sweep" -f $cid, $nm) }
      }
    } else { Write-Output 'id cache belongs to another tree hwnd -> full sweep' }
  } catch { Write-Output ('id cache unreadable (' + $_.Exception.Message + ') -> full sweep') }
}
if ($id -lt 0) {
  $swS = [System.Diagnostics.Stopwatch]::StartNew()
  for ($i = 1; $i -le $maxId; $i++) {
    $n = ''
    try { $n = [string]$acc.accName($i) } catch { continue }
    if ($n -eq $Node) { $id = $i; break }
  }
  Write-Output ("sweep of {0} ids took {1} ms" -f $maxId, $swS.ElapsedMilliseconds)
}
if ($id -lt 0) { throw ("node '{0}' not found in the tree - nothing to delete (already gone?)" -f $Node) }
Write-Output ("target '{0}' id={1}" -f $Node, $id)

# --- select it and make sure the click will land on THAT row ------------------------------------
[void][DL.U]::SetForegroundWindow($main); Start-Sleep -Milliseconds 200
$fx = $treeInfo.rect.Left + 20
$fy = $treeInfo.rect.Top + [int](($treeInfo.rect.Bottom - $treeInfo.rect.Top) / 2)
[void][DL.U]::SetCursorPos($fx, $fy); Start-Sleep -Milliseconds 120
[DL.U]::mouse_event($LD,0,0,0,0); [DL.U]::mouse_event($LU,0,0,0,0)
Start-Sleep -Milliseconds 300
try { $acc.accSelect(3, [int]$id) } catch { Write-Output ('accSelect failed: ' + $_.Exception.Message) }
Start-Sleep -Milliseconds 350
$l=[int]0;$t=[int]0;$w=[int]0;$hh=[int]0
[void]$acc.accLocation([ref]$l,[ref]$t,[ref]$w,[ref]$hh,$id)
$sel = ''
try { $sel = [string]$acc.accName([int]$acc.accFocus) } catch { }
Write-Output ("node rect=({0},{1} {2}x{3})  accFocus='{4}'" -f $l,$t,$w,$hh,$sel)
if ($hh -le 0 -or $t -lt $treeInfo.rect.Top -or ($t + $hh) -gt $treeInfo.rect.Bottom) {
  throw ("the row is not inside the tree pane (y={0} h={1}, pane {2}..{3}) - refusing to click" -f $t, $hh, $treeInfo.rect.Top, $treeInfo.rect.Bottom)
}
if ($sel -ne $Node) { throw ("the tree's focused node is '{0}', expected '{1}' - refusing to click" -f $sel, $Node) }

# --- right-click -> 删除 -------------------------------------------------------------------------
$before = TopWindows; $beforeIds = @($before | ForEach-Object { $_.Hwnd })
$rx = $l + 40; $ry = $t + [int]($hh/2)
Write-Output ("right-clicking '{0}' at ({1},{2})" -f $Node, $rx, $ry)
ClickRaw $rx $ry $RD $RU
Wait-Until { @((TopWindows) | Where-Object { $beforeIds -notcontains $_.Hwnd }).Count -gt 0 } 2500 80 'the tree context-menu popup'
$popup = @((TopWindows) | Where-Object { $beforeIds -notcontains $_.Hwnd } | Sort-Object { -($_.W * $_.H) })
if ($popup.Count -eq 0) { throw 'right-click raised no context menu' }
$p = $popup[0]
Write-Output ("popup class='{0}' {1}x{2} at {3},{4}" -f $p.Cls, $p.W, $p.H, $p.X, $p.Y)
# ★ MEASURED 2026-09-21: the tree menu is NOT the same for every node type -- both the item SET and the
#   row ORDER change, so "删除 is the first row" is simply wrong for blocks:
#     105x142 struct leaf      : 删除 +15  (打开 打开/复制/粘贴/删除/重命名          -- 删除 is row 1)
#     272x... subprogram (SBR_): 删除 +93  (打开/复制/粘贴/删除/重命名/属性/…        -- 删除 is row 4)
#     246x... FB               : 删除 +119 (打开/复制/粘贴/重命名/删除/导出FB/…     -- 删除 is row 5)
#   ⇒ the row is looked up by the MEASURED popup height; anything unknown is refused rather than guessed.
#   (The guard already paid off: it refused on SBR_气缸/FB_气缸 instead of clicking 打开 or 重命名.)
$menuTable = @{ 142 = 15; 246 = 119; 272 = 93 }
$dy = 0; $knownH = 0
if ($DeleteOffsetY -gt 0) {
  $dy = $DeleteOffsetY; $knownH = $ExpectedMenuH
  Write-Output ("  row offset given by the caller: +{0} (menu height {1})" -f $dy, $knownH)
} else {
  foreach ($k in ($menuTable.Keys | Sort-Object)) {
    if ([Math]::Abs($p.H - $k) -le $MenuHTolerance) { $dy = $menuTable[$k]; $knownH = $k; break }
  }
}
if ($dy -le 0) {
  if ($Shot -ne '') { [void](SavePng $p.Hwnd $p.W $p.H $Shot) }
  [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
  throw ("popup height {0} is not in the measured menu table (142/246/272 +/-{1}) - a DIFFERENT menu is open, refusing to guess the row (PNG: {2})" -f $p.H, $MenuHTolerance, $Shot)
}
$cx = $p.X + $MenuOffsetX; $cy = $p.Y + $dy
Write-Output ("menu matched the measured height {0} -> 删除 at popup + {1},{2} ; clicking ({3},{4})" -f $knownH, $MenuOffsetX, $dy, $cx, $cy)
ClickRaw $cx $cy $LD $LU

# --- what happened? ------------------------------------------------------------------------------
Wait-Until { @(Dialogs).Count -gt 0 } 1500 60 'either a confirmation prompt or nothing (a silent delete is the normal case)'
$pressed = 0
foreach ($d in (Dialogs)) {
  Write-Output ("  dialog '{0}' {{ {1},{2} {3}x{4} }}" -f (TxtOf $d.Hwnd), $d.X, $d.Y, $d.W, $d.H)
  $kids = New-Object System.Collections.ArrayList
  $cb5 = [DL.U+EnumProc]{ param($h,$p) if ([DL.U]::IsWindowVisible($h)) { [void]$kids.Add($h) }; return $true }
  [void][DL.U]::EnumChildWindows($d.Hwnd, $cb5, [IntPtr]::Zero)
  $btns = New-Object System.Collections.ArrayList
  foreach ($k in $kids) {
    if ((ClsOf $k) -eq 'Button') { $r = RectOf $k; [void]$btns.Add([pscustomobject]@{ H=$k; T=(TxtOf $k); L=$r.Left; Tp=$r.Top; W=($r.Right-$r.Left); Ht=($r.Bottom-$r.Top) }) }
  }
  foreach ($k in $kids) { $tt = TxtOf $k; if ($tt -ne '') { Write-Output ("      {0} '{1}'" -f (ClsOf $k), $tt) } }
  if ($btns.Count -eq 0) { Write-Output '      no buttons found - LEAVING THE BOX ALONE'; continue }
  # the affirmative button: 是(&Y) preferred, else 确定, else the LEFTMOST (Windows puts the default
  # action first in these AutoShop boxes). Only pressed when the caller said -ConfirmDelete.
  $yesTxt = [string][char]0x662F; $okTxt = [string][char]0x786E + [string][char]0x5B9A
  $pick = @($btns | Where-Object { $_.T -like ('*' + $yesTxt + '*') } | Sort-Object L | Select-Object -First 1)
  if ($pick.Count -eq 0) { $pick = @($btns | Where-Object { $_.T -like ('*' + $okTxt + '*') } | Sort-Object L | Select-Object -First 1) }
  if ($pick.Count -eq 0) { $pick = @($btns | Sort-Object L | Select-Object -First 1) }
  if (-not $ConfirmDelete) {
    Write-Output ("      the box offers '{0}' - NOT pressing it (no -ConfirmDelete). Answer it and re-run." -f $pick[0].T)
    continue
  }
  $_bl = [int]$pick[0].L; $_br = [int]$pick[0].L + [int]$pick[0].W      # Left / Right, in screen px
  $_cx = [int]((($_bl + $_br) / 2)); $_cy = [int]$pick[0].Tp + [int]($pick[0].Ht / 2)
  Write-Output ("      button rect = ({0},{1} {2}x{3}) -> centre ({4},{5})" -f $_bl, $pick[0].Tp, $pick[0].W, $pick[0].Ht, $_cx, $_cy)
  Write-Output ("      pressing '{0}' at ({1},{2})" -f $pick[0].T, $_cx, $_cy)
  ClickRaw $_cx $_cy $LD $LU
  $pressed++
  Wait-Until { -not (@(Dialogs) | Where-Object { $_.Hwnd -eq $d.Hwnd }) } 2000 60 'the prompt to close'
}
if ($pressed -gt 0) { Write-Output ("  pressed {0} confirmation button(s)" -f $pressed) }

# --- verify by NAME, not by id (ids below the deleted node all shift by one) ---------------------
Start-Sleep -Milliseconds 300
$stillThere = Count-NodeName
Write-Output ("verification: the tree now contains {0} node(s) named '{1}'" -f $stillThere, $Node)
if ($stillThere -eq 0) {
  Write-Output 'DELETED (the name is gone from the tree)'
  try {
    if (Test-Path -LiteralPath $cacheFile) { Remove-Item -LiteralPath $cacheFile -Force; Write-Output 'id cache dropped (deleting renumbers every id below this node)' }
  } catch { Write-Output ('could not drop the id cache: ' + $_.Exception.Message) }
  Write-Output ("### delete script wall time: {0} ms" -f $swAll.ElapsedMilliseconds)
  [void][DL.U]::SetCursorPos(1500, 900)
  exit 0
}
Write-Output '*** NOT DELETED: the name is still in the tree ***'
if ($Shot -ne '') { Write-Output ("  (screenshot: {0})" -f $Shot) }
Write-Output ("### delete script wall time: {0} ms" -f $swAll.ElapsedMilliseconds)
[void][DL.U]::SetCursorPos(1500, 900)
exit 3
