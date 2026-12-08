# autoshop-read-structs-disk.ps1
#
# Read Inovance AutoShop ".stru" struct containers PURELY FROM DISK (no AutoShop, no GUI,
# no writes into the project) and emit, for every struct, a member-table CSV whose byte
# layout is identical to what AutoShop's own grid "Export (X)" produces -- so it can be
# fed straight back through "Import (M)".
#
# ---------------------------------------------------------------------------------------
# CONTAINER FORMAT (reverse engineered from 28 real .stru files, verified against 28
# byte-exact AutoShop exports; see the report that ships with this script):
#
#   [0..]      "AutoShop" + zeros + version string.  "5.01"/"5.03" => strings are GBK,
#              "6.0" (header tail "clQobtqa") => strings are UTF-8.  We do not trust the
#              version: we probe with a strict UTF-8 decoder and fall back to GBK.
#   [217]      struct name token: <1 byte byteLen> <name bytes>
#   [..]       0x40 ('@')  -- end-of-name marker
#   [..]       <4 byte big-endian member count>
#   [..]       3 reserved bytes (observed 00 00 00 in all 28 files)
#   then <count> member records, back to back, until EOF:
#
#     <1 byte typeNameLen> <typeName bytes ...>   (omitted when typeNameLen == 0)
#     <4 byte flags, little-endian>               (see FLAGS below)
#     <1 byte nameLen> <name bytes>
#     <1 byte commentLen> <comment bytes>
#
#   Note: the FIRST member record carries a 4-byte big-endian typeNameLen instead of a
#   1-byte one; that is byte-identical to "3 reserved bytes + 1 byte length", which is how
#   this script models it.
#
# FLAGS (bit values; the type name string, when present, always wins):
#   0x0001 BOOL      0x0004 INT        0x0010 DINT      0x0020 REAL
#   0x0040 nested struct             0x0080 array       0x0800 STRING<n>
#
# Comments are stored as a byte-blob in which 5 control bytes stand for punctuation, so
# that a comment never contains a raw delimiter/label character. Derived from the ground
# truth (the blob and the exported cell have the SAME character count, and every
# non-control character matches 1:1 -- verified over all 28 structs, 0 mismatches):
#   0x03 -> '('   0x04 -> ')'   0x06 -> ':'   0x08 -> '='   0x10 -> ';'
# Anything else is literal text. A control byte outside this table is reported and
# dropped, so it can never leak into an importable CSV.
#
# Export row shapes (this is what AutoShop writes, and what we reproduce):
#   declared member .... "<n>,<name>,<type>,<comment>,"  + LF
#   expanded row ....... ",<path>,<type>,,"               + CRLF   (nested struct / array)
#   nested struct path . "stX.sub"        array element . "arX[k]"
#   struct element ..... "arX[k]" is emitted, then the struct is expanded as "arX[k].sub"
#   array element type . the declared type with its trailing "[N]" stripped
#   expanded rows carry NO comment.
#
# KEEP THIS FILE PURE ASCII (comments included): Windows PowerShell 5.1 reads a BOM-less
# .ps1 as ANSI/GBK, so a non-ASCII byte here corrupts the parse. All Chinese text comes
# from the data (file bytes, command line).
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File autoshop-read-structs-disk.ps1 `
#       -ProjectDir <dir with .stru> -OutDir <dir to write csv> [-Only "A,B"] [-Quiet]
# ---------------------------------------------------------------------------------------

[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$ProjectDir,
  [Parameter(Mandatory = $true)][string]$OutDir,
  [string]$Only = '',
  [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

$GBK = [System.Text.Encoding]::GetEncoding(936)
# a GBK encoder that refuses to silently turn an un-representable character into '?'
$GBKSTRICT = [System.Text.Encoding]::GetEncoding(936,
  [System.Text.EncoderFallback]::ExceptionFallback,
  [System.Text.DecoderFallback]::ReplacementFallback)
$UTF8STRICT = New-Object System.Text.UTF8Encoding($false, $true)
$UTF8BOM = New-Object System.Text.UTF8Encoding($true)

# GBK bytes of the export header: 4 column captions, each ASCII-comma terminated, then LF.
# (Built as bytes so this source file stays ASCII-only; decoded to a string at run time.)
$HeaderGbk = [byte[]](
  0xD0,0xF2,0xBA,0xC5, 0x2C,                                     # seq no
  0xB3,0xC9,0xD4,0xB1,0xB1,0xE4,0xC1,0xBF,0xC3,0xFB, 0x2C,       # member name
  0xCA,0xFD,0xBE,0xDD,0xC0,0xE0,0xD0,0xCD, 0x2C,                 # data type
  0xD7,0xA2,0xCA,0xCD, 0x2C,                                     # comment
  0x0A
)
$Header = $GBK.GetString($HeaderGbk)

$FlagBool = 0x0001
$FlagInt = 0x0004
$FlagDint = 0x0010
$FlagReal = 0x0020
$FlagStruct = 0x0040
$FlagArray = 0x0080
$FlagString = 0x0800

$script:Warnings = New-Object System.Collections.ArrayList
$script:MissingTypes = @{}
function Warn([string]$msg) { [void]$script:Warnings.Add($msg); Write-Warning $msg }

# built-in element types: never expanded as structs, never reported as "not found"
$BasicTypes = @{}
foreach ($t in @('BOOL','SINT','USINT','BYTE','INT','UINT','WORD','DINT','UDINT','DWORD',
                 'LINT','ULINT','LWORD','REAL','LREAL','TIME','DATE','DT','TOD','STRING')) {
  $BasicTypes[$t] = $true
}
function Test-BasicType([string]$t) {
  if ($BasicTypes.ContainsKey($t)) { return $true }
  if ($t -match '^STRING<\d+>$') { return $true }
  return $false
}

function Read-Be32([byte[]]$b, [int]$p) {
  return ([int]$b[$p] -shl 24) -bor ([int]$b[$p+1] -shl 16) -bor ([int]$b[$p+2] -shl 8) -bor [int]$b[$p+3]
}
function Read-Le32([byte[]]$b, [int]$p) {
  return [int]$b[$p] -bor ([int]$b[$p+1] -shl 8) -bor ([int]$b[$p+2] -shl 16) -bor ([int]$b[$p+3] -shl 24)
}

# Pick the string encoding of one container: a GBK blob almost never survives a strict
# UTF-8 decode, and the struct name token must round-trip to the file name either way.
function Resolve-Encoding([byte[]]$b, [string]$baseName) {
  foreach ($enc in @($UTF8STRICT, $GBK)) {
    try {
      [void]$enc.GetString($b, 218, $b.Length - 218)
    } catch { continue }
    if ($enc.GetString($b, 218, [int]$b[217]) -ceq $baseName) { return $enc }
  }
  return $GBK
}

# Offset 217 is where the struct-name token sits in every container seen so far; if that
# no longer holds, look for a "<len><name>@ == file name" token nearby instead of failing.
function Find-NameToken([byte[]]$b, [System.Text.Encoding]$enc, [string]$baseName) {
  if ($b[217] -gt 0 -and (218 + $b[217]) -lt $b.Length -and $b[218 + $b[217]] -eq 0x40) {
    if ($enc.GetString($b, 218, [int]$b[217]) -ceq $baseName) { return 217 }
  }
  for ($o = 200; $o -lt [Math]::Min(400, $b.Length - 1); $o++) {
    $len = [int]$b[$o]
    if ($len -le 0 -or ($o + 1 + $len) -ge $b.Length) { continue }
    if ($b[$o + 1 + $len] -ne 0x40) { continue }
    $nm = $enc.GetString($b, $o + 1, $len)
    if ($nm -ceq $baseName) { return $o }
  }
  throw "cannot locate the struct-name token for '$baseName' (offset 217 does not validate)"
}

$PunctMap = @{
  0x03 = '('
  0x04 = ')'
  0x05 = ','
  0x06 = ':'
  0x08 = '='
  0x10 = ';'
}
$script:UnknownCtrl = @{}

function Convert-Comment([System.Text.Encoding]$enc, [byte[]]$raw, [string]$where) {
  $s = $enc.GetString($raw)
  $out = New-Object System.Text.StringBuilder
  foreach ($ch in $s.ToCharArray()) {
    $code = [int][char]$ch
    if ($code -lt 0x20) {
      if ($PunctMap.ContainsKey($code)) { [void]$out.Append($PunctMap[$code]) }
      elseif ($code -ne 0x09 -and $code -ne 0x0A -and $code -ne 0x0D) {
        [void]$out.Append(' ')
        if (-not $script:UnknownCtrl.ContainsKey($code)) {
          $script:UnknownCtrl[$code] = $true
          Warn "$where : unmapped control byte 0x$('{0:X2}' -f $code) in a comment (dropped)"
        }
      }
      continue
    }
    [void]$out.Append($ch)
  }
  return $out.ToString()
}

function Read-StructFile([string]$path) {
  $b = [System.IO.File]::ReadAllBytes($path)
  $baseName = [System.IO.Path]::GetFileNameWithoutExtension($path)
  if ($b.Length -lt 224) { throw "file too short ($($b.Length) bytes)" }
  $enc = Resolve-Encoding $b $baseName
  $nameOff = Find-NameToken $b $enc $baseName
  $nameLen = [int]$b[$nameOff]
  $structName = $enc.GetString($b, $nameOff + 1, $nameLen)
  $p = $nameOff + 1 + $nameLen
  if ($b[$p] -ne 0x40) { Warn "$baseName : expected '@' after the struct name, found 0x$('{0:X2}' -f $b[$p])" }
  $p++
  $declared = Read-Be32 $b $p
  $p += 4
  if ($b[$p] -ne 0 -or $b[$p+1] -ne 0 -or $b[$p+2] -ne 0) {
    Warn "$baseName : the 3 reserved bytes after the member count are not zero (0x$('{0:X2}{1:X2}{2:X2}' -f $b[$p], $b[$p+1], $b[$p+2])) - the first member type length may be 4 bytes long here"
  }
  $p += 3   # reserved gap (see header note: equals the 4-byte form of the 1st type length)
  $members = New-Object System.Collections.ArrayList
  while ($p -lt $b.Length) {
    $typeLen = [int]$b[$p]; $p++
    $typeName = ''
    if ($typeLen -gt 0) {
      if (($p + $typeLen) -gt $b.Length) { throw "type name runs past EOF at offset $p" }
      $typeName = $enc.GetString($b, $p, $typeLen); $p += $typeLen
    }
    if (($p + 5) -gt $b.Length) { throw "record header runs past EOF at offset $p" }
    $flags = Read-Le32 $b $p; $p += 4
    $nameLen2 = [int]$b[$p]; $p++
    if (($p + $nameLen2) -gt $b.Length) { throw "member name runs past EOF at offset $p" }
    $mname = $enc.GetString($b, $p, $nameLen2); $p += $nameLen2
    if ($p -ge $b.Length) { throw "missing comment length at offset $p" }
    $cmtLen = [int]$b[$p]; $p++
    $cmt = ''
    if ($cmtLen -gt 0) {
      if (($p + $cmtLen) -gt $b.Length) { throw "comment runs past EOF at offset $p" }
      $cmt = Convert-Comment $enc $b[$p..($p + $cmtLen - 1)] "$baseName.$mname"
      $p += $cmtLen
    }
    $type = $typeName
    if ($type.EndsWith('@')) {
      # the '@' is an end-of-name marker in the container; it is never part of a name
      $type = $type.Substring(0, $type.Length - 1)
      Warn "$baseName : member '$mname' carried a trailing '@' in its type name"
    }
    if ($type -eq '') {
      if ($flags -band $FlagBool) { $type = 'BOOL' }
      elseif ($flags -band $FlagInt) { $type = 'INT' }
      elseif ($flags -band $FlagDint) { $type = 'DINT' }
      elseif ($flags -band $FlagReal) { $type = 'REAL' }
      elseif ($flags -band $FlagString) { $type = 'STRING' }
      else { $type = ''; Warn "$baseName : member '$mname' has neither an explicit type nor a known flag (0x$('{0:X4}' -f $flags))" }
    }
    # cross-check the two independent "this is an array" signals
    $bracketed = [bool]($type -match '\[\d+\]$')
    $flagged = [bool]($flags -band $FlagArray)
    if ($bracketed -ne $flagged) {
      Warn "$baseName : member '$mname' type '$type' vs flags 0x$('{0:X4}' -f $flags) disagree about being an array"
    }
    [void]$members.Add([pscustomobject]@{
      name = $mname; type = $type; comment = $cmt; flags = $flags
    })
  }
  if ($declared -ne $members.Count) {
    Warn "$baseName : header declares $declared members but $($members.Count) records were parsed"
  }
  return [pscustomobject]@{ name = $structName; members = $members }
}

function ConvertTo-CsvField([string]$s) {
  if ($null -eq $s) { return '' }
  if ($s -match '[",\r\n]') { return '"' + ($s -replace '"', '""') + '"' }
  return $s
}

function Expand-Member {
  param(
    [string]$Path,
    [string]$Type,
    [hashtable]$Index,
    [System.Collections.ArrayList]$Lines,
    [System.Collections.Generic.HashSet[string]]$Open
  )
  # array: "<elem>[n]" -> n element rows, then each element expanded on its own
  $m = [regex]::Match($Type, '^(?<base>.+)\[(?<n>\d+)\]$')
  if ($m.Success) {
    $elem = $m.Groups['base'].Value
    $n = [int]$m.Groups['n'].Value
    for ($k = 0; $k -lt $n; $k++) {
      $kp = "$Path[$k]"
      [void]$Lines.Add((",{0},{1},," -f (ConvertTo-CsvField $kp), (ConvertTo-CsvField $elem)) + "`r`n")
      Expand-Member -Path $kp -Type $elem -Index $Index -Lines $Lines -Open $Open
    }
    return
  }
  # nested struct: pull its member list from the sibling .stru and recurse
  if (-not $Index.ContainsKey($Type)) {
    # only a type that is not a built-in can be a struct we failed to find
    if (-not (Test-BasicType $Type) -and -not $script:MissingTypes.ContainsKey($Type)) {
      $script:MissingTypes[$Type] = $true
      Warn "no .stru defines struct '$Type' - rows of that type are kept but not expanded"
    }
    return
  }
  if ($Open.Contains($Type)) { Warn "struct cycle through '$Type' - expansion stopped"; return }
  [void]$Open.Add($Type)
  foreach ($sub in $Index[$Type].members) {
    $sp = "$Path.$($sub.name)"
    [void]$Lines.Add((",{0},{1},," -f (ConvertTo-CsvField $sp), (ConvertTo-CsvField $sub.type)) + "`r`n")
    Expand-Member -Path $sp -Type $sub.type -Index $Index -Lines $Lines -Open $Open
  }
  [void]$Open.Remove($Type)
}

# ---------------------------------------------------------------- load every struct first
if (-not (Test-Path -LiteralPath $ProjectDir)) { throw "project dir not found: $ProjectDir" }
# this tool is strictly read-only against the project: refuse an output inside it
$projFull = [System.IO.Path]::GetFullPath($ProjectDir).TrimEnd('\')
$outFull = [System.IO.Path]::GetFullPath($OutDir).TrimEnd('\')
if ($outFull -eq $projFull -or $outFull.StartsWith($projFull + '\')) {
  throw "refusing to write inside the project directory: OutDir '$OutDir' is under '$ProjectDir'"
}
$files = @(Get-ChildItem -LiteralPath $ProjectDir -File -Filter '*.stru' | Sort-Object Name)
if ($Only -ne '') {
  $want = @($Only -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
  $files = @($files | Where-Object { $want -contains [System.IO.Path]::GetFileNameWithoutExtension($_.Name) })
}
if ($files.Count -eq 0) {
  # A project with NO structs at all is LEGAL: a brand-new project has an empty struct folder, so
  # there is no .stru file to read. Throwing here used to take down the three readers that call
  # this one for struct expansion (read-gvl-disk / read-fbinst-disk / read-pou-disk) on any fresh
  # project -- the only symptom was one line on stderr, which reads like "no data".
  # Warn and continue with an empty index: nothing to expand, nothing to write.
  # (fixed 2026-10-17, measured on an empty Easy522 project)
  Warn "no .stru file under $ProjectDir - continuing with an empty struct index"
}

$Index = @{}
foreach ($f in $files) {
  $s = Read-StructFile $f.FullName
  $Index[$s.name] = $s
  # the type name written into a nested member is the struct name; make sure the file name
  # spelling also resolves, in case they ever drift apart
  $bn = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
  if (-not $Index.ContainsKey($bn)) { $Index[$bn] = $s }
}

if (-not (Test-Path -LiteralPath $OutDir)) { [void](New-Item -ItemType Directory -Path $OutDir -Force) }

$okCount = 0
foreach ($f in $files) {
  $base = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
  $s = $Index[$base]
  $lines = New-Object System.Collections.ArrayList
  [void]$lines.Add($Header)
  $seq = 0
  foreach ($mem in $s.members) {
    $seq++
    [void]$lines.Add(("{0},{1},{2},{3}," -f $seq, (ConvertTo-CsvField $mem.name),
      (ConvertTo-CsvField $mem.type), (ConvertTo-CsvField $mem.comment)) + "`n")
    $open = New-Object 'System.Collections.Generic.HashSet[string]'
    Expand-Member -Path $mem.name -Type $mem.type -Index $Index -Lines $lines -Open $open
  }
  $text = [string]::Join('', [string[]]$lines)
  # the grid export is GBK; refuse to silently downgrade a character to '?'
  $bytes = $null
  try { $bytes = $GBKSTRICT.GetBytes($text) }
  catch {
    Warn "$base : a character cannot be represented in GBK and was written as '?' - inspect this struct"
    $bytes = $GBK.GetBytes($text)
  }
  [System.IO.File]::WriteAllBytes((Join-Path $OutDir "$base.csv"), $bytes)
  [System.IO.File]::WriteAllText((Join-Path $OutDir "$base.utf8.csv"), $text, $UTF8BOM)
  $okCount++
  if (-not $Quiet) {
    $expanded = $lines.Count - 1 - $s.members.Count
    Write-Host ("{0,-16} {1,3} declared + {2,4} expanded row(s) -> {0}.csv" -f $base, $s.members.Count, $expanded)
  }
}

if (-not $Quiet) {
  Write-Host ("structs written: {0}   -> {1}" -f $okCount, $OutDir)
  if ($script:Warnings.Count -gt 0) { Write-Host ("warnings: {0}" -f $script:Warnings.Count) }
}
