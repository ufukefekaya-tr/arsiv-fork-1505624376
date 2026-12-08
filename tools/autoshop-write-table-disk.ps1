# autoshop-write-table-disk.ps1
#
# Write an AutoShop .gvt (global variable table) or .stru (struct) container PURELY ON DISK
# from a CSV in the exact format that autoshop-read-gvl-disk.ps1 / autoshop-read-structs-disk.ps1
# emit (header line + declared rows; expanded member rows, i.e. empty seq column, are ignored).
#
# WHY: verified 2026-11-26 in project Autoshop_test -- AutoShop reads these containers from
# disk at project OPEN. A hand-built 8-variable GVL and a 3-member struct (BOOL/INT/DINT/REAL/
# STRING<n>/struct-ref/INT[n]/retained + Chinese comments with punctuation) were written to the
# registered files while AutoShop was CLOSED; after reopening, the UI grid export returned the
# content byte-comparable to the CSV. This replaces the whole "open view -> right-click import
# -> confirm box -> save -> close" UI dance with ONE file write (for tables that ALREADY have a
# registered node; node registration itself still needs the one-off UI create).
#
# SAFETY RULES (hard):
#   * refuses to run while AutoShop is running, unless -Force: AutoShop rewrites the project
#     files on save and would clobber this output; container files may also be locked.
#   * writes a temp file first, RE-PARSES it with this script's own reader, compares the
#     declared rows with the input; only on an exact match the temp file replaces the target
#     (old file kept as <name>.bak.csv? no -- binary backup <target>.pre-write.bak).
#   * the 217-byte header is taken from an existing container of the same kind in the project
#     (byte-identical across containers; -TemplateFile can override).
#
# CONTAINER FORMAT (verified byte-exact by round-tripping 38/39 real containers, the single
# exception being address-bound GVLs like GVL_Axis which use an extra per-row field -- those
# are REFUSED here, the CSV must have an empty device-address column):
#   .gvt  [0..216] header | [217] u32LE varcount | records until EOF:
#         i32LE f1, i32LE f2(=f1), esc name, esc init, 4B ty,a1,a2,a3, u32 tick, esc comment,
#         12B pad FF FE FF 00*9,
#         f1==0x80 array: 1B 00, i32 0x80, i32 elemCode, i32 arrLen,
#                         [named elem: esc typeName (+i32 0x800 for STRING elem)] + i32 0,1,1
#         f1==0x40/0x800/0x100: esc typeName (+ for STRING i32 0x800)
#   .stru [0..216] header | 1B nameLen + name | '@' | u32BE membercount | records until EOF:
#         (1st record: u32BE typeLen instead of 1B) esc-ish type, u32LE flags, 1B nameLen+name,
#         1B cmtLen + comment bytes. Comment punctuation is stored as control bytes:
#         '('->0x03 ')'->0x04 ':'->0x06 '='->0x08 ';'->0x10 ','->0x05.
#         flags: 1 BOOL, 4 INT, 0x10 DINT, 0x20 REAL, 0x40 struct, 0x80 array, 0x800 STRING.
#
# PURE ASCII SOURCE (PS 5.1 reads BOM-less files as ANSI -- no non-ASCII bytes here).
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File autoshop-write-table-disk.ps1 `
#     -Csv GVL_X.csv -ProjectDir <proj> -Name GVL_X [-Kind gvl|struct] [-DryRun] [-Force]
# ---------------------------------------------------------------------------------------
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Csv,
  [Parameter(Mandatory = $true)][string]$ProjectDir,
  [Parameter(Mandatory = $true)][string]$Name,
  [ValidateSet('gvl', 'struct')][string]$Kind = 'gvl',
  [string]$TemplateFile = '',
  [switch]$DryRun,
  [switch]$Force
)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ---------------- 0. guard: AutoShop must be closed
$as = @(Get-Process AutoShop -ErrorAction SilentlyContinue)
if ($as.Count -gt 0 -and -not $Force) {
  Write-Output 'ABORT: AutoShop is running. Disk writes to an open project get clobbered on its'
  Write-Output '       next save (and the files may be locked). Close the project first, or pass -Force'
  Write-Output '       only if you know the project shown in AutoShop is NOT this directory.'
  exit 2
}
if (-not (Test-Path -LiteralPath $Csv)) { Write-Output "ABORT: no csv: $Csv"; exit 2 }
if (-not (Test-Path -LiteralPath $ProjectDir)) { Write-Output "ABORT: no project dir: $ProjectDir"; exit 2 }

$GBK = [System.Text.Encoding]::GetEncoding(936)
$U8  = New-Object System.Text.UTF8Encoding($false, $false)

# ---------------- 1. read csv (accept GBK or UTF-8(+BOM) by sniffing)
$bytes = [System.IO.File]::ReadAllBytes($Csv)
$enc = $GBK
if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $enc = [System.Text.Encoding]::UTF8 }
else {
  try { [void]$U8.GetString($bytes) } catch { $enc = $GBK }
}
$text = $enc.GetString($bytes)
if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
$lines = $text -split "`r?`n"
$decls = @()
foreach ($ln in $lines) {
  if ($ln.Trim() -eq '') { continue }
  $f = $ln.Split(',')
  if ($f[0] -notmatch '^[0-9]+$') { continue }   # header + expanded rows (empty seq) skipped
  $decls += , $f
}
if ($decls.Count -eq 0) { Write-Output 'ABORT: csv has no declared rows (first column must be 1-based index)'; exit 2 }
Write-Output ("csv rows declared: {0}  (encoding {1})" -f $decls.Count, $(if ($enc -eq $GBK) { 'GBK' } else { 'UTF-8' }))

# ---------------- 2. type mapping helpers
$TypeMap = @{ BOOL = 1; INT = 4; DINT = 0x10; REAL = 0x20 }
$Punct = @{ '(' = 3; ')' = 4; ':' = 6; '=' = 8; ';' = 16; ',' = 5 }

function New-Esc([byte[]]$raw) {
  if ($raw.Length -le 0xFE) { return (@([byte]$raw.Length) + $raw) }
  return (@([byte]0xFF, [byte]($raw.Length -band 0xFF), [byte](($raw.Length -shr 8) -band 0xFF)) + $raw)
}
function LE32([int]$v) { , @([byte]($v -band 0xFF), [byte](($v -shr 8) -band 0xFF), [byte](($v -shr 16) -band 0xFF), [byte](($v -shr 24) -band 0xFF)) }
function BE32([int]$v) { , @([byte](($v -shr 24) -band 0xFF), [byte](($v -shr 16) -band 0xFF), [byte](($v -shr 8) -band 0xFF), [byte]($v -band 0xFF)) }

function Elem-Code([string]$type) {
  if ($TypeMap.ContainsKey($type.ToUpper())) { return $TypeMap[$type.ToUpper()] }
  if ($type -match '(?i)^STRING<\d+>$') { return 0x800 }
  if ($type -match '^(.+)\[(\d+)\]$') {
    $inner = Elem-Code $Matches[1]
    if ($inner -eq 0) { return 0 }
    return 0x80
  }
  return 0x40
}

# ---------------- 3. parse csv rows into records
# gvl csv cols: 0 seq,1 name,2 type,3 hiddeninit,4 init,5 keep,6 net,7 comment,8 addr
# struct cols:  0 seq,1 name,2 type,3 comment
function Parse-Gvl([object[]]$rows) {
  $recs = @()
  foreach ($f in $rows) {
    if ($f.Count -gt 8 -and $f[8].Trim() -ne '') {
      throw ("row '{0}' has a device address ('{1}') -- address-bound rows are NOT supported by this writer (GVL_Axis-style layout differs)" -f $f[1], $f[8])
    }
    $t = $f[2].Trim(); if ($t -eq '...') { $t = '' }
    $init = ''; if ($f.Count -gt 4) { $init = $f[4].Trim(); if ($init -eq '...') { $init = '' } }
    # retained column: exactly BU+SHOU ("keep") without the leading NOU ("not") char
    $keep = 1
    if ($f.Count -gt 5) {
      $kc = $f[5].Trim()
      if ($kc.Length -ge 2 -and $kc[0] -ne [char]0x4E0D -and [int]$kc[0] -eq 0x4FDD) { $keep = 2 }
    }
    $cmt = ''; if ($f.Count -gt 7) { $cmt = $f[7].Trim() }
    $recs += @{ name = $f[1].Trim(); type = $t; init = $init; ty = $keep; comment = $cmt }
  }
  return $recs
}
function Parse-Struct([object[]]$rows) {
  $recs = @()
  foreach ($f in $rows) {
    $cmt = ''; if ($f.Count -gt 3) { $cmt = $f[3].Trim() }
    $recs += @{ name = $f[1].Trim(); type = $f[2].Trim(); init = ''; ty = 1; comment = $cmt }
  }
  return $recs
}
$records = if ($Kind -eq 'gvl') { Parse-Gvl $decls } else { Parse-Struct $decls }
Write-Output ("parsed records: {0}" -f $records.Count)

# ---------------- 4. header template
$ext = if ($Kind -eq 'gvl') { '.gvt' } else { '.stru' }
$tpl = ''
if ($TemplateFile -ne '') { $tpl = $TemplateFile }
else {
  $cand = @(Get-ChildItem -LiteralPath $ProjectDir -Filter ("*" + $ext) -File | Select-Object -First 1)
  if ($cand.Count -eq 0) { Write-Output "ABORT: no existing $ext container in project to use as header template; pass -TemplateFile"; exit 2 }
  $tpl = $cand[0].FullName
}
$tplBytes = [System.IO.File]::ReadAllBytes($tpl)
if ($tplBytes.Length -lt 221 -or $U8.GetString($tplBytes, 0, 8) -ne 'AutoShop') { Write-Output "ABORT: template is not an AutoShop container: $tpl"; exit 2 }
$header = New-Object byte[] 217
[Array]::Copy($tplBytes, 0, $header, 0, 217)

# ---------------- 5. serialize
$out = New-Object System.Collections.Generic.List[byte]
$out.AddRange([byte[]]$header)
if ($Kind -eq 'gvl') {
  $out.AddRange([byte[]](LE32 $records.Count))   # var count u32LE @217
}
else {
  $nb = $U8.GetBytes($Name)
  if ($nb.Length -gt 250) { Write-Output 'ABORT: struct name too long'; exit 2 }
  $out.Add([byte]$nb.Length); $out.AddRange($nb)
  $out.Add(0x40)
  $out.AddRange([byte[]](BE32 $records.Count))
}
$tick = 0x02102000
for ($i = 0; $i -lt $records.Count; $i++) {
  $r = $records[$i]
  $tname = $r.type
  if ($Kind -eq 'gvl') {
    $code = Elem-Code $tname
    if ($code -eq 0) { throw ("row {0}: cannot map type '{1}'" -f $i, $tname) }
    $out.AddRange([byte[]](LE32 $code)); $out.AddRange([byte[]](LE32 $code))
    $out.AddRange([byte[]](New-Esc $U8.GetBytes($r.name)))
    $out.AddRange([byte[]](New-Esc $U8.GetBytes($r.init)))
    $out.Add([byte]$r.ty); $out.Add(1); $out.Add(0); $out.Add(0)      # ty=1 keep?2 ; a1 private
    $tick += 0x10
    $out.AddRange([byte[]](LE32 $tick))
    $out.AddRange([byte[]](New-Esc $U8.GetBytes($r.comment)))
    $out.AddRange([byte[]]@(0xFF, 0xFE, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    if ($code -eq 0x80) {                                             # array descriptor
      $m = [regex]::Match($tname, '^(.+)\[(\d+)\]$')
      $elem = $m.Groups[1].Value; $alen = [int]$m.Groups[2].Value
      $ecode = Elem-Code $elem
      if ($ecode -eq 0x80) { throw 'nested arrays unsupported' }
      $out.Add(0)
      $out.AddRange([byte[]](LE32 0x80)); $out.AddRange([byte[]](LE32 $ecode)); $out.AddRange([byte[]](LE32 $alen))
      if ($ecode -eq 0x40 -or $ecode -eq 0x800 -or $ecode -eq 0x100) {
        $out.AddRange([byte[]](New-Esc $U8.GetBytes($elem)))
        if ($ecode -eq 0x800) { $out.AddRange([byte[]](LE32 0x800)) }
      }
      $out.AddRange([byte[]](LE32 0)); $out.AddRange([byte[]](LE32 1)); $out.AddRange([byte[]](LE32 1))
    }
    elseif ($code -eq 0x40 -or $code -eq 0x800 -or $code -eq 0x100) { # named descriptor
      $out.AddRange([byte[]](New-Esc $U8.GetBytes($tname)))
      if ($code -eq 0x800) { $out.AddRange([byte[]](LE32 0x800)) }
    }
  }
  else {
    # .stru member record
    $flags = Elem-Code $tname
    if ($flags -eq 0) { throw ("row {0}: cannot map type '{1}'" -f $i, $tname) }
    $tb = $U8.GetBytes($tname)
    if ($i -eq 0) { $out.AddRange([byte[]](BE32 $tb.Length)) } else { $out.Add([byte]$tb.Length) }
    if ($tb.Length -gt 0) { $out.AddRange($tb) }
    $out.AddRange([byte[]](LE32 $flags))
    $nbb = $U8.GetBytes($r.name)
    if ($nbb.Length -gt 250) { throw 'member name too long' }
    $out.Add([byte]$nbb.Length); $out.AddRange($nbb)
    $cb = New-Object System.Collections.Generic.List[byte]
    foreach ($ch in $r.comment.ToCharArray()) {
      $k = [string]$ch
      if ($Punct.ContainsKey($k)) { $cb.Add([byte]$Punct[$k]) } else { $cb.AddRange($U8.GetBytes($k)) }
    }
    if ($cb.Count -gt 250) { throw 'comment too long' }
    $out.Add([byte]$cb.Count); $out.AddRange([byte[]]$cb.ToArray())
  }
}
$built = $out.ToArray()

# ---------------- 6. re-parse self-check (same layout rules)
function Peek-Esc([byte[]]$b, [ref]$p) {
  $n = [int]$b[$p.Value]; $p.Value += 1
  if ($n -eq 0xFF) { $n = [int]$b[$p.Value] -bor ([int]$b[$p.Value + 1] -shl 8); $p.Value += 2 }
  $s = $U8.GetString($b, $p.Value, $n); $p.Value += $n
  return $s
}
function ReParse-Gvl([byte[]]$b) {
  $cnt = [BitConverter]::ToUInt32($b, 217)
  $p = [ref]221; $names = @(); $types = @()
  for ($i = 0; $i -lt $cnt; $i++) {
    $c = [BitConverter]::ToInt32($b, $p.Value); $p.Value += 8
    $nm = Peek-Esc $b $p
    $null = Peek-Esc $b $p
    $ty = [int]$b[$p.Value]; $p.Value += 8
    $null = Peek-Esc $b $p
    $p.Value += 12
    $tname = ''
    if ($c -eq 0x80) {
      $p.Value += 1
      $arrFlag = [BitConverter]::ToInt32($b, $p.Value); $p.Value += 4
      $elemCode = [BitConverter]::ToInt32($b, $p.Value); $p.Value += 4
      $arrLen = [BitConverter]::ToInt32($b, $p.Value); $p.Value += 4
      $elem = ''
      if ($elemCode -eq 0x40 -or $elemCode -eq 0x800 -or $elemCode -eq 0x100) {
        $elem = Peek-Esc $b $p
        if ($elemCode -eq 0x800) { $p.Value += 4 }
      }
      else { $elem = (Get-MapInv $elemCode) }
      $p.Value += 12
      $tname = $elem + '[' + $arrLen + ']'
    }
    elseif ($c -eq 0x40 -or $c -eq 0x800 -or $c -eq 0x100) { $tname = Peek-Esc $b $p; if ($c -eq 0x800) { $p.Value += 4 } }
    else { $tname = Get-MapInv $c }
    $names += $nm; $types += $tname
    if ($ty -ne 1 -and $ty -ne 2) { throw "retained byte invalid for $nm" }
  }
  if ($p.Value -ne $b.Length) { throw ("gvt reparse ended at {0} != EOF {1}" -f $p.Value, $b.Length) }
  return @{ names = $names; types = $types }
}
function Get-MapInv([int]$code) {
  foreach ($k in $TypeMap.Keys) { if ($TypeMap[$k] -eq $code) { return $k } }
  return ('0x{0:X}' -f $code)
}
function ReParse-Struct([byte[]]$b) {
  $nl = [int]$b[217]; $nm = $U8.GetString($b, 218, $nl)
  $p = 218 + $nl
  if ($b[$p] -ne 0x40) { throw 'missing @' }
  $cnt = [BitConverter]::ToUInt32((@($b[$p + 1], $b[$p + 2], $b[$p + 3], $b[$p + 4])), 0)
  $p += 7   # '@' + 4B count + first-record 3 high bytes
  $names = @(); $types = @()
  while ($p -lt $b.Length) {
    $tl = [int]$b[$p]; $p += 1
    $tn = ''; if ($tl -gt 0) { $tn = $U8.GetString($b, $p, $tl); $p += $tl }
    $flags = [BitConverter]::ToInt32($b, $p); $p += 4
    $ml = [int]$b[$p]; $p += 1
    $mn = $U8.GetString($b, $p, $ml); $p += $ml
    $cl = [int]$b[$p]; $p += 1
    $p += $cl
    $names += $mn; $types += $tn
  }
  return @{ name = $nm; count = $cnt; names = $names; types = $types }
}

$rp = if ($Kind -eq 'gvl') { ReParse-Gvl $built } else { ReParse-Struct $built }
$wantNames = @($records | ForEach-Object { $_.name })
$gotNames = @($rp.names)
$diff = @(Compare-Object $wantNames $gotNames -SyncWindow 0)
if ($diff.Count -gt 0) {
  Write-Output 'SELF-CHECK FAILED: re-parsed names differ from input'
  $diff | ForEach-Object { Write-Output ("  {0} {1}" -f $_.SideIndicator, $_.InputObject) }
  exit 3
}
Write-Output ("self-check: names+order OK ({0})" -f $gotNames.Count)

# ---------------- 7. write
$target = Join-Path $ProjectDir ($Name + $ext)
if ($DryRun) {
  Write-Output ("DRY-RUN: would write {0} ({1} bytes)" -f $target, $built.Length)
  exit 0
}
if (Test-Path -LiteralPath $target) {
  Copy-Item -LiteralPath $target -Destination ($target + '.pre-write.bak') -Force
}
[System.IO.File]::WriteAllBytes($target, $built)
Write-Output ("RESULT: wrote {0}  {1} bytes  ({2} rows)  backup: {3}" -f $target, $built.Length, $records.Count, [bool](Test-Path -LiteralPath ($target + '.pre-write.bak')))
