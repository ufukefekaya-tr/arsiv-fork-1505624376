# autoshop-struct-watch.ps1 -- DISK-ONLY sentinel for the struct mirror.
#
# WHY THIS EXISTS (fused with the UI export, 2026-09-23):
#   * The authoritative struct table is what AutoShop's own editor EXPORTS (grid right-click -> Export(X)).
#     Only that CSV has the exact member types / comments / array notation, and only it can be imported
#     back into the project. It costs ~7 s per struct because it drives the UI.
#   * The .stru container ALSO carries the declared members as length-prefixed GBK strings, so a pure
#     disk parse costs ~0.2 s for the WHOLE project. But it is NOT a substitute:
#       - nested type references come back as the short prefix (st) instead of the real type (St_<x>)
#       - array members come back misaligned (REAL[10] vs arVal|REAL[10])
#       - some comments are glued into the member name
#       - a .stru written by a NEWER AutoShop has a different container header and parses to 0 rows
#     (measured on the user's desktop project: 240 members found, but only 5 of 28 structs
#      matched the exported CSV field-for-field, and 2 structs parsed to nothing at all)
#   * So the two are FUSED like this: the disk parse is only a SENTINEL that says WHAT needs a real
#     export; the UI export stays the only thing that ever lands in the mirror.
#
# WHAT DECIDES "needs a re-export":
#   1. the mirror CSV for that struct is missing                  -> MIRROR-CSV-MISSING
#   2. the SHA256 of the .stru differs from the recorded baseline  -> STRU-CHANGED  (+ member diff)
#   3. no baseline recorded yet for that struct                    -> NO-BASELINE-YET
#   A member-name diff is only REPORTED (as what changed); on its own it never triggers an export when
#   the file hash is unchanged, because the parser's own glitches would otherwise flag 23 of 28 structs.
#
# PURE ASCII ON PURPOSE (Chinese literals in a BOM-less .ps1 are read as ANSI -> mojibake).
param(
  [Parameter(Mandatory=$true)][string]$ProjectDir,
  [Parameter(Mandatory=$true)][string]$MirrorDir,
  [switch]$Update,        # record the current .stru hashes as the new baseline (do this AFTER an export)
  [switch]$ListAll,       # list every struct, not just the ones needing work
  [int]$ShowDiff = 6      # how many added/removed member names to print per struct
)
$ErrorActionPreference = 'Stop'
$GBK = [System.Text.Encoding]::GetEncoding(936)
$DIR_STRUCTS = [string][char]0x7ED3 + [string][char]0x6784 + [string][char]0x4F53   # the struct directory name
$stateFile = Join-Path $MirrorDir '_struct-watch-state.json'

function Parse-StructMembers([string]$path) {
  # .stru = "AutoShop" binary container; member records are length-prefixed GBK strings.
  $bytes = [System.IO.File]::ReadAllBytes($path)
  $text = $GBK.GetString($bytes)
  $tokens = ($text -split '[\x00-\x08\x0B\x0C\x0E-\x1F]+') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
  $name = $null
  $rows = New-Object System.Collections.ArrayList
  $pendingType = $null
  foreach ($tok in $tokens) {
    if ($null -eq $name) { if ($tok -match '^(.+)@$') { $name = $Matches[1] }; continue }
    if ($tok -match '^(STRING<\d+>|STRING|BOOL|BYTE|INT|DINT|UINT|UDINT|WORD|DWORD|REAL|LREAL|TIME|DATE|DT)$') { $pendingType = $tok; continue }
    if ($tok -match '@$') { continue }
    if ($tok -match '^(udi|udu|dw|di|ui|st|dt|lr|b|i|r|w|s|t|l|e|x)([^\x00-\x7F].*|[A-Z].*)$') {
      $prefix = $Matches[1]; $rest = $Matches[2]
      $member = $rest
      if ($rest -match '^(\S+)\s+(.*)$') { $member = $Matches[1] }
      $pendingType = $null
      [void]$rows.Add("$prefix$member")
    }
  }
  # NOTE: return the array WITHOUT a leading comma. "return ,$arr" plus a caller-side @(...) wraps it
  # twice, so a 4-member struct reported as "1 member" (measured 2026-09-23). The bare array lets the
  # pipeline unroll it, which is what every caller here expects.
  return $rows.ToArray()
}

function Split-Csv([string]$line) {
  $out = New-Object System.Collections.ArrayList
  $sb = New-Object System.Text.StringBuilder
  $q = $false
  foreach ($ch in $line.ToCharArray()) {
    if ($ch -eq '"') { $q = -not $q; continue }
    if ($ch -eq ',' -and -not $q) { [void]$out.Add($sb.ToString().Trim()); [void]$sb.Clear(); continue }
    [void]$sb.Append($ch)
  }
  [void]$out.Add($sb.ToString().Trim())
  return ,$out.ToArray()
}

