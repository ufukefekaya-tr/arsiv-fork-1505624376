# autoshop-mirror-v3.ps1 -- mirror an AutoShop project to local, BATCHED, with NO coordinates, NO
# scrolling and NO arrow keys.
#
# WHY v3 EXISTS (user, 2026-09-21 -- the three requirements):
#   1) "why does mirroring still need the ARROW KEYS?" -> v2 had two offenders: it pressed {RIGHT} to unfold folders and
#      it scrolled the tree row by row (WM_VSCROLL SB_LINEUP/SB_LINEDOWN) so a coordinate double-click
#      would land on the right row. v3 opens blocks the way the probe proved works on V4.11.0.5:
#          accSelect(3, id)   (MSAA, no coordinates, no scrolling)
#          Ctrl+O             (the accelerator AutoShop already answers to)
#      MEASURED by autoshop-probe-a11y-open.ps1: accDoDefaultAction FAILS here with
#      DISP_E_MEMBERNOTFOUND (0x80020003), accSelect+Ctrl+O opens in 373-522 ms.
#   2) "while mirroring you can do 5 and then close them all" -> open up to -BatchClose views (default 5), then read EVERY
#      one of them WITHOUT activating it (WM_GETTEXT on each view's Scintilla), then WM_CLOSE them
#      together. Saves the per-block activate/close round trips.
#   3) "if a program has BOTH a variable export and a program, mirror them together" -> for FB/FC blocks (which own a variable table) the
#      same pass also exports the table with grid right-click -> Export(X) -> Save As, and records it as
#      `vartable:`.
#
# WHAT IT READS: the editor text comes back as AutoShop's RAW form -- each UTF-16 code unit carries two
# UTF-8 bytes (LE) -- so it is re-paired and decoded as UTF-8 exactly like autoshop-read-block.ps1 does.
# (Reading it as plain Unicode gives mojibake: '//' arrives as U+2F2F.)
#
# SAFETY: read-only against the project. It only closes the views IT opened, and if WM_CLOSE raises a
# "save?" prompt the answer is NEVER the yes button: it is answered No / Cancel, or ESC.
# PURE ASCII ON PURPOSE (Chinese literals in a BOM-less .ps1 are read as ANSI -> mojibake, and they can
# even shift the parser's line numbers). Chinese block names travel on the command line or come from
# AutoShop itself.
param(
  [Parameter(Mandatory=$true)][string]$ProjectDir,
  [Parameter(Mandatory=$true)][string]$MirrorDir,
  [switch]$Write,                       # without this it is a dry run: nothing is written
  [int]$Limit = 0,                      # 0 = every block that still needs work
  [int]$BatchClose = 5,                 # open this many views, read them all, then close them together
  [switch]$WithVarTables,               # FB/FC: also export the variable table in the same pass
  [string]$Only = '',                   # comma-separated block names (targeted runs / tests)
  [int]$OpenTimeoutMs = 6000,
  [int]$CloseTimeoutMs = 3000,
  [string]$ExportScript = 'autoshop-export-vartable.ps1',
  [int]$VarMenuOffsetY = 430,           # FB/FC variable-table view: Export(X) row = popup + 100,+430
  [int]$VarMenuOffsetX = 100,
  [int]$VarExpectedMenuH = 512,
  [switch]$KeepOpen                     # leave the batch open (debugging only)
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }
$swAll = [System.Diagnostics.Stopwatch]::StartNew()

if (-not ('V3.U' -as [type])) {
Add-Type -Namespace V3 -Name U -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageStr(IntPtr h, uint msg, IntPtr wp, System.Text.StringBuilder lp);
[DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr wp, IntPtr lp);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, int e);
public struct RECT { public int Left, Top, Right, Bottom; }
'@
}
if (-not ('V3.A' -as [type])) {
Add-Type -Namespace V3 -Name A -MemberDefinition @'
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object acc);
'@
}
$WM_GETTEXT = 0x000D; $WM_GETTEXTLENGTH = 0x000E; $WM_CLOSE = 0x0010
$WM_MDIGETACTIVE = 0x0229; $WM_MDIACTIVATE = 0x0222
$LD = 0x02; $LU = 0x04; $RD = 0x08; $RU = 0x10
# button texts are built from code points: No=U+5426, Cancel=U+53D6 U+6D88, Yes=U+662F (NEVER pressed).
$NO_TXT   = [string][char]0x5426
$CANCEL_TXT = [string][char]0x53D6 + [string][char]0x6D88
$YES_TXT  = [string][char]0x662F

function ClsOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][V3.U]::GetClassNameW($h,$b,256); $b.ToString().Trim() }
function TxtOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][V3.U]::GetWindowTextW($h,$b,512); $b.ToString() }
function RectOf([IntPtr]$h) { $r = New-Object V3.U+RECT; [void][V3.U]::GetWindowRect($h, [ref]$r); return $r }
function ClickAt([int]$x,[int]$y) {
  [void][V3.U]::SetCursorPos($x,$y); Start-Sleep -Milliseconds 140
  [V3.U]::mouse_event($LD,0,0,0,0); Start-Sleep -Milliseconds 60; [V3.U]::mouse_event($LU,0,0,0,0) }
