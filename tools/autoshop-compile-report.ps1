# autoshop-compile-report.ps1 -- read compile results FROM FILES, no screenshot needed.
#
# Verified 2026-11-26 (Autoshop_test3 experiment):
#   * STTemp\<block>.rst  = per-block compile error report, PLAIN TEXT UTF-8,
#     one error per line: LINE,COL,MESSAGE.
#     e.g. the ERROR word). Written when the compile FAILS for that block.
#   * failed compile: Temp\*.o files DELETED (stprog.o gone), old il_log.log NOT refreshed.
#   * successful compile: Temp\stprog.o / il_log.log refreshed (seen from a real user compile).
#   * the compile command itself could NOT be triggered by posted WM_COMMAND (ids 32992/32993/
#     37096 all no-op) -- until the trigger is solved, run this AFTER pressing compile, or
#     use -Wait to watch for the artifact flush.
#
# Output: machine-readable block + human lines. Exit 0 = no errors, 4 = errors found,
#         3 = nothing fresh / compile did not write anything.
# PURE ASCII. Severity words matched by codepoints (ERROR / WARNING in Chinese).
param(
  [Parameter(Mandatory = $true)][string]$ProjectDir,
  [switch]$Wait,                    # poll until something changes or timeout
  [int]$TimeoutSec = 90,
  [double]$FreshMaxAgeSec = 600     # how fresh must a changed artifact be to count
)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$errW = [string]([char]0x9519 + [string][char]0x8BEF)    # error
$warnW = [string]([char]0x8B66 + [string][char]0x544A)   # warning

function Get-State {
  $sttemp = Join-Path $ProjectDir 'STTemp'
  $tempd  = Join-Path $ProjectDir 'Temp'
  $o = [pscustomobject]@{
    rst     = @(Get-ChildItem -LiteralPath $sttemp -Filter *.rst -File -ErrorAction SilentlyContinue | ForEach-Object { [pscustomobject]@{ Name = $_.BaseName; Ticks = $_.LastWriteTime.Ticks; Size = $_.Length; Path = $_.FullName } })
    stprog  = (Get-Item -LiteralPath (Join-Path $tempd 'stprog.o') -ErrorAction SilentlyContinue)
    illog   = (Get-Item -LiteralPath (Join-Path $ProjectDir 'il_log.log') -ErrorAction SilentlyContinue)
  }
  return $o
}
function Sig($s) {
  $a = ($s.rst | ForEach-Object { $_.Name + ':' + $_.Ticks + ':' + $_.Size }) -join ','
  $b = if ($s.stprog) { 'stprog:' + $s.stprog.LastWriteTime.Ticks + ':' + $s.stprog.Length } else { 'stprog:none' }
  $c = if ($s.illog) { 'il:' + $s.illog.LastWriteTime.Ticks } else { 'il:none' }
  return ($a + '|' + $b + '|' + $c)
}

$before = Get-State
if ($Wait) {
  $sig0 = Sig $before
  $end = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $end) {
    Start-Sleep -Milliseconds 1000
    $nowS = Get-State
    if ((Sig $nowS) -ne $sig0) { $before = Get-State; break }
  }
}
$st = Get-State

# freshness gate: an artifact counts only if touched within the last FreshMaxAgeSec
$now = Get-Date
$errs = @(); $warns = @(); $blocksClean = @()
foreach ($r in $st.rst) {
  $age = ($now - (Get-Item -LiteralPath $r.Path).LastWriteTime).TotalSeconds
  if ($age -gt $FreshMaxAgeSec) { Write-Output ("STALE {0}.rst (age {1:N0}s)" -f $r.Name, $age); continue }
  $lines = [System.IO.File]::ReadAllLines($r.Path, [System.Text.Encoding]::UTF8)
  # success marker: the whole file is just "Success!" (verified 2026-11-26)
  if ($lines.Count -ge 1 -and $lines[0].Trim() -match '^(?i)success') { Write-Output ("CLEAN {0}.rst : Success!" -f $r.Name); continue }
  foreach ($ln in $lines) {
    if ($ln.Trim() -eq '') { continue }
    # "<line>,<col>,<message>" -- message itself may contain commas; keep it whole
    $m = [regex]::Match($ln, '^(\d+),(\d+),(.*)$')
    if (-not $m.Success) { continue }
    $msg = $m.Groups[3].Value
    if ($msg.Contains($errW)) { $errs += ('{0}:{1},{2}: {3}' -f $r.Name, $m.Groups[1].Value, $m.Groups[2].Value, $msg) }
    elseif ($msg.Contains($warnW)) { $warns += ('{0}:{1},{2}: {3}' -f $r.Name, $m.Groups[1].Value, $m.Groups[2].Value, $msg) }
  }
}
$staleRst = @($st.rst | Where-Object { (($now - (Get-Item -LiteralPath $_.Path).LastWriteTime).TotalSeconds) -le $FreshMaxAgeSec } | ForEach-Object { $_.Name })

Write-Output ("project      : {0}" -f (Split-Path $ProjectDir -Leaf))
$sp = $st.stprog
$il = $st.illog
Write-Output ("stprog.o     : " + $(if ($sp) { ('{0} B  {1}' -f $sp.Length, $sp.LastWriteTime.ToString('MM-dd HH:mm:ss')) } else { 'MISSING (compile failed or never ran)' }))
Write-Output ("il_log.log   : " + $(if ($il) { $il.LastWriteTime.ToString('MM-dd HH:mm:ss') } else { 'MISSING' }))
Write-Output ("fresh .rst   : " + $(if (@($staleRst).Count) { ($staleRst -join ',') } else { 'none' }))
if (@($warns).Count) { Write-Output 'warnings:'; $warns | ForEach-Object { Write-Output ('  ' + $_) } }
if (@($errs).Count) {
  Write-Output 'ERRORS:'
  $errs | ForEach-Object { Write-Output ('  ' + $_) }
  Write-Output 'VERDICT: COMPILE-ERRORS'
  exit 4
}
if (-not $sp -or ($sp.LastWriteTime -lt $now.AddSeconds(-$FreshMaxAgeSec))) {
  Write-Output 'VERDICT: NO-FRESH-ARTIFACT (the compile did not run yet or nothing changed)'
  exit 3
}
Write-Output 'VERDICT: CLEAN (stprog.o fresh, no fresh .rst errors)'
exit 0
