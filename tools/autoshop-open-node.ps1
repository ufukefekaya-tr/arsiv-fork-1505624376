# Open an AutoShop tree node WITHOUT scanning/walking the whole tree.
#
# WHY THIS EXISTS (user, 2026-09-20, translated): "every time I find a variable table and double-click it,
# the left pane scrollbar scrolls down -- should opening it not leave the pane where it was?"
# Cause: autoshop-jump.ps1 builds a ROW TABLE by paging through the tree ("scanning 187 rows
# (40 per page)") to compute a click Y -- that paging IS the visible scrolling.
# This script never walks rows:
#   1) one MSAA name sweep (accName over ids 1..N) -- pure reads, does NOT scroll
#   2) duplicate names -> smallest display row (needs the rect of each candidate only)
#   3) accSelect(3,id)      -- selects; the tree scrolls ONLY the target row into view
#   4) read accLocation(id) -- fresh, because the row is now realized
#   5) accHitTest(x,y)      -- verify it really is the target before clicking
#   6) double-click, then verify the MDI caption
#   7) restore the tree's original scroll position
# KEEP PURE ASCII.
param(
  [Parameter(Mandatory=$true)][string]$Node,
  [int]$MaxId = 0,                 # default accChildCount + 3000
  [switch]$SelectOnly,             # select, do not double-click
  [switch]$KeepScroll              # do not restore the original scroll position
)

# --- shared helpers (portability patches, skill 17.4 / 17.6) ------------------------------------
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }
$ErrorActionPreference = 'Stop'
if (-not ('ON.U' -as [type])) {
Add-Type -Namespace ON -Name U -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool GetScrollInfo(IntPtr h, int bar, ref SCROLLINFO si);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, int e);
public struct RECT { public int Left, Top, Right, Bottom; }
public struct SCROLLINFO { public uint cbSize; public uint fMask; public int nMin, nMax; public uint nPage; public int nPos, nTrackPos; }
'@
}
function ClsOf([IntPtr]$h){ $b = New-Object System.Text.StringBuilder 256; [void][ON.U]::GetClassNameW($h,$b,256); $b.ToString().Trim() }
function TxtOf([IntPtr]$h){ $b = New-Object System.Text.StringBuilder 512; [void][ON.U]::GetWindowTextW($h,$b,512); $b.ToString() }

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
[void][ON.U]::SetForegroundWindow($main); Start-Sleep -Milliseconds 350

# ★ The id cache is keyed on the PROJECT as well as the tree hwnd (measured 2026-09-21): switching the
#   open project inside the SAME AutoShop process keeps the tree hwnd but renumbers every node id, so a
#   hwnd-only check accepted a cache pointing at the previous project's ids. The name re-check below
#   caught it ("cache stale"), but the cache must not be trusted in the first place.
$projKey = ''
$__t = TxtOf $main
if ($__t -match 'AutoShop\s+\S+\s+(.+?)\s+-\s*\[') { $projKey = $Matches[1].Trim() }

# --- EARLY OUT: is the target already the ACTIVE tab? (2026-09-21 speedup, user request #2) -----
# User (2026-09-21, translated): "if the next step uses the SAME variable table or the SAME program,
# there is no need to close the program or the table".
# The AutoShop main window's caption ends with the ACTIVE view, e.g.
#     'AutoShop V4.11.0.5  C:\...\<project> - [GVL_SYS]'      (dirty: '- [GVL_SYS *]')
# So when the target is already on top there is NOTHING to open: the MSAA sweep, the accSelect and the
# double-click are all pure waste (~3.5 s), and re-clicking the tree node can only disturb the scroll
# position. One GetWindowText decides it. The foreground grab above is kept on purpose -- the caller
# (import / read) right-clicks and clicks, and those need AutoShop to be the foreground window.
$activeTxt = TxtOf $main
if ($activeTxt -match ('-\s*\[' + [regex]::Escape($Node) + '\s*\*?\]')) {
  Write-Output ("already the ACTIVE tab -> '{0}'" -f $activeTxt)
  Write-Output '  nothing to open: skipped the MSAA sweep, accSelect, double-click and scroll restore'
  exit 0
}

