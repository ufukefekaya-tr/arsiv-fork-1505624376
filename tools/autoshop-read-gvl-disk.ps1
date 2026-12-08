# autoshop-read-gvl-disk.ps1
#
# Read Inovance AutoShop global-variable-table containers (".gvt") PURELY FROM DISK
# (no AutoShop, no GUI, no writes into the project) and emit, for every table, a CSV
# whose byte layout is identical to what AutoShop's own grid "Export (X)" produces --
# so it can be fed straight back through "Import (M)".
#
# ---------------------------------------------------------------------------------------
# CONTAINER FORMAT (reverse engineered from the 14 real .gvt files of one project and
# verified byte-exactly against 15 AutoShop grid exports; see the report):
#
#   [0..216]   fixed header, byte-identical in every container:
#                "AutoShop" + zeros + version string ("5.05" / "6.0") + zeros,
#                then 04 00 FF FF 01 00 08 00 "CLVTItem" 00 00 00 00 01 00 00 00 ...
#   [217]      <4 byte LE variable count>   -- used as a hard self-check
#   [221..]    <count> variable records, back to back, until EOF.
#
# One record:
#     <4B LE f1>            type code (see TYPE CODES below); always == f2
#     <4B LE f2>
#     <esc-len name>        variable name
#     <esc-len init>        initial value, as text ("" when absent)
#     <1B ty> <1B a1> <1B a2> <1B a3>     attribute bytes
#     <4B u>                unknown (looks like a per-variable modification counter)
#     <esc-len comment>     comment, plain text (real punctuation, unlike .stru)
#     <pad>                 padLen zero bytes (9 in 5.05 containers, 12 in 6.0 ones;
#                           the 6.0 variant has FF FE FF in front of the 9 zeros)
#     <type descriptor>     see below
#
#   esc-len = MFC style length: <1B n>; when n == 0xFF a <2B LE> real length follows.
#   (Proven by record 12: 0xFF B0 04 then exactly 1200 bytes of struct literal.)
#
# TYPE CODES (f1).  Derived by joining every record of all 14 tables with the exported
# data-type column of the ground truth (0 mismatches):
#     0x0001 BOOL     0x0004 INT     0x0010 DINT    0x0020 REAL
#     0x0040 struct / DUT        (descriptor = the type name, e.g. a struct name or DUT)
#     0x0080 array               (descriptor = array block + element descriptor)
#     0x0800 STRING<n>           (descriptor = the literal type name, e.g. "STRING<40>")
#     0x0100 FB instance         (only seen in .fbi containers)
#
# Type descriptor, present only for the last four codes above:
#     f1 = 0x40 / 0x800 / 0x100 :  <esc-len typeName>            (STRING also carries a
#                                  trailing 4 byte 00 08 00 00, see report)
#     f1 = 0x80                 :  <1B 00> <4B LE 0x80> <4B LE elemType> <4B LE arrLen>
#                                  then the element's own descriptor when elemType is a
#                                  named type (0x40 / 0x800), then -- in 6.0 containers
#                                  only -- 12 extra bytes (00 00 00 00 01 00 00 00 01 00 00 00)
#
# ATTRIBUTES (from the ground truth, 100% of the declared rows):
#     ty : 1 = not-retained       2 = retained
#     a1 : 1 = private
#     a2, a3 : always 0 in this project -- reported, never guessed at
#     hidden-init and soft-element-address are empty for every row here
#     row of every one of the 15 tables, so their codes are UNKNOWN here.
#
# EXPORT ROW SHAPES (what AutoShop writes, and what we reproduce):
#     header .......... nine comma-terminated columns, then LF
#     declared row .... "<n>,<name>,<type>,<hidden>,<init>,<keep>,<net>,<comment>,<addr>," + LF
#     expanded row .... ",<path>,<type>,,<defaultInit>,,,<comment>,,"                        + CRLF
#     struct/array variables are expanded recursively (see Expand-Node), each element row
#     repeating the member's own comment; a variable whose type is an array or a struct
#     prints "..." in the initial-value column instead of a value.
#
# KEEP THIS FILE PURE ASCII (comments included): Windows PowerShell 5.1 reads a BOM-less
# .ps1 as ANSI/GBK, so a non-ASCII byte here corrupts the parse. All Chinese text comes
# from the data (file bytes, command line); the header is built from GBK byte literals.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File autoshop-read-gvl-disk.ps1 `
#       -ProjectDir <dir with .gvt> -OutDir <dir to write csv> [-Only "A,B"] [-Quiet]
# ---------------------------------------------------------------------------------------

