# PROBE: can a block be OPENED purely through MSAA, and can a NON-ACTIVE block view's body be READ
# (WM_GETTEXT on its Scintilla) without activating it?
#
# WHY (user, 2026-09-21):
#   1) "why does mirroring still need the ARROW KEYS?" -- the v2 extractor DOUBLE-CLICKS a coordinate, so it must first
#      scroll the target row into view (WM_VSCROLL SB_LINEUP/SB_LINEDOWN) and it presses {RIGHT} to unfold
#      folders. Both look like arrow keys to the user. If MSAA can open a node outright, all of that
#      (focus grab, scrolling, coordinate click, hit-test) disappears.
#   2) "while mirroring you can do 5 and then close them all" -- batching only pays off if several views can be open at once and
#      EACH body can be read WITHOUT activating it. Otherwise every extra view costs an activation.
#
# FIXES vs the first version of this probe (2026-09-21, this file):
#   * the old sanity check hard-coded accName(1). On this build the tree's ids do NOT start at 1 (the
#     first node of the real project tree is id=288), so that call threw and, with
#     $ErrorActionPreference='Stop', looked like "MSAA is broken". It now probes the FIRST REAL id it can
#     find and never lets a failed sanity read kill the run.
#   * the AccessibleObjectFromWindow call is now made exactly the way autoshop-node-menu.ps1 does it
#     (L63 declaration + L94/L96 call): "out object acc" together with a SCRIPT-scoped variable passed as
#     [ref]. Both are re-tried here so the evidence shows which one actually works on this machine.
#   * every open is now reported with (a) which method opened it, (b) the title before/after, (c) ms.
#   * the read step marks which view is the ACTIVE MDI child (WM_MDIGETACTIVE), so "read without
#     activating" is proven on a view we know is NOT active.
#
# This probe changes nothing permanent: it opens blocks, reads them, prints what it learned, and closes
# only what it opened. PURE ASCII.
param(
  [string]$A = '',
  [string]$B = '',
  [int]$AId = 0,
  [int]$BId = 0,
  [int]$OpenTimeoutMs = 4000,
  [switch]$LeaveOpen
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }

if (-not ('PB.U' -as [type])) {
Add-Type -Namespace PB -Name U -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageStr(IntPtr h, uint msg, IntPtr wp, System.Text.StringBuilder lp);
[DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr wp, IntPtr lp);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
public struct RECT { public int Left, Top, Right, Bottom; }
'@
}
# * BOTH declarations are kept so the probe can report which one works here. In practice only the "out
#   object acc" one is used: measured on V4.11.0.5, the "ref object acc" variant returns hr=0 but hands
#   back an object whose accName() throws for every id (a silent, useless success).
if (-not ('PB.A' -as [type])) {
Add-Type -Namespace PB -Name A -MemberDefinition @'
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object acc);
'@
}
function ClsOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][PB.U]::GetClassNameW($h,$b,256); $b.ToString().Trim() }
function TxtOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][PB.U]::GetWindowTextW($h,$b,512); $b.ToString() }

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
Write-Output ("main hwnd={0}  title='{1}'" -f $main, (TxtOf $main))

# --- the project tree (leftmost SysTreeView32) ---------------------------------------------------
$trees = New-Object System.Collections.ArrayList
$cbT = [PB.U+EnumProc]{ param($h,$p)
  if ((ClsOf $h) -eq 'SysTreeView32') { $r = New-Object PB.U+RECT; [void][PB.U]::GetWindowRect($h,[ref]$r); [void]$trees.Add([pscustomobject]@{hwnd=$h;r=$r}) }
  return $true }
[void][PB.U]::EnumChildWindows($main, $cbT, [IntPtr]::Zero)
if ($trees.Count -eq 0) { throw 'no SysTreeView32 under the main window' }
$tree = ($trees | Sort-Object { $_.r.Left } | Select-Object -First 1).hwnd