# --- the tree ---------------------------------------------------------------------------------
# There are SEVERAL SysTreeView32 windows in AutoShop (the project tree on the left AND the toolbox
# tree on the right). Picking "the first one found" grabbed the TOOLBOX tree -- the sweep then reported
# accName(1)='EtherCAT Devices' and every project node was missing. The engine's rule is the right one:
# collect them all and take the LEFTMOST (smallest rect.Left) = the project tree.
$trees = New-Object System.Collections.ArrayList
$cb = [ON.U+EnumProc]{
  param($h,$p)
  if ((ClsOf $h) -eq 'SysTreeView32') {
    $r = New-Object ON.U+RECT; [void][ON.U]::GetWindowRect($h, [ref]$r)
    [void]$trees.Add([pscustomobject]@{ hwnd = $h; rect = $r })
  }
  return $true
}
[void][ON.U]::EnumChildWindows($main, $cb, [IntPtr]::Zero)
if ($trees.Count -eq 0) { throw 'no SysTreeView32 found' }
$treeInfo = $trees | Sort-Object { $_.rect.Left } | Select-Object -First 1
$tree = $treeInfo.hwnd
Write-Output ("tree hwnd={0} rect={{ {1},{2} {3}x{4} }}  (of {5} SysTreeView32 candidates)" -f `
  $tree, $treeInfo.rect.Left, $treeInfo.rect.Top, ($treeInfo.rect.Right-$treeInfo.rect.Left), ($treeInfo.rect.Bottom-$treeInfo.rect.Top), $trees.Count)

$acc = $null
if (-not ('ON.A' -as [type])) {
  Add-Type -Namespace ON -Name A -MemberDefinition @'
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object acc);
'@
}
# OBJID_CLIENT = 0xFFFFFFFC: bind MSAA straight to THIS tree hwnd.
# NOTE: the marshalling signature matters -- the working engine declares "out object acc"; writing it as
# "ref object ppv" silently binds a DIFFERENT object (the sweep then reports ~1000 names that are not the
# tree's items and every lookup misses). Keep it identical to autoshop-extract-blocks2.ps1.
$iidAcc = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'
$hrAcc = [ON.A]::AccessibleObjectFromWindow($tree, [uint32]4294967292, [ref]$iidAcc, [ref]$acc)
if ($hrAcc -ne 0 -or $null -eq $acc) { throw ("AccessibleObjectFromWindow failed hr=0x{0:X8}" -f $hrAcc) }
# PORTABILITY (field report from AutoShop V4.12, skill 17.2): on 4.12 the id space starts at 128 and
# accName(1) THROWS (E_INVALIDARG) instead of returning an empty string -- an unguarded probe kills the
# whole run before the sweep even starts. Probe several ids with try/catch, report the first that answers.
$msaaProbe = ''
foreach ($probeId in @(1, 2, 3, 128, 129, 130, 200, 300)) {
  try { $t = [string]$acc.accName([int]$probeId); if ($t) { $msaaProbe = ("accName({0})='{1}'" -f $probeId, $t); break } } catch { }
}
Write-Output ("MSAA live: " + $(if ($msaaProbe) { $msaaProbe } else { 'no id in 1..300 answered' }))

$count = [int]$acc.accChildCount
$maxId = $MaxId; if ($maxId -le 0) { $maxId = $count + 3000 }
$hits = New-Object System.Collections.ArrayList
$named = 0
$nameMap = @{}

# ★★ id CACHE (2026-09-21, speed work): the sweep below probes ~3000 ids over COM and costs ~2 s --
#    on EVERY call, even when the very same node was opened a moment ago. The tree's hwnd plus the node
#    name is enough to reuse a previously resolved id, and the reuse is SAFE because MSAA is asked for
#    the name AT that id: a stale id (tree changed, ids reassigned) simply fails the check and the real
#    sweep runs. A full sweep also repopulates the cache for every other node.
$cacheFile = Join-Path $env:TEMP 'autoshop-tree-idcache.json'
$cacheHit = $false
if (Test-Path -LiteralPath $cacheFile) {
  try {
    $cj = [System.IO.File]::ReadAllText($cacheFile, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
    if ([int64]$cj.tree -eq [int64]$tree -and [string]$cj.proj -eq $projKey) {
      $prop = $cj.names.PSObject.Properties | Where-Object { $_.Name -eq $Node } | Select-Object -First 1
      if ($null -ne $prop) {
        $cid = [int]$prop.Value
        $nmAt = ''
        try { $nmAt = [string]$acc.accName($cid) } catch { }
        if ($nmAt -eq $Node) {
          [void]$hits.Add($cid)
          $cacheHit = $true
          Write-Output ("id cache HIT: '{0}' -> id={1}  (sweep of {2} ids skipped)" -f $Node, $cid, $maxId)
        } else {
          Write-Output ("id cache stale: id={0} now holds '{1}' -> falling back to a full sweep" -f $cid, $nmAt)
        }
      }
    } else {
      Write-Output ('id cache belongs to another tree hwnd or project ({0}) -> full sweep' -f $projKey)
    }
  } catch { Write-Output ('id cache unreadable (' + $_.Exception.Message + ') -> full sweep') }
}

if (-not $cacheHit) {
  # ★ A sweep walks ids in ID ORDER, but the duplicate rule (below) picks by ROW order -- for this
  #   project those disagree: MAIN exists as id=34 (row 59) and id=65 (row 28), and id=34's view has no
  #   code editor at all ("no Scintilla control inside the block view"). Caching the id-order winner for
  #   a DUPLICATED name therefore poisons the cache for every later call that merely warms it in passing
  #   (measured: a sweep serving another node cached MAIN->34, and the next write_block to MAIN failed).
  #   => ambiguous names are collected here and REMOVED from the cache: they are always re-resolved, and
  #     only the name actually requested is written back (with the row-rule winner, right below).
  $dupNames = @{}
  for ($i = 1; $i -le $maxId; $i++) {
    $nm = ''
    try { $nm = [string]$acc.accName($i) } catch { continue }
    if ([string]::IsNullOrWhiteSpace($nm)) { continue }
    $named++
    if ($nameMap.ContainsKey($nm)) { $dupNames[$nm] = $true } else { $nameMap[$nm] = $i }
    if ($nm -eq $Node) { [void]$hits.Add($i) }
  }
  foreach ($d in @($dupNames.Keys)) { [void]$nameMap.Remove($d) }
  if ($dupNames.Count -gt 0) { Write-Output ("  {0} duplicated name(s) NOT cached (they are re-resolved by row order): {1}" -f $dupNames.Count, (($dupNames.Keys | Sort-Object) -join ', ')) }
  Write-Output ("name sweep: {0} named ids (swept 1..{1}); '{2}' -> {3} candidate(s)" -f $named, $maxId, $Node, $hits.Count)
}
if ($hits.Count -eq 0) { throw ("node '{0}' not found in the name sweep" -f $Node) }

# --- duplicate resolution: SMALLEST display row wins (row = nPos + (rect.top - treeTop)/20) -----
function Get-NPos {
  $si = New-Object ON.U+SCROLLINFO
  $si.cbSize = [uint32][System.Runtime.InteropServices.Marshal]::SizeOf($si)
  $si.fMask = 0x17
  [void][ON.U]::GetScrollInfo($tree, 1, [ref]$si)
  return [int]$si.nPos
}
function RectOfId([int]$id) {
  $x=0;$y=0;$w=0;$h=0
  try { $acc.accLocation([ref]$x,[ref]$y,[ref]$w,[ref]$h, $id) } catch { }
  return [pscustomobject]@{ Id=$id; X=$x; Y=$y; W=$w; H=$h }
}
$tr = New-Object ON.U+RECT; [void][ON.U]::GetWindowRect($tree, [ref]$tr)
$chosen = $null
if ($hits.Count -eq 1) {
  $chosen = RectOfId $hits[0]
} else {
  $npos = Get-NPos
  $cands = @($hits | ForEach-Object { $r = RectOfId $_; $r | Add-Member -NotePropertyName Row -NotePropertyValue ($npos + [int](($r.Y - $tr.Top) / 20)) -PassThru })
  # ★★ USER RULE (2026-09-21): "the FIRST MAIN under the program folder is the program; the lower one
  #   is NOT". This project really does have two nodes called MAIN: id=92 (x=127, row 28, child of the
  #   program folder -- THE PROGRAM) and id=34 (x=104, row 59 -- NOT the program; its view has no code
  #   editor at all, which is how it announced itself: write_block failed with
  #   'no Scintilla control inside the block view').
  #   Row order happens to pick the right one, but that is a coincidence -- so the rule is applied
  #   EXPLICITLY: prefer the candidate whose MSAA PARENT is the program folder (name built from code
  #   points, never written as a literal here -- see the ASCII rule below). If the parent cannot be read
  #   (or no candidate matches), fall back to row order as before.
  #   ★ PURE ASCII ONLY, COMMENTS INCLUDED: Chinese in this file is read as ANSI/GBK mojibake, and a bad
  #     byte pair silently ate two comment lines -- the tokenizer then reported "unexpected }" two lines
  #     away from the real damage. That is how this very comment block was found out.
  $progFolder = [string][char]0x7A0B + [string][char]0x5E8F + [string][char]0x5757
  foreach ($c in $cands) {
    $pn = ''
    try { $pp = $acc.accParent([int]$c.Id); if ($null -ne $pp) { $pn = [string]$pp.accName(0) } } catch { $pn = '' }
    $c | Add-Member -NotePropertyName Parent -NotePropertyValue $pn -Force
  }
  foreach ($c in $cands) { Write-Output ("  DUP id={0} x={1} row={2} parent='{3}'" -f $c.Id, $c.X, $c.Row, $c.Parent) }
  $pref = @($cands | Where-Object { $_.Parent -eq $progFolder } | Sort-Object Row)
  if ($pref.Count -gt 0) {
    $chosen = $pref[0]
    Write-Output ("  chosen id={0} (row {1}, parent='{2}') -- child of the program folder, per the user's rule" -f $chosen.Id, $chosen.Row, $chosen.Parent)
  } else {
    $chosen = @($cands | Sort-Object Row, @{Expression='X';Descending=$true} | Select-Object -First 1)[0]
    Write-Output ("  chosen id={0} (row {1}) -- no candidate sits under the program folder, so the FIRST occurrence in the tree wins (user's rule)" -f $chosen.Id, $chosen.Row)
  }
}
Write-Output ("target id={0}" -f $chosen.Id)

# ★ keep the cache warm: after a real sweep we know every name -> id, and after every call we know the
#   one id that was actually used (which is also what the duplicate rule picked, so it stays consistent).
try {
  if (-not $cacheHit) { $nameMap[$Node] = [int]$chosen.Id } else {
    if ($nameMap.Count -eq 0) {
      # nothing swept this time -- merge into the existing cache instead of dropping the other names
      if (Test-Path -LiteralPath $cacheFile) {
        $old = [System.IO.File]::ReadAllText($cacheFile, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
        if ([int64]$old.tree -eq [int64]$tree) {
          foreach ($pp in $old.names.PSObject.Properties) { $nameMap[$pp.Name] = [int]$pp.Value }
        }
      }
      $nameMap[$Node] = [int]$chosen.Id
    }
  }
  $payload = @{ tree = [int64]$tree; proj = $projKey; names = $nameMap } | ConvertTo-Json -Depth 4 -Compress
  [System.IO.File]::WriteAllText($cacheFile, $payload, (New-Object System.Text.UTF8Encoding($false)))
  Write-Output ("id cache saved: {0} name(s)" -f $nameMap.Count)
} catch { Write-Output ('id cache not saved: ' + $_.Exception.Message) }

# --- remember the scroll position, then select (this scrolls ONLY the target into view) --------
$nposBefore = Get-NPos
# ★ MEASURED 2026-09-21 (user report, translated: "it clicks the first struct and then drags the tree down
#   somewhere else"): accSelect scrolls the row into view EVEN WHEN IT IS ALREADY FULLY VISIBLE, and the
#   restore below then scrolls it back -- two visible movements for a node the user could already see.
#   So: if the target row is already inside the pane, skip the focus-click, the accSelect AND the restore.
#   Nothing needs to move for a row that is on screen; the double-click below selects it implicitly.
$r0 = RectOfId $chosen.Id
$alreadyVisible = ($r0.H -gt 0 -and $r0.Y -ge $treeInfo.rect.Top -and ($r0.Y + $r0.H) -le $treeInfo.rect.Bottom)
$fresh = $null
if ($alreadyVisible) {
  Write-Output ("  row already visible (y={0} h={1}, pane {2}..{3}) -> no focus-click, no accSelect, no scroll restore" -f `
    $r0.Y, $r0.H, $treeInfo.rect.Top, $treeInfo.rect.Bottom)
  $fresh = $r0
} else {
# accSelect only scrolls the row into view when the TREE has the focus; without it the target can stay
# unrealized (measured: accLocation returned y=-1712 and the hit-test came back empty). Grabbing focus
# with a click inside the tree pane is what the engine's jump tool does too.
# accSelect only scrolls the row into view when the TREE has the focus; without it the target can stay
# unrealized (measured: accLocation returned y=-1712 and the hit-test came back empty). Grabbing focus
# with a click inside the tree pane is what the engine's jump tool does too.
# ★ 2026-09-21: I tried REMOVING this click to stop the scrollbar moving on off-screen rows -- measured
#   result: accSelect still scrolled (afterOpen=115) AND one open failed outright (tab never appeared), so
#   the click is back. The scroll itself is unavoidable; only the EXACT restore below can be promised.
[void][ON.U]::SetForegroundWindow($main); Start-Sleep -Milliseconds 200
$clickX = $treeInfo.rect.Left + 20
$clickY = $treeInfo.rect.Top + [int](($treeInfo.rect.Bottom - $treeInfo.rect.Top) / 2)
[void][ON.U]::SetCursorPos($clickX, $clickY); Start-Sleep -Milliseconds 120
[ON.U]::mouse_event(0x02,0,0,0,0); [ON.U]::mouse_event(0x04,0,0,0,0)
Start-Sleep -Milliseconds 300
try { $acc.accSelect(3, [int]$chosen.Id) } catch { }
Start-Sleep -Milliseconds 300
$fresh = RectOfId $chosen.Id
if ($fresh.H -le 0 -or $fresh.Y -lt $treeInfo.rect.Top -or $fresh.Y -gt $treeInfo.rect.Bottom) {
  # still not realized -> scroll by the row estimate (nPos + (y - treeTop)/20) the same way the jump tool does
  $est = Get-NPos + [int](($fresh.Y - $treeInfo.rect.Top) / 20)
  if ($est -lt 0) { $est = 0 }
  Write-Output ("  row not realized (rect y={0}); scrolling to the estimated row {1}" -f $fresh.Y, $est)
  if (-not ('ON.S' -as [type])) {
    Add-Type -Namespace ON -Name S -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr wp, IntPtr lp);
'@
  }
  for ($g = 1; $g -le 40; $g++) {
    $now = Get-NPos
    if ([Math]::Abs($now - $est) -le 1) { break }
    $cmd = if ($now -gt $est) { 0 } else { 1 }   # SB_LINEUP / SB_LINEDOWN
    [void][ON.S]::SendMessageW($tree, 0x0115, [IntPtr]$cmd, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 40
  }
  try { $acc.accSelect(3, [int]$chosen.Id) } catch { }
  Start-Sleep -Milliseconds 300
  $fresh = RectOfId $chosen.Id
}
}   # end of: the row was NOT already visible (the select/realize block above)
if ($fresh.H -le 0) { throw 'the row did not realize after accSelect' }
$cx = $fresh.X + 40; $cy = $fresh.Y + [int]($fresh.H / 2)
$hit = ''
try {
  $h2 = $acc.accHitTest($cx, $cy)
  if ($h2 -is [int]) { $hit = [string]$acc.accName([int]$h2) } elseif ($null -ne $h2) { $hit = [string]$h2.accName(0) }
} catch { }
Write-Output ("  rect=({0},{1} {2}x{3}) click=({4},{5}) hitTest says '{6}'" -f $fresh.X,$fresh.Y,$fresh.W,$fresh.H,$cx,$cy,$hit)
if ($hit -ne $Node) { throw ("hit-test at the row centre says '{0}', expected '{1}' - refusing to click" -f $hit, $Node) }