[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$ProjectDir,
  [Parameter(Mandatory = $true)][string]$OutDir,
  [string]$Only = '',
  [switch]$Quiet,
  [string]$Dump = ''    # diagnostic: dump records whose name matches this substring
)

$ErrorActionPreference = 'Stop'

$GBK = [System.Text.Encoding]::GetEncoding(936)
$GBKSTRICT = [System.Text.Encoding]::GetEncoding(936,
  [System.Text.EncoderFallback]::ExceptionFallback,
  [System.Text.DecoderFallback]::ReplacementFallback)
$UTF8STRICT = New-Object System.Text.UTF8Encoding($false, $true)
$UTF8BOM = New-Object System.Text.UTF8Encoding($true)

# GBK bytes of the 9 export captions, each ASCII-comma terminated, then LF.
$HeaderGbk = [byte[]](
  0xD0,0xF2,0xBA,0xC5, 0x2C,                                              # seq no
  0xB1,0xE4,0xC1,0xBF,0xC3,0xFB, 0x2C,                                    # variable name
  0xCA,0xFD,0xBE,0xDD,0xC0,0xE0,0xD0,0xCD, 0x2C,                          # data type
  0xD2,0xFE,0xB2,0xD8,0xB3,0xF5,0xCA,0xBC,0xD6,0xB5, 0x2C,                # hidden init
  0xB3,0xF5,0xCA,0xBC,0xD6,0xB5, 0x2C,                                    # init value
  0xB5,0xF4,0xB5,0xE7,0xB1,0xA3,0xB3,0xD6, 0x2C,                          # power-loss retain
  0xCD,0xF8,0xC2,0xE7,0xB9,0xAB,0xBF,0xAA, 0x2C,                          # net publish
  0xD7,0xA2,0xCA,0xCD, 0x2C,                                              # comment
  0xC8,0xED,0xD4,0xAA,0xBC,0xFE,0xB5,0xD8,0xD6,0xB7, 0x2C,                # soft element addr
  0x0A
)
$Header = $GBK.GetString($HeaderGbk)

# GBK bytes of the two enumerated attribute words (built as bytes: this file stays ASCII).
$KeepGbk = [byte[]](0xB1,0xA3,0xB3,0xD6)                                  # retained
$NoKeepGbk = [byte[]](0xB2,0xBB,0xB1,0xA3,0xB3,0xD6)                      # not retained
$PrivateGbk = [byte[]](0xCB,0xBD,0xD3,0xD0)                               # private
$KeepText = $GBK.GetString($KeepGbk)
$NoKeepText = $GBK.GetString($NoKeepGbk)
$PrivateText = $GBK.GetString($PrivateGbk)

$F1Bool = 0x0001
$F1Int = 0x0004
$F1Dint = 0x0010
$F1Real = 0x0020
$F1Struct = 0x0040
$F1Array = 0x0080
$F1FbInst = 0x0100
$F1String = 0x0800

$BasicByCode = @{ 0x0001 = 'BOOL'; 0x0004 = 'INT'; 0x0010 = 'DINT'; 0x0020 = 'REAL' }
# default initial value AutoShop shows on expanded (element / member) rows
$DefaultInit = @{
  'BOOL' = 'OFF'; 'SINT' = '0'; 'USINT' = '0'; 'BYTE' = '0'; 'INT' = '0'; 'UINT' = '0'
  'WORD' = '0'; 'DINT' = '0'; 'UDINT' = '0'; 'DWORD' = '0'; 'LINT' = '0'; 'ULINT' = '0'
  'LWORD' = '0'; 'REAL' = '0.000000'; 'LREAL' = '0.000000'; 'TIME' = '0'; 'DATE' = '0'
  'DT' = '0'; 'TOD' = '0'
}
$NamedCodes = @($F1Struct, $F1String, $F1FbInst)

$script:Warnings = New-Object System.Collections.ArrayList
function Warn([string]$msg) { [void]$script:Warnings.Add($msg); Write-Warning $msg }

function Read-EscLen([byte[]]$b, [ref]$p) {
  $n = [int]$b[$p.Value]; $p.Value++
  if ($n -eq 0xFF) {
    if (($p.Value + 2) -gt $b.Length) { throw "escaped length runs past EOF at offset $($p.Value)" }
    $n = [int][BitConverter]::ToUInt16($b, $p.Value); $p.Value += 2
  }
  return $n
}

