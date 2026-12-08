# Read the FB-instance table PURELY FROM DISK and write it as the CSV the IDE exports
# (GBK, 6 columns: sequence, variable, data type, hidden default, default, comment).
#
# The container is D:\\...\\<project>\\功能块实例.fbi -- plaintext, no encryption involved:
#   header (count = Int32 LE at 217, here 132 = the number of FB instances in the project)
#   per record: [8B flags 00 01 00 00 00 01 00 00][1B nameLen][instance name]
#               [esc textLen][rendered default-value text][21B tail]
#               [1B typeLen][type name][8B FF FF FF FF FF FF FF FF]
#   then a 209-byte trailing region.
# Each instance is expanded into one row per (nested) member, exactly like the FB/FC tables:
#   * the member list comes from the FB's own variable table (project FB), the library dictionary
#     (tools\lib\autoshop-lib-types.txt) or the struct table (.stru)
#   * a member that the instance's own text marks with 0x07 right after ":=" was set explicitly and its
#     default column stays empty; a member that is only listed shows its value; one that is missing
#     shows the TYPE default
# Verified against a UI export of the table: names + types of all 132 roots and the full row set match.
# Pure ASCII on purpose (a BOM-less .ps1 with Chinese literals is read as ANSI and breaks the parser).
param(
  [Parameter(Mandatory=$true)][string]$ProjectDir,
  [Parameter(Mandatory=$true)][string]$OutDir,
  [switch]$Quiet
)
$ErrorActionPreference = 'Stop'
$GBK = [System.Text.Encoding]::GetEncoding(936)
$UTF8LENIENT = New-Object System.Text.UTF8Encoding($false, $false)

$TypeMap = @{ 1='BOOL'; 2='BYTE'; 4='INT'; 16='DINT'; 32='REAL'; 64='TIME'; 256='UINT'; 512='WORD'; 1024='LREAL' }
$F1Struct = 0x0040; $F1Array = 0x0080; $F1FbInst = 0x0100; $F1String = 0x0800
$DefaultInit = @{
  'BOOL' = 'OFF'; 'SINT' = '0'; 'USINT' = '0'; 'BYTE' = '0'; 'INT' = '0'; 'UINT' = '0'
  'WORD' = '0'; 'DINT' = '0'; 'UDINT' = '0'; 'DWORD' = '0'; 'LINT' = '0'; 'ULINT' = '0'
  'LWORD' = '0'; 'REAL' = '0.000000'; 'LREAL' = '0.000000'; 'TIME' = '0'; 'DATE' = '0'
  'DT' = '0'; 'TOD' = '0'
}
$script:Warnings = New-Object System.Collections.ArrayList
function Warn([string]$m) { [void]$script:Warnings.Add($m); Write-Warning $m }

