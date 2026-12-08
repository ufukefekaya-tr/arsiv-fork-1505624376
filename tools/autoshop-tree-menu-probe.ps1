# PROBE: right-click a PROJECT-TREE node and report the context-menu popup (class, size, position) plus a
# PNG of it, so the 删除 row offset can be measured the same way the grid menu's 导入/导出 offsets were.
#
# WHY A SEPARATE SCRIPT (and why it is allowed to run outside the MCP): this is a one-off COORDINATE
# RE-MEASUREMENT -- the kind of job the workspace rules explicitly exempt from the "everything through the
# MCP" rule, because no MCP tool can do it. It changes NOTHING: it opens the menu, photographs it, and
# presses ESC. The menu row it measures is later used by the (MCP-wrapped) delete flow.
#
# The node is located by MSAA id -- the same id cache autoshop-open-node.ps1 keeps warm
# (%TEMP%\autoshop-tree-idcache.json) -- so this never walks or scrolls the tree.
# KEEP PURE ASCII.
param(
  [string]$Node = '',
  [int]$NodeId = 0,                 # MSAA id straight from the cache -- avoids passing a Chinese name on the
                                # command line (the name/encoding route has bitten us before)
  [string]$Shot = '',
  [int]$MaxId = 0
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }

if (-not ('PR.U' -as [type])) {
Add-Type -Namespace PR -Name U -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, int e);
[DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr h);
[DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr h, IntPtr dc);
[DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleDC(IntPtr dc);
[DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
[DllImport("gdi32.dll")] public static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
[DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr o);
[DllImport("gdi32.dll")] public static extern bool DeleteDC(IntPtr dc);
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
public struct RECT { public int Left, Top, Right, Bottom; }
'@
}
$LD = 0x02; $LU = 0x04; $RD = 0x08; $RU = 0x10
function ClsOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][PR.U]::GetClassNameW($h,$b,256); $b.ToString().Trim() }
function TxtOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][PR.U]::GetWindowTextW($h,$b,512); $b.ToString() }
function RectOf([IntPtr]$h) { $r = New-Object PR.U+RECT; [void][PR.U]::GetWindowRect($h, [ref]$r); return $r }
function ClickBtn([int]$x,[int]$y,[uint32]$down,[uint32]$up) {
  [void][PR.U]::SetCursorPos($x,$y); Start-Sleep -Milliseconds 150
  [PR.U]::mouse_event($down,0,0,0,0); Start-Sleep -Milliseconds 70; [PR.U]::mouse_event($up,0,0,0,0) }
function TopWindows {
  $l = New-Object System.Collections.ArrayList
  $cb = [PR.U+EnumProc]{ param($h,$p) if ([PR.U]::IsWindowVisible($h)) { $r = RectOf $h
      [void]$l.Add([pscustomobject]@{ Hwnd=$h; Cls=(ClsOf $h); X=$r.Left; Y=$r.Top; W=($r.Right-$r.Left); H=($r.Bottom-$r.Top); Text=(TxtOf $h) }) }
    return $true }
  [void][PR.U]::EnumWindows($cb, [IntPtr]::Zero); return $l }
function SavePng([IntPtr]$hwnd,[int]$w,[int]$h,[string]$path) {
  $hs=[PR.U]::GetDC([IntPtr]::Zero); $hm=[PR.U]::CreateCompatibleDC($hs); $hb=[PR.U]::CreateCompatibleBitmap($hs,$w,$h)
  $ho=[PR.U]::SelectObject($hm,$hb); $ok=[PR.U]::PrintWindow($hwnd,$hm,2); if(-not $ok){$ok=[PR.U]::PrintWindow($hwnd,$hm,0)}
  $img=[System.Drawing.Image]::FromHbitmap($hb); $img.Save($path,[System.Drawing.Imaging.ImageFormat]::Png); $img.Dispose()
  [void][PR.U]::SelectObject($hm,$ho); [void][PR.U]::DeleteObject($hb); [void][PR.U]::DeleteDC($hm); [void][PR.U]::ReleaseDC([IntPtr]::Zero,$hs)
  return $ok }

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
[void][PR.U]::SetCursorPos(1500, 900); Start-Sleep -Milliseconds 200

# --- the project tree = the LEFTMOST SysTreeView32 ---------------------------------------------
$trees = New-Object System.Collections.ArrayList
$cbT = [PR.U+EnumProc]{ param($h,$p)
  if ((ClsOf $h) -eq 'SysTreeView32') { $r = RectOf $h; [void]$trees.Add([pscustomobject]@{ hwnd=$h; rect=$r }) }
  return $true }
