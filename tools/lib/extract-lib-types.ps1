# Extract, ONCE, the member list of every type that has NO definition on disk: the library DUTs
# (_sMCAXIS_INFO / _sMCAXIS_CONFIG) and the library FBs (TRIG.R_TRIG / TRIG.F_TRIG).
#
# Why this exists: the FB/FC variable tables and the FB-instance table both EXPAND such a variable into
# one row per member, and those rows carry the member's data type. Those types are not stored anywhere in
# the project -- the .fbi container keeps rendered default texts but not a single type name -- so they are
# taken from a UI export of the FB-instance table (the table in which the pins of every FB instance are
# visible) and kept in autoshop-lib-types.txt, which the mirror pipeline then reads. Everything else in
# that pipeline stays disk-only.
#
# Output format (UTF-8, no BOM, tab separated):
#   <type> <TAB> <member> <TAB> <member type> <TAB> <default value> <TAB> <comment>
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File extract-lib-types.ps1 `
#       -Snapshot <FB-instance-table.csv> -ProjectDir <project> -Out autoshop-lib-types.txt
# Pure ASCII on purpose: a BOM-less .ps1 with Chinese literals is read as ANSI and breaks the parser.
param(
  [Parameter(Mandatory=$true)][string]$Snapshot,
  [Parameter(Mandatory=$true)][string]$ProjectDir,
  [Parameter(Mandatory=$true)][string]$Out
)
$ErrorActionPreference = 'Stop'
$GBK = [System.Text.Encoding]::GetEncoding(936)

function Split-CsvLine([string]$line) {
  $out = New-Object System.Collections.ArrayList
  $cur = ''; $inq = $false
  foreach ($ch in $line.ToCharArray()) {
    if ($ch -eq '"') { $inq = -not $inq; continue }
    if ($ch -eq ',' -and -not $inq) { [void]$out.Add($cur); $cur = ''; continue }
    $cur += $ch
  }
  [void]$out.Add($cur)
  return ,$out
}

# ---- 1. read the snapshot in file order: a declared row is followed by its expanded member rows
$rows = New-Object System.Collections.ArrayList
foreach ($line in ([System.IO.File]::ReadAllLines($Snapshot, $GBK) | Select-Object -Skip 1)) {
  if ($line.Trim() -eq '') { continue }
  $c = Split-CsvLine $line
  if ($c.Count -lt 3) { continue }
  $f4 = ''; if ($c.Count -gt 3) { $f4 = $c[3] }
  $f5 = ''; if ($c.Count -gt 4) { $f5 = $c[4] }
  $cm = ''; if ($c.Count -gt 5) { $cm = $c[5] }
  [void]$rows.Add([pscustomobject]@{ path = $c[1]; type = $c[2]; f4 = $f4; f5 = $f5; cmt = $cm })
}

# ---- 2. which types have no definition in the project?
$known = @{}
foreach ($f in (Get-ChildItem -LiteralPath $ProjectDir -File -Filter *.stru)) { $known[$f.BaseName] = $true }
foreach ($f in (Get-ChildItem -LiteralPath $ProjectDir -File -Filter *.FB)) { $known[$f.BaseName] = $true }

# ---- 3. every row of a library type -> its direct members (the following rows, in order).
# A declared row AND an expanded member row can own members: a nested member row such as
# "<instance>.IO_sys轴.sConfig" (type _sMCAXIS_CONFIG) is itself an expanded row of the axis DUT.
$dict = @{}
$order = New-Object System.Collections.ArrayList
$conflicts = 0
for ($i = 0; $i -lt $rows.Count; $i++) {
  $r = $rows[$i]
  if ($known.ContainsKey($r.type)) { continue }
  if ($r.type -match '^\?') { continue }
  if ($r.type -match '\[') { continue }
  $members = New-Object System.Collections.ArrayList
  for ($j = $i + 1; $j -lt $rows.Count; $j++) {
    $k = $rows[$j]
    if (-not $k.path.StartsWith($r.path + '.')) { break }
    $rest = $k.path.Substring($r.path.Length + 1)
    if ($rest.Contains('.')) { continue }                    # a deeper member belongs to a nested type
    if ($rest -match '\[\d+\]$') { continue }                # an array ELEMENT row, not a member
    [void]$members.Add(("{0}`t{1}`t{2}`t{3}" -f $rest, $k.type, $k.f5, $k.cmt))
  }
  if ($members.Count -eq 0) { continue }
  $sig = ($members -join '|')
  if (-not $dict.ContainsKey($r.type)) {
    $dict[$r.type] = $sig
    [void]$order.Add($r.type)
  } elseif ($dict[$r.type] -ne $sig) {
    $conflicts++
    if ($conflicts -le 5) { Write-Host ("CONFLICT {0} from {1}" -f $r.type, $r.path) }
  }
}

# ---- 4. write it out
$lines = New-Object System.Collections.ArrayList
[void]$lines.Add('# AutoShop library types that have no definition on disk:')
[void]$lines.Add('#   <type> <TAB> <member> <TAB> <member type> <TAB> <default value> <TAB> <comment>')
[void]$lines.Add('# extracted once from a UI export of the FB-instance table (see extract-lib-types.ps1)')
foreach ($t in $order) {
  foreach ($m in ($dict[$t] -split '\|')) {
    $p = $m -split "`t"
    $def = ''; if ($p.Count -gt 2) { $def = $p[2] }
    $cm = ''; if ($p.Count -gt 3) { $cm = $p[3] }
    [void]$lines.Add(("{0}`t{1}`t{2}`t{3}`t{4}" -f $t, $p[0], $p[1], $def, $cm))
  }
}
[System.IO.File]::WriteAllLines($Out, [string[]]$lines, (New-Object System.Text.UTF8Encoding($false)))
Write-Host ("library types written: {0} -> {1}" -f $order.Count, $Out)
foreach ($t in $order) { Write-Host ("  {0,-18} {1} members" -f $t, (($dict[$t] -split '\|').Count)) }
if ($conflicts -gt 0) { Write-Host ("WARNING: {0} conflicting member signatures (first kept)" -f $conflicts) }