function ClickRight([int]$x,[int]$y) {
  [void][V3.U]::SetCursorPos($x,$y); Start-Sleep -Milliseconds 140
  [V3.U]::mouse_event($RD,0,0,0,0); Start-Sleep -Milliseconds 80; [V3.U]::mouse_event($RU,0,0,0,0) }

function From-RawForm([string]$raw) {
  # AutoShop's Scintilla hands text back as: one UTF-16 code unit per TWO UTF-8 bytes (LE).
  if ([string]::IsNullOrEmpty($raw)) { return $raw }
  $bytes = New-Object byte[] ($raw.Length * 2)
  for ($i = 0; $i -lt $raw.Length; $i++) {
    $u = [int][char]$raw[$i]
    $bytes[2*$i] = [byte]($u -band 0xFF); $bytes[2*$i+1] = [byte](($u -shr 8) -band 0xFF)
  }
  $n = 0; while ($n -lt $bytes.Length -and $bytes[$n] -ne 0) { $n++ }
  try { return (New-Object System.Text.UTF8Encoding($false,$true)).GetString($bytes, 0, $n) } catch { return $raw }
}

# --- main window + project tree (leftmost visible SysTreeView32) ---------------------------------
$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
Write-Output ("AutoShop main hwnd={0}  pid={1}" -f $main, $proc.Id)
Write-Output ("title: {0}" -f (TxtOf $main))
$trees = New-Object System.Collections.ArrayList
$cbT = [V3.U+EnumProc]{ param($h,$p) if ((ClsOf $h) -eq 'SysTreeView32' -and [V3.U]::IsWindowVisible($h)) { [void]$trees.Add($h) }; return $true }
[void][V3.U]::EnumChildWindows($main, $cbT, [IntPtr]::Zero)
if ($trees.Count -eq 0) { throw 'no visible SysTreeView32 under the AutoShop main window' }
$tree = $trees | Sort-Object { (RectOf $_).Left } | Select-Object -First 1
$script:acc = $null
$iid = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'
$hr = [V3.A]::AccessibleObjectFromWindow($tree, [uint32]4294967292, [ref]$iid, [ref]$script:acc)
if ($null -eq $script:acc) { throw ("AccessibleObjectFromWindow failed hr=0x{0:X}" -f $hr) }
$acc = $script:acc
$childCount = 0; try { $childCount = [int]$acc.accChildCount } catch { }
$firstId = 0; $firstName = ''
foreach ($probeId in @(1,2,10,100,200,288,300,400,500)) {
  try { $n = [string]$acc.accName($probeId) } catch { continue }
  if (-not [string]::IsNullOrWhiteSpace($n)) { $firstId = $probeId; $firstName = $n; break }
}
Write-Output ("tree hwnd={0}  accChildCount={1}  first answering id={2} name='{3}'" -f $tree, $childCount, $firstId, $firstName)
if ($firstId -eq 0) { throw 'MSAA name sweep cannot read the tree (no id answered accName)' }

# --- MDI client + view helpers -------------------------------------------------------------------
$script:mdi = [IntPtr]::Zero
$cbM = [V3.U+EnumProc]{ param($h,$p) if ((ClsOf $h) -eq 'MDIClient') { $script:mdi = $h; return $false }; return $true }
[void][V3.U]::EnumChildWindows($main, $cbM, [IntPtr]::Zero)
$mdi = $script:mdi
if ($mdi -eq [IntPtr]::Zero) { throw 'no MDIClient under the main window' }
Write-Output ("MDI client hwnd={0}" -f $mdi)
# Ctrl+O is a keyboard accelerator: it reaches AutoShop only while AutoShop is the foreground window.
# v2 grabbed the foreground for the same reason; here it is done ONCE (and again per batch, in case a
# dialog or another app stole it mid-run).
[void][V3.U]::SetForegroundWindow($main)
Start-Sleep -Milliseconds 300

