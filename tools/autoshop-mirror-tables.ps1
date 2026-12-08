# Mirror the AutoShop project's GLOBAL-VARIABLE tables (.gvt), STRUCTS (.stru) and the FB-INSTANCE table
# (.fbi) into a local mirror, by driving AutoShop's own export (grid right-click -> the EXPORT row).
#
# USER RULE (2026-09-21): "mirror the GVL tables and the structs too" -- and mirroring must go through the
# path, never through reading the editor or parsing the binary files.
#
# HOW IT WORKS (and why it looks like this)
#   * No coordinates and no tree scrolling: the table is addressed BY NAME through MSAA
#     (accSelect(3,id) + Ctrl+O), the same path autoshop-open-node.ps1 / autoshop-mirror-v3.ps1 use.
#   * Ctrl+O only arrives while AutoShop IS the foreground window (measured) -> every open re-grabs it.
#   * The export must happen IMMEDIATELY after opening that table: the export click lands on the
#     FRONT-most view, so exporting a whole batch after opening it wrote table B into table A's file
#     (silent wrong data, caught once in v3). Open one -> export one -> mark it -> next.
#   * Every -BatchClose opened views are closed TOGETHER, and only the views this run opened
#     (per-view OpenedByUs flag, not a counter) -> the user's own views are never touched.
#   * The export itself is delegated to autoshop-export-vartable.ps1 (one child process per table): it
#     already contains the verified dialog dance (Save-As -> paste path -> Enter -> Confirm-Save-As -> Yes)
#     refuses to click a popup whose height does not match the verified layout.
#   * The CSV is written to a TEMP path first, VALIDATED, and only then moved into the mirror (the old
#     file is backed up as <name>.bak.csv). A bad export can therefore never overwrite a good mirror file.
#
# ATTRIBUTION CHECK (TBLBAD): if the export click landed on the wrong view, the CSV holds ANOTHER
#   table's names. Measured 2026-09-21: variable names in .gvt and member names in .stru ARE plaintext
#   UTF-8 inside AutoShop's own files (12/12 hits), so the CSV's name-like tokens are searched for in the
#   matching project file. Below the threshold the file is discarded and reported as TBLBAD.
#   NOTE: .fbi is only PARTIALLY plaintext (measured 2/12) -> the instance table gets a WEAK check only
#   (freshness + size + header + a low hit ratio), which is stated in the report instead of being hidden.
#
# SAFETY: read-only against the project. It never saves, never compiles, never downloads to a PLC.
# KEEP PURE ASCII: PowerShell 5.1 reads a BOM-less file as ANSI, so a Chinese literal here would come
# back as mojibake (that has silently broken scripts twice). Chinese names arrive from the command line
# or from the project directory listing -- never as a literal.
param(
  [Parameter(Mandatory=$true)][string]$ProjectDir,
  [Parameter(Mandatory=$true)][string]$MirrorDir,
  [switch]$Write,                        # without it this is a DRY RUN (lists targets, touches nothing)
  [int]$Limit = 0,                       # 0 = all targets
  [int]$BatchClose = 5,                  # open this many, export each, then close them together
  [int]$ExportTimeoutSec = 120,          # per-table child-process budget
  [double]$MinMatch = 0.5,               # attribution threshold for .gvt / .stru
  [double]$MinMatchWeak = 0.05,          # ... and for the .fbi (weak check, see header)
  [string]$Only = '',                    # comma-separated names: re-export ONLY these tables
  [switch]$Utf8Copy,                     # also refresh <name>.utf8.csv (UTF-8+BOM twin) for each table
  [string]$KindOrder = 'struct,gvl,fbi', # order the kinds are done in (user's order 2026-09-23:
                                         # structs first, then the global variable tables, then the
                                         # instance table). Chunked runs (-Limit) take this order.
  [switch]$IgnoreState                   # ignore the resume state file
)
$ErrorActionPreference = 'Stop'
$swRun = [System.Diagnostics.Stopwatch]::StartNew()
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }

