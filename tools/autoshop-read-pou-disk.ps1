# autoshop-read-pou-disk.ps1 -- read AutoShop POU containers (PROGRAM .ST / FUNCTION BLOCK .FB /
# FUNCTION .FC) PURELY FROM DISK: the block body (code) and, for FB/FC, the variable table.
#
# WHY / WHAT IS TRUE (measured 2026-09-23 on the user's project, 98 blocks):
#   * The container header is the same family as .stru/.gvt: "AutoShop" + version + "CLVTItem".
#   * The CODE is stored as PLAIN TEXT for the older containers and only for those:
#       version 2.4  -> 54/55 blocks byte-identical to what the editor shows (LF line endings)
#       version 5.02 -> 26/26 blocks byte-identical AFTER normalising the container's CRLF to LF
#       version 6.0/6.1 -> the code section is COMPRESSED/ENCRYPTED (only ~10% printable) => NOT readable
#     AutoShop upgrades a container to 6.x when the block is edited+saved, so a block can LOSE disk
#     readability over time. Those blocks are reported as NO-CODE and must come from the UI instead.
#   * The VARIABLE TABLE of an FB/FC is plain text in BOTH container generations, so the variable tables
#     stay disk-readable even for 6.x blocks (verified: a 6.0 FB still shows its variable names).
#   * Record shapes (verified field-by-field against the UI-exported CSVs):
#       header : [1B nameLen][name][00][1B ?][3B BE variable count][4B 0]
#       FB rec : [4B typeCode][1B nameLen][name][1B commentLen][comment][1B initLen][init]
#                [4B category][4B retain][4B FFFFFFFF][4B 0][1B 0]
#       FC rec : [4B typeCode][1B nameLen][name][1B commentLen][comment][4B category][4B FFFFFFFF][4B 0][1B 0]
#     category: 0=VAR 1=IN 2=OUT (3=INOUT assumed); retain: 1=not retained, 2=retained.
#   * Type codes are the same table as .gvt/.stru: 1=BOOL 4=INT 0x10=DINT 0x20=REAL 0x800=STRING<n>
#     0x40=struct (a length-prefixed type name follows the record).
#
# PURE ASCII ON PURPOSE: every Chinese string is built from GBK byte arrays or borrowed from an existing
# mirror CSV, never written literally here (a BOM-less .ps1 with Chinese literals is read as ANSI).
param(
  [Parameter(Mandatory=$true)][string]$ProjectDir,
  [Parameter(Mandatory=$true)][string]$OutDir,
  [string]$Only = '',
  [string]$Dump = '',
  [switch]$Quiet
)
$ErrorActionPreference = 'Stop'
$GBK = [System.Text.Encoding]::GetEncoding(936)
$UTF8LENIENT = New-Object System.Text.UTF8Encoding($false, $false)
$UTF8BOM = New-Object System.Text.UTF8Encoding($true)

# Warn() is used by Get-StructIndex (struct reader missing / index failed) and by the library-type
# dictionary check. It was NEVER DEFINED here (found 2026-09-25 by a first-time caller on AutoShop
# V4.12 -- the calls would die with "The term 'Warn' is not recognized"). Keep it defined ABOVE the
# first function so every call site below works.
function Warn([string]$m) { Write-Host ('WARNING: ' + $m) }
$script:StructTypesExpected = 0

$ProgDir = [string][char]0x7A0B + [string][char]0x5E8F      # program dir name
$KeepNo  = $GBK.GetString([byte[]](0xB2,0xBB,0xB1,0xA3,0xB3,0xD6))   # not retained
$KeepYes = $GBK.GetString([byte[]](0xB1,0xA3,0xB3,0xD6))             # retained
$CatIn   = 'IN'; $CatOut = 'OUT'; $CatInOut = 'INOUT'; $CatVar = 'VAR'
$TypeMap = @{ 1='BOOL'; 2='BYTE'; 4='INT'; 16='DINT'; 32='REAL'; 64='TIME'; 256='UINT'; 512='WORD'; 1024='LREAL' }
# record type-code markers (a record that carries one of these also carries the type NAME, which wins)
$F1Struct = 0x0040; $F1Array = 0x0080; $F1FbInst = 0x0100; $F1String = 0x0800

function Read-EscLen([byte[]]$b, [ref]$p) {
  $n = [int]$b[$p.Value]; $p.Value++
  if ($n -eq 0xFF) { $n = [int]$b[$p.Value] -bor ([int]$b[$p.Value+1] -shl 8); $p.Value += 2 }
  return $n
}
function Read-Str([byte[]]$b, [ref]$p, [System.Text.Encoding]$e) {
  $n = Read-EscLen $b $p
  if ($n -le 0) { return '' }
  $s = $e.GetString($b, $p.Value, $n); $p.Value += $n
  return $s
}
# pick GBK or UTF-8 by validating the POU-name token against the file name
function Resolve-Enc([byte[]]$b, [string]$base) {
  foreach ($e in @($GBK, (New-Object System.Text.UTF8Encoding($false, $true)))) {
    try {
      if ([int]$b[217] -gt 0 -and (218 + [int]$b[217]) -lt $b.Length) {
        if ($e.GetString($b, 218, [int]$b[217]) -ceq $base) { if ($e -eq $GBK) { return $GBK } else { return $UTF8LENIENT } }
      }
    } catch { }
  }
  return $GBK
}
function Find-CodeRegion([byte[]]$b) {
  # The code text is the LONGEST run of printable bytes (plus LF/CR/TAB). It is preceded by its length
  # field -- one byte, or 0xFF + a 2-byte little-endian length when it does not fit in a byte -- exactly
  # like the .gvt escaped length. Scanning for the longest run is robust for both shapes and for every
  # container generation seen so far (verified: FC03 has "60" = 96 bytes, MAIN has FF C9 02 = 713 bytes).
  # A run shorter than 16 bytes means the payload is compressed (6.x containers) -> treated as no code.
  $bestOff = -1; $bestLen = 0; $cur = 0
  for ($i = 0; $i -lt $b.Length; $i++) {
    $x = $b[$i]
    # 0xFF is NOT text in either GBK or UTF-8 -- counting it as printable made the run start at the
    # length marker itself, which is why five bodies came out exactly 2 characters too long.
    if (($x -ge 32 -and $x -ne 0xFF) -or $x -eq 9 -or $x -eq 10 -or $x -eq 13) { $cur++ } else { $cur = 0 }
    if ($cur -gt $bestLen) { $bestLen = $cur; $bestOff = $i - $cur + 1 }
  }
  if ($bestLen -lt 16) { return $null }
  # the winner must be mostly TEXT, not a binary region that happens to contain newlines
  $print = 0
  for ($k = 0; $k -lt $bestLen; $k++) {
    $x = $b[$bestOff + $k]
    if (($x -ge 32 -and $x -ne 0xFF) -or $x -eq 9) { $print++ }
  }
  if (($print / [double]$bestLen) -lt 0.5) { return $null }
  # Strip the length field that precedes the code. It is either
  #   [0xFF][2B LE length]  -- when the payload does not fit in one byte (e.g. MAIN.ST: FF C9 02 = 713)
  #   [1B length]           -- otherwise (e.g. FC03: 60 = 96) -- and those bytes are PRINTABLE, so the
  #                            run above swallowed them (that is why bodies came out 1-2 chars too long).
  $off = $bestOff; $len = $bestLen
  # Trust the length field itself, do not try to reconcile it with the run length: the earlier
  # "does the declared length match the run length" test was off by one on the CRLF containers and left
  # a byte behind. The payload is exactly L bytes.
  $off = $bestOff; $len = $bestLen
  if ($off -ge 1 -and $b[$off - 1] -eq 0xFF -and ($off + 1) -lt $b.Length) {
    $decl = [int]$b[$off] -bor ([int]$b[$off + 1] -shl 8)
    if ($decl -gt 0 -and ($off + 2 + $decl) -le $b.Length) { $off += 2; $len = $decl }
  } elseif ($len -ge 2 -and [int]$b[$off] -eq ($len - 1)) {
    $off += 1; $len -= 1
  }
  return [pscustomobject]@{ Off = $off; Len = $len }
}