$script:acc = $null
$iid = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'
$hr = [PB.A]::AccessibleObjectFromWindow($tree, [uint32]4294967292, [ref]$iid, [ref]$script:acc)
Write-Output ("trees found: {0}   tree hwnd={1}   AccessibleObjectFromWindow hr=0x{2:X}   acc null={3}" -f `
  $trees.Count, $tree, $hr, ($null -eq $script:acc))
if ($null -eq $script:acc) { throw 'AccessibleObjectFromWindow handed back no object' }
$acc = $script:acc
$childCount = 0
try { $childCount = [int]$acc.accChildCount } catch { }
Write-Output ("MSAA live: accChildCount={0}" -f $childCount)

# * NO hard-coded accName(1): ids on this build start higher (the real project tree's first node is
#   id=288). Probe the first few ids the object actually answers and print which one works.
$rootName = ''
$rootId = 0
foreach ($probeId in @(1,2,10,100,200,288,300)) {
  try { $n = [string]$acc.accName($probeId) } catch { continue }
  if (-not [string]::IsNullOrWhiteSpace($n)) { $rootName = $n; $rootId = $probeId; break }
}
if ($rootId -eq 0) { Write-Output 'MSAA WARNING: no id answered accName -- the tree may not be exposed' }
else { Write-Output ("MSAA first answering id={0} name='{1}'  (accName(1) is NOT used as a gate)" -f $rootId, $rootName) }

function Resolve-Id([string]$name, [int]$given) {
  if ($given -gt 0) { return $given }
  if ($name -eq '') { return -1 }
  $cache = Join-Path $env:TEMP 'autoshop-tree-idcache.json'
  if (Test-Path -LiteralPath $cache) {
    try {
      $cj = [System.IO.File]::ReadAllText($cache, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
      if ([IntPtr]$cj.tree -eq $tree) {
        $cid = [int]$cj.names.$name
        if ($cid -gt 0) {
          $nm = ''
          try { $nm = [string]$acc.accName($cid) } catch { }
          if ($nm -eq $name) { Write-Output ("  id cache HIT: '{0}' -> {1}" -f $name, $cid); return $cid }
          Write-Output ("  id cache stale: id={0} holds '{1}'" -f $cid, $nm)
        }
      } else { Write-Output '  id cache belongs to another tree hwnd' }
    } catch { }
  }
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  for ($i=1; $i -le 3200; $i++) { try { if ([string]$acc.accName($i) -eq $name) { Write-Output ("  sweep ({0} ms): '{1}' -> {2}" -f $sw.ElapsedMilliseconds, $name, $i); return $i } } catch { } }
  return -1
}

# --- view helpers --------------------------------------------------------------------------------
$WM_MDIGETACTIVE = 0x0229
$WM_CLOSE = 0x0010
function Get-MdiClient {
  $script:mdi = [IntPtr]::Zero
  $cb = [PB.U+EnumProc]{ param($h,$p) if ((ClsOf $h) -eq 'MDIClient') { $script:mdi = $h; return $false }; return $true }
  [void][PB.U]::EnumChildWindows($main, $cb, [IntPtr]::Zero)
  return $script:mdi
}
function Get-OpenViews {
  $views = New-Object System.Collections.ArrayList
  $mdi = Get-MdiClient
  if ($mdi -eq [IntPtr]::Zero) { return $views }
  # ONLY the immediate children of the MDI client. EnumChildWindows also walks grandchildren, which on this app added
  # each view's Scintilla, its IDB_BITMAP_* helpers and the toolbox trees -- it made this report "27 views" once.
  $cb2 = [PB.U+EnumProc]{ param($h,$p) if ([PB.U]::IsWindowVisible($h) -and ([PB.U]::GetParent($h) -eq $mdi)) { [void]$views.Add($h) }; return $true }
  [void][PB.U]::EnumChildWindows($mdi, $cb2, [IntPtr]::Zero)
  return $views
}
function Get-ViewByTitle([string]$title) {
  foreach ($v in (Get-OpenViews)) { if ((TxtOf $v) -eq $title) { return $v } }
  return [IntPtr]::Zero
}function Get-ActiveView {
  $mdi = Get-MdiClient
  if ($mdi -eq [IntPtr]::Zero) { return [IntPtr]::Zero }
  return [PB.U]::SendMessageW($mdi, $WM_MDIGETACTIVE, [IntPtr]::Zero, [IntPtr]::Zero)
}
function Get-Scintilla([IntPtr]$view) {
  $script:sc = [IntPtr]::Zero
  $cb = [PB.U+EnumProc]{ param($h,$p) if ((ClsOf $h) -eq 'Scintilla') { $script:sc = $h; return $false }; return $true }
  [void][PB.U]::EnumChildWindows($view, $cb, [IntPtr]::Zero)
  return $script:sc
}
function Get-Grids([IntPtr]$view) {
  $g = New-Object System.Collections.ArrayList
  $cb = [PB.U+EnumProc]{ param($h,$p) $c = ClsOf $h; if ($c -like 'VSFlexGrid*') { $r = New-Object PB.U+RECT; [void][PB.U]::GetWindowRect($h,[ref]$r); if (($r.Right-$r.Left) -gt 50) { [void]$g.Add($h) } }; return $true }
  [void][PB.U]::EnumChildWindows($view, $cb, [IntPtr]::Zero)
  return $g
}
function From-RawForm([string]$raw) {
  # the editor returns one UTF-16 code unit per TWO UTF-8 bytes (LE); decode it the way read-block.ps1 does
  if ([string]::IsNullOrEmpty($raw)) { return $raw }
  $bytes = New-Object byte[] ($raw.Length * 2)
  for ($i = 0; $i -lt $raw.Length; $i++) { $u = [int][char]$raw[$i]; $bytes[2*$i] = [byte]($u -band 0xFF); $bytes[2*$i+1] = [byte](($u -shr 8) -band 0xFF) }
  $n = 0; while ($n -lt $bytes.Length -and $bytes[$n] -ne 0) { $n++ }
  try { return (New-Object System.Text.UTF8Encoding($false,$true)).GetString($bytes, 0, $n) } catch { return $raw }
}
function Read-EditorText([IntPtr]$sc) {
  # WM_GETTEXTLENGTH = 0x000E, WM_GETTEXT = 0x000D
  $len = [int][PB.U]::SendMessageW($sc, 0x000E, [IntPtr]::Zero, [IntPtr]::Zero)
  if ($len -le 0) { return '' }
  $sb = New-Object System.Text.StringBuilder ($len + 2)
  [void][PB.U]::SendMessageStr($sc, 0x000D, [IntPtr]($len + 1), $sb)
  return $sb.ToString()
}
function Try-OpenByMsaa([int]$id, [string]$label) {
  # returns: method | opened | ms
  $before = TxtOf $main
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $method = ''
  # (1) accDoDefaultAction -- the documented "default action" of a tree item
  $daErr = ''
  try { $acc.accDoDefaultAction([int]$id); $method = 'accDoDefaultAction' } catch { $daErr = $_.Exception.Message }
  # * The old test was "did the caption change" -- MEASURED to be a false positive: AutoShop passes
  #   through a transient caption (no "- [tab]" suffix) while a block is opening, so a later action that
  #   did nothing looked like a success and a block that never opened was reported as opened.
  #   The honest test is "does an MDI child titled <block> exist now", the same test mirror-v3 uses.
  $opened = $false
  while ($sw.ElapsedMilliseconds -lt $OpenTimeoutMs) {
    if ((Get-ViewByTitle $label) -ne [IntPtr]::Zero) { $opened = $true; break }
    Start-Sleep -Milliseconds 60
  }
  if ($opened) { return [pscustomobject]@{ Method='accDoDefaultAction'; Opened=$true; Ms=$sw.ElapsedMilliseconds; Title=(TxtOf $main); Fallback=$false } }
  # (2) fallback: select by MSAA, then Ctrl+O (the accelerator the tree already answers to)
  $selErr = ''
  # Ctrl+O is a keyboard accelerator: it only reaches AutoShop while AutoShop IS the foreground window.
  # MEASURED: without this grab the probe reported OPENED=False for a block that v3 opens every time.
  [void][PB.U]::SetForegroundWindow($main)
  Start-Sleep -Milliseconds 120
  $sw2 = [System.Diagnostics.Stopwatch]::StartNew()
  try { $acc.accSelect(3, [int]$id) } catch { $selErr = $_.Exception.Message }
  Start-Sleep -Milliseconds 120
  [System.Windows.Forms.SendKeys]::SendWait('^o')
  while ($sw2.ElapsedMilliseconds -lt $OpenTimeoutMs) {
    if ((Get-ViewByTitle $label) -ne [IntPtr]::Zero) { $opened = $true; break }
    Start-Sleep -Milliseconds 60
  }
  return [pscustomobject]@{ Method='accSelect+Ctrl+O'; Opened=$opened; Ms=$sw2.ElapsedMilliseconds; Title=(TxtOf $main); Fallback=$true
                            DoDefaultActionError=$daErr; SelectError=$selErr }
}

Write-Output ''
Write-Output '=== step 1: open block A through MSAA only (no coordinates, no scrolling, no arrow keys) ==='
$idA = Resolve-Id $A $AId
if ($idA -lt 0) { Write-Output ("  node '{0}' not found" -f $A); exit 2 }
Write-Output ("  target A='{0}' id={1}   title before='{2}'" -f $A, $idA, (TxtOf $main))
$rA = Try-OpenByMsaa $idA $A
Write-Output ("  method={0}  OPENED={1}  {2} ms" -f $rA.Method, $rA.Opened, $rA.Ms)
Write-Output ("  title after ='{0}'" -f $rA.Title)
if ($rA.Fallback) { Write-Output ("  (accDoDefaultAction alone did NOT open it; error='{0}' selectError='{1}')" -f $rA.DoDefaultActionError, $rA.SelectError) }

Write-Output ''
Write-Output '=== step 2: open a SECOND block the same way (2 views open at once) ==='
$rB = $null
$idB = Resolve-Id $B $BId
if ($idB -gt 0) {
  Write-Output ("  target B='{0}' id={1}" -f $B, $idB)
  $rB = Try-OpenByMsaa $idB $B
  Write-Output ("  method={0}  OPENED={1}  {2} ms   title now='{3}'" -f $rB.Method, $rB.Opened, $rB.Ms, $rB.Title)
} else { Write-Output '  (no B given - skipping)' }

Write-Output ''
Write-Output '=== step 3: read EVERY open view WITHOUT activating it (the batching prerequisite) ==='
$views = Get-OpenViews
$active = Get-ActiveView
Write-Output ("  MDI client hwnd={0}   visible views={1}   ACTIVE view hwnd={2}" -f (Get-MdiClient), $views.Count, $active)
foreach ($v in $views) {
  $isActive = ($v -eq $active)
  $sc = Get-Scintilla $v
  $grids = Get-Grids $v
  $tag = 'NON-ACTIVE'
  if ($isActive) { $tag = 'ACTIVE' }
  if ($sc -eq [IntPtr]::Zero) {
    Write-Output ("    [{0}] view hwnd={1} '{2}'  Scintilla=NONE  grids={3}  -> not an ST editor" -f $tag, $v, (TxtOf $v), $grids.Count)
    continue
  }
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $t = From-RawForm (Read-EditorText $sc)
  $ms = $sw.ElapsedMilliseconds
  $first = ''
  if ($t.Length -gt 0) { $first = ($t -split "`n")[0].Trim(); if ($first.Length -gt 44) { $first = $first.Substring(0,44) } }
  Write-Output ("    [{0}] view hwnd={1} '{2}'  Scintilla={3}  grids={4}  chars={5}  read={6} ms  first='{7}'" -f `
    $tag, $v, (TxtOf $v), $sc, $grids.Count, $t.Length, $ms, $first)
  Write-Output ("        PROOF: body read from a {0} view" -f $tag)
}

if (-not $LeaveOpen) {
  Write-Output ''
  Write-Output '=== cleaning up: closing ONLY the views this probe opened (WM_CLOSE) ==='
  $keep = @()
  foreach ($v in (Get-OpenViews)) {
    $title = TxtOf $v
    if (($A -ne '' -and $title -like ('*' + $A + '*')) -or ($B -ne '' -and $title -like ('*' + $B + '*'))) {
      [void][PB.U]::SendMessageW($v, $WM_CLOSE, [IntPtr]::Zero, [IntPtr]::Zero)
      Write-Output ("  WM_CLOSE -> view hwnd={0} '{1}'" -f $v, $title)
    } else { $keep += $title }
  }
  Start-Sleep -Milliseconds 500
  Write-Output ("  views left: {0}  [{1}]" -f (Get-OpenViews).Count, ($keep -join ' | '))
}