# ---------------------------------------------------------------- container parsing
# Try every layout variant and keep the one that consumes the file EXACTLY with EXACTLY
# the declared number of records. That is a very strong structural self-check: a wrong
# variant desynchronises within a record or two.
function Read-Container([byte[]]$b, [int]$count, [int]$pad, [bool]$tail12) {
  $p = 221
  $recs = New-Object System.Collections.ArrayList
  for ($i = 0; $i -lt $count; $i++) {
    $st = $p
    if (($p + 24) -gt $b.Length) { return $null }
    $f1 = [BitConverter]::ToInt32($b, $p); $p += 4
    $f2 = [BitConverter]::ToInt32($b, $p); $p += 4
    if ($f1 -ne $f2) { return $null }
    $rp = [ref]$p
    $nLen = Read-EscLen $b $rp; $p = $rp.Value
    if (($p + $nLen) -gt $b.Length) { return $null }
    $nOff = $p; $p += $nLen
    $rp = [ref]$p
    $iLen = Read-EscLen $b $rp; $p = $rp.Value
    if (($p + $iLen) -gt $b.Length) { return $null }
    $iOff = $p; $p += $iLen
    if (($p + 4) -gt $b.Length) { return $null }
    $ty = [int]$b[$p]; $a1 = [int]$b[$p + 1]; $a2 = [int]$b[$p + 2]; $a3 = [int]$b[$p + 3]; $p += 4
    $u = [BitConverter]::ToUInt32($b, $p); $p += 4
    $rp = [ref]$p
    $cLen = Read-EscLen $b $rp; $p = $rp.Value
    if (($p + $cLen) -gt $b.Length) { return $null }
    $cOff = $p; $p += $cLen
    $padOff = $p
    $p += $pad
    if ($p -gt $b.Length) { return $null }
    $tOff = 0; $tLen = 0; $elemCode = 0; $arrLen = 0
    if ($f1 -eq $F1Array) {
      $x0 = [int]$b[$p]; $p++
      $arrFlag = [BitConverter]::ToInt32($b, $p); $p += 4
      $elemCode = [BitConverter]::ToInt32($b, $p); $p += 4
      $arrLen = [BitConverter]::ToInt32($b, $p); $p += 4
      if ($arrFlag -ne $F1Array) { return $null }
      if ($NamedCodes -contains $elemCode) {
        $rp = [ref]$p
        $tLen = Read-EscLen $b $rp; $p = $rp.Value
        if (($p + $tLen) -gt $b.Length) { return $null }
        $tOff = $p; $p += $tLen
        if ($elemCode -eq $F1String -and ($p + 4) -le $b.Length -and
            [BitConverter]::ToInt32($b, $p) -eq $F1String) { $p += 4 }
      }
      if ($tail12) { $p += 12 }
    }
    elseif ($NamedCodes -contains $f1) {
      $rp = [ref]$p
      $tLen = Read-EscLen $b $rp; $p = $rp.Value
      if (($p + $tLen) -gt $b.Length) { return $null }
      $tOff = $p; $p += $tLen
      if ($f1 -eq $F1String -and ($p + 4) -le $b.Length -and
          [BitConverter]::ToInt32($b, $p) -eq $F1String) { $p += 4 }
    }
    if ($p -gt $b.Length) { return $null }
    [void]$recs.Add([pscustomobject]@{
      idx = $i + 1; f1 = $f1; ty = $ty; a1 = $a1; a2 = $a2; a3 = $a3; u = $u
      nOff = $nOff; nLen = $nLen; iOff = $iOff; iLen = $iLen; cOff = $cOff; cLen = $cLen
      tOff = $tOff; tLen = $tLen; padOff = $padOff
      elemCode = $elemCode; arrLen = $arrLen
    })
  }
  if ($p -ne $b.Length) { return $null }
  return , $recs
}

function Get-EncodingOf([byte[]]$b, $recs) {
  foreach ($r in $recs) {
    foreach ($seg in @(@($r.nOff, $r.nLen), @($r.iOff, $r.iLen), @($r.cOff, $r.cLen), @($r.tOff, $r.tLen))) {
      if ($seg[1] -le 0) { continue }
      $high = $false
      for ($k = 0; $k -lt $seg[1]; $k++) { if ($b[$seg[0] + $k] -ge 0x80) { $high = $true; break } }
      if (-not $high) { continue }
      try { [void]$UTF8STRICT.GetString($b, $seg[0], $seg[1]) } catch { return $GBK }
    }
  }
  return $UTF8STRICT
}