[void][PR.U]::EnumChildWindows($main, $cbT, [IntPtr]::Zero)
$treeInfo = $trees | Sort-Object { $_.rect.Left } | Select-Object -First 1
$tree = $treeInfo.hwnd
Write-Output ("tree hwnd={0} rect={{ {1},{2} {3}x{4} }}  (of {5} candidates)" -f $tree, $treeInfo.rect.Left, $treeInfo.rect.Top, ($treeInfo.rect.Right-$treeInfo.rect.Left), ($treeInfo.rect.Bottom-$treeInfo.rect.Top), $trees.Count)

# --- MSAA --------------------------------------------------------------------------------------
$IID = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'
$OBJID_CLIENT = [uint32]4294967292   # 0xFFFFFFFC; writing the hex literal makes PowerShell parse it as a
                                     # NEGATIVE Int32 (-4) and [uint32]-4 then throws InvalidCast
if (-not ('PR.A' -as [type])) {
  Add-Type -Namespace PR -Name A -MemberDefinition @'
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] ref object acc);
'@
}
$iid = $IID; $o = $null
$hr = [PR.A]::AccessibleObjectFromWindow($tree, $OBJID_CLIENT, [ref]$iid, [ref]$o)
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

# resolve the node id: cache first, then a bounded sweep
$maxId = $MaxId
if ($maxId -le 0) { $maxId = [int]$acc.accChildCount + 3000 }
$id = -1
if ($NodeId -gt 0) {
  $nm = ''
  try { $nm = [string]$acc.accName($NodeId) } catch { }
  Write-Output ("id given on the command line: {0} -> accName='{1}'" -f $NodeId, $nm)
  if ($Node -ne '' -and $nm -ne $Node) { throw ("id {0} holds '{1}', expected '{2}'" -f $NodeId, $nm, $Node) }
  if ($Node -eq '') { $Node = $nm }
  $id = $NodeId
}
$cacheFile = Join-Path $env:TEMP 'autoshop-tree-idcache.json'
if ($id -lt 0 -and (Test-Path -LiteralPath $cacheFile)) {
  try {
    $cj = [System.IO.File]::ReadAllText($cacheFile, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
    if ([IntPtr]$cj.tree -eq $tree) {
      $cid = [int]$cj.names.$Node
      if ($cid -gt 0) {
        $nm = ''
        try { $nm = [string]$acc.accName($cid) } catch { }
        if ($nm -eq $Node) { $id = $cid; Write-Output ("id cache HIT: '{0}' -> id={1}" -f $Node, $cid) }
        else { Write-Output ("cache stale: id={0} now holds '{1}'" -f $cid, $nm) }
      }
    } else { Write-Output 'tree hwnd changed -> cache ignored' }
  } catch { Write-Output ('cache unreadable: ' + $_.Exception.Message) }
}
if ($id -lt 0 -and $Node -ne '') {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  for ($i = 1; $i -le $maxId; $i++) {
    $n = ''
    try { $n = [string]$acc.accName($i) } catch { continue }
    if ($n -eq $Node) { $id = $i; break }
  }
  Write-Output ("sweep of {0} ids took {1} ms" -f $maxId, $sw.ElapsedMilliseconds)
}
if ($id -lt 0) { throw ("node '{0}' not found in the tree" -f $Node) }
Write-Output ("target id={0}" -f $id)

$l=[int]0;$t=[int]0;$w=[int]0;$hh=[int]0
[void]$acc.accLocation([ref]$l,[ref]$t,[ref]$w,[ref]$hh,$id)
Write-Output ("node rect (before select) = ({0},{1} {2}x{3})" -f $l,$t,$w,$hh)

# A tree node that is scrolled out of view is NOT realized: accLocation then returns a nonsense y
# (measured elsewhere: y=-1712) and right-clicking at it opens the menu on some OTHER row -- i.e. a
# probe like this could delete the wrong block. So: focus the tree, accSelect to scroll the row into
# view, re-read the rect, and refuse to click unless the row is really inside the pane.
[void][PR.U]::SetForegroundWindow($main); Start-Sleep -Milliseconds 200
$fx = $treeInfo.rect.Left + 20
$fy = $treeInfo.rect.Top + [int](($treeInfo.rect.Bottom - $treeInfo.rect.Top) / 2)
[void][PR.U]::SetCursorPos($fx, $fy); Start-Sleep -Milliseconds 120
[PR.U]::mouse_event($LD,0,0,0,0); [PR.U]::mouse_event($LU,0,0,0,0)
Start-Sleep -Milliseconds 300
try { $acc.accSelect(3, [int]$id) } catch { Write-Output ('accSelect failed: ' + $_.Exception.Message) }
Start-Sleep -Milliseconds 350
$l=[int]0;$t=[int]0;$w=[int]0;$hh=[int]0
[void]$acc.accLocation([ref]$l,[ref]$t,[ref]$w,[ref]$hh,$id)
Write-Output ("node rect (after select)  = ({0},{1} {2}x{3})" -f $l,$t,$w,$hh)
$sel = ''
try { $sel = [string]$acc.accName([int]$acc.accFocus) } catch { }
Write-Output ("accFocus says '{0}'" -f $sel)
if ($hh -le 0 -or $t -lt $treeInfo.rect.Top -or ($t + $hh) -gt $treeInfo.rect.Bottom) {
  throw ("the row is not inside the tree pane (y={0} h={1}, pane {2}..{3}) - refusing to right-click" -f $t, $hh, $treeInfo.rect.Top, $treeInfo.rect.Bottom)
}
if ($sel -ne $Node) { throw ("the tree's focused node is '{0}', expected '{1}' - refusing to right-click" -f $sel, $Node) }

# --- right-click it -----------------------------------------------------------------------------
$before = TopWindows; $beforeIds = @($before | ForEach-Object { $_.Hwnd })
$rx = $l + 40; $ry = $t + [int]($hh/2)
Write-Output ("right-clicking the tree node at ({0},{1})" -f $rx,$ry)
ClickBtn $rx $ry $RD $RU
$swW = [System.Diagnostics.Stopwatch]::StartNew()
$popup = @()
while ($swW.ElapsedMilliseconds -lt 2500) {
  $popup = @((TopWindows) | Where-Object { $beforeIds -notcontains $_.Hwnd } | Sort-Object { -($_.W * $_.H) })
  if ($popup.Count -gt 0) { break }
  Start-Sleep -Milliseconds 80
}
Write-Output ("waited {0} ms for the popup" -f $swW.ElapsedMilliseconds)
if ($popup.Count -eq 0) { Write-Output 'NO popup appeared'; exit 2 }

foreach ($p in $popup) { Write-Output ("  popup hwnd={0} class='{1}' rect={{ {2},{3} {4}x{5} }} text='{6}'" -f $p.Hwnd,$p.Cls,$p.X,$p.Y,$p.W,$p.H,$p.Text) }
$p0 = $popup[0]
Write-Output ("chosen popup {0}x{1} at {2},{3}  class='{4}'" -f $p0.W,$p0.H,$p0.X,$p0.Y,$p0.Cls)

# child windows (MFC menus usually expose none -- then the PNG / OCR is the only way to read the rows)
$kids = New-Object System.Collections.ArrayList
$cb2 = [PR.U+EnumProc]{ param($h,$p) if ([PR.U]::IsWindowVisible($h)) { $r = RectOf $h
    [void]$kids.Add([pscustomobject]@{ Hwnd=$h; Cls=(ClsOf $h); X=$r.Left; Y=$r.Top; W=($r.Right-$r.Left); H=($r.Bottom-$r.Top); Text=(TxtOf $h) }) }
  return $true }
[void][PR.U]::EnumChildWindows($p0.Hwnd, $cb2, [IntPtr]::Zero)
Write-Output ("visible child windows: {0}" -f $kids.Count)
foreach ($k in $kids) { Write-Output ("    '{0}' {{ {1},{2} {3}x{4} }} text='{5}'" -f $k.Cls,$k.X,$k.Y,$k.W,$k.H,$k.Text) }

if ($Shot -ne '') {
  $ok = SavePng $p0.Hwnd $p0.W $p0.H $Shot
  Write-Output ("popup PNG (PrintWindow ok={0}) -> {1}" -f $ok, $Shot)
  Write-Output ("  popup origin for offset math: X={0} Y={1}" -f $p0.X, $p0.Y)
}

# --- close the menu and leave the cursor off the app --------------------------------------------
[System.Windows.Forms.SendKeys]::SendWait('{ESC}')
Start-Sleep -Milliseconds 300
[void][PR.U]::SetCursorPos(1500, 900)
Write-Output 'ESC sent; cursor parked'