function Get-Views {
  # IMMEDIATE children of the MDI client only. EnumChildWindows walks EVERY descendant, which on this
  # app returns ~27 handles (each view's Scintilla, its bitmap helpers, the toolbox trees...) and made an
  # earlier probe report "27 views". GetParent()==$mdi is what makes this the real view list.
  $v = New-Object System.Collections.ArrayList
  $cb = [V3.U+EnumProc]{ param($h,$p) if ([V3.U]::GetParent($h) -eq $mdi) { [void]$v.Add($h) }; return $true }
  [void][V3.U]::EnumChildWindows($mdi, $cb, [IntPtr]::Zero)
  return $v
}
function Get-ViewByTitle([string]$title) {
  foreach ($v in (Get-Views)) { if ((TxtOf $v) -eq $title) { return $v } }
  return [IntPtr]::Zero
}
function Get-ActiveView { return [V3.U]::SendMessageW($mdi, $WM_MDIGETACTIVE, [IntPtr]::Zero, [IntPtr]::Zero) }
function Get-Scintilla([IntPtr]$view) {
  $script:sc = [IntPtr]::Zero
  $cb = [V3.U+EnumProc]{ param($h,$p) if ((ClsOf $h) -eq 'Scintilla') { $script:sc = $h; return $false }; return $true }
  [void][V3.U]::EnumChildWindows($view, $cb, [IntPtr]::Zero)
  return $script:sc
}
function Get-GridCount([IntPtr]$view) {
  $n = 0
  $cb = [V3.U+EnumProc]{ param($h,$p) if ((ClsOf $h) -like 'VSFlexGrid*') { $r = RectOf $h; if (($r.Right-$r.Left) -gt 50) { $script:gn++ } }; return $true }
  $script:gn = 0
  [void][V3.U]::EnumChildWindows($view, $cb, [IntPtr]::Zero)
  return $script:gn
}
function Read-ViewBody([IntPtr]$view) {
  $sc = Get-Scintilla $view
  if ($sc -eq [IntPtr]::Zero) { return [pscustomobject]@{ Ok=$false; Text=''; Scintilla=[IntPtr]::Zero; Ms=0; Reason='no Scintilla control in this view' } }
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $len = [int][V3.U]::SendMessageW($sc, $WM_GETTEXTLENGTH, [IntPtr]::Zero, [IntPtr]::Zero)
  $cap = [Math]::Max(256, $len + 512)
  $sb = New-Object System.Text.StringBuilder $cap
  [void][V3.U]::SendMessageStr($sc, $WM_GETTEXT, [IntPtr]$cap, $sb)
  $raw = $sb.ToString()
  $txt = From-RawForm $raw
  $txt = ($txt -replace "`r`n", "`n")
  $sw.Stop()
  return [pscustomobject]@{ Ok=$true; Text=$txt; Scintilla=$sc; Ms=$sw.ElapsedMilliseconds; Reason='' }
}
function Activate-View([IntPtr]$view, [int]$id) {
  # MEASURED 2026-09-21: AutoShop IGNORES WM_MDIACTIVATE sent to the MDI client (WM_MDIGETACTIVE never
  # changed), so the documented way is tried first and then the way proven to work on this build:
  # re-select the node by MSAA and press Ctrl+O, which switches to that block's tab.
  [void][V3.U]::SendMessageW($mdi, $WM_MDIACTIVATE, [IntPtr]::Zero, $view)
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt 600) {
    if ((Get-ActiveView) -eq $view) { return 'WM_MDIACTIVATE' }
    Start-Sleep -Milliseconds 50
  }
  if ($id -gt 0) {
    [void][V3.U]::SetForegroundWindow($main)
    try { $acc.accSelect(3, [int]$id) } catch { }
    Start-Sleep -Milliseconds 100
    [System.Windows.Forms.SendKeys]::SendWait('^o')
    $sw2 = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw2.ElapsedMilliseconds -lt 2500) {
      if ((Get-ActiveView) -eq $view) { return 'accSelect+Ctrl+O' }
      Start-Sleep -Milliseconds 50
    }
  }
  return ''
}
function Test-CsvBelongsToBlock([string]$csvPath, [string]$body) {
  # * This check exists because the export click lands on the TOP-most view: the first v3 run exported
  #   FB05's variable table into FB01's file (both views share the same MDI rectangle). Printing a
  #   correct-looking CSV full of another block's variables is the worst possible outcome, so the table
  #   is only accepted when the block's own body mentions its variable names.
  if (-not (Test-Path -LiteralPath $csvPath)) { return [pscustomobject]@{ Ok=$false; Reason='csv missing'; Hit=0; Total=0 } }
  $gbk = [System.Text.Encoding]::GetEncoding(936)   # AutoShop exports the table as GBK
  $raw = ''
  try { $raw = [System.IO.File]::ReadAllText($csvPath, $gbk) } catch { return [pscustomobject]@{ Ok=$false; Reason='csv unreadable'; Hit=0; Total=0 } }
  $lines = $raw -split "`r?`n"
  $names = New-Object System.Collections.ArrayList
  for ($i = 1; $i -lt $lines.Count; $i++) {
    $c = $lines[$i].Split(',')
    if ($c.Count -lt 3) { continue }
    $n = $c[2].Trim()
    if ($n -eq '') { continue }
    if ($n.Contains('.')) { $n = $n.Split('.')[0] }   # members share their base variable's name
    if (-not $names.Contains($n)) { [void]$names.Add($n) }
    if ($names.Count -ge 10) { break }
  }
  if ($names.Count -eq 0) { return [pscustomobject]@{ Ok=$false; Reason='csv has no variable names'; Hit=0; Total=0 } }
  if ([string]::IsNullOrWhiteSpace($body)) { return [pscustomobject]@{ Ok=$false; Reason=('block body is empty - cannot verify the table belongs to it (' + $names.Count + ' names)'); Hit=0; Total=$names.Count } }
  $hit = 0
  foreach ($n in $names) { if ($body.Contains($n)) { $hit++ } }
  $need = [Math]::Ceiling($names.Count / 2.0)
  $ok = ($hit -ge $need)
  return [pscustomobject]@{ Ok=$ok; Reason=("its variable names appear in the block body {0}/{1}" -f $hit, $names.Count); Hit=$hit; Total=$names.Count }
}
function Export-VarTable([object]$entry, [int]$id) {
  # requirement 3: the SAME pass mirrors the body AND the variable table of an FB/FC.
  $t = $entry.Target
  $p = Get-OutPaths $t.Name $t.Kind
  $grids = Get-GridCount $entry.View
  if ($grids -le 0) {
    Write-Output ("  VAR   {0,-28} : no variable-table grid in this view (grids=0) - nothing to export" -f $t.Name)
    return
  }
  if (-not $Write) { Write-Output ("  VAR   {0,-28} : DRY RUN - would export to {1}" -f $t.Name, $p.Csv); return }
  $how = 'already on top'
  if ((Get-ActiveView) -ne $entry.View) { $how = Activate-View $entry.View $id }
  if ((Get-ActiveView) -ne $entry.View) {
    $entry | Add-Member -NotePropertyName VarFail -NotePropertyValue 'view could not be brought to the front (refused: the click would export ANOTHER block''s table)' -Force
    Write-Output ("  VAR   {0,-28} : REFUSED - not the front view (activation='{1}')" -f $t.Name, $how)
    return
  }
  $swE = [System.Diagnostics.Stopwatch]::StartNew()
  $expScript = Join-Path $PSScriptRoot $ExportScript
  $out = @()
  try {
    $out = @(& powershell -STA -NoProfile -ExecutionPolicy Bypass -File $expScript -Block $t.Name -CsvPath $p.Csv `
             -MenuOffsetY $VarMenuOffsetY -MenuOffsetX $VarMenuOffsetX -ExpectedMenuH $VarExpectedMenuH 2>&1 |
             ForEach-Object { [string]$_ })
  } catch { $out = @('export threw: ' + $_.Exception.Message) }
  $swE.Stop()
  if ((Test-Path -LiteralPath $p.Csv) -and ((Get-Item -LiteralPath $p.Csv).Length -gt 0)) {
    $entry | Add-Member -NotePropertyName Csv -NotePropertyValue $p.Csv -Force
    Write-Output ("  VAR   {0,-28} : front='{1}'  csv={2} bytes  {3} ms  (ownership verified after the bodies are read)" -f `
      $t.Name, $how, (Get-Item -LiteralPath $p.Csv).Length, $swE.ElapsedMilliseconds)
  } else {
    $tail = ($out | Select-Object -Last 2) -join ' / '
    $entry | Add-Member -NotePropertyName VarFail -NotePropertyValue ('export failed: ' + $tail) -Force
    Write-Output ("  VAR   {0,-28} : FAILED to export ({1} ms) :: {2}" -f $t.Name, $swE.ElapsedMilliseconds, $tail)
  }
}
function Get-Dialogs {
  $d = New-Object System.Collections.ArrayList
  $cb = [V3.U+EnumProc]{ param($h,$p) if ((ClsOf $h) -eq '#32770' -and [V3.U]::IsWindowVisible($h)) { [void]$d.Add($h) }; return $true }
  [void][V3.U]::EnumWindows($cb, [IntPtr]::Zero)
  return $d
}
function Answer-No([IntPtr]$dlg) {
  # the mirror is READ-ONLY, so a "save?" prompt must never be answered yes. Prefer No, then Cancel, else ESC.
  $script:btns = New-Object System.Collections.ArrayList
  $cb = [V3.U+EnumProc]{ param($h,$p) if ((ClsOf $h) -eq 'Button' -and [V3.U]::IsWindowVisible($h)) { [void]$script:btns.Add($h) }; return $true }
  [void][V3.U]::EnumChildWindows($dlg, $cb, [IntPtr]::Zero)
  $pick = $null
  foreach ($b in $script:btns) { $t = TxtOf $b; if ($t -like ('*' + $NO_TXT + '*')) { $pick = $b; break } }
  if ($null -eq $pick) { foreach ($b in $script:btns) { $t = TxtOf $b; if ($t -like ('*' + $CANCEL_TXT + '*')) { $pick = $b; break } } }
  if ($null -eq $pick) {
    [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
    return 'ESC (no No/Cancel button found)'
  }
  $t = TxtOf $pick
  if ($t -like ('*' + $YES_TXT + '*')) { return 'REFUSED to press the yes button' }
  $r = RectOf $pick
  ClickAt ([int](($r.Left+$r.Right)/2)) ([int](($r.Top+$r.Bottom)/2))
  return ("pressed '" + $t + "'")
}
function Close-View([IntPtr]$view, [string]$title) {
  [void][V3.U]::SendMessageW($view, $WM_CLOSE, [IntPtr]::Zero, [IntPtr]::Zero)
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt $CloseTimeoutMs) {
    if (-not [V3.U]::IsWindow($view)) { break }
    $d = @(Get-Dialogs)
    if ($d.Count -gt 0) {
      $how = Answer-No $d[0]
      Write-Output ("      [close] save prompt on '{0}' -> {1} (NEVER the yes button)" -f $title, $how)
      Start-Sleep -Milliseconds 250
    }
    Start-Sleep -Milliseconds 60
  }
  return (-not [V3.U]::IsWindow($view))
}

