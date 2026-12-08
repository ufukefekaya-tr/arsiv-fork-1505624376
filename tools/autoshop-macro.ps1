# autoshop-macro.ps1 -- tiny macro runtime for AutoShop tool chains (inspired by the
# CLI-Anything / MacroCLI pattern: parameter validation -> preconditions -> steps with
# gates -> postconditions -> structured telemetry; never guess-click dialogs on failure).
#
# A macro is a JSON file under <pack>\macros\<name>.json:
#   { "name": "...", "description": "...",
#     "gates": true|false,                          # save+close gates after every step (default true)
#     "params": [ {"name":"block","required":true,"default":null} ],
#     "pre":    [ {"check":"file_exists","path":"{{text_file}}"}, ... ],
#     "steps":  [ {"script":"autoshop-msg-open-node.ps1","args":{"Node":"{{block}}"},"when":"compile"} ],
#     "post":   [ {"check":"no_dialogs"} ],
#     "onfail": [ {"script":"autoshop-dialog-answer.ps1","args":{"Action":"list"}} ] }
#
#   {{param}} substitution inside every string. "when" = skip the item unless that param is truthy.
#
# Checks: file_exists{path} dir_exists{path} dir_empty_or_absent{path} autoshop_running
#         autoshop_closed project_open{expect} node_exists{name} no_dialogs
#         views_lt{max} title_clean
#
# Exit: 0 PASS | 1 a step/postcheck failed (ABORT lines explain) | 2 bad usage/macro file
# PURE ASCII. Arguments to the inner scripts travel as UTF-8 JSON spec files (mcp-invoke.ps1).
[CmdletBinding()]
param(
  [string]$Macro = '',
  [string]$ParamsFile = '',
  [string]$MacroDir = '',
  [switch]$List
)
$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$ScriptDir = $PSScriptRoot
if ($MacroDir -eq '') { $MacroDir = Join-Path (Split-Path $ScriptDir -Parent) 'macros' }
$utf8 = New-Object System.Text.UTF8Encoding($false, $false)

if ($List) {
  if (-not (Test-Path -LiteralPath $MacroDir)) { Write-Output "no macros dir: $MacroDir"; exit 0 }
  foreach ($f in @(Get-ChildItem -LiteralPath $MacroDir -Filter *.json -File)) {
    $m = [System.IO.File]::ReadAllText($f.FullName, $utf8) | ConvertFrom-Json
    Write-Output ("{0,-24} {1}" -f [string]$m.name, [string]$m.description)
  }
  exit 0
}
if ($Macro -eq '') { Write-Output 'usage: -Macro <name> [-ParamsFile <json>] | -List'; exit 2 }
$mfile = Join-Path $MacroDir ($Macro + '.json')
if (-not (Test-Path -LiteralPath $mfile)) { Write-Output "ABORT: no macro '$Macro' in $MacroDir"; exit 2 }
$mac = [System.IO.File]::ReadAllText($mfile, $utf8) | ConvertFrom-Json

# ---------------- params
$P = @{}
foreach ($d in @($mac.params)) {
  if ($null -eq $d) { continue }
  $P[[string]$d.name] = $d.default
}
if ($ParamsFile -ne '' -and (Test-Path -LiteralPath $ParamsFile)) {
  $given = [System.IO.File]::ReadAllText($ParamsFile, $utf8) | ConvertFrom-Json
  foreach ($k in $given.PSObject.Properties) { $P[[string]$k.Name] = $k.Value }
}
foreach ($d in @($mac.params)) {
  if ($null -eq $d) { continue }
  $nm = [string]$d.name
  if ($d.required -eq $true -and (-not $P.ContainsKey($nm) -or [string]::IsNullOrWhiteSpace([string]$P[$nm]))) {
    Write-Output "ABORT: required param missing: $nm"; exit 2
  }
}
function Tpl([string]$s) {
  if ($null -eq $s) { return '' }
  $out = $s
  foreach ($k in $P.Keys) { $out = $out.Replace('{{' + $k + '}}', [string]$P[$k]) }
  return $out
}
function Truthy([string]$k) {
  if (-not $P.ContainsKey($k)) { return $false }
  $v = $P[$k]
  if ($v -is [bool]) { return $v }
  $s = ([string]$v).Trim().ToLower()
  return ($s -ne '' -and $s -ne 'false' -and $s -ne '0')
}