# ---------------------------------------------------------------- .stru member index
# Reuse the already verified struct reader instead of re-implementing the .stru binary
# format: run it into a scratch dir and index its DECLARED rows (which carry the member
# name, type and comment of every struct, at every nesting level).
function Get-StructIndex([string]$proj) {
  $reader = Join-Path $PSScriptRoot 'autoshop-read-structs-disk.ps1'
  $idx = @{}
  if (-not (Test-Path -LiteralPath $reader)) {
    Warn "autoshop-read-structs-disk.ps1 not found next to this script - struct/array expansion is impossible"
    return $idx
  }
  $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gvl-structs-' + [guid]::NewGuid().ToString('N'))
  [void](New-Item -ItemType Directory -Path $tmp -Force)
  try {
    $exe = (Get-Process -Id $PID).Path
    if (-not $exe) { $exe = 'powershell.exe' }
    $null = & $exe -NoProfile -ExecutionPolicy Bypass -File $reader -ProjectDir $proj -OutDir $tmp -Quiet 2>&1
    foreach ($f in (Get-ChildItem -LiteralPath $tmp -File -Filter '*.csv' | Where-Object { $_.Name -notlike '*.utf8.csv' })) {
      $base = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
      $text = $GBK.GetString([System.IO.File]::ReadAllBytes($f.FullName))
      $members = New-Object System.Collections.ArrayList
      foreach ($line in ($text -split "`n")) {
        $line = $line -replace "`r", ''
        if ($line -eq '') { continue }
        $fld = Split-CsvLine $line
        if ($fld.Count -lt 4) { continue }
        if ($fld[0] -notmatch '^[0-9]+$') { continue }
        [void]$members.Add([pscustomobject]@{ name = $fld[1]; type = $fld[2]; comment = $fld[3] })
      }
      $idx[$base] = $members
    }
  }
  finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  }
  return $idx
}

# RFC4180-ish single line splitter (quotes may contain commas)
function Split-CsvLine([string]$line) {
  $out = New-Object System.Collections.ArrayList
  $cur = New-Object System.Text.StringBuilder
  $q = $false
  for ($i = 0; $i -lt $line.Length; $i++) {
    $c = $line[$i]
    if ($q) {
      if ($c -eq '"') {
        if (($i + 1) -lt $line.Length -and $line[$i + 1] -eq '"') { [void]$cur.Append('"'); $i++ }
        else { $q = $false }
      }
      else { [void]$cur.Append($c) }
    }
    else {
      if ($c -eq '"') { $q = $true }
      elseif ($c -eq ',') { [void]$out.Add($cur.ToString()); [void]$cur.Clear() }
      else { [void]$cur.Append($c) }
    }
  }
  [void]$out.Add($cur.ToString())
  return , $out
}

function ConvertTo-CsvField([string]$s) {
  if ($null -eq $s) { return '' }
  if ($s -match '[",\r\n]') { return '"' + ($s -replace '"', '""') + '"' }
  return $s
}

# ---------------------------------------------------------------- expansion
$script:MissingTypes = @{}
function Test-BasicTypeName([string]$t) {
  if ($t -eq '') { return $false }
  if ($BasicByCode.Values -contains $t) { return $true }
  if ($DefaultInit.ContainsKey($t)) { return $true }
  if ($t -match '^STRING<\d+>$') { return $true }
  return $false
}
function Get-DefaultInit([string]$t) {
  if ($t -match '^STRING<\d+>$') { return '' }
  if ($DefaultInit.ContainsKey($t)) { return $DefaultInit[$t] }
  return ''
}

# An array variable's initial value doubles as its per-element comment list. Two shapes
# exist in the container:
#   "[<n>(<element default>)]"      the plain array default, no per-element comments
#   "[c0, c1, ...]"                 one comment per element, each item introduced by 0x07
# (an array variable init blob can carry one comment per element)
function Get-ElemComments([string]$init) {
  $map = @{}
  if ($init -notmatch '^\[[\s\S]*\]$') { return $map }
  $inner = $init.Substring(1, $init.Length - 2)
  if ($inner -match '^\d+\(') { return $map }
  $parts = $inner -split ([char]0x07)
  if ($parts.Count -lt 2) { return $map }
  for ($k = 1; $k -lt $parts.Count; $k++) {
    $map[$k - 1] = ($parts[$k] -replace ',\s*$', '')
  }
  return $map
}