if (-not $SelectOnly) {
  [void][ON.U]::SetCursorPos($cx, $cy); Start-Sleep -Milliseconds 120
  [ON.U]::mouse_event(0x02,0,0,0,0); [ON.U]::mouse_event(0x04,0,0,0,0)
  Start-Sleep -Milliseconds 90
  [ON.U]::mouse_event(0x02,0,0,0,0); [ON.U]::mouse_event(0x04,0,0,0,0)
  # Poll for the tab to actually open instead of always sleeping 900 ms: the MDI caption carrying
  # '[<Node>' is the proof, and it usually arrives in ~150 ms.
  $swOpen = [System.Diagnostics.Stopwatch]::StartNew()
  $opened = $false
  while ($swOpen.ElapsedMilliseconds -lt 1200) {
    if ((TxtOf $main) -match ('\[' + [regex]::Escape($Node))) { $opened = $true; break }
    Start-Sleep -Milliseconds 60
  }
  Write-Output ("  main window title: '{0}'   (waited {1} ms; was a fixed 900 ms){2}" -f `
    (TxtOf $main), $swOpen.ElapsedMilliseconds, $(if ($opened) { '' } else { '  *** TIMEOUT: the tab did not open ***' }))
}

# --- restore the original scroll position ------------------------------------------------------
# Only needed when we actually had to scroll to reveal the row; a row that was already visible was never
# scrolled (see above), so there is nothing to restore and the tree stays exactly where the user left it.
if (-not $KeepScroll -and -not $alreadyVisible) {
  $nposNow = Get-NPos
  if ($nposNow -ne $nposBefore) {
    # delta = rows; each WM_VSCROLL line scrolls one row
    $delta = $nposNow - $nposBefore
    $cmd = if ($delta -gt 0) { 0 } else { 1 }   # SB_LINEUP / SB_LINEDOWN
    if (-not ('ON.S' -as [type])) {
      Add-Type -Namespace ON -Name S -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr wp, IntPtr lp);
'@
    }
    for ($i = 0; $i -lt [Math]::Abs($delta); $i++) { [void][ON.S]::SendMessageW($tree, 0x0115, [IntPtr]$cmd, [IntPtr]::Zero) }
    # print BOTH ends explicitly: "before -> after" is the only way to tell whether the restore really landed
    # (the old line printed "current -> new", which read like a failure even when it had worked).
    $afterRestore = Get-NPos
    Write-Output ("  scroll restored: before={0}  afterOpen={1}  afterRestore={2}  {3}" -f `
      $nposBefore, $nposNow, $afterRestore, $(if ($afterRestore -eq $nposBefore) { 'EXACT' } else { '*** NOT exact ***' }))
  } else {
    Write-Output '  scroll unchanged'
  }
}
