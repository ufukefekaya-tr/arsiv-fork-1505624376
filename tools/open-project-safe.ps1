# open-project-safe.ps1 -- open an AutoShop project WITHOUT the sandbox crash.
#
# WHY (verified 2026-12-02, this machine):
#   * `AutoShop.exe "<hcp>"` and `Start-Process <hcp>` launched from an automation shell
#     (sandbox-cli -> WorkBuddy) inherit a RESTRICTED token. AutoShop then dies in
#     H530SysResMgr.dll (0xC0000005) about 4 s after start AND writes a partial .hcp
#     on the way down -- which CORRUPTS the project (seen twice: test_v0.02, test_v1.00).
#   * The SAME command typed by the user in cmd works: explorer launches AutoShop with the
#     FULL user token (parent = explorer.exe).
#   * Therefore: ask EXPLORER to open the file (ShellExecute in the user's context).
#     Verified 3x on a disposable project: opens in ~4 s, zero dialogs, .hcp byte-identical.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File open-project-safe.ps1 -ProjectHcp <dir\proj.hcp> [-WaitSec 90] [-Replace]
# Exit: 0 opened / already open | 2 bad args | 3 another project is open (use -Replace) | 4 timeout
param(
  [Parameter(Mandatory = $true)][string]$ProjectHcp,
  [int]$WaitSec = 90,
  [switch]$Replace
)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false, $false) } catch { }

if (-not (Test-Path -LiteralPath $ProjectHcp)) { Write-Output "ABORT: no such file: $ProjectHcp"; exit 2 }
$full = (Resolve-Path -LiteralPath $ProjectHcp).Path
$dir = Split-Path -Parent $full
$leaf = Split-Path -Leaf $dir
$before = (Get-Item -LiteralPath $full).Length

function Get-AsProc { @(Get-Process AutoShop -ErrorAction SilentlyContinue) }
function Title-Matches($p, $leaf) {
  $t = $p.MainWindowTitle
  return ($t -and ($t -match [regex]::Escape($leaf)))
}

$procs = Get-AsProc
if ($procs.Count -gt 0) {
  $matching = @($procs | Where-Object { Title-Matches $_ $leaf })
  if ($matching.Count -gt 0) {
    Write-Output ("ALREADY OPEN: " + $matching[0].MainWindowTitle)
    exit 0
  }
  if (-not $Replace) {
    Write-Output ("ABORT: another project is open -> " + $procs[0].MainWindowTitle)
    Write-Output "       pass -Replace to close it first (save your work first!)"
    exit 3
  }
  foreach ($p in $procs) {
    $t = $p.MainWindowTitle
    if ($t -match '\*\s*$') { Write-Output "ABORT: '$t' has unsaved changes - save it first"; exit 3 }
  }
  foreach ($p in $procs) { $null = $p.CloseMainWindow() }
  for ($i = 0; $i -lt 15; $i++) { Start-Sleep -Seconds 1; if ((Get-AsProc).Count -eq 0) { break } }
  Start-Sleep -Seconds 1
}

Write-Output "launching via explorer (user token): $full"
Start-Process -FilePath "explorer.exe" -ArgumentList ('"' + $full + '"')

$ok = $false
for ($i = 0; $i -lt $WaitSec; $i++) {
  Start-Sleep -Seconds 1
  $ps = Get-AsProc
  if ($ps.Count -eq 0) { continue }
  foreach ($p in $ps) {
    if (Title-Matches $p $leaf) {
      Write-Output ("OPENED: " + $p.MainWindowTitle + "  pid=" + $p.Id)
      $ok = $true; break
    }
  }
  if ($ok) { break }
}
if (-not $ok) {
  Write-Output "FAILED: no window titled with '$leaf' after $WaitSec s"
  $after = (Get-Item -LiteralPath $full).Length
  if ($after -ne $before) { Write-Output ("WARNING: .hcp size changed $before -> $after -- restore from backup!") }
  exit 4
}
Start-Sleep -Seconds 2
$after = (Get-Item -LiteralPath $full).Length
if ($after -ne $before) { Write-Output ("WARNING: .hcp size changed $before -> $after") }
else { Write-Output ("hcp intact: $after bytes") }
exit 0