# ---------------------------------------------------------------- default-value text rendering
# A complex variable (struct / DUT / FB instance) stores its default value as a TEXT group in the
# container: FB01's struct-typed variable (an axis struct) carries
#   "(stConfig:=(iType:=0<labels>, iJogMode:=0<labels>, ), astPos:=[20((iCmd:=1<labels>, ))], ...)"
# The variable table the IDE exports shows the same information RE-RENDERED:
#   "(ASTPOS:=[20((ICMD:=1<labels>))], ..., STCONFIG:=(IJOGMODE:=0<labels>, ITYPE:=0<labels>))"
# The rules (all verified character-for-character against the UI exports):
#   * member names are UPPERCASED
#   * members are sorted by that uppercased name, ORDINAL (this is why a name starting with "I_"
#     sorts AFTER one starting with "IS": '_' 0x5F > 'S' 0x53, while a culture-aware sort differs)
#   * a literal ASCII '(' ')' ',' inside a value text is DROPPED (only the structural ones stay),
#     e.g. "text(no,te)" -> "textnote" and "1.0, 0.0" -> "1.0 0.0"
#   * an empty trailing member (the ", " before the closing paren) disappears
# Control bytes appear where a character would break the serialisation: 0x03 = '(' 0x04 = ')'
# 0x06 = ':' 0x07 = the value/comment boundary (it is DROPPED when the text is rendered). The struct
# containers themselves store the real characters, so only texts taken from the FB-instance table
# need those decoded.
$DefaultInit = @{
  'BOOL' = 'OFF'; 'SINT' = '0'; 'USINT' = '0'; 'BYTE' = '0'; 'INT' = '0'; 'UINT' = '0'
  'WORD' = '0'; 'DINT' = '0'; 'UDINT' = '0'; 'DWORD' = '0'; 'LINT' = '0'; 'ULINT' = '0'
  'LWORD' = '0'; 'REAL' = '0.000000'; 'LREAL' = '0.000000'; 'TIME' = '0'; 'DATE' = '0'
  'DT' = '0'; 'TOD' = '0'
}
function ConvertFrom-Placeholder([string]$s) {
  # the containers write a character that would break the serialisation as a control byte
  # (0x03 '(' 0x04 ')' 0x06 ':' 0x08 '=' 0x10 ';'); the NAME and COMMENT columns are exported decoded,
  # while a default-value TEXT is exported with the control bytes intact -- so keep both forms.
  if ($s -eq '') { return '' }
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $s.ToCharArray()) {
    $c = [int]$ch
    if ($c -eq 3) { [void]$sb.Append('(') }
    elseif ($c -eq 4) { [void]$sb.Append(')') }
    elseif ($c -eq 6) { [void]$sb.Append(':') }
    elseif ($c -eq 8) { [void]$sb.Append('=') }
    elseif ($c -eq 16) { [void]$sb.Append(';') }
    else { [void]$sb.Append($ch) }
  }
  return $sb.ToString()
}
function ConvertTo-ValueText([string]$t) {
  # A leaf value keeps every character, but the three ASCII characters that would break the
  # serialisation become control bytes -- exactly the placeholder convention the containers use:
  #   '(' -> 0x03   ')' -> 0x04   ',' -> 0x05
# the blob holds a comment with ASCII parens and commas and the
  # exported cell holds the same text with <03> <05> substituted. (Earlier I read this as "the IDE drops
  # the parens" -- the control bytes are simply invisible in a terminal.)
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
function Remove-LiteralParen([string]$s) {
  # A '(' is STRUCTURAL only when it opens the whole text or directly follows ':=' or '[<digits>';
  # every other '(' is literal text. Inside a literal span the characters '(' ')' ',' are dropped
# the IDE turns every ASCII bracket and comma of a leaf value into a control byte, while a full-width
  # comma is full width and survives, and "1.0, 0.0" -> "1.0 0.0", where the ASCII commas do not).
  $n = $s.Length
  $lit = New-Object 'bool[]' $n
  $stack = New-Object System.Collections.ArrayList
  $lead = 0
  while ($lead -lt $n -and $s[$lead] -eq ' ') { $lead++ }
  for ($i = 0; $i -lt $n; $i++) {
    if ($s[$i] -eq '(') {
      $j = $i - 1
      while ($j -ge 0 -and $s[$j] -eq ' ') { $j-- }
      $struct = ($i -eq $lead)
      if (-not $struct -and $j -ge 1 -and $s[$j] -eq '=' -and $s[$j - 1] -eq ':') { $struct = $true }
      if (-not $struct -and $j -ge 0 -and $s[$j] -eq '(' -and $stack.Count -gt 0 -and $stack[$stack.Count - 1] -eq 'S') { $struct = $true }
      if (-not $struct -and $j -ge 0 -and [char]::IsDigit($s[$j])) {
        $k = $j
        while ($k -ge 0 -and [char]::IsDigit($s[$k])) { $k-- }
        if ($k -ge 0 -and $s[$k] -eq '[') { $struct = $true }
      }
      [void]$stack.Add($(if ($struct) { 'S' } else { 'L' }))
    } elseif ($s[$i] -eq ')') {
      if ($stack.Count -gt 0) {
        if ($stack[$stack.Count - 1] -eq 'L') { $lit[$i] = $true }
        $stack.RemoveAt($stack.Count - 1)
      } else { $lit[$i] = $true }
    }
    if ($stack.Count -gt 0 -and $stack[$stack.Count - 1] -eq 'L') { $lit[$i] = $true }
    if ($s[$i] -eq '(' -and $stack.Count -gt 0 -and $stack[$stack.Count - 1] -eq 'L') { $lit[$i] = $true }
  }
  $sb = New-Object System.Text.StringBuilder
  for ($i = 0; $i -lt $n; $i++) {
    $ch = $s[$i]
    if ($lit[$i]) {
      if ($ch -eq '(' -or $ch -eq ')' -or $ch -eq ',') { continue }
      [void]$sb.Append($ch)
    } else { [void]$sb.Append($ch) }
  }
  return $sb.ToString()
}
function Split-MemberText([string]$s) {
  # "NAME:=value, NAME:=value" -- an ASCII comma only starts a new member when it sits at nesting
  # depth 0 AND a NAME:= follows it (the DUT member comments contain plain commas, e.g. a default of
  # "1.0, 0.0, 0.0"). The parens are literal-free by now, so depth tracking is exact.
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
function Sort-MemberPairs($pairs) {
  for ($a = 1; $a -lt $pairs.Count; $a++) {
    $tmp = $pairs[$a]; $b = $a - 1
    while ($b -ge 0 -and ([string]::CompareOrdinal($pairs[$b].k, $tmp.k) -gt 0)) { $pairs[$b + 1] = $pairs[$b]; $b-- }
    $pairs[$b + 1] = $tmp
  }
  return $pairs
}
function Split-TrailingComment([string]$t, [ref]$head, [ref]$tail) {
  # a value that IS a group/array may carry a trailing "<0x07>comment" right AFTER its closing bracket
# measured on the axis DUT, where a group is followed by a 0x07 and a comment. A 0x07 deeper inside
  # the "iCmd:=<07>1" marker) must NOT split anything, so the split point is structural.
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
function Get-MemberTypes([string]$t) {
  # member name -> declared type, for the members of one level of a default-value text. Used to
  # substitute the type default where an FB instance's own text left a nested member empty
# measured on FB17, where an instance left a nested member empty and the table still shows its default.
  if ($t -eq '') { return $null }
  $map = @{}
  if ($script:LibIndex.ContainsKey($t)) { foreach ($m in $script:LibIndex[$t]) { $map[$m.name] = $m.type } ; return $map }
  if ($script:FbIndex.ContainsKey($t)) {
    foreach ($m in $script:FbIndex[$t]) {
      $ty = $m.tname
      if ($ty -eq '' -and $TypeMap.ContainsKey($m.code)) { $ty = $TypeMap[$m.code] }
      if ($m.name -ne '') { $map[$m.name] = $ty }
    }
    return $map
  }
  if ($script:StructIndex.ContainsKey($t)) { foreach ($m in $script:StructIndex[$t]) { $map[$m.name] = $m.type } ; return $map }
  return $null
}
function Get-TypeDefaultValue([string]$t) {
  if ($t -eq '') { return '' }
  $open = New-Object 'System.Collections.Generic.HashSet[string]'
  if ($script:LibIndex.ContainsKey($t)) { return '(' + (Get-LibDefaultText $t) + ')' }
  if ($script:FbIndex.ContainsKey($t)) { return '(' + (Get-FbDefaultText $t $script:FbIndex $script:StructIndex $open) + ')' }
  if ($script:StructIndex.ContainsKey($t)) { return '(' + (Get-StructDefaultText $t $script:StructIndex $open) + ')' }
  if ($DefaultInit.ContainsKey($t)) { return $DefaultInit[$t] }
  return ''
}
function Render-ValueText([string]$v, [bool]$Upper, $Types) {
  $t = $v.Trim()
  $tail = ''
  Split-TrailingComment $t ([ref]$t) ([ref]$tail)
  $head = ''
  if ($t.Length -ge 2 -and $t[0] -eq '(' -and $t[$t.Length - 1] -eq ')') {
    $head = '(' + (Render-MemberList $t.Substring(1, $t.Length - 2) $Upper $Types) + ')'
  } elseif ($t.Length -ge 3 -and $t[0] -eq '[') {
    $m = [regex]::Match($t, '^\[(?<n>\d+)\((?<b>[\s\S]*)\)\]$')
    if ($m.Success) {
# the array body is itself a group ("[20((NAME:=...))]") when the element is a struct
      $body = $m.Groups['b'].Value
      if ($body.StartsWith('(')) { $head = ('[' + $m.Groups['n'].Value + '(' + (Render-ValueText $body $Upper $null) + ')]') }
      else { $head = ('[' + $m.Groups['n'].Value + '(' + (Render-MemberList $body $Upper $Types) + ')]') }
    } else { $head = (ConvertTo-ValueText $t) }
  } else {
    # a trailing comma is the separator before an empty member (a group's ", )" tail) and is dropped
    while ($t.EndsWith(',')) { $t = $t.Substring(0, $t.Length - 1).TrimEnd() }
    $head = (ConvertTo-ValueText $t)
  }
  return ($head + $tail)
}
function Render-MemberList([string]$inner, [bool]$Upper, $Types) {
  $pairs = New-Object System.Collections.ArrayList
  foreach ($it in (Split-MemberText $inner)) {
    $v = $it.Trim()
    if ($v -eq '') { continue }
    $e = $v.IndexOf(':=')
    if ($e -lt 0) { continue }
    $nm = $v.Substring(0, $e).Trim()
    if ($Upper) { $nm = $nm.ToUpperInvariant() }
    $raw = $v.Substring($e + 2)
    $mt = ''
    if ($null -ne $Types) { $k2 = $v.Substring(0, $e).Trim(); if ($Types.ContainsKey($k2)) { $mt = $Types[$k2] } }
    $val = ''
    if ($raw.Trim() -eq '' -or $raw.Trim() -eq [string][char]7) {
      # an FB instance's own text can leave a nested member empty; the table then shows that member's
# TYPE default (FB17 leaves a nested FB member empty and the table fills it in)
      $val = Get-TypeDefaultValue $mt
    } else {
      $val = Render-ValueText $raw $Upper (Get-MemberTypes $mt)
    }
    [void]$pairs.Add([pscustomobject]@{ k = $nm.ToUpperInvariant(); s = ($nm + ':=' + $val) })
  }
  $null = Sort-MemberPairs $pairs
  return (($pairs | ForEach-Object { $_.s }) -join ', ')
}
function Render-DefaultText([string]$txt, [bool]$Upper, $Types) {
  if ($txt -eq '') { return '' }
  $clean = $txt.Trim()
  if ($clean.Length -ge 2 -and $clean[0] -eq '(' -and $clean[$clean.Length - 1] -eq ')') {
    return '(' + (Render-MemberList $clean.Substring(1, $clean.Length - 2) $Upper $Types) + ')'
  }
  $m = [regex]::Match($clean, '^\[(?<n>\d+)\((?<b>[\s\S]*)\)\]$')
  if ($m.Success) {
    $body = $m.Groups['b'].Value
    if ($body.StartsWith('(')) { return ('[' + $m.Groups['n'].Value + '(' + (Render-ValueText $body $Upper $null) + ')]') }
    return ('[' + $m.Groups['n'].Value + '(' + (Render-MemberList $body $Upper $Types) + ')]')
  }
  return (ConvertTo-ValueText $clean)
}
function ConvertTo-MemberTree([string]$inner) {
  # the same text, parsed into a tree: UPPERCASENAME -> @{kind;text} or @{kind='group'|'array';map}
# (PowerShell hashtables are case-insensitive, so a container member name in another case still matches)
  $map = @{}
  foreach ($it in (Split-MemberText $inner)) {
    $v = $it.Trim()
    if ($v -eq '') { continue }
    $e = $v.IndexOf(':=')
    if ($e -lt 0) { continue }
    $nm = $v.Substring(0, $e).Trim().ToUpperInvariant()
    $val = $v.Substring($e + 2).Trim()
    $vtail = ''
    Split-TrailingComment $val ([ref]$val) ([ref]$vtail)
    if ($val.Length -ge 2 -and $val[0] -eq '(' -and $val[$val.Length - 1] -eq ')') {
      $map[$nm] = @{ kind = 'group'; map = (ConvertTo-MemberTree $val.Substring(1, $val.Length - 2)) }
    } elseif ($val -match '^\[(?<n>\d+)\((?<b>[\s\S]*)\)\]$') {
      # the body of an array holds the element group, so strip its wrapper before parsing the members
      $body = $Matches['b']
      if ($body.Length -ge 2 -and $body[0] -eq '(' -and $body[$body.Length - 1] -eq ')') { $body = $body.Substring(1, $body.Length - 2) }
      $map[$nm] = @{ kind = 'array'; map = (ConvertTo-MemberTree $body) }
    } else {
      # 0x07 straight after ':=' marks a member whose default value was set explicitly: the IDE then
      # leaves the initial-value column of that member EMPTY. When 0x07 instead follows the value it
      # separates the value from its comment, and the value itself is what the column shows.
# Verified: one member stored as "NAME:=OFF<07>comment" shows OFF, one stored as "NAME:=<07>1<06>label" shows empty.
      $ex = $false; $vt = $val
      if ($vt.StartsWith([string][char]7)) { $ex = $true; $vt = $vt.Substring(1) }
      # "<value><0x07><comment>": the comment is what an expanded member row shows in its comment column
      $ncmt = ''
      $ci = $vt.IndexOf([char]7)
      if ($ci -ge 0) { $ncmt = (ConvertFrom-Placeholder $vt.Substring($ci + 1)).TrimEnd(' '); $vt = $vt.Substring(0, $ci) }
      $tok = (($vt -split '[\x06\x07,]')[0]).Trim()
      $map[$nm] = @{ kind = 'text'; text = (ConvertTo-ValueText $vt); explicit = $ex; val = $tok; cmt = $ncmt }
    }
  }
  return $map
}
function Get-DefaultTree([string]$txt) {
  if ($txt -eq '') { return $null }
  $clean = $txt.Trim()
  if ($clean.Length -ge 2 -and $clean[0] -eq '(' -and $clean[$clean.Length - 1] -eq ')') {
    return (ConvertTo-MemberTree $clean.Substring(1, $clean.Length - 2))
  }
  return $null
}

# ---------------------------------------------------------------- struct expansion for FB/FC variables
# A variable whose type is a struct is EXPANDED into one row per (nested) member, exactly like the global
# variable tables do: the declared row is followed by rows with an EMPTY sequence number and an empty
# category. Verified against the UI-exported FB/FC tables (e.g. FB01: 526 rows, of which the first two
# are the declared row itself, then one row per member with an empty sequence number and category.
# The member list comes from the already-verified struct reader, which is run once into a scratch dir.
function Get-StructIndex([string]$proj) {
  $reader = Join-Path $PSScriptRoot 'autoshop-read-structs-disk.ps1'
  $idx = @{}
  if (-not (Test-Path -LiteralPath $reader)) { Warn 'struct reader not found next to this script - struct expansion skipped'; return $idx }
  $tmp = Join-Path $env:TEMP ('pou-structs-' + [guid]::NewGuid().ToString('N'))
  [void](New-Item -ItemType Directory -Path $tmp -Force)
  try {
    $null = & powershell -NoProfile -ExecutionPolicy Bypass -File $reader -ProjectDir $proj -OutDir $tmp -Quiet 2>&1
    foreach ($f in (Get-ChildItem -LiteralPath $tmp -File -Filter *.csv | Where-Object { $_.Name -notlike '*.utf8.csv' })) {
      $rows = New-Object System.Collections.ArrayList
      foreach ($line in ([System.IO.File]::ReadAllLines($f.FullName, $GBK) | Select-Object -Skip 1)) {
        if ($line.Trim() -eq '') { continue }
        $c = $line.Split(',')
        if ($c.Count -lt 3) { continue }
        if ($c[0] -eq '') { continue }              # only DECLARED members (they carry the sequence number)
        if ($c[1] -eq '') { continue }
        $cmt = ''; if ($c.Count -ge 4) { $cmt = $c[3] }
        [void]$rows.Add([pscustomobject]@{ name = $c[1]; type = $c[2]; comment = $cmt })
      }
      $idx[$f.BaseName] = $rows
    }
  } catch { Warn ('struct index failed: ' + $_.Exception.Message) }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  $struCount = @(Get-ChildItem -LiteralPath $proj -Filter *.stru -File -ErrorAction SilentlyContinue).Count
  Write-Host ("struct types indexed: {0}  (project .stru files: {1})" -f $idx.Count, $struCount)
  if ($idx.Count -eq 0 -and $struCount -gt 0) {
    Warn ("struct index is EMPTY although this project has {0} .stru file(s): rows whose type is a struct would be SILENTLY MISSING from the CSVs. Fix the struct reader before trusting the output." -f $struCount) }
  return $idx
}
function Test-BasicTypeName([string]$t) {
  if ($t -match '^(BOOL|SINT|USINT|BYTE|INT|UINT|WORD|DINT|UDINT|DWORD|LINT|ULINT|LWORD|REAL|LREAL|TIME|DATE|DT|TOD)$') { return $true }
  if ($t -match '^STRING<\d+>$') { return $true }
  return $false
}
function Add-PouRow($Lines, [string]$Cat, [string]$Name, [string]$Type, [string]$Hidden, [string]$Init, [string]$Keep, [string]$Cmt, [int]$N, [bool]$Expanded) {
  [void]$Lines.Add([pscustomobject]@{ n = $(if ($N -gt 0) { $N } else { '' }); cat = $Cat; name = $Name; type = $Type
                                      hidden = $Hidden; init = $Init; keep = $Keep; cmt = $Cmt; exp = $Expanded })
}
function Test-BasicTypeNameOrArray([string]$t) {
  if (Test-BasicTypeName $t) { return $true }
  if ($t -match '^(BOOL|SINT|USINT|BYTE|INT|UINT|WORD|DINT|UDINT|DWORD|LINT|ULINT|LWORD|REAL|LREAL|TIME|DATE|DT|TOD|STRING<\d+>)\[\d+\]$') { return $true }
  return $false
}
# One expanded row per (nested) member. Two sources:
#   * a struct / DUT type -> the member list comes from the .stru table (already byte-verified)
#   * an FB instance type -> the member list is the FB's own variable table (declaration order, and the
#     member's own default value is what the row shows (an FB instance member keeps its own default)
# The initial-value column of an expanded row is EMPTY when the member is set in the variable's own
# default blob -> empty, and the type default otherwise (verified on FB01: a member that is set in the
# blob shows an empty initial value while one that is not set shows '0').
function Expand-PouRow($Lines, [string]$Path, [string]$Type, [hashtable]$Index, [hashtable]$FbIndex, $Open, $Tree, [bool]$IsFb) {
  if ($Type -eq '') { return }
  $m = [regex]::Match($Type, '^(?<b>.+)\[(?<n>\d+)\]$')
  if ($m.Success) {
    $elem = $m.Groups['b'].Value; $n = [int]$m.Groups['n'].Value
    $einit = ''
    if ($DefaultInit.ContainsKey($elem)) { $einit = $DefaultInit[$elem] }
    for ($k = 0; $k -lt $n; $k++) {
      $kp = "$Path[$k]"
      Add-PouRow $Lines '' $kp $elem '' $einit '' '' 0 $true
      Expand-PouRow $Lines $kp $elem $Index $FbIndex $Open $Tree $IsFb
    }
    return
  }
  if (Test-BasicTypeName $Type) { return }
  if ($Open.Contains($Type)) { return }
  [void]$Open.Add($Type)
  if ($script:LibIndex.ContainsKey($Type)) {
    # a type with no definition on disk: members (and their types + defaults + comments) come from the
    # library dictionary, while the variable's own blob decides the initial-value column and, when it has
    # an entry for the member, also the comment.
    foreach ($sub in $script:LibIndex[$Type]) {
      $sp = "$Path.$($sub.name)"
      $inBlob = $false; $ex = $false; $tok = ''; $subTree = $null; $nodeCmt = ''
      if ($null -ne $Tree -and $Tree.ContainsKey($sub.name)) {
        $inBlob = $true
        $node = $Tree[$sub.name]
        if ($node.ContainsKey('explicit')) { $ex = $node.explicit }
        if ($node.ContainsKey('val')) { $tok = $node.val }
        if ($node.ContainsKey('cmt')) { $nodeCmt = $node.cmt }
        $subTree = $node.map
      }
      $sinit = ''
      if ($inBlob) { if (-not $ex) { $sinit = $tok } }
      elseif ($sub.init -ne '') { $sinit = $sub.init }
      $scmt = $sub.cmt
      if ($inBlob -and $nodeCmt -ne '') { $scmt = $nodeCmt }
      if (-not $IsFb) { $scmt = '' }
      Add-PouRow $Lines '' $sp $sub.type '' $sinit '' $scmt 0 $true
      Expand-PouRow $Lines $sp $sub.type $Index $FbIndex $Open $subTree $IsFb
    }
    return
  }
  if ($FbIndex.ContainsKey($Type)) {
    foreach ($sub in $FbIndex[$Type]) {
      if ($sub.name -eq '') { continue }
      $sp = "$Path.$($sub.name)"
      $sty = $sub.tname
      if ($sty -eq '' -and $TypeMap.ContainsKey($sub.code)) { $sty = $TypeMap[$sub.code] }
      $fc = $sub.cmt; if (-not $IsFb) { $fc = '' }
      Add-PouRow $Lines '' $sp $sty '' $sub.init '' $fc 0 $true
      Expand-PouRow $Lines $sp $sty $Index $FbIndex $Open $null $IsFb
    }
    [void]$Open.Remove($Type)
    return
  }
  if (-not $Index.ContainsKey($Type)) { [void]$Open.Remove($Type); return }
  foreach ($sub in $Index[$Type]) {
    $sp = "$Path.$($sub.name)"
    # an FC export carries no comment on an expanded row (verified on FC01/FC02: the IDE leaves the
    # comment column empty there, while an FB export does print the member comment)
    $scmt = $sub.comment.TrimEnd(' ')
    if (-not $IsFb) { $scmt = '' }
    $inBlob = $false; $ex = $false; $tok = ''; $subTree = $null
    if ($null -ne $Tree -and $Tree.ContainsKey($sub.name)) {
      $inBlob = $true
      $node = $Tree[$sub.name]
      if ($node.ContainsKey('explicit')) { $ex = $node.explicit }
      if ($node.ContainsKey('val')) { $tok = $node.val }
      $subTree = $node.map
    }
    $sinit = ''
    if ($inBlob) { if (-not $ex) { $sinit = $tok } }
    elseif ($DefaultInit.ContainsKey($sub.type)) { $sinit = $DefaultInit[$sub.type] }
    Add-PouRow $Lines '' $sp $sub.type '' $sinit '' $scmt 0 $true
    Expand-PouRow $Lines $sp $sub.type $Index $FbIndex $Open $subTree $IsFb
  }
  [void]$Open.Remove($Type)
}

# ---------------------------------------------------------------- variable-table records
# FB record: [4B BE typeNameLen][typeName][4B LE code][esc name][esc comment][esc default][4B category]
#            [4B retain][4B FFFFFFFF][1B 0]
# FC record: the same minus the default text and the retain word.
# The leading 4-byte type-name length is what the first reader mistook for padding after the record
# counter: in a 5.02 container that word is 0 (so those FBs happened to parse) while every 6.x FB
# carries the name length there and fell apart after the first record. The type name is written for
# user types, for arrays (typeName already carries "[3]") and sometimes for basic types too.
function Read-VarRecords([byte[]]$b, [System.Text.Encoding]$enc, [string]$kind) {
  $p = [ref]217
  $null = Read-Str $b $p $enc          # POU name
  $p.Value += 2                        # NUL + a 1-byte flag
  $count = ([int]$b[$p.Value] -shl 16) -bor ([int]$b[$p.Value+1] -shl 8) -bor [int]$b[$p.Value+2]
  $p.Value += 3
  $out = New-Object System.Collections.ArrayList
  for ($i = 1; $i -le $count; $i++) {
    if (($p.Value + 16) -gt $b.Length) { return $null }
    $tl = ([int]$b[$p.Value] -shl 24) -bor ([int]$b[$p.Value+1] -shl 16) -bor ([int]$b[$p.Value+2] -shl 8) -bor [int]$b[$p.Value+3]
    $p.Value += 4
    if ($tl -lt 0 -or $tl -gt 255 -or ($p.Value + $tl) -gt $b.Length) { return $null }
    $tname = ''
    if ($tl -gt 0) { $tname = $enc.GetString($b, $p.Value, $tl); $p.Value += $tl }
    if (($p.Value + 8) -gt $b.Length) { return $null }
    $code = [BitConverter]::ToInt32($b, $p.Value); $p.Value += 4
    $nm = Read-Str $b $p $enc
    $cmt = Read-Str $b $p $enc
    $init = ''
    if ($kind -eq 'fb') { $init = Read-Str $b $p $enc }
    if (($p.Value + 9) -gt $b.Length) { return $null }
    $cat = [BitConverter]::ToInt32($b, $p.Value); $p.Value += 4
    $ret = 1
    if ($kind -eq 'fb') { $ret = [BitConverter]::ToInt32($b, $p.Value); $p.Value += 4 }
    $w = [BitConverter]::ToInt32($b, $p.Value); $p.Value += 4
    $z = [int]$b[$p.Value]; $p.Value++
    [void]$out.Add([pscustomobject]@{ name = (ConvertFrom-Placeholder $nm); nameRaw = $nm
                                      cmt = (ConvertFrom-Placeholder $cmt); cmtRaw = $cmt
                                      tname = $tname; code = $code; init = $init; cat = $cat; ret = $ret; w = $w; z = $z })
  }
  return ,$out
}
function Get-FbVarIndex([string]$proj) {
  # type name -> that FB's own member records (used to expand FB instance variables)
  $idx = @{}
  foreach ($f in (Get-ChildItem -LiteralPath $proj -File -Filter *.FB)) {
    $b = [System.IO.File]::ReadAllBytes($f.FullName)
    $enc = Resolve-Enc $b $f.BaseName
    $recs = Read-VarRecords $b $enc 'fb'
    if ($null -ne $recs -and $recs.Count -gt 0) { $idx[$f.BaseName] = $recs }
  }
  return $idx
}
# The default-value text of an FB instance whose own record carries no blob: the FB's members, sorted by
# their uppercased name, each shown as NAME:=<default><comment>. Verified on FB01's TON instance ->
# "(ET:=0, IN:=OFF, iRecordCount:=0<comment>, PT:=0, Q:=OFF)" -- mixed case: these names are NOT
# here, unlike a struct's).
function Get-LibTypeIndex([string]$scriptDir) {
  # The member list of a type that has no definition on disk (the axis DUTs, the TRIG library FBs).
  # Its types are not stored in the project at all, so they come from tools\lib\autoshop-lib-types.txt,
  # extracted once from a UI export of the FB-instance table (see tools\lib\extract-lib-types.ps1).
  $idx = @{}
  $f = Join-Path $scriptDir 'lib\autoshop-lib-types.txt'
  if (-not (Test-Path -LiteralPath $f)) {
    Warn 'library type dictionary missing (tools\lib\autoshop-lib-types.txt) - library members cannot be expanded'
    return $idx
  }
  foreach ($line in [System.IO.File]::ReadAllLines($f, $UTF8LENIENT)) {
    if ($line.StartsWith('#') -or $line.Trim() -eq '') { continue }
    $p = $line -split "`t"
    if ($p.Count -lt 3) { continue }
    if (-not $idx.ContainsKey($p[0])) { $idx[$p[0]] = New-Object System.Collections.ArrayList }
    $ini = ''; if ($p.Count -gt 3) { $ini = $p[3] }
    $cmt = ''; if ($p.Count -gt 4) { $cmt = $p[4] }
    [void]$idx[$p[0]].Add([pscustomobject]@{ name = $p[1]; type = $p[2]; init = $ini; cmt = $cmt })
  }
  return $idx
}
function Get-LibDefaultText([string]$t) {
  # the default-value text of a library FB, in the same form the IDE shows: members sorted by their
  # uppercased name, each as NAME:=<default><0x07><comment> (measured: "(CLK:=OFF, M:=ON, Q:=OFF)")
  if (-not $script:LibIndex.ContainsKey($t)) { return '' }
  $pairs = New-Object System.Collections.ArrayList
  foreach ($m in $script:LibIndex[$t]) {
    $val = $m.init
    if ($m.cmt -ne '') { $val = $val + [string][char]7 + $m.cmt }
    [void]$pairs.Add([pscustomobject]@{ k = $m.name.ToUpperInvariant(); s = ($m.name + ':=' + $val) })
  }
  $null = Sort-MemberPairs $pairs
  return (($pairs | ForEach-Object { $_.s }) -join ', ')
}
function Get-FbDefaultText([string]$t, [hashtable]$FbIndex, [hashtable]$Index, $Open) {
  if ($script:LibIndex.ContainsKey($t)) { return (Get-LibDefaultText $t) }
  if (-not $FbIndex.ContainsKey($t)) { return '' }
  if ($Open.Contains($t)) { return '' }
  [void]$Open.Add($t)
  $pairs = New-Object System.Collections.ArrayList
  foreach ($r in $FbIndex[$t]) {
    if ($r.name -eq '') { continue }
    $ty = $r.tname
    if ($ty -eq '' -and $TypeMap.ContainsKey($r.code)) { $ty = $TypeMap[$r.code] }
    $val = $r.init
    if (-not (Test-BasicTypeName $ty)) {
      if ($script:LibIndex.ContainsKey($ty)) { $val = '(' + (Get-LibDefaultText $ty) + ')' }
      elseif ($FbIndex.ContainsKey($ty)) { $val = '(' + (Get-FbDefaultText $ty $FbIndex $Index $Open) + ')' }
      elseif ($Index.ContainsKey($ty)) { $val = '(' + (Get-StructDefaultText $ty $Index (New-Object 'System.Collections.Generic.HashSet[string]')) + ')' }
      else { $val = '' }
    }
    # the member's comment is appended after a 0x07 byte and the comment keeps its control bytes
# measured: the value, a 0x07 byte and the comment appear in that order in the exported CSV
    if ($r.cmtRaw -ne '') { $val = $val + [string][char]7 + $r.cmtRaw }
    [void]$pairs.Add([pscustomobject]@{ k = $r.name.ToUpperInvariant(); s = ($r.name + ':=' + $val) })
  }
  [void]$Open.Remove($t)
  $null = Sort-MemberPairs $pairs
  return (($pairs | ForEach-Object { $_.s }) -join ', ')
}
function Get-StructDefaultText([string]$t, [hashtable]$Index, $Open) {
  # a struct used as a member value: its members with the type defaults (no blobs at this level)
  if (-not $Index.ContainsKey($t)) { return '' }
  if ($Open.Contains($t)) { return '' }
  [void]$Open.Add($t)
  $pairs = New-Object System.Collections.ArrayList
  foreach ($sub in $Index[$t]) {
    $val = ''
    if ($DefaultInit.ContainsKey($sub.type)) { $val = $DefaultInit[$sub.type] }
    elseif ($Index.ContainsKey($sub.type)) { $val = '(' + (Get-StructDefaultText $sub.type $Index $Open) + ')' }
    [void]$pairs.Add([pscustomobject]@{ k = $sub.name.ToUpperInvariant(); s = ($sub.name + ':=' + $val + $sub.comment) })
  }
  [void]$Open.Remove($t)
  $null = Sort-MemberPairs $pairs
  return (($pairs | ForEach-Object { $_.s }) -join ', ')
}

function Get-StructVersions([string]$proj) {
  # the version the struct's OWN container was written in decides how its member names appear in a
  # rendered default text: a 5.x struct (and a library DUT, which has no .stru at all) renders them
# UPPERCASED, while a 6.x struct keeps the declared case. In this project exactly one of the structs
# rendered here is 6.0 and it is also the only one whose render keeps its declared lower-case name.
  $v = @{}
  foreach ($f in (Get-ChildItem -LiteralPath $proj -File -Filter *.stru)) {
    $b = [System.IO.File]::ReadAllBytes($f.FullName)
    if ($b.Length -lt 26) { continue }
    $v[$f.BaseName] = ([System.Text.Encoding]::ASCII.GetString($b, 20, 4)).Trim()
  }
  return $v
}
$script:StructIndex = Get-StructIndex $ProjectDir
$script:FbIndex = Get-FbVarIndex $ProjectDir
$script:StructVer = Get-StructVersions $ProjectDir
$script:LibIndex = Get-LibTypeIndex $PSScriptRoot
if (-not $Quiet) { Write-Host ("library types indexed: {0}" -f $script:LibIndex.Count) }
$files = Get-ChildItem -LiteralPath $ProjectDir -File | Where-Object { $_.Extension -in '.ST', '.FB', '.FC' } | Sort-Object Name
if ($Only -ne '') { $want = @($Only -split ',' | ForEach-Object { $_.Trim() }); $files = $files | Where-Object { $want -contains $_.BaseName } }
if (-not (Test-Path -LiteralPath $OutDir)) { [void](New-Item -ItemType Directory -Path $OutDir -Force) }

foreach ($f in $files) {
  $b = [System.IO.File]::ReadAllBytes($f.FullName)
  $ext = $f.Extension.ToUpper()
  $kind = 'program'; if ($ext -eq '.FB') { $kind = 'fb' }; if ($ext -eq '.FC') { $kind = 'fc' }
  $enc = Resolve-Enc $b $f.BaseName
  $ver = $enc.GetString($b, 20, 4)
  $status = 'OK'
  $notes = @()

  # ---------------- variable table (FB / FC only)
  $varLines = New-Object System.Collections.ArrayList
  if ($kind -ne 'program') {
    $recs = Read-VarRecords $b $enc $kind
    if ($null -eq $recs) {
      $status = 'PARTIAL'; $notes += 'variable table did not parse with the known record shape'
    } else {
      $open = New-Object 'System.Collections.Generic.HashSet[string]'
      for ($i = 1; $i -le $recs.Count; $i++) {
        $r = $recs[$i - 1]
        $type = $r.tname
        if ($type -eq '' -and $TypeMap.ContainsKey($r.code)) { $type = $TypeMap[$r.code] }
        if ($type -eq '') { $type = "?0x$('{0:X}' -f $r.code)"; $notes += "unknown type code 0x$('{0:X}' -f $r.code) for '$($r.name)'" }
        $catTxt = $CatVar
        if ($r.cat -eq 1) { $catTxt = $CatIn } elseif ($r.cat -eq 2) { $catTxt = $CatOut } elseif ($r.cat -eq 3) { $catTxt = $CatInOut }
        elseif ($r.cat -ne 0) { $catTxt = "?$($r.cat)"; $notes += "unknown category code $($r.cat) for '$($r.name)'" }
        $keepTxt = $KeepNo; if ($r.ret -eq 2) { $keepTxt = $KeepYes }
        # hidden / shown initial value: identical for a basic type; for a complex one the shown column is
        # "..." while the hidden column carries the default value text (an FB instance whose record has
        # no blob falls back to its type's default text).
        $hidden = $r.init; $shown = $r.init
        if ($Dump -ne '' -and $r.name -like ('*' + $Dump + '*')) {
          $vis = -join ($r.init.ToCharArray() | ForEach-Object { $c = [int]$_ ; if ($c -lt 32) { '<' + $c.ToString('X2') + '>' } else { $_ } })
          Write-Host ("DUMP {0}.{1} code=0x{2:X} type='{3}' initLen={4}" -f $f.BaseName, $r.name, $r.code, $type, $r.init.Length)
          Write-Host ("DUMP   init: {0}" -f $vis)
          $up = $true
          if ($script:StructVer.ContainsKey($type) -and $script:StructVer[$type] -like '6.*') { $up = $false }
          $ren = Render-DefaultText $r.init $up (Get-MemberTypes $type)
          $rvis = -join ($ren.ToCharArray() | ForEach-Object { $c = [int]$_ ; if ($c -lt 32) { '<' + $c.ToString('X2') + '>' } else { $_ } })
          Write-Host ("DUMP   render(up={0}): {1}" -f $up, $rvis)
        }
        if (-not (Test-BasicTypeName $type)) {
          $shown = '...'
          if ($r.code -eq $F1FbInst) {
            # FB instance: rendered in the declared case (NOT uppercased, unlike a struct), and with a
            # nested member that the instance left empty filled from that member's type
            if ($r.init -eq '') {
              $openFb = New-Object 'System.Collections.Generic.HashSet[string]'
              $d = Get-FbDefaultText $type $script:FbIndex $script:StructIndex $openFb
              if ($d -ne '') { $hidden = '(' + $d + ')' } else { $hidden = ''; $notes += "FB type '$type' has no member table in this project" }
            } else {
              $hidden = Render-DefaultText $r.init $false (Get-MemberTypes $type)
            }
          } else {
            $up = $true
            if ($script:StructVer.ContainsKey($type) -and $script:StructVer[$type] -like '6.*') { $up = $false }
            $hidden = Render-DefaultText $r.init $up (Get-MemberTypes $type)
          }
        }
        Add-PouRow $varLines $catTxt $r.name $type $hidden $shown $keepTxt $r.cmt $i $false
        $null = $open.Clear()
        Expand-PouRow $varLines $r.name $type $script:StructIndex $script:FbIndex $open (Get-DefaultTree $r.init) ($kind -eq 'fb')
      }
    }
  }

  # ---------------- code body
  $body = $null
  $region = $null
  if ($ver -notmatch '^6\.') { $region = Find-CodeRegion $b }
  if ($null -ne $region) {
    $raw = $b[$region.Off..($region.Off + $region.Len - 1)]
    # stop at the first NUL (padding) and normalise the container's CRLF to the editor's LF
    $n = $raw.Length
    for ($i = 0; $i -lt $raw.Length; $i++) { if ($raw[$i] -eq 0) { $n = $i; break } }
    try { $txt = $enc.GetString($raw, 0, $n) } catch { $txt = $GBK.GetString($raw, 0, $n) }
    $txt = $txt -replace "`r`n", "`n"
    # trailing blank lines are KEPT on purpose: the editor's text really ends with them and the UI-read
    # mirror files carry them too (stripping them cost 24 characters on MAIN alone).
    if ($txt.Trim() -ne '') { $body = $txt }
  }
  if ($null -eq $body -and $ver -notmatch '^6\.') { $body = '' }   # old container without a code region = genuinely empty block
  if ($null -eq $body) {
    $status = if ($status -eq 'PARTIAL') { 'PARTIAL' } else { 'NO-CODE' }
    $notes += ("code section is not plain text (container $ver) - the body must be read through the UI")
  }

  # ---------------- write
  $base = $f.BaseName
  $sub = $ProgDir; if ($kind -eq 'fb') { $sub = 'FB' }; if ($kind -eq 'fc') { $sub = 'FC' }
  $dir = Join-Path $OutDir $sub
  if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
  $lang = 'ST'; $fence = 'st'
  if ($kind -eq 'fb') { $lang = 'FB'; $fence = 'fb' }
  if ($kind -eq 'fc') { $lang = 'FC'; $fence = 'fc' }
  if ($null -ne $body) {
    $fm = @('---', ('project: ' + (Split-Path -Leaf $ProjectDir)), ('kind: ' + $kind), ('block: ' + $base),
            ('language: ' + $lang), ('source: ' + $f.FullName), ('chars: ' + $body.Length),
            ('lines: ' + (($body -split "`n").Count)))
    # the UI-read mirror files name the sibling variable table, so a generated one must too
    if ($varLines.Count -gt 0) { $fm += ('vartable: ' + $sub + '\' + $base + '.csv') }
    $fm += @('status: EXTRACTED', '---', '')
    $md = (($fm -join "`n") + "`n" + '```' + $fence + "`n" + $body)
    if (-not $md.EndsWith("`n")) { $md += "`n" }
    $md += '```' + "`n"
    [System.IO.File]::WriteAllText((Join-Path $dir ($base + '.md')), $md, (New-Object System.Text.UTF8Encoding($false)))
  }
  if ($varLines.Count -gt 0) {
    # column captions come from the mirror's own export, so no Chinese literal is needed here
    $sb = New-Object System.Text.StringBuilder
    if ($kind -eq 'fb') {
      [void]$sb.Append($GBK.GetString([byte[]](0xD0,0xF2,0xBA,0xC5,0x2C,0xC0,0xE0,0xB1,0xF0,0x2C,0xC3,0xFB,0xB3,0xC6,0x2C,0xCA,0xFD,0xBE,0xDD,0xC0,0xE0,0xD0,0xCD,0x2C,0xD2,0xFE,0xB2,0xD8,0xB3,0xF5,0xCA,0xBC,0xD6,0xB5,0x2C,0xB3,0xF5,0xCA,0xBC,0xD6,0xB5,0x2C,0xB5,0xF4,0xB5,0xE7,0xB1,0xA3,0xB3,0xD6,0x2C,0xD7,0xA2,0xCA,0xCD,0x2C)) + "`n")
    } else {
      [void]$sb.Append($GBK.GetString([byte[]](0xD0,0xF2,0xBA,0xC5,0x2C,0xC0,0xE0,0xB1,0xF0,0x2C,0xC3,0xFB,0xB3,0xC6,0x2C,0xCA,0xFD,0xBE,0xDD,0xC0,0xE0,0xD0,0xCD,0x2C,0xD7,0xA2,0xCA,0xCD,0x2C)) + "`n")
    }
    foreach ($v in $varLines) {
      $q = @{}
      foreach ($k in @('cmt', 'hidden', 'init')) {
        $fld = [string]$v.$k
        if ($fld -match '[,"]') { $fld = '"' + ($fld -replace '"', '""') + '"' }
        $q[$k] = $fld
      }
      # declared rows end with LF, the expanded member rows with CRLF -- verified byte-for-byte
      # (FB01: 526 lines and 486 CRLF, i.e. exactly the expanded rows plus nothing else)
      if ($kind -eq 'fb') {
        $line = if ($v.exp) { ",,{0},{1},{2},{3},,{4}," -f $v.name, $v.type, $q.hidden, $q.init, $q.cmt }
                else { "{0},{1},{2},{3},{4},{5},{6},{7}," -f $v.n, $v.cat, $v.name, $v.type, $q.hidden, $q.init, $v.keep, $q.cmt }
      } else {
        $line = if ($v.exp) { ",,{0},{1},{2}," -f $v.name, $v.type, $q.cmt }
                else { "{0},{1},{2},{3},{4}," -f $v.n, $v.cat, $v.name, $v.type, $q.cmt }
      }
      $eol = if ($v.exp) { "`r`n" } else { "`n" }
      [void]$sb.Append($line + $eol)
    }
    [System.IO.File]::WriteAllBytes((Join-Path $dir ($base + '.csv')), $GBK.GetBytes($sb.ToString()))
  }
  if (-not $Quiet) {
    Write-Host ("{0,-8} {1,-26} ver={2,-5} vars={3,3} body={4,6}  {5} {6}" -f $kind, $base, $ver, $varLines.Count,
      $(if ($null -ne $body) { $body.Length } else { 0 }), $status, ($notes -join '; '))
  }
}