function Expand-Node {
  param(
    [string]$Path,
    [string]$Type,
    [hashtable]$Index,
    [System.Collections.ArrayList]$Lines,
    [System.Collections.Generic.HashSet[string]]$Open,
    [hashtable]$ElemComments = $null
  )
  $m = [regex]::Match($Type, '^(?<base>.+)\[(?<n>\d+)\]$')
  if ($m.Success) {
    $elem = $m.Groups['base'].Value
    $n = [int]$m.Groups['n'].Value
    for ($k = 0; $k -lt $n; $k++) {
      $kp = "$Path[$k]"
      $cmt = ''
      if ($null -ne $ElemComments -and $ElemComments.ContainsKey($k)) { $cmt = $ElemComments[$k] }
      [void]$Lines.Add((",{0},{1},,{2},,,{3},," -f (ConvertTo-CsvField $kp), (ConvertTo-CsvField $elem),
        (ConvertTo-CsvField (Get-DefaultInit $elem)), (ConvertTo-CsvField $cmt)) + "`r`n")
      Expand-Node -Path $kp -Type $elem -Index $Index -Lines $Lines -Open $Open
    }
    return
  }
  if ($Type -eq '' -or (Test-BasicTypeName $Type)) { return }
  if (-not $Index.ContainsKey($Type)) {
    if (-not $script:MissingTypes.ContainsKey($Type)) {
      $script:MissingTypes[$Type] = $true
      Warn "no .stru defines type '$Type' - the row is kept but not expanded"
    }
    return
  }
  if ($Open.Contains($Type)) { Warn "type cycle through '$Type' - expansion stopped"; return }
  [void]$Open.Add($Type)
  foreach ($sub in $Index[$Type]) {
    $sp = "$Path.$($sub.name)"
    # EMPIRICALLY DERIVED (2026-09-23, two rounds against the truth tables):
    #  * free text IS carried over (short labels and long sentences alike appear on expanded rows)
    #    -- so an "enum only" filter is WRONG; it broke GVL_CM, the variable table and GVL_UN.
    #  * a PURELY NUMERIC comment is dropped: one struct member carries the comment "1" in its
    #    .stru but the export leaves that cell empty (a bare number reads as an enum with no label).
    $scmt = $sub.comment.TrimEnd(' ')
    if ($scmt -match '^\s*\d+\s*$') { $scmt = '' }
    [void]$Lines.Add((",{0},{1},,{2},,,{3},," -f (ConvertTo-CsvField $sp), (ConvertTo-CsvField $sub.type),
      (ConvertTo-CsvField (Get-DefaultInit $sub.type)), (ConvertTo-CsvField $scmt)) + "`r`n")
    Expand-Node -Path $sp -Type $sub.type -Index $Index -Lines $Lines -Open $Open
  }
  [void]$Open.Remove($Type)
}

# ---------------------------------------------------------------- DUT / union expansion (from the blob)
# A DUT type (e.g. _uBOOL16_UNION_DUT) has NO .stru file, but the variable's own default blob spells its
# members out: "(ab:=[16(OFF)], abyte:=[2(0)], byte0:=0, byte1:=0, i0:=0)". Member types are inferred
# from the element default (OFF => BOOL) or from the Hungarian name prefix (byte => BYTE, i => INT, ...),
# and members are emitted in DESCENDING BIT WIDTH with ties by name. That order is what the export uses,
# verified on the only DUT sample in this project: ab(16b) abyte(16b) i0(16b) byte0(8b) byte1(8b).
$PrefixTypes = @(
  @('udint','UDINT'), @('dword','DWORD'), @('dint','DINT'), @('lreal','LREAL'), @('usint','USINT'),
  @('word','WORD'), @('byte','BYTE'), @('real','REAL'), @('bool','BOOL'), @('time','TIME'),
  @('string','STRING'), @('sint','SINT'), @('uint','UINT'), @('lword','LWORD'), @('lint','LINT'),
  @('di','DINT'), @('dw','DWORD'), @('ui','UINT'), @('lr','LREAL'), @('w','WORD'), @('b','BOOL'),
  @('i','INT'), @('r','REAL'), @('s','STRING'), @('t','TIME')
)
$TypeBits = @{ BOOL=1; SINT=8; USINT=8; BYTE=8; INT=16; UINT=16; WORD=16; DINT=32; UDINT=32
  DWORD=32; REAL=32; TIME=32; DATE=32; DT=32; TOD=32; LREAL=64; LINT=64; ULINT=64; LWORD=64 }