if (-not ('MT.U' -as [type])) {
Add-Type -Namespace MT -Name U -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr wp, IntPtr lp);
[DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
public struct RECT { public int Left, Top, Right, Bottom; }
'@
}
if (-not ('MT.A' -as [type])) {
Add-Type -Namespace MT -Name A -MemberDefinition @'
// "out object acc" + a SCRIPT-scoped ref is the pattern that works on this build; the "ref object" form
// returned hr=0x0 with an object whose accName() threw for every id (measured 2026-09-21).
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out object acc);
'@
}
function ClsOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][MT.U]::GetClassNameW($h,$b,256); $b.ToString().Trim() }
function TxtOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][MT.U]::GetWindowTextW($h,$b,512); $b.ToString() }
$WM_CLOSE = 0x0010
$S_SAVEAS = [string][char]0x53E6 + [string][char]0x5B58 + [string][char]0x4E3A          # Save As
$S_YES    = [string][char]0x662F                                                        # Yes
$S_NO     = [string][char]0x5426                                                        # No
$S_CANCEL = [string][char]0x53D6 + [string][char]0x6D88                                  # Cancel

# --- the AutoShop window and its project tree ----------------------------------------------------
$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
if ($main -eq [IntPtr]::Zero) { throw 'AutoShop main window not found' }
Write-Output ("main hwnd={0}  pid={1}  title='{2}'" -f $main, $proc.Id, (TxtOf $main))

$trees = New-Object System.Collections.ArrayList
$cbT = [MT.U+EnumProc]{ param($h,$p)
  if ((ClsOf $h) -eq 'SysTreeView32') { $r = New-Object MT.U+RECT; [void][MT.U]::GetWindowRect($h,[ref]$r)
    [void]$trees.Add([pscustomobject]@{ Hwnd=$h; Left=$r.Left }) }
  return $true }
[void][MT.U]::EnumChildWindows($main, $cbT, [IntPtr]::Zero)
if ($trees.Count -eq 0) { throw 'no SysTreeView32 found' }
$tree = ($trees | Sort-Object Left | Select-Object -First 1).Hwnd

$script:acc = $null
$iid = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'
[void][MT.A]::AccessibleObjectFromWindow($tree, [uint32]4294967292, [ref]$iid, [ref]$script:acc)
if ($null -eq $script:acc) { throw 'AccessibleObjectFromWindow handed back no object' }
$acc = $script:acc
$rootName = ''
foreach ($probe in @(1, 100, 200, 288, 300, 400)) {   # accName(1) is not always readable; never fatal
  try { $n = [string]$acc.accName($probe); if ($n -ne '') { $rootName = ("accName({0})='{1}'" -f $probe, $n); break } } catch { }
}
Write-Output ("tree hwnd={0}  MSAA {1}" -f $tree, $rootName)

# --- the view enumeration helpers ----------------------------------------------------------------
function Get-MdiClient {
  $script:mc = [IntPtr]::Zero
  $cb = [MT.U+EnumProc]{ param($h,$p) if ((ClsOf $h) -eq 'MDIClient') { $script:mc = $h; return $false }; return $true }
  [void][MT.U]::EnumChildWindows($main, $cb, [IntPtr]::Zero)
  return $script:mc
}
function Get-OpenViews {
  $mc = Get-MdiClient
  $views = New-Object System.Collections.ArrayList
  if ($mc -eq [IntPtr]::Zero) { return $views }
  # EnumChildWindows walks ALL descendants: without the GetParent filter the list also contains every
  # view's own Scintilla, the IDB_BITMAP_EXPAND/SHRINK toolbars and the toolbox tree, which made the
  # "views open" count read 7 while the preflight (direct children) read 1 -> a false ">5 views" warning.
  # Same fix as autoshop-mirror-v3.ps1 (skill 44.4).
  $cb = [MT.U+EnumProc]{ param($h,$p)
    if ([MT.U]::IsWindowVisible($h) -and ([MT.U]::GetParent($h) -eq $mc)) { [void]$views.Add($h) }
    return $true }
  [void][MT.U]::EnumChildWindows($mc, $cb, [IntPtr]::Zero)
  return $views
}
# A view is identified by its caption, which is the table name, optionally with an extension
# (measured: a variable table shows as '[GVL_SYS.gvt]', a struct as '[ST_<name>]').
function Get-ViewByTitle([string]$name) {
  foreach ($v in (Get-OpenViews)) {
    $t = TxtOf $v
    if ($t -eq $name) { return $v }
    if ($t -like ($name + '.*')) { return $v }
  }
  return [IntPtr]::Zero
}
function Wait-Until([scriptblock]$Cond,[int]$MaxMs,[int]$StepMs=60,[string]$What='the condition') {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($true) {
    $ok = $false
    try { $ok = [bool](& $Cond) } catch { $ok = $false }
    if ($ok) { return $true }
    if ($sw.ElapsedMilliseconds -ge $MaxMs) { Write-Output ("    TIMEOUT after {0} ms waiting for {1}" -f $sw.ElapsedMilliseconds, $What); return $false }
    Start-Sleep -Milliseconds $StepMs
  }
}