# ---------------- infra
$PACK = Split-Path $ScriptDir -Parent
$invoke = Join-Path $PACK 'mcp\mcp-invoke.ps1'
if (-not (Test-Path -LiteralPath $invoke)) { $invoke = Join-Path $PACK 'mcp-autoshop\mcp-invoke.ps1' }
if (-not (Test-Path -LiteralPath $invoke)) { Write-Output "ABORT: mcp-invoke.ps1 not found under $PACK"; exit 2 }
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$script:n = 0
function RunScript([string]$name, $arght) {
  $script:n++
  $one = @{ script = $name; params = $arght }
  $tmp = Join-Path $env:TEMP ('as-macro-' + $PID + '-' + $script:n + '.json')
  [System.IO.File]::WriteAllText($tmp, ($one | ConvertTo-Json -Depth 8 -Compress), $utf8)
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $outl = & $ps -STA -NoProfile -ExecutionPolicy Bypass -File $invoke -SpecFile $tmp -ScriptDir $ScriptDir 2>&1 | ForEach-Object { [string]$_ }
  $code = $LASTEXITCODE
  $sw.Stop()
  Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
  return @{ code = $code; out = $outl; ms = $sw.ElapsedMilliseconds }
}
function WinStatus() {
  $r = RunScript 'autoshop-window-status.ps1' @{}
  $line = ''
  foreach ($l in $r.out) { if ($l -match '^\d+\|') { $line = $l.Trim(); break } }
  return $line
}

# ---------------- checks
function DoCheck($c) {
  $ck = [string]$c.check
  switch ($ck) {
    'file_exists'  { if (Test-Path -LiteralPath (Tpl ([string]$c.path))) { return $true } ; return ('missing file: ' + (Tpl ([string]$c.path))) }
    'dir_exists'   { if (Test-Path -LiteralPath (Tpl ([string]$c.path))) { return $true } ; return ('missing dir: ' + (Tpl ([string]$c.path))) }
    'dir_empty_or_absent' {
      $d = Tpl ([string]$c.path)
      if (-not (Test-Path -LiteralPath $d)) { return $true }
      $left = @(Get-ChildItem -LiteralPath $d -ErrorAction SilentlyContinue)
      if ($left.Count -eq 0) { return $true }
      return ('dir not empty (' + $left.Count + ' items): ' + $d)
    }
    'autoshop_running' { if (@(Get-Process AutoShop -ErrorAction SilentlyContinue).Count -gt 0) { return $true } ; return 'AutoShop is not running' }
    'autoshop_closed'  { if (@(Get-Process AutoShop -ErrorAction SilentlyContinue).Count -eq 0) { return $true } ; return 'AutoShop is still running - close the project first' }
    'project_open' {
      $line = WinStatus
      if ($line -eq '') { return 'AutoShop is not running (no window status)' }
      $proj = ($line -split '\|')[1]
      $exp = (Tpl ([string]$c.expect)) -replace '/', '\'
      $proj = $proj -replace '/', '\'
      if ($proj -like ('*' + $exp + '*')) { return $true }
      return ('open project is "' + $proj + '", expected *' + $exp + '*')
    }
    'no_dialogs' {
      $r = RunScript 'autoshop-dialog-answer.ps1' @{ Action = 'list' }
      foreach ($l in $r.out) {
        if ($l -match 'dialogs:\s*(\d+)') {
          if ([int]$Matches[1] -eq 0) { return $true }
          return ($Matches[1] + ' modal dialog(s) up')
        }
      }
      return 'could not read dialog count'
    }
    'views_lt' {
      $r = RunScript 'autoshop-list-views.ps1' @{}
      foreach ($l in $r.out) {
        if ($l -match 'open views.*?:\s*(\d+)') {
          if ([int]$Matches[1] -lt [int](Tpl ([string]$c.max))) { return $true }
          return ($Matches[1] + ' views open (limit ' + (Tpl ([string]$c.max)) + ')')
        }
      }
      return 'could not count views'
    }
    'node_exists' {
      $r = RunScript 'autoshop-node-menu.ps1' @{ ListNodes = $true }
      $nm = Tpl ([string]$c.name)
      foreach ($l in $r.out) { if ($l -match ('^\s*id=\d+\s+' + [regex]::Escape($nm) + '\s*$')) { return $true } }
      return ('node not in tree: ' + $nm)
    }
    'title_clean' {
      $q = @(Get-Process AutoShop -ErrorAction SilentlyContinue)
      if ($q.Count -eq 0) { return 'AutoShop not running' }
      if ($q[0].MainWindowTitle -notmatch '\*') { return $true }
      return 'title shows a dirty marker (*) - the save did not stick'
    }
    default { return ('unknown check: ' + $ck) }
  }
}
function RunChecks([object]$arr, [string]$tag) {
  $i = 0
  foreach ($c in @($arr)) {
    if ($null -eq $c) { continue }
    $i++
    if ($c.PSObject.Properties['when'] -and -not (Truthy ([string]$c.when))) { Write-Host ("  [{0} {1}] skipped (when=false)" -f $tag, $i); continue }
    $res = DoCheck $c
    if ($res -eq $true) { Write-Host ("  [{0} {1}] ok: {2}" -f $tag, $i, [string]$c.check) }
    else { Write-Host ("  [{0} {1}] FAIL: {2} -> {3}" -f $tag, $i, [string]$c.check, [string]$res); return $false }
  }
  return $true
}