function Get-MirrorDeclaredNames([string]$csvPath) {
  # the exported table lists declared members on rows that carry a sequence number in column 1
  $names = New-Object System.Collections.ArrayList
  $lines = @()
  try { $lines = [System.IO.File]::ReadAllLines($csvPath, $GBK) } catch { return @() }
  for ($i = 1; $i -lt $lines.Count; $i++) {
    if ($lines[$i].Trim() -eq '') { continue }
    $c = Split-Csv $lines[$i]
    if ($c.Count -lt 2) { continue }
    if ($c[0] -eq '') { continue }
    if ($c[1] -ne '') { [void]$names.Add($c[1]) }
  }
  return $names.ToArray()
}

$baseline = @{}
if (Test-Path -LiteralPath $stateFile) {
  try {
    $j = [System.IO.File]::ReadAllText($stateFile, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
    foreach ($p in $j.hashes.PSObject.Properties) { $baseline[$p.Name] = [string]$p.Value }
  } catch { Write-Output ('state file unreadable: ' + $_.Exception.Message) }
}

$sha = [System.Security.Cryptography.SHA256]::Create()
$need = New-Object System.Collections.ArrayList
$same = 0
$hashes = @{}
$structDir = Join-Path $MirrorDir $DIR_STRUCTS
$files = @(Get-ChildItem -LiteralPath $ProjectDir -File -Filter '*.stru' | Sort-Object Name)

foreach ($f in $files) {
  $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
  $hash = ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '')
  $hashes[$f.BaseName] = $hash
  $csv = Join-Path $structDir ($f.BaseName + '.csv')

  $why = New-Object System.Collections.ArrayList
  $csvThere = Test-Path -LiteralPath $csv
  if (-not $csvThere) { [void]$why.Add('MIRROR-CSV-MISSING') }
  $prev = ''
  if ($baseline.ContainsKey($f.BaseName)) { $prev = $baseline[$f.BaseName] }
  $changed = ($prev -eq '') -or ($prev -ne $hash)
  if ($changed) { [void]$why.Add($(if ($prev -eq '') { 'NO-BASELINE-YET' } else { 'STRU-CHANGED' })) }

  $diskNames = @(Parse-StructMembers $f.FullName)
  $note = ''
  if ($diskNames.Count -eq 0) {
    $note = 'disk parse read 0 members (newer .stru header?) - the export is the only source here'
    if ($csvThere -and $changed) { [void]$why.Add('DISK-PARSE-FAILED') }
  } elseif ($csvThere) {
    $mirNames = @(Get-MirrorDeclaredNames $csv)
    $added = @($diskNames | Where-Object { $mirNames -notcontains $_ })
    $removed = @($mirNames | Where-Object { $diskNames -notcontains $_ })
    if ($added.Count -gt 0 -or $removed.Count -gt 0) {
      $d = ('members: +{0} / -{1}' -f $added.Count, $removed.Count)
      if ($changed) {
        [void]$why.Add($d)
        $note = 'added: ' + (($added | Select-Object -First $ShowDiff) -join ', ')
        if ($removed.Count -gt 0) { $note += '   removed: ' + (($removed | Select-Object -First $ShowDiff) -join ', ') }
      } else {
        $note = ('parser-only difference ({0}) - .stru hash unchanged, so the mirror is current' -f $d)
      }
    } else {
      $note = ('members match ({0})' -f $diskNames.Count)
    }
  } elseif ($diskNames.Count -gt 0) {
    $note = ('disk parse found {0} member(s) - available if the export cannot run' -f $diskNames.Count)
  }

  if ($why.Count -eq 0) {
    $same++
    if ($ListAll) { Write-Output ('  SAME  {0,-16} {1}' -f $f.BaseName, $note) }
  } else {
    [void]$need.Add($f.BaseName)
    Write-Output ('  NEED  {0,-16} {1}   {2}' -f $f.BaseName, ($why -join ' | '), $note)
  }
}

Write-Output ''
Write-Output ('structs: {0}   mirror csv present/current: {1}   need a UI re-export: {2}' -f $files.Count, $same, $need.Count)
if ($need.Count -gt 0) { Write-Output ('NEED_LIST ' + ($need -join ',')) } else { Write-Output 'NEED_LIST' }

if ($Update) {
  $payload = @{ at = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); project = $ProjectDir; hashes = $hashes } |
    ConvertTo-Json -Depth 4 -Compress
  [System.IO.File]::WriteAllText($stateFile, $payload, (New-Object System.Text.UTF8Encoding($false)))
  Write-Output ('baseline updated: {0} hash(es) -> {1}' -f $hashes.Count, (Split-Path -Leaf $stateFile))
}