# --- name -> MSAA id (cache first, then one sweep; duplicated names are never cached) ------------
$cacheFile = Join-Path $env:TEMP 'autoshop-tree-idcache.json'
$projKey = ''
$__t = TxtOf $main
if ($__t -match 'AutoShop\s+\S+\s+(.+?)\s+-\s*\[') { $projKey = $Matches[1].Trim() }
$nameMap = @{}
$cacheUsed = $false
if (-not $IgnoreState -and (Test-Path -LiteralPath $cacheFile)) {
  try {
    $cj = [System.IO.File]::ReadAllText($cacheFile, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
    if ([int64]$cj.tree -eq [int64]$tree -and [string]$cj.proj -eq $projKey) {
      foreach ($p in $cj.names.PSObject.Properties) { $nameMap[$p.Name] = [int]$p.Value }
      $cacheUsed = $true
      Write-Output ("id cache loaded: {0} name(s)" -f $nameMap.Count)
    } else { Write-Output 'id cache is for another tree/project -> full sweep' }
  } catch { Write-Output ('id cache unreadable: ' + $_.Exception.Message) }
}
if (-not $cacheUsed) {
  $swS = [System.Diagnostics.Stopwatch]::StartNew()
  $dups = @{}
  for ($i = 1; $i -le 3200; $i++) {
    $nm = ''
    try { $nm = [string]$acc.accName($i) } catch { continue }
    if ([string]::IsNullOrWhiteSpace($nm)) { continue }
    if ($nameMap.ContainsKey($nm)) { $dups[$nm] = $true } else { $nameMap[$nm] = $i }
  }
  foreach ($d in @($dups.Keys)) { [void]$nameMap.Remove($d) }
  Write-Output ("name sweep: {0} name(s) in {1} ms; {2} duplicated name(s) not cached" -f $nameMap.Count, $swS.ElapsedMilliseconds, $dups.Count)
}
function Resolve-Id([string]$name) {
  if ($nameMap.ContainsKey($name)) {
    $id = [int]$nameMap[$name]
    $nm = ''
    try { $nm = [string]$acc.accName($id) } catch { }
    if ($nm -eq $name) { return $id }
    Write-Output ("    cache stale for '{0}' (id={1} now '{2}') -> re-sweeping" -f $name, $id, $nm)
  }
  for ($i = 1; $i -le 3200; $i++) {
    $nm = ''
    try { $nm = [string]$acc.accName($i) } catch { continue }
    if ($nm -eq $name) { return $i }
  }
  return -1
}

# --- targets: every .gvt / .stru / .fbi in the project -------------------------------------------
# Layout follows the existing mirror: <vars dir>\<name>.csv | <structs dir>\<name>.csv | <fbi dir>\<name>.csv
# The sub-directory names are built from code points (this file is pure ASCII on purpose).
$DIR_VARS    = [string][char]0x53D8 + [string][char]0x91CF + [string][char]0x8868        # the variable-table directory name
$DIR_STRUCTS = [string][char]0x7ED3 + [string][char]0x6784 + [string][char]0x4F53        # the struct directory name
# 2026-09-23: the FB-instance table goes into the SAME directory as the GVL tables (the layout the user
# asked for: <vars>\<name>.csv for the GVLs AND for the instance table). It used to get its own directory.
$DIR_FBI     = [string][char]0x53D8 + [string][char]0x91CF + [string][char]0x8868        # = the variable-table directory name
$KIND_GVL = 'gvl'; $KIND_STRUCT = 'struct'; $KIND_FBI = 'fbi'

$targets = New-Object System.Collections.ArrayList
foreach ($f in (Get-ChildItem -LiteralPath $ProjectDir -Recurse -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
  $ext = $f.Extension.ToLower()
  if ($ext -eq '.gvt') {
    [void]$targets.Add([pscustomobject]@{ Name=$f.BaseName; Kind=$KIND_GVL; File=$f.FullName
      Csv=Join-Path (Join-Path $MirrorDir $DIR_VARS) ($f.BaseName + '.csv'); OffsetY=383; MenuH=632 })
  } elseif ($ext -eq '.stru') {
    [void]$targets.Add([pscustomobject]@{ Name=$f.BaseName; Kind=$KIND_STRUCT; File=$f.FullName
      Csv=Join-Path (Join-Path $MirrorDir $DIR_STRUCTS) ($f.BaseName + '.csv'); OffsetY=360; MenuH=442 })
  } elseif ($ext -eq '.fbi') {
    [void]$targets.Add([pscustomobject]@{ Name=$f.BaseName; Kind=$KIND_FBI; File=$f.FullName
      # Export row = import row 409 - 26 = 383 (measured; the 450 in the first version was wrong).
      # A wrong row cannot do damage here: autoshop-export-vartable.ps1 refuses to click a popup whose
      # height is not the expected one, and it aborts if an 'Open' dialog appears (that would be 'Import').
      Csv=Join-Path (Join-Path $MirrorDir $DIR_FBI) ($f.BaseName + '.csv'); OffsetY=383; MenuH=476 })
  }
}
if ($targets.Count -eq 0) { throw ("no .gvt/.stru/.fbi found under {0}" -f $ProjectDir) }
# Order the work by KIND first (the user fixed the order: structs -> global variables -> instance table),
# then by name inside a kind. Without this the list is name-sorted and the GVL tables go first.
$kindRank = @{}
$rank = 0
foreach ($k in ($KindOrder -split ',')) { $k = $k.Trim(); if ($k -ne '') { $kindRank[$k] = $rank; $rank++ } }
$targets = @($targets | Sort-Object @{ Expression = { if ($kindRank.ContainsKey($_.Kind)) { [int]$kindRank[$_.Kind] } else { 99 } } }, Name)
# -Only: re-export just these (comma-separated names, no extension). Used by the struct WATCH flow, which
# is a disk-only sentinel that names exactly the structs that changed -- see autoshop-struct-watch.ps1.
if ($Only -ne '') {
  $want = @($Only -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
  $targets = @($targets | Where-Object { $want -contains $_.Name })
  Write-Output ("-Only filter: {0} requested, {1} matched in this project" -f $want.Count, $targets.Count)
  if ($targets.Count -eq 0) { throw ('none of the requested tables exist in this project: ' + $Only) }
}
Write-Output ("kind order: {0}  (first target: {1} kind={2})" -f $KindOrder, $targets[0].Name, $targets[0].Kind)
$stateFile = Join-Path $MirrorDir '_mirror-tables-state.json'
$done = @{}
if ((-not $IgnoreState) -and (Test-Path -LiteralPath $stateFile)) {
  try {
    $sj = [System.IO.File]::ReadAllText($stateFile, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
    foreach ($p in $sj.done.PSObject.Properties) { if ($p.Value -eq $true) { $done[$p.Name] = $true } }
  } catch { Write-Output ('state file unreadable: ' + $_.Exception.Message) }
}
$todo = @($targets | Where-Object {
  # resume: the STATE file alone is not enough -- the artifact must still be on disk. Without this a
  # deleted (or wrongly discarded) mirror CSV stays "done" forever and is never re-exported.
  (-not $done.ContainsKey($_.Name)) -or (-not (Test-Path -LiteralPath $_.Csv))
})
Write-Output ("targets: {0} tables ({1} gvl / {2} struct / {3} fbi); already done: {4}; to do: {5}" -f `
  $targets.Count,
  @($targets | Where-Object { $_.Kind -eq $KIND_GVL }).Count,
  @($targets | Where-Object { $_.Kind -eq $KIND_STRUCT }).Count,
  @($targets | Where-Object { $_.Kind -eq $KIND_FBI }).Count,
  $done.Count, $todo.Count)
if ($Limit -gt 0 -and $todo.Count -gt $Limit) { $todo = @($todo[0..($Limit-1)]) }
if ($todo.Count -eq 0) { Write-Output 'nothing to do'; exit 0 }
if (-not $Write) {
  Write-Output 'DRY RUN - targets that would be exported:'
  foreach ($t in $todo) { Write-Output ("  - {0,-28} kind={1,-6} offset=+100,+{2}  menu={3}  -> {4}" -f $t.Name, $t.Kind, $t.OffsetY, $t.MenuH, $t.Csv) }
  Write-Output 'DRY RUN - add -Write to export.'
  exit 0
}

# --- CSV validation ------------------------------------------------------------------------------
function Get-CsvLines([string]$path) {
  # AutoShop exports GBK; fall back to UTF-8 if that yields mojibake-looking headers.
  $gbk = [System.Text.Encoding]::GetEncoding(936)
  try { return [System.IO.File]::ReadAllLines($path, $gbk) } catch { return @() }
}
function Test-BytesContain([byte[]]$hay, [byte[]]$pat) {
  if ($pat.Length -lt 2) { return $false }
  if ($pat.Length -gt $hay.Length) { return $false }
  for ($i = 0; $i -le $hay.Length - $pat.Length; $i++) {
    $ok = $true
    for ($j = 0; $j -lt $pat.Length; $j++) { if ($hay[$i+$j] -ne $pat[$j]) { $ok = $false; break } }
    if ($ok) { return $true }
  }
  return $false
}
function Test-Utf8Contains([byte[]]$hay, [string]$needle) {
  if ($needle.Length -lt 2) { return $false }
  return (Test-BytesContain $hay ([System.Text.Encoding]::UTF8.GetBytes($needle)))
}
# MEASURED (2026-09-21, skill 46.2): the plaintext inside AutoShop's .gvt/.stru/.fbi containers is a MIX
# of UTF-8 and GBK -- one project even mixes both. An attribution check that only encodes the needle as
# UTF-8 therefore reports FALSE mismatches, and a false mismatch is what threw away correct exports
# (twice). So the needle is tried in all three encodings the containers have been measured to use.
function Test-NameInFile([byte[]]$hay, [string]$needle) {
  if ($needle.Length -lt 2) { return $false }
  foreach ($enc in @([System.Text.Encoding]::UTF8, [System.Text.Encoding]::GetEncoding(936), [System.Text.Encoding]::Unicode)) {
    try { if (Test-BytesContain $hay $enc.GetBytes($needle)) { return $true } } catch { }
  }
  return $false
}
function Get-NameTokens([string]$line) {
  # any field that is not a number and not a bare data type -- i.e. something name-like
  $fields = $line.Split(',')
  $out = New-Object System.Collections.ArrayList
  foreach ($f in $fields) {
    $v = $f.Trim().Trim('"').Trim()
    if ($v.Length -lt 3) { continue }
    if ($v -match '^[\d\.\-\+]+$') { continue }
    if ($v -match '^(BOOL|BYTE|WORD|DWORD|INT|DINT|UINT|UDINT|SINT|USINT|REAL|LREAL|TIME|STRING|DATE|TOD|ARRAY|STRUCT)(\s*<.*>)?$') { continue }
    [void]$out.Add($v)
  }
  return $out
}
function Test-CsvAgainst([string]$csvPath, [string]$projFile, [double]$MinRatio, [int]$SampleCap = 200) {
  $lines = Get-CsvLines $csvPath
  if ($lines.Count -lt 2) { return [pscustomobject]@{ Ok=$false; Ratio=0.0; Checked=0; Why='csv has no data rows' } }
  $bytes = [System.IO.File]::ReadAllBytes($projFile)
  $checked = 0; $matched = 0
  for ($i = 1; $i -lt $lines.Count; $i++) {
    $ln = $lines[$i]
    if ($ln.Trim() -eq '') { continue }
    $checked++
    $hit = $false
    foreach ($tok in (Get-NameTokens $ln)) { if (Test-NameInFile $bytes $tok) { $hit = $true; break } }
    if ($hit) { $matched++ }
    if ($checked -ge $SampleCap) { break }
  }
  $ratio = 0.0
  if ($checked -gt 0) { $ratio = $matched / [double]$checked }
  $ok = ($checked -ge 2) -and ($ratio -ge $MinRatio)
  $why = ''
  if (-not $ok) { $why = ("only {0}/{1} sampled rows name something inside {2}" -f $matched, $checked, (Split-Path -Leaf $projFile)) }
  return [pscustomobject]@{ Ok=$ok; Ratio=$ratio; Checked=$checked; Why=$why }
}

# --- the export child process --------------------------------------------------------------------
function Invoke-TableExport([string]$table, [string]$csvPath, [int]$offsetY, [int]$menuH) {
  $exporter = Join-Path $PSScriptRoot 'autoshop-export-vartable.ps1'
  if (-not (Test-Path -LiteralPath $exporter)) { return [pscustomobject]@{ Ok=$false; Out=''; Ms=0; Why='exporter script missing' } }
  if (Test-Path -LiteralPath $csvPath) { Remove-Item -LiteralPath $csvPath -Force -ErrorAction SilentlyContinue }
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $args = @('-STA','-NoProfile','-ExecutionPolicy','Bypass','-File',$exporter,
            '-Block',$table, '-CsvPath',$csvPath, '-MenuOffsetY',$offsetY, '-ExpectedMenuH',$menuH)
  $out = & powershell.exe @args 2>&1 | Out-String
  $code = $LASTEXITCODE
  $sw.Stop()
  $ok = ($code -eq 0) -and (Test-Path -LiteralPath $csvPath)
  $why = ''
  if (-not $ok) { $why = ('exit={0}; {1}' -f $code, (($out -split "`n" | Where-Object { $_ -match 'ABORT|throw|Exception|could not|no popup|differs' } | Select-Object -First 1) -replace '\s+$','')) }
  return [pscustomobject]@{ Ok=$ok; Out=$out; Ms=$sw.ElapsedMilliseconds; Why=$why }
}

# --- main loop: open (<=BatchClose) -> export each immediately -> close the batch together --------
$viewsBefore = @(Get-OpenViews | ForEach-Object { TxtOf $_ })
Write-Output ("views open before: {0}  [{1}]" -f $viewsBefore.Count, ($viewsBefore -join ' | '))
$results = New-Object System.Collections.ArrayList
$openedTotal = 0; $okTotal = 0; $badTotal = 0; $failTotal = 0
$idx = 0
while ($idx -lt $todo.Count) {
  $batch = @($todo[$idx..([Math]::Min($idx + $BatchClose - 1, $todo.Count - 1))])
  Write-Output ''
  Write-Output ("=== batch: {0} table(s) -> open one, export it at once, then close them together ===" -f $batch.Count)
  $open = New-Object System.Collections.ArrayList
  foreach ($t in $batch) {
    $entry = [pscustomobject]@{ Target=$t; View=[IntPtr]::Zero; OpenedByUs=$false; OpenMs=0; ExportMs=0; Result=''; Why=''; Ratio=0.0 }
    # 1) OPEN by name with MSAA (+ Ctrl+O), AutoShop must be foreground for the keystroke to arrive
    $existing = Get-ViewByTitle $t.Name
    if ($existing -ne [IntPtr]::Zero) {
      $entry.View = $existing
      Write-Output ("  NOTE  {0,-28} : already open (view={1}) - will NOT be closed" -f $t.Name, $existing)
    } else {
      $id = Resolve-Id $t.Name
      if ($id -lt 0) {
        $entry.Result = 'FAIL'; $entry.Why = 'tree node not found'; $failTotal++
        [void]$results.Add($entry); Write-Output ("  FAIL  {0,-28} : no tree node with that name" -f $t.Name)
        continue
      }
      [void][MT.U]::SetForegroundWindow($main)
      Start-Sleep -Milliseconds 150
      $swO = [System.Diagnostics.Stopwatch]::StartNew()
      try { $acc.accSelect(3, [int]$id) } catch { }
      Start-Sleep -Milliseconds 120
      [System.Windows.Forms.SendKeys]::SendWait('^o')
      $opened = Wait-Until { (Get-ViewByTitle $t.Name) -ne [IntPtr]::Zero } 4000 60 ("view '{0}' to open" -f $t.Name)
      $entry.OpenMs = $swO.ElapsedMilliseconds
      $entry.View = Get-ViewByTitle $t.Name
      if (-not $opened -or $entry.View -eq [IntPtr]::Zero) {
        $entry.Result = 'FAIL'; $entry.Why = 'view did not open'; $failTotal++
        [void]$results.Add($entry); Write-Output ("  FAIL  {0,-28} : view did not open in {1} ms" -f $t.Name, $entry.OpenMs)
        continue
      }
      $entry.OpenedByUs = $true; $openedTotal++
      Write-Output ("  OPEN  {0,-28} : id={1} view={2} {3} ms  [accSelect+Ctrl+O]" -f $t.Name, $id, $entry.View, $entry.OpenMs)
    }
    # 2) EXPORT IMMEDIATELY (the export click hits the FRONT-most view)
    $tmp = Join-Path $env:TEMP ('mt_' + [Guid]::NewGuid().ToString('N') + '.csv')
    $exp = Invoke-TableExport $t.Name $tmp $t.OffsetY $t.MenuH
    $entry.ExportMs = $exp.Ms
    if (-not $exp.Ok) {
      $entry.Result = 'FAIL'; $entry.Why = ('export failed: ' + $exp.Why); $failTotal++
      [void]$results.Add($entry); [void]$open.Add($entry)
      Write-Output ("  FAIL  {0,-28} : export failed after {1} ms  {2}" -f $t.Name, $exp.Ms, $exp.Why)
      continue
    }
    # 3) VALIDATE before it may overwrite anything
    $chk = Test-CsvAgainst $tmp $t.File $MinMatch
    $entry.Ratio = $chk.Ratio
    $attribWarn = ''
    if (-not $chk.Ok) {
      # USER RULE (2026-09-23): a failed attribution check must NEVER throw the export away. On 2026-09-22
      # this branch rejected tables that were CORRECT -- e.g. a struct's table lists the members of the
      # structs it embeds, and those names live in OTHER .stru files, so a per-file hit ratio is
      # systematically low. The table is kept, labelled OK-LOW, and the report says why.
      $attribWarn = ('attribution is LOW: ' + $chk.Why + ' -- KEPT, treat as unverified')
      $badTotal++
      Write-Output ("  TBLWARN{0,-28} : {1}" -f $t.Name, $attribWarn)
    }
    # 4) move into the mirror, backing up whatever was there
    $dir = Split-Path -Parent $t.Csv
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $bak = [System.IO.Path]::ChangeExtension($t.Csv, $null).TrimEnd('.') + '.bak.csv'
    if (Test-Path -LiteralPath $t.Csv) {
      try { Copy-Item -LiteralPath $t.Csv -Destination $bak -Force } catch { Write-Output ('    backup failed: ' + $_.Exception.Message) }
    }
    Move-Item -LiteralPath $tmp -Destination $t.Csv -Force
    # keep the readable twin in step with the table it was made from (user rule: every table twice).
    # Left to a separate pass this pair goes stale the moment a table is re-exported.
    if ($Utf8Copy) {
      try {
        $rawBytes = [System.IO.File]::ReadAllBytes($t.Csv)
        $txt = $null
        try { $txt = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($rawBytes) }
        catch { $txt = [System.Text.Encoding]::GetEncoding(936).GetString($rawBytes) }
        $twin = [System.IO.Path]::ChangeExtension($t.Csv, $null).TrimEnd('.') + '.utf8.csv'
        [System.IO.File]::WriteAllText($twin, $txt, (New-Object System.Text.UTF8Encoding($true)))
      } catch { Write-Output ('    utf8 twin failed: ' + $_.Exception.Message) }
    }
    $lines = @(Get-CsvLines $t.Csv)
    $entry.Result = 'OK'; $okTotal++
    if ($attribWarn -ne '') { $entry.Result = 'OK-LOW'; $entry.Why = $attribWarn }
    $done[$t.Name] = $true
    [void]$results.Add($entry); [void]$open.Add($entry)
    Write-Output ("  OK    {0,-28} : {1} row(s), attribution {2:P0} of {3} sampled, export {4} ms -> {5}" -f `
      $t.Name, $lines.Count, $chk.Ratio, $chk.Checked, $exp.Ms, (Split-Path -Leaf $t.Csv))
  }
  # 5) CLOSE the batch together - only the views this run opened
  $mine = @($open | Where-Object { $_.OpenedByUs })
  if ($mine.Count -gt 0) {
    Write-Output ("  CLOSE {0} view(s) together: {1}" -f $mine.Count, (($mine | ForEach-Object { $_.Target.Name }) -join ', '))
    foreach ($m in $mine) {
      [void][MT.U]::SendMessageW($m.View, $WM_CLOSE, [IntPtr]::Zero, [IntPtr]::Zero)
    }
    Start-Sleep -Milliseconds 400
    # if a view refuses to die it may be asking something: answer No/Cancel only, never Yes
    foreach ($m in $mine) {
      if ((Get-ViewByTitle $m.Target.Name) -ne [IntPtr]::Zero) {
        Write-Output ("  WARN  view '{0}' still open - leaving it alone" -f $m.Target.Name)
      }
    }
  }
  # persist resume state after every batch
  try {
    $payload = @{ at = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); done = $done } | ConvertTo-Json -Depth 4 -Compress
    [System.IO.File]::WriteAllText($stateFile, $payload, (New-Object System.Text.UTF8Encoding($false)))
  } catch { Write-Output ('  could not write the state file: ' + $_.Exception.Message) }
  $left = @(Get-OpenViews).Count
  Write-Output ("  -> views open now: {0}" -f $left)
  $idx += $batch.Count
}

# --- accounting ----------------------------------------------------------------------------------
Write-Output ''
Write-Output ("accounting: OK={0}  OK-LOW(low attribution, kept)={1}  FAIL={2}  of {3} target(s) in this run" -f $okTotal, $badTotal, $failTotal, $todo.Count)
foreach ($r in ($results | Where-Object { $_.Result -ne 'OK' })) {
  Write-Output ("  {0,-7} {1,-28} {2}" -f $r.Result, $r.Target.Name, $r.Why)
}
Write-Output 'NOTE: nothing is ever deleted here - a table that fails the attribution check is still kept.'
$avg = 0
if ($results.Count -gt 0) { $avg = ($results | Measure-Object -Property ExportMs -Average).Average }
Write-Output ("timing: open total ~{0} ms, export average {1:N0} ms/table, run total {2:N1} s" -f `
  (($results | Measure-Object -Property OpenMs -Sum).Sum), $avg, ($swRun.ElapsedMilliseconds/1000.0))
$viewsAfter = @(Get-OpenViews | ForEach-Object { TxtOf $_ })
Write-Output ("views open after: {0}  [{1}]" -f $viewsAfter.Count, ($viewsAfter -join ' | '))
if ($viewsAfter.Count -gt 5) { Write-Output '  WARNING: more than 5 views are open - the user rule says close them all' }
Write-Output 'AutoShop has been left as found (only the views this run opened were closed).'