function Split-TopLevel([string]$s, [char]$sep) {
  $out = New-Object System.Collections.ArrayList
  $depth = 0; $cur = ''
  foreach ($ch in $s.ToCharArray()) {
    if ($ch -eq '(' -or $ch -eq '[') { $depth++ }
    elseif ($ch -eq ')' -or $ch -eq ']') { $depth-- }
    if ($ch -eq $sep -and $depth -eq 0) { [void]$out.Add($cur); $cur = ''; continue }
    $cur += $ch
  }
  if ($cur.Trim() -ne '') { [void]$out.Add($cur) }
  return $out.ToArray()
}
function Get-DutElemType([string]$name, [string]$def) {
  if ($def -eq 'OFF' -or $def -eq 'ON') { return 'BOOL' }
  if ($def -match '^0\.0+$') { return 'REAL' }
  $ln = $name.ToLower()
  if ($ln.StartsWith('a')) { $ln = $ln.Substring(1) }
  foreach ($p in $PrefixTypes) { if ($ln.StartsWith($p[0])) { return $p[1] } }
  return ''
}
function Get-DutBits([string]$t) {
  $m = [regex]::Match($t, '^(?<b>[A-Za-z_][A-Za-z0-9_]*)(<(?<w>\d+)>)?(\[(?<n>\d+)\])?$')
  if (-not $m.Success) { return 0 }
  $base = $m.Groups['b'].Value.ToUpper()
  $n = 1; if ($m.Groups['n'].Success) { $n = [int]$m.Groups['n'].Value }
  $bits = 0
  if ($TypeBits.ContainsKey($base)) { $bits = $TypeBits[$base] }
  elseif ($base -eq 'STRING' -and $m.Groups['w'].Success) { $bits = 8 * [int]$m.Groups['w'].Value }
  return ($bits * $n)
}
function Expand-DutBlob {
  param([string]$Path, [string]$Blob, [System.Collections.ArrayList]$Lines)
  if ($Blob -notmatch '^\(') { return 0 }
  $inner = $Blob.Substring(1, $Blob.Length - 2)
  $ms = New-Object System.Collections.ArrayList
  foreach ($it in (Split-TopLevel $inner ',')) {
    $t = $it.Trim(); if ($t -eq '') { continue }
    $i = $t.IndexOf(':='); if ($i -lt 0) { continue }
    $nm = $t.Substring(0, $i).Trim(); $vl = $t.Substring($i + 2).Trim()
    $ty = ''
    $am = [regex]::Match($vl, '^\[(?<n>\d+)\((?<d>[^)]*)\)\]$')
    if ($am.Success) {
      $elem = Get-DutElemType $nm $am.Groups['d'].Value
      if ($elem -eq '') { $elem = 'INT'; Warn "DUT member '$Path.$nm' : array element type not inferable - assumed INT" }
      $ty = "$elem[$($am.Groups['n'].Value)]"
    } else {
      $ty = Get-DutElemType $nm $vl
      if ($ty -eq '') { $ty = 'INT'; Warn "DUT member '$Path.$nm' : type not inferable from '$vl' - assumed INT" }
    }
    [void]$ms.Add([pscustomobject]@{ name = $nm; type = $ty; bits = (Get-DutBits $ty) })
  }
  $sorted = @($ms | Sort-Object -Property @{Expression = { $_.bits }; Descending = $true }, @{Expression = { $_.name }; Descending = $false })
  foreach ($mm in $sorted) {
    $p = "$Path.$($mm.name)"
    $ar = [regex]::Match($mm.type, '^(?<b>.+)\[(?<n>\d+)\]$')
    if ($ar.Success) {
      [void]$Lines.Add((",{0},{1},,,,,,," -f (ConvertTo-CsvField $p), (ConvertTo-CsvField $mm.type)) + "`r`n")
      $elem = $ar.Groups['b'].Value; $n = [int]$ar.Groups['n'].Value
      for ($k = 0; $k -lt $n; $k++) {
        [void]$Lines.Add((",{0},{1},,{2},,,,," -f (ConvertTo-CsvField "$p[$k]"), (ConvertTo-CsvField $elem),
          (ConvertTo-CsvField (Get-DefaultInit $elem))) + "`r`n")
      }
    } else {
      [void]$Lines.Add((",{0},{1},,{2},,,,," -f (ConvertTo-CsvField $p), (ConvertTo-CsvField $mm.type),
        (ConvertTo-CsvField (Get-DefaultInit $mm.type))) + "`r`n")
    }
  }
  return $sorted.Count
}