# ---------------- main
Write-Output ("### MACRO {0}: {1}" -f $Macro, [string]$mac.description)
$gates = $true
if ($mac.PSObject.Properties['gates'] -and $mac.gates -eq $false) { $gates = $false }

Write-Output 'preconditions:'
if (-not (RunChecks @($mac.pre) 'pre')) { Write-Output 'RESULT: ABORT (precondition)'; exit 1 }

$stepTot = @($mac.steps).Count; $si = 0; $sfail = 0; $durs = @()
foreach ($s in @($mac.steps)) {
  $si++
  if ($s.PSObject.Properties['when'] -and -not (Truthy ([string]$s.when))) { Write-Output ("===== step {0}/{1} : {2} -- skipped (when=false) =====" -f $si, $stepTot, [string]$s.script); continue }
  $arght = @{}
  if ($null -ne $s.args) {
    foreach ($ap in $s.args.PSObject.Properties) {
      $v = $ap.Value
      if ($v -is [bool]) { $arght[[string]$ap.Name] = [bool]$v }        # JSON true/false -> real bool (switch params!)
      else { $arght[[string]$ap.Name] = (Tpl ([string]$v)) }
    }
  }
  Write-Output ("===== step {0}/{1} : {2} =====" -f $si, $stepTot, [string]$s.script)
  $r = RunScript ([string]$s.script) $arght
  $durs += ('{0} {1}ms/exit{2}' -f [string]$s.script, $r.ms, $r.code)
  foreach ($l in $r.out) { Write-Output ('  ' + $l) }
  if ($r.code -ne 0) {
    $sfail++
    Write-Output ("*** step {0} FAILED exit={1} -- running onfail, aborting rest" -f $si, $r.code)
    foreach ($of in @($mac.onfail)) {
      if ($null -eq $of) { continue }
      $oarg = @{}
      if ($null -ne $of.args) {
        foreach ($ap in $of.args.PSObject.Properties) {
          $v2 = $ap.Value
          if ($v2 -is [bool]) { $oarg[[string]$ap.Name] = [bool]$v2 } else { $oarg[[string]$ap.Name] = (Tpl ([string]$v2)) }
        }
      }
      $ro = RunScript ([string]$of.script) $oarg
      foreach ($l in $ro.out) { Write-Output ('  [onfail] ' + $l) }
    }
    break
  }
  if ($gates) {
    $g1 = RunScript 'autoshop-msg-press-save.ps1' @{ All = $true }
    foreach ($l in @($g1.out | Where-Object { $_ -match 'RESULT:' })) { Write-Output ('  [GATE save ] ' + $l.Trim()) }
    $g2 = RunScript 'autoshop-msg-close-all.ps1' @{ Max = 5 }
    foreach ($l in @($g2.out | Where-Object { $_ -match 'open windows:' })) { Write-Output ('  [GATE close] ' + $l.Trim()) }
  }
}

$ok = ($sfail -eq 0)
if ($ok) {
  Write-Output 'postconditions:'
  if (-not (RunChecks @($mac.post) 'post')) { $ok = $false }
}

Write-Output ('telemetry: ' + ($durs -join '; '))
if ($ok) { Write-Output ("RESULT: MACRO {0} PASS ({1}/{2} steps)" -f $Macro, $si, $stepTot); exit 0 }
Write-Output ("RESULT: MACRO {0} FAIL (steps run {1}/{2}, failures {3})" -f $Macro, $si, $stepTot, $sfail)
exit 1