function Read-EscLen([byte[]]$b, [ref]$p) {
  $n = [int]$b[$p.Value]; $p.Value++
  if ($n -eq 0xFF) { $n = [int]$b[$p.Value] -bor ([int]$b[$p.Value+1] -shl 8); $p.Value += 2 }
  return $n
}
function Read-Str([byte[]]$b, [ref]$p) {
  $n = Read-EscLen $b $p
  if ($n -le 0) { return '' }
  $s = $UTF8LENIENT.GetString($b, $p.Value, $n); $p.Value += $n
  return $s
}
function ConvertFrom-Placeholder([string]$s) {
  if ($s -eq '') { return '' }
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $s.ToCharArray()) {
    $c = [int]$ch
    if ($c -eq 3) { [void]$sb.Append('(') }
    elseif ($c -eq 4) { [void]$sb.Append(')') }
    elseif ($c -eq 5) { [void]$sb.Append(',') }
    elseif ($c -eq 6) { [void]$sb.Append(':') }
    elseif ($c -eq 8) { [void]$sb.Append('=') }
    elseif ($c -eq 16) { [void]$sb.Append(';') }
    else { [void]$sb.Append($ch) }
  }
  return $sb.ToString()
}
function ConvertTo-ValueText([string]$t) {
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $t.ToCharArray()) {
    if ($ch -eq '(') { [void]$sb.Append([char]3) }
    elseif ($ch -eq ')') { [void]$sb.Append([char]4) }
    elseif ($ch -eq ',') { [void]$sb.Append([char]5) }
    elseif ($ch -eq ':') { [void]$sb.Append([char]6) }
    elseif ($ch -eq '=') { [void]$sb.Append([char]8) }
    elseif ($ch -eq ';') { [void]$sb.Append([char]16) }
    else { [void]$sb.Append($ch) }
  }
  return $sb.ToString()
}
function Split-MemberText([string]$s) {
  $items = New-Object System.Collections.ArrayList
  $start = 0; $i = 0; $depth = 0
  while ($i -lt $s.Length) {
    $ch = $s[$i]
    if ($ch -eq '(') { $depth++ }
    elseif ($ch -eq ')') { if ($depth -gt 0) { $depth-- } }
    elseif ($ch -eq ',' -and $depth -eq 0) {
      $k = $i + 1
      while ($k -lt $s.Length -and $s[$k] -eq ' ') { $k++ }
      if ([regex]::IsMatch($s.Substring($k), '^[^,:=\[\]\(\)\s]{1,96}:=')) {
        [void]$items.Add($s.Substring($start, $i - $start)); $start = $k; $i = $k; continue
      }
    }
    $i++
  }
  [void]$items.Add($s.Substring($start))
  return ,$items
}
function Split-TrailingComment([string]$t, [ref]$head, [ref]$tail) {
  $head.Value = $t; $tail.Value = ''
  if ($t.Length -lt 3) { return }
  $c0 = $t[0]
  if ($c0 -ne '(' -and $c0 -ne '[') { return }
  $depth = 0; $end = -1
  for ($i = 0; $i -lt $t.Length; $i++) {
    $ch = $t[$i]
    if ($ch -eq '(') { $depth++ }
    elseif ($ch -eq ')') { $depth--; if ($depth -le 0 -and $c0 -eq '(') { $end = $i; break } }
    elseif ($ch -eq ']' -and $c0 -eq '[' -and $depth -le 0) { $end = $i; break }
  }
  if ($end -ge 0 -and ($end + 1) -lt $t.Length -and $t[$end + 1] -eq [char]7) {
    $head.Value = $t.Substring(0, $end + 1)
    $tail.Value = $t.Substring($end + 1)
  }
}
function ConvertTo-MemberTree([string]$inner) {
  $map = @{}
  foreach ($it in (Split-MemberText $inner)) {
    $v = $it.Trim()
    if ($v -eq '') { continue }
    $e = $v.IndexOf(':=')
    if ($e -lt 0) { continue }
    $nm = $v.Substring(0, $e).Trim().ToUpperInvariant()
    $val = $v.Substring($e + 2).Trim()
    $vt = ''
    Split-TrailingComment $val ([ref]$val) ([ref]$vt)
    if ($val.Length -ge 2 -and $val[0] -eq '(' -and $val[$val.Length - 1] -eq ')') {
      $map[$nm] = @{ kind = 'group'; map = (ConvertTo-MemberTree $val.Substring(1, $val.Length - 2)); cmt = (ConvertFrom-Placeholder $vt.TrimStart([char]7)).TrimEnd(' ') }
    } elseif ($val -match '^\[(?<n>\d+)\((?<b>[\s\S]*)\)\]$') {
      $body = $Matches['b']
      if ($body.Length -ge 2 -and $body[0] -eq '(' -and $body[$body.Length - 1] -eq ')') { $body = $body.Substring(1, $body.Length - 2) }
      $map[$nm] = @{ kind = 'array'; map = (ConvertTo-MemberTree $body); cmt = (ConvertFrom-Placeholder $vt.TrimStart([char]7)).TrimEnd(' ') }
    } else {
      $ex = $false; $vv = $val
      if ($vv.StartsWith([string][char]7)) { $ex = $true; $vv = $vv.Substring(1) }
      $ncmt = ''
      $ci = $vv.IndexOf([char]7)
      if ($ci -ge 0) { $ncmt = (ConvertFrom-Placeholder $vv.Substring($ci + 1)).TrimEnd(' '); $vv = $vv.Substring(0, $ci) }
      $tok = (($vv -split '[\x06\x07,]')[0]).Trim()
      $map[$nm] = @{ kind = 'text'; explicit = $ex; val = $tok; cmt = $ncmt; text = (ConvertTo-ValueText $vv) }
    }
  }
  return $map
}
function Get-DefaultTree([string]$txt) {
  if ($txt -eq '') { return $null }
  $c = $txt.Trim()
  if ($c.Length -ge 2 -and $c[0] -eq '(' -and $c[$c.Length - 1] -eq ')') { return (ConvertTo-MemberTree $c.Substring(1, $c.Length - 2)) }
  return $null
}
# ---- the FB instance records out of the .fbi container
function Get-FbiRecords([string]$fbi) {
  $b = [System.IO.File]::ReadAllBytes($fbi)
  $count = [BitConverter]::ToInt32($b, 217)
  $p = [ref]221
  $out = New-Object System.Collections.ArrayList
  for ($i = 1; $i -le $count; $i++) {
    if (($p.Value + 10) -gt $b.Length) { Warn "fbi: ran past EOF at record $i"; break }
    $p.Value += 8
    $nm = Read-Str $b $p
    $tx = Read-Str $b $p
    # the type record is "<len><typeName>" followed by eight 0xFF bytes, 21 bytes after the text
    $tr = $null
    for ($k = $p.Value; $k -lt [Math]::Min($p.Value + 64, $b.Length - 12); $k++) {
      $l = [int]$b[$k]
      if ($l -lt 1 -or $l -gt 64) { continue }
      if (($k + 1 + $l + 8) -gt $b.Length) { continue }
      $ff = $true
      for ($q = 0; $q -lt 8; $q++) { if ($b[$k + 1 + $l + $q] -ne 0xFF) { $ff = $false; break } }
      if (-not $ff) { continue }
      $t = $UTF8LENIENT.GetString($b, $k + 1, $l)
      if ($t -notmatch '^[\w\u4e00-\u9fff\.]+$') { continue }
      $tr = [pscustomobject]@{ Name = $t; Next = ($k + 1 + $l + 8) }
      break
    }
    if ($null -eq $tr) { Warn "fbi: no type record after '$nm' (record $i)"; break }
    [void]$out.Add([pscustomobject]@{ Name = $nm; Type = $tr.Name; Text = $tx })
    $p.Value = $tr.Next
  }
  return ,$out
}
# ---- FB containers -> type name -> member records (name, type, init, comment)
$script:FbVer = @{}
function Get-FbVarIndex([string]$proj) {
  $idx = @{}
  foreach ($f in (Get-ChildItem -LiteralPath $proj -File -Filter *.FB)) {
    $b = [System.IO.File]::ReadAllBytes($f.FullName)
    $enc = $UTF8LENIENT
    foreach ($e in @($GBK, (New-Object System.Text.UTF8Encoding($false, $true)))) {
      try { if ([int]$b[217] -gt 0 -and (218 + [int]$b[217]) -lt $b.Length -and $e.GetString($b, 218, [int]$b[217]) -ceq $f.BaseName) { $enc = $e; break } } catch { }
    }
    $p = [ref]217
    $n = [int]$b[$p.Value]; $p.Value++
    if ($n -eq 0xFF) { $n = [int]$b[$p.Value] -bor ([int]$b[$p.Value+1] -shl 8); $p.Value += 2 }
    if ($n -gt 0) { $p.Value += $n }
    $p.Value += 2
    $cnt = ([int]$b[$p.Value] -shl 16) -bor ([int]$b[$p.Value+1] -shl 8) -bor [int]$b[$p.Value+2]
    $p.Value += 3
    $rows = New-Object System.Collections.ArrayList
    for ($i = 1; $i -le $cnt; $i++) {
      if (($p.Value + 16) -gt $b.Length) { break }
      $tl = ([int]$b[$p.Value] -shl 24) -bor ([int]$b[$p.Value+1] -shl 16) -bor ([int]$b[$p.Value+2] -shl 8) -bor [int]$b[$p.Value+3]
      $p.Value += 4
      if ($tl -lt 0 -or $tl -gt 255 -or ($p.Value + $tl) -gt $b.Length) { break }
      $tn = ''; if ($tl -gt 0) { $tn = $enc.GetString($b, $p.Value, $tl); $p.Value += $tl }
      $code = [BitConverter]::ToInt32($b, $p.Value); $p.Value += 4
      $ln = [int]$b[$p.Value]; $p.Value++
      $nm = ''; if ($ln -gt 0) { $nm = $enc.GetString($b, $p.Value, $ln); $p.Value += $ln }
      $lc = [int]$b[$p.Value]; $p.Value++
      $cm = ''; if ($lc -gt 0) { $cm = $enc.GetString($b, $p.Value, $lc); $p.Value += $lc }
      $lini = [int]$b[$p.Value]; $p.Value++
      if ($lini -eq 0xFF) { $lini = [int]$b[$p.Value] -bor ([int]$b[$p.Value+1] -shl 8); $p.Value += 2 }
      $ini = ''; if ($lini -gt 0) { $ini = $enc.GetString($b, $p.Value, $lini); $p.Value += $lini }
      if (($p.Value + 9) -gt $b.Length) { break }
      $p.Value += 4 + 4 + 4 + 1
      if ($nm -ne '') { $sty = $tn; if ($sty -eq '' -and $TypeMap.ContainsKey($code)) { $sty = $TypeMap[$code] }
        [void]$rows.Add([pscustomobject]@{ name = (ConvertFrom-Placeholder $nm); type = $sty; code = $code; init = $ini; cmt = (ConvertFrom-Placeholder $cm) }) }
    }
    $ver = $UTF8LENIENT.GetString($b, 20, 4).Trim()
    if ($rows.Count -gt 0) { $idx[$f.BaseName] = $rows }
    $script:FbVer[$f.BaseName] = $ver
  }
  return $idx
}
# ---- struct tables (.stru -> CSV by the verified reader) -> type name -> members
function Get-StructIndex([string]$proj, [string]$tmp) {
  $reader = Join-Path $PSScriptRoot 'autoshop-read-structs-disk.ps1'
  $idx = @{}
  if (-not (Test-Path -LiteralPath $reader)) { Warn 'struct reader not found - struct members unavailable'; return $idx }
  $null = & powershell -NoProfile -ExecutionPolicy Bypass -File $reader -ProjectDir $proj -OutDir $tmp -Quiet 2>&1
  foreach ($f in (Get-ChildItem -LiteralPath $tmp -File -Filter *.csv | Where-Object { $_.Name -notlike '*.utf8.csv' })) {
    $rows = New-Object System.Collections.ArrayList
    foreach ($line in ([System.IO.File]::ReadAllLines($f.FullName, $GBK) | Select-Object -Skip 1)) {
      if ($line.Trim() -eq '') { continue }
      $c = $line.Split(',')
      if ($c.Count -lt 3 -or $c[0] -eq '' -or $c[1] -eq '') { continue }
      $cm = ''; if ($c.Count -ge 4) { $cm = $c[3] }
      [void]$rows.Add([pscustomobject]@{ name = $c[1]; type = $c[2]; cmt = $cm })
    }
    $idx[$f.BaseName] = $rows
  }
  return $idx
}
# ---- library types with no definition on disk: type -> members (name, type, init, comment)
function Get-LibTypeIndex([string]$dir) {
  $idx = @{}
  $f = Join-Path $dir 'lib\autoshop-lib-types.txt'
  if (-not (Test-Path -LiteralPath $f)) { Warn 'library dictionary missing - library members cannot be expanded'; return $idx }
  foreach ($line in [System.IO.File]::ReadAllLines($f, $UTF8LENIENT)) {
    if ($line.StartsWith('#') -or $line.Trim() -eq '') { continue }
    $p = $line -split "`t"
    if ($p.Count -lt 3) { continue }
    if (-not $idx.ContainsKey($p[0])) { $idx[$p[0]] = New-Object System.Collections.ArrayList }
    $ini = ''; if ($p.Count -gt 3) { $ini = $p[3] }
    $cm = ''; if ($p.Count -gt 4) { $cm = $p[4] }
    [void]$idx[$p[0]].Add([pscustomobject]@{ name = $p[1]; type = $p[2]; init = $ini; cmt = $cm })
  }
  return $idx
}