# ---------------------------------------------------------------- main
if (-not (Test-Path -LiteralPath $ProjectDir)) { throw "project dir not found: $ProjectDir" }
$projFull = [System.IO.Path]::GetFullPath($ProjectDir).TrimEnd('\')
$outFull = [System.IO.Path]::GetFullPath($OutDir).TrimEnd('\')
if ($outFull -eq $projFull -or $outFull.StartsWith($projFull + '\')) {
  throw "refusing to write inside the project directory: OutDir '$OutDir' is under '$ProjectDir'"
}

$files = @(Get-ChildItem -LiteralPath $ProjectDir -File | Where-Object { $_.Extension -eq '.gvt' } | Sort-Object Name)
$fbiFiles = @(Get-ChildItem -LiteralPath $ProjectDir -File | Where-Object { $_.Extension -eq '.fbi' } | Sort-Object Name)
if ($Only -ne '') {
  $want = @($Only -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
  $files = @($files | Where-Object { $want -contains [System.IO.Path]::GetFileNameWithoutExtension($_.Name) })
  $fbiFiles = @($fbiFiles | Where-Object { $want -contains [System.IO.Path]::GetFileNameWithoutExtension($_.Name) })
}
if ($files.Count -eq 0 -and $fbiFiles.Count -eq 0) { throw "no .gvt/.fbi file selected under $ProjectDir" }

$Index = Get-StructIndex $ProjectDir
if (-not $Quiet) { Write-Host ("struct types indexed: {0}" -f $Index.Count) }
if (-not (Test-Path -LiteralPath $OutDir)) { [void](New-Item -ItemType Directory -Path $OutDir -Force) }

$written = 0
foreach ($f in $files) {
  $base = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
  $b = [System.IO.File]::ReadAllBytes($f.FullName)
  if ($b.Length -lt 221) { Warn "$base : file too short ($($b.Length) bytes) - skipped"; continue }
  $count = [BitConverter]::ToInt32($b, 217)
  $recs = $null; $usedPad = 0; $usedTail = $false
  foreach ($pad in @(9, 12)) {
    foreach ($tail in @($false, $true)) {
      $r = Read-Container $b $count $pad $tail
      if ($null -ne $r) { $recs = $r; $usedPad = $pad; $usedTail = $tail; break }
    }
    if ($null -ne $recs) { break }
  }
  if ($null -eq $recs) {
    Warn "$base : no layout variant parses this container to EOF - skipped (format change?)"
    continue
  }
  $enc = Get-EncodingOf $b $recs
  if (-not $Quiet) {
    Write-Host ("{0,-20} vars={1,-4} pad={2,-3} tail12={3,-6} enc={4}" -f $base, $recs.Count, $usedPad, $usedTail,
      $(if ($enc -eq $UTF8STRICT) { 'UTF-8' } else { 'GBK' }))
  }

  $lines = New-Object System.Collections.ArrayList
  [void]$lines.Add($Header)
  foreach ($r in $recs) {
    $g = {
      param($off, $len)
      if ($len -gt 0) { return $enc.GetString($b, $off, $len) }
      return ''
    }
    $name = & $g $r.nOff $r.nLen
    $init = & $g $r.iOff $r.iLen
    $cmt = & $g $r.cOff $r.cLen
    $tname = & $g $r.tOff $r.tLen

    # ---- diagnostic dump (my own addition, 2026-09-23): show one record's raw fields so the
    #      blob (init) shape can be studied without a second parser. -Dump takes a name substring.
    if ($Dump -ne '' -and $name -like ('*' + $Dump + '*')) {
      $vis = -join ($init.ToCharArray() | ForEach-Object { $c = [int]$_
        if ($c -lt 0x20) { '<' + $c.ToString('X2') + '>' } else { $_ } })
      Write-Host ("DUMP {0}#{1} name='{2}' f1=0x{3:X} ty={4} a1={5} a2={6} a3={7} elemCode=0x{8:X} arrLen={9} tname='{10}'" -f `
        $base, $r.idx, $name, $r.f1, $r.ty, $r.a1, $r.a2, $r.a3, $r.elemCode, $r.arrLen, $tname)
      Write-Host ("DUMP   init({0} chars): {1}" -f $init.Length, $vis)
      Write-Host ("DUMP   comment: '{0}'" -f $cmt)
    }

    # ---- data type expression
    if ($r.f1 -eq $F1Array) {
      $elemExpr = ''
      if ($r.tLen -gt 0) { $elemExpr = $tname }
      elseif ($BasicByCode.ContainsKey($r.elemCode)) { $elemExpr = $BasicByCode[$r.elemCode] }
      else { $elemExpr = "?0x$('{0:X}' -f $r.elemCode)"; Warn "$base.$name : unknown element type code 0x$('{0:X}' -f $r.elemCode)" }
      $typeExpr = "$elemExpr[$($r.arrLen)]"
    }
    elseif ($r.tLen -gt 0) { $typeExpr = $tname }
    elseif ($BasicByCode.ContainsKey($r.f1)) { $typeExpr = $BasicByCode[$r.f1] }
    else { $typeExpr = "?0x$('{0:X}' -f $r.f1)"; Warn "$base.$name : unknown type code 0x$('{0:X}' -f $r.f1)" }

    # ---- attributes
    if ($r.ty -eq 1) { $keep = $NoKeepText }
    elseif ($r.ty -eq 2) { $keep = $KeepText }
    else { $keep = ''; Warn "$base.$name : unknown retain code $($r.ty) - left blank" }
    if ($r.a1 -eq 1) { $net = $PrivateText }
    elseif ($r.a1 -eq 0) { $net = '' }
    else { $net = ''; Warn "$base.$name : unknown net-publish code $($r.a1) - left blank" }
    if ($r.a2 -ne 0 -or $r.a3 -ne 0) { Warn "$base.$name : attribute bytes 3/4 are $($r.a2)/$($r.a3), not 0 - meaning unknown" }

    # ---- initial value column
    if ($r.f1 -eq $F1Struct -or $r.f1 -eq $F1Array -or $r.f1 -eq $F1FbInst) {
      $initCol = if ($keep -ne '' -or $net -ne '') { '...' } else { '' }
    }
    else { $initCol = $init }

    [void]$lines.Add(("{0},{1},{2},,{3},{4},{5},{6},," -f $r.idx, (ConvertTo-CsvField $name),
      (ConvertTo-CsvField $typeExpr), (ConvertTo-CsvField $initCol), (ConvertTo-CsvField $keep),
      (ConvertTo-CsvField $net), (ConvertTo-CsvField $cmt)) + "`n")

    $open = New-Object 'System.Collections.Generic.HashSet[string]'
    $elemCmt = $null
    if ($r.f1 -eq $F1Array) { $elemCmt = Get-ElemComments $init }
    Expand-Node -Path $name -Type $typeExpr -Index $Index -Lines $lines -Open $open -ElemComments $elemCmt
    # a DUT / union type has no .stru: expand it from the variable's own default blob instead
    if ($r.f1 -eq $F1Struct -and -not $Index.ContainsKey($typeExpr) -and $init -match '^\(') {
      $null = Expand-DutBlob -Path $name -Blob $init -Lines $lines
    }
  }

  $text = [string]::Join('', [string[]]$lines)
  $bytes = $null
  try { $bytes = $GBKSTRICT.GetBytes($text) }
  catch {
    Warn "$base : a character cannot be represented in GBK and was written as '?'"
    $bytes = $GBK.GetBytes($text)
  }
  [System.IO.File]::WriteAllBytes((Join-Path $OutDir "$base.csv"), $bytes)
  [System.IO.File]::WriteAllText((Join-Path $OutDir "$base.utf8.csv"), $text, $UTF8BOM)
  $written++
}

foreach ($f in $fbiFiles) { Warn ("$($f.Name) : the .fbi (function-block instance) container uses a different record shape and is NOT handled yet - see the report") }

if (-not $Quiet) {
  Write-Host ("tables written: {0}   -> {1}" -f $written, $OutDir)
  if ($script:Warnings.Count -gt 0) { Write-Host ("warnings: {0}" -f $script:Warnings.Count) }
}