# --- target list: the blocks of THIS project (files ARE the authority) ---------------------------
# Directory names follow the mirror convention the user already has: the program dir for programs,
# FB\ and FC\ for blocks with a variable table. The program dir name is built from code points (ASCII file).
$PROG_DIRNAME = [string][char]0x7A0B + [string][char]0x5E8F
$kindMap = @{ '.ST' = 'program'; '.FB' = 'fb'; '.FC' = 'fc' }
$projectName = Split-Path -Leaf $ProjectDir
$targets = New-Object System.Collections.ArrayList
$allBlocks = @(Get-ChildItem -LiteralPath $ProjectDir -File | Sort-Object Name | Where-Object { $kindMap.ContainsKey($_.Extension.ToUpper()) })
foreach ($f in $allBlocks) {
  $k = $kindMap[$f.Extension.ToUpper()]
  [void]$targets.Add([pscustomobject]@{ Name=$f.BaseName; Kind=$k; Source=$f.FullName; Ext=$f.Extension })
}
if ($Only -ne '') {
  $want = @($Only -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
  $targets = @($targets | Where-Object { $want -contains $_.Name })
  Write-Output ("-Only filter: {0} requested, {1} matched in this project" -f $want.Count, $targets.Count)
}
Write-Output ("project: {0}" -f $ProjectDir)
Write-Output ("mirror : {0}" -f $MirrorDir)
Write-Output ("blocks in project: {0} (program={1} fb={2} fc={3})  selected={4}" -f `
  $allBlocks.Count,
  @($allBlocks | Where-Object { $_.Extension.ToUpper() -eq '.ST' }).Count,
  @($allBlocks | Where-Object { $_.Extension.ToUpper() -eq '.FB' }).Count,
  @($allBlocks | Where-Object { $_.Extension.ToUpper() -eq '.FC' }).Count,
  $targets.Count)

# --- ONE MSAA sweep: name -> id (no arrow keys, no scrolling, no re-sweep per block) --------------
$nameToId = @{}
for ($i = 1; $i -le 3200; $i++) {
  $n = ''
  try { $n = [string]$acc.accName($i) } catch { continue }
  if ([string]::IsNullOrWhiteSpace($n)) { continue }
  if (-not $nameToId.ContainsKey($n)) { $nameToId[$n] = $i }   # FIRST occurrence = topmost rule
}
Write-Output ("name index: {0} names" -f $nameToId.Count)

function Get-OutPaths([string]$name, [string]$kind) {
  $kindDir = $PROG_DIRNAME
  if ($kind -eq 'fb') { $kindDir = 'FB' }
  if ($kind -eq 'fc') { $kindDir = 'FC' }
  $mdDir = Join-Path $MirrorDir $kindDir
  return [pscustomobject]@{ MdDir=$mdDir; Md=(Join-Path $mdDir ($name + '.md')); Csv=(Join-Path $mdDir ($name + '.csv')) }
}

# --- resume: what still needs work ---------------------------------------------------------------
$todo = New-Object System.Collections.ArrayList
$already = 0
foreach ($t in $targets) {
  $p = Get-OutPaths $t.Name $t.Kind
  $mdOk = Test-Path -LiteralPath $p.Md
  $csvNeeded = $WithVarTables -and ($t.Kind -ne 'program')
  $csvOk = (-not $csvNeeded) -or (Test-Path -LiteralPath $p.Csv)
  if ($mdOk -and $csvOk) { $already++; continue }
  [void]$todo.Add($t)
}
Write-Output ("resume: {0} already mirrored (skipped), {1} still need work" -f $already, $todo.Count)
# * MEASURED 2026-09-23: on a FRESH mirror the variable-table export fails for every FB/FC
#   ("waited ... for the overwrite prompt OR the dialog closing") because the Save-As dialog is handed
#   <mirror>\FB\<name>.csv while FB\ does not exist yet -- the dir used to be created much later, in the
#   body-writing step. The exporter then cannot close the dialog and aborts. So create the three stage
#   directories UP FRONT, before any export runs.
foreach ($d in @((Join-Path $MirrorDir $PROG_DIRNAME), (Join-Path $MirrorDir 'FB'), (Join-Path $MirrorDir 'FC'))) {
  if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
}
if ($Limit -gt 0 -and $todo.Count -gt $Limit) {
  $todo = @($todo | Select-Object -First $Limit)
  Write-Output ("  -Limit {0} -> taking the first {1}" -f $Limit, $todo.Count)
}
$todo = @($todo)
if ($todo.Count -eq 0) { Write-Output 'nothing to do'; exit 0 }
if (-not $Write) { Write-Output 'DRY RUN - pass -Write to write files.' }

$results = New-Object System.Collections.ArrayList
$openedTotal = 0; $readTotal = 0; $csvTotal = 0; $failTotal = 0

# --- the batch loop ------------------------------------------------------------------------------
$idx = 0
while ($idx -lt $todo.Count) {
  $batch = @($todo[$idx..([Math]::Min($idx + $BatchClose - 1, $todo.Count - 1))])
  $idx += $batch.Count
  Write-Output ''
  Write-Output ("=== batch: {0} block(s) -> open all, read all, close all ===" -f $batch.Count)
  [void][V3.U]::SetForegroundWindow($main)
  Start-Sleep -Milliseconds 120

  # 1) OPEN up to BatchClose views with MSAA (accSelect + Ctrl+O). No coordinates, no scrolling.
  $open = New-Object System.Collections.ArrayList
  foreach ($t in $batch) {
    $id = 0
    if ($nameToId.ContainsKey($t.Name)) { $id = [int]$nameToId[$t.Name] }
    $p = Get-OutPaths $t.Name $t.Kind
    if ($id -le 0) {
      [void]$results.Add([pscustomobject]@{ Block=$t.Name; Kind=$t.Kind; Status='FAIL'; Chars=0; Ms=0; Md=$p.Md; Csv=''; Reason='not found in the tree by name' })
      $failTotal++
      Write-Output ("  FAIL  {0,-28} : not found in the tree by name" -f $t.Name)
      continue
    }
    if ((Get-ViewByTitle $t.Name) -ne [IntPtr]::Zero) {
      # already open (e.g. the user had it open): use it, but never close it later
      $entry0 = [pscustomobject]@{ Target=$t; View=(Get-ViewByTitle $t.Name); OpenedByUs=$false; OpenMs=0; Method='already open'; Csv='' }
      [void]$open.Add($entry0)
      Write-Output ("  OPEN  {0,-28} : already open (will NOT be closed by us)" -f $t.Name)
      # an already-open view is not necessarily the front one, so it needs a real activation first
      if ($WithVarTables -and $t.Kind -ne 'program') { Export-VarTable $entry0 $id }
      continue
    }
    $swO = [System.Diagnostics.Stopwatch]::StartNew()
    $err = ''
    try { $acc.accSelect(3, [int]$id) } catch { $err = $_.Exception.Message }
    Start-Sleep -Milliseconds 100
    [System.Windows.Forms.SendKeys]::SendWait('^o')
    $view = [IntPtr]::Zero
    while ($swO.ElapsedMilliseconds -lt $OpenTimeoutMs) {
      $view = Get-ViewByTitle $t.Name
      if ($view -ne [IntPtr]::Zero) { break }
      Start-Sleep -Milliseconds 50
    }
    $swO.Stop()
    if ($view -eq [IntPtr]::Zero) {
      [void]$results.Add([pscustomobject]@{ Block=$t.Name; Kind=$t.Kind; Status='FAIL'; Chars=0; Ms=$swO.ElapsedMilliseconds; Md=$p.Md; Csv=''; Reason=('no view appeared for id=' + $id + ' ' + $err) })
      $failTotal++
      Write-Output ("  FAIL  {0,-28} : accSelect({1}) + Ctrl+O produced no view in {2} ms {3}" -f $t.Name, $id, $OpenTimeoutMs, $err)
      continue
    }
    [void]$open.Add([pscustomobject]@{ Target=$t; View=$view; OpenedByUs=$true; OpenMs=$swO.ElapsedMilliseconds; Method='accSelect+Ctrl+O'; Csv='' })
    $openedTotal++
    Write-Output ("  OPEN  {0,-28} : id={1}  view={2}  {3} ms  [accSelect+Ctrl+O]" -f $t.Name, $id, $view, $swO.ElapsedMilliseconds)
    # * EXPORT THE VARIABLE TABLE RIGHT NOW, WHILE THIS BLOCK'S VIEW IS THE FRONT ONE.
    #   Opening a block brings it to the front, so nothing has to be activated here. Exporting LATER
    #   (after the whole batch is open) is what produced WRONG data in the first v3 run: the export click
    #   hits the top-most view, so FB05's table was written into FB01's file (MEASURED 2026-09-21).
    if ($WithVarTables -and $t.Kind -ne 'program') { Export-VarTable $open[$open.Count - 1] $id }
  }

  if ($open.Count -eq 0) { continue }
  $viewsNow = @(Get-Views)
  Write-Output ("  -> {0} view(s) open now (this batch opened {1}); ACTIVE view = {2}" -f `
    $viewsNow.Count, @($open | Where-Object { $_.OpenedByUs }).Count, (Get-ActiveView))

  # 2) READ every open view WITHOUT activating it
  $activeBefore = Get-ActiveView
  foreach ($o in $open) {
    $isActive = ($o.View -eq $activeBefore)
    $tag = 'NON-ACTIVE'; if ($isActive) { $tag = 'ACTIVE' }
    $r = Read-ViewBody $o.View
    $p = Get-OutPaths $o.Target.Name $o.Target.Kind
    if (-not $r.Ok) {
      [void]$results.Add([pscustomobject]@{ Block=$o.Target.Name; Kind=$o.Target.Kind; Status='FAIL'; Chars=0; Ms=$o.OpenMs; Md=$p.Md; Csv=''; Reason=('read failed: ' + $r.Reason) })
      $failTotal++
      Write-Output ("  FAIL  {0,-28} : {1}" -f $o.Target.Name, $r.Reason)
      continue
    }
    $readTotal++
    $lines = @($r.Text -split "`n").Count
    $o | Add-Member -NotePropertyName Text -NotePropertyValue $r.Text -Force
    $o | Add-Member -NotePropertyName Chars -NotePropertyValue $r.Text.Length -Force
    $o | Add-Member -NotePropertyName Lines -NotePropertyValue $lines -Force
    $o | Add-Member -NotePropertyName ReadMs -NotePropertyValue $r.Ms -Force
    # The accounting row is created HERE so that a dry run reports real per-block numbers as well.
    # (It used to be created only inside the -Write branch, so a dry run claimed "0 block(s)".)
    $st = 'OK'; if (-not $Write) { $st = 'DRY' }
    $row = [pscustomobject]@{ Block=$o.Target.Name; Kind=$o.Target.Kind; Status=$st; Chars=$r.Text.Length; Ms=($o.OpenMs + $r.Ms); Md=$p.Md; Csv=''; Reason='' }
    $o | Add-Member -NotePropertyName Row -NotePropertyValue $row -Force
    [void]$results.Add($row)
    Write-Output ("  READ  {0,-28} : [{1}] chars={2} lines={3} read={4} ms" -f $o.Target.Name, $tag, $r.Text.Length, $lines, $r.Ms)
  }

  # 3) VERIFY every exported variable table really belongs to its block (no silent wrong data)
  #    The export click acts on the FRONT view, so a mismatch is possible; a table whose variable names
  #    do not appear in the block body is deleted and reported instead of being kept.
  foreach ($o in $open) {
    if (-not $o.PSObject.Properties['Csv'] -or $o.Csv -eq '') { continue }
    if (-not $o.PSObject.Properties['Text']) { continue }
    $v = Test-CsvBelongsToBlock $o.Csv $o.Text
    if ($v.Ok) {
      $csvTotal++
      Write-Output ("  VAROK {0,-28} : {1}  ->  {2}" -f $o.Target.Name, $v.Reason, (Split-Path -Leaf $o.Csv))
    } else {
      # USER RULE (2026-09-23, after two WRONG rejections threw a correct export away): a failed
      # attribution check must NEVER delete the exported table. Keep the bytes, park them under a
      # .suspect suffix so they cannot masquerade as a verified table, and say so in the report.
      $keptLeaf = (Split-Path -Leaf $o.Csv)
      $parked = $o.Csv + '.suspect'
      try { Move-Item -LiteralPath $o.Csv -Destination $parked -Force; $keptLeaf = (Split-Path -Leaf $parked) } catch { }
      Write-Output ("  VARBAD{0,-28} : the exported table did NOT verify ({1}) - KEPT as {2} (never deleted)" -f $o.Target.Name, $v.Reason, $keptLeaf)
      $o.Csv = ''
      $o | Add-Member -NotePropertyName VarFail -NotePropertyValue ('exported table NOT verified: ' + $v.Reason + ' (kept as ' + $keptLeaf + ', not accepted)') -Force
    }
  }

  # 4) WRITE the block bodies
  if ($Write) {
    foreach ($o in $open) {
      if (-not $o.PSObject.Properties['Text']) { continue }
      $p = Get-OutPaths $o.Target.Name $o.Target.Kind
      if (-not (Test-Path -LiteralPath $p.MdDir)) { [void](New-Item -ItemType Directory -Path $p.MdDir -Force) }
      $vt = ''
      if ($o.PSObject.Properties['Csv'] -and $o.Csv -ne '') { $vt = (Split-Path -Leaf (Split-Path -Parent $o.Csv)) + '\' + (Split-Path -Leaf $o.Csv) }
      # language tag + fence follow the mirror convention the user already has (ST / FB / FC)
      $lang = 'ST'; $fence = 'st'
      if ($o.Target.Kind -eq 'fb') { $lang = 'FB'; $fence = 'fb' }
      if ($o.Target.Kind -eq 'fc') { $lang = 'FC'; $fence = 'fc' }
      $fm = @()
      $fm += '---'
      $fm += ('project: ' + $projectName)
      $fm += ('kind: ' + $o.Target.Kind)
      $fm += ('block: ' + $o.Target.Name)
      $fm += ('language: ' + $lang)
      $fm += ('source: ' + $o.Target.Source)
      $fm += ('chars: ' + $o.Chars)
      $fm += ('lines: ' + $o.Lines)
      if ($vt -ne '') { $fm += ('vartable: ' + $vt) }
      $fm += 'status: EXTRACTED'
      $fm += '---'
      $fm += ''
      $fm += ('```' + $fence)
      $body = ($fm -join "`n") + "`n" + $o.Text
      if (-not $body.EndsWith("`n")) { $body += "`n" }
      $body += '```' + "`n"
      [System.IO.File]::WriteAllText($p.Md, $body, (New-Object System.Text.UTF8Encoding($false)))
      # update the accounting row created at READ time (do not add a second one for the same block)
      $csvForReport = ''
      if ($o.PSObject.Properties['Csv']) { $csvForReport = $o.Csv }
      if ($o.PSObject.Properties['Row']) {
        $o.Row.Status = 'OK'; $o.Row.Csv = $csvForReport; $o.Row.Md = $p.Md
        if ($o.PSObject.Properties['VarFail']) {
          # the body is fine but the variable table is missing or was rejected: say so, never pretend OK
          $o.Row.Status = 'PARTIAL'; $o.Row.Reason = $o.VarFail
        }
      }
      Write-Output ("  WROTE {0,-28} : {1} bytes -> {2}" -f $o.Target.Name, (Get-Item -LiteralPath $p.Md).Length, (Split-Path -Leaf $p.Md))
    }
  }

  # 5) CLOSE the batch together - only the views this script opened
  if (-not $KeepOpen) {
    $mine = @($open | Where-Object { $_.OpenedByUs })
    Write-Output ("  CLOSE {0} view(s) together: {1}" -f $mine.Count, (($mine | ForEach-Object { $_.Target.Name }) -join ', '))
    foreach ($o in $mine) { $null = Close-View $o.View $o.Target.Name }
    Start-Sleep -Milliseconds 200
    $left = @(Get-Views)
    Write-Output ("  -> views left: {0}  [{1}]" -f $left.Count, (($left | ForEach-Object { TxtOf $_ }) -join ' | '))
  }
}

# --- per-block accounting (NOTHING may be silently skipped) ---------------------------------------
Write-Output ''
Write-Output '=== per-block accounting ==='
Write-Output ('  {0,-30} {1,-9} {2,-6} {3,7} {4,9}  {5}' -f 'BLOCK', 'KIND', 'STATUS', 'CHARS', 'MS', 'ARTIFACTS / REASON')
foreach ($r in $results) {
  $art = ''
  if ($r.Status -eq 'OK' -or $r.Status -eq 'DRY' -or $r.Status -eq 'PARTIAL') {
    $art = (Split-Path -Leaf $r.Md)
    if ($r.Csv -ne '') { $art += ' + ' + (Split-Path -Leaf $r.Csv) }
    if ($r.Status -eq 'DRY') { $art += '  (DRY - not written)' }
    if ($r.Status -eq 'PARTIAL') { $art += '  [body only] ' + $r.Reason }
  } else { $art = $r.Reason }
  Write-Output ('  {0,-30} {1,-9} {2,-6} {3,7} {4,9}  {5}' -f $r.Block, $r.Kind, $r.Status, $r.Chars, $r.Ms, $art)
}
$okN = @($results | Where-Object { $_.Status -eq 'OK' -or $_.Status -eq 'DRY' }).Count
$partialN = @($results | Where-Object { $_.Status -eq 'PARTIAL' }).Count
$failN = @($results | Where-Object { $_.Status -ne 'OK' -and $_.Status -ne 'DRY' -and $_.Status -ne 'PARTIAL' }).Count
$untouched = $todo.Count - $results.Count
Write-Output ''
Write-Output ("accounting: OK={0}  PARTIAL={1}  FAIL={2}  not-attempted={3}  (batch target set {4})" -f $okN, $partialN, $failN, $untouched, $todo.Count)
Write-Output ("views opened by this run: {0}   bodies read: {1}   var tables verified: {2}" -f $openedTotal, $readTotal, $csvTotal)
if ($partialN -gt 0) {
  Write-Output 'PARTIAL (body mirrored, variable table missing/rejected - each line names why):'
  foreach ($r in ($results | Where-Object { $_.Status -eq 'PARTIAL' })) { Write-Output ('   - {0}: {1}' -f $r.Block, $r.Reason) }
}
if ($failN -gt 0) {
  Write-Output 'FAILURES (each one names its reason, nothing is dropped silently):'
  foreach ($r in ($results | Where-Object { $_.Status -ne 'OK' })) { Write-Output ('   - {0}: {1}' -f $r.Block, $r.Reason) }
}
$sec = $swAll.Elapsed.TotalSeconds
$per = 0.0
if ($results.Count -gt 0) { $per = $sec / $results.Count }
Write-Output ("### TOTAL {0:N1} s for {1} block(s) = {2:N2} s/block (open+read{3}; variable tables included)" -f `
  $sec, $results.Count, $per, $(if ($WithVarTables) { '+var-table' } else { '' }))
if (-not $Write) { Write-Output 'DRY RUN - nothing was written. Add -Write.' }