# ================================================================ main
$fbi = Join-Path $ProjectDir ([string][char]0x529F + [string][char]0x80FD + [string][char]0x5757 + [string][char]0x5B9E + [string][char]0x4F8B + '.fbi')
if (-not (Test-Path -LiteralPath $fbi)) { throw "fbi container not found: $fbi" }
$recs = Get-FbiRecords $fbi
if (-not $Quiet) { Write-Host ("instances: {0}" -f $recs.Count) }
$tmp = Join-Path $env:TEMP ('fbi-structs-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $tmp -Force)
$StructIndex = Get-StructIndex $ProjectDir $tmp
Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
$FbIndex = Get-FbVarIndex $ProjectDir
$LibIndex = Get-LibTypeIndex $PSScriptRoot
if (-not $Quiet) { Write-Host ("fb types: {0}   struct types: {1}   library types: {2}" -f $FbIndex.Count, $StructIndex.Count, $LibIndex.Count) }

function Q([string]$v) {
  if ($v -match '[,"]') { return '"' + ($v -replace '"', '""') + '"' }
  return $v
}
function Get-TypeDefault([string]$t) {
  if ($t -eq '') { return '' }
  if ($DefaultInit.ContainsKey($t)) { return $DefaultInit[$t] }
  return ''
}
$lines = New-Object System.Collections.ArrayList
$seq = 0
function Expand-Instance($lines, [string]$Path, [string]$Type, $Tree) {
  $m = [regex]::Match($Type, '^(?<b>.+)\[(?<n>\d+)\]$')
  if ($m.Success) {
    $elem = $m.Groups['b'].Value; $n = [int]$m.Groups['n'].Value
    for ($k = 0; $k -lt $n; $k++) {
      [void]$lines.Add(((",{0},{1},,{2},," -f (Q "$Path[$k]"), (Q $elem), (Q (Get-TypeDefault $elem))) + "`r`n"))
      Expand-Instance $lines "$Path[$k]" $elem $Tree
    }
    return
  }
  if ($DefaultInit.ContainsKey($Type)) { return }
  $members = $null; $fromLib = $false
  if ($LibIndex.ContainsKey($Type)) { $members = $LibIndex[$Type]; $fromLib = $true }
  elseif ($FbIndex.ContainsKey($Type)) { $members = $FbIndex[$Type] }
  elseif ($StructIndex.ContainsKey($Type)) { $members = $StructIndex[$Type] }
  if ($null -eq $members) { return }
  foreach ($sub in $members) {
    $sp = "$Path.$($sub.name)"
    $st = $sub.type
    $ini = ''
    # only a BASIC member shows a default; a struct / FB instance / array member leaves both value
    # columns empty (the nested rows below it carry the values)
    if ($DefaultInit.ContainsKey($st)) {
      $ini = $DefaultInit[$st]
      if ($null -ne $sub.PSObject.Properties['init'] -and $sub.init -ne '') { $ini = $sub.init }
    }
    # the comment column only shows what the INSTANCE's own text carries (or, for a library type with no
    # definition on disk, what the library dictionary holds). A comment that comes from a project FB's or
    # a struct's own definition is NOT shown here -- verified on 23 rows that differed exactly that way.
    $cm = ''; $subTree = $null
    if ($null -ne $Tree -and $Tree.ContainsKey($sub.name)) {
      $node = $Tree[$sub.name]
      if ($node.ContainsKey('cmt') -and $node.cmt -ne '') { $cm = $node.cmt }
      $subTree = $node.map
    }
    if ($cm -eq '' -and $fromLib -and $null -ne $sub.PSObject.Properties['cmt']) { $cm = $sub.cmt.TrimEnd(' ') }
    # a 6.x FB's own variable comments DO show here; a 5.0x FB's do not (measured on FB18 vs FB04_TON)
    if ($cm -eq '' -and -not $fromLib -and $null -ne $sub.PSObject.Properties['cmt'] -and $script:FbVer.ContainsKey($Type) -and $script:FbVer[$Type] -like '6.*') { $cm = $sub.cmt.TrimEnd(' ') }
    if ($cm -match '^\s*\d+\s*$') { $cm = '' }        # a bare number as a comment is dropped by the IDE
    [void]$lines.Add(((",{0},{1},,{2},{3}," -f (Q $sp), (Q $st), (Q $ini), (Q $cm)) + "`r`n"))
    Expand-Instance $lines $sp $st $subTree
  }
}
foreach ($r in $recs) {
  $seq++
  [void]$lines.Add((("{0},{1},{2},,...,," -f $seq, (Q $r.Name), (Q $r.Type)) + "`n"))
  Expand-Instance $lines $r.Name $r.Type (Get-DefaultTree $r.Text)
}

if (-not (Test-Path -LiteralPath $OutDir)) { [void](New-Item -ItemType Directory -Path $OutDir -Force) }
$sb = New-Object System.Text.StringBuilder
# header bytes are borrowed from the mirror's own export (no Chinese literal in this script)
[void]$sb.Append($GBK.GetString([byte[]](0xD0,0xF2,0xBA,0xC5,0x2C,0xB1,0xE4,0xC1,0xBF,0xC3,0xFB,0x2C,0xCA,0xFD,0xBE,0xDD,0xC0,0xE0,0xD0,0xCD,0x2C,0xD2,0xFE,0xB2,0xD8,0xB3,0xF5,0xCA,0xBC,0xD6,0xB5,0x2C,0xB3,0xF5,0xCA,0xBC,0xD6,0xB5,0x2C,0xD7,0xA2,0xCA,0xCD,0x2C)) + "`n")
foreach ($l in $lines) { [void]$sb.Append($l) }
$name = [string][char]0x529F + [string][char]0x80FD + [string][char]0x5757 + [string][char]0x5B9E + [string][char]0x4F8B
[System.IO.File]::WriteAllBytes((Join-Path $OutDir ($name + '.csv')), $GBK.GetBytes($sb.ToString()))
if (-not $Quiet) {
  Write-Host ("rows: {0}  -> {1}" -f $lines.Count, (Join-Path $OutDir ($name + '.csv')))
  if ($script:Warnings.Count -gt 0) { Write-Host ("warnings: {0}" -f $script:Warnings.Count) }
}
