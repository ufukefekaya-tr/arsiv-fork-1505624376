# autoshop-safe-close.ps1 -- IRON RULE G3 mechanized: SAVE FIRST, then close the window.
# Chain: dialogs clean -> msg-press-save -All -> hcp baseline -> CloseMainWindow ->
#        wait process exit -> recheck dialogs + .hcp size.
# Pure ASCII (PS 5.1 reads BOM-less files as ANSI). Exit: 0 closed/clean | 2 args |
# 3 dialogs or save failure | 4 process still running after WaitSec.
param(
  [Parameter(Mandatory = $true)][string]$ProjectHcp,
  [int]$WaitSec = 25
)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false, $false) } catch { }

if (-not (Test-Path -LiteralPath $ProjectHcp)) { Write-Output ('ABORT: no such file: ' + $ProjectHcp); exit 2 }
$full = (Resolve-Path -LiteralPath $ProjectHcp).Path
$ROOT = Split-Path -Parent $PSScriptRoot
$ctl = Join-Path $ROOT 'bin\autoshopctl.exe'
$save = Join-Path $PSScriptRoot 'autoshop-msg-press-save.ps1'

$procs = @(Get-Process AutoShop -ErrorAction SilentlyContinue)
if ($procs.Count -eq 0) { Write-Output 'ALREADY CLOSED: no AutoShop process'; exit 0 }
if ($procs.Count -gt 1) { Write-Output ('ABORT: ' + $procs.Count + ' AutoShop instances - resolve first'); exit 2 }

Write-Output '--- 1) dialogs before save ---'
$dl = & $ctl dialogs
if (($dl | Out-String).Trim() -ne '') {
  Write-Output 'ABORT: dialogs present - message injection is swallowed while modals are up (G6).'
  $dl | ForEach-Object { Write-Output ('   ' + $_) }
  Write-Output 'Clear them with click_btn.ps1 first, then retry.'
  exit 3
}
Write-Output '  (none)'

Write-Output '--- 2) press-save -All (IRON RULE G3: save BEFORE close) ---'
if (-not (Test-Path -LiteralPath $save)) { Write-Output ('ABORT: save driver missing: ' + $save); exit 2 }
$sv = & powershell -NoProfile -ExecutionPolicy Bypass -File $save -All 2>&1
$sv | ForEach-Object { Write-Output ('  save| ' + $_) }
if ($LASTEXITCODE -ne 0) { Write-Output ('ABORT: press-save failed exit=' + $LASTEXITCODE + ' - do NOT close'); exit 3 }
$dl2 = & $ctl dialogs
if (($dl2 | Out-String).Trim() -ne '') {
  Write-Output 'ABORT: a dialog appeared during save - handle it before closing:'
  $dl2 | ForEach-Object { Write-Output ('   ' + $_) }
  exit 3
}

Write-Output '--- 3) close window ---'
$before = (Get-Item -LiteralPath $full).Length
$null = $procs[0].CloseMainWindow()
$gone = $false
for ($i = 0; $i -lt $WaitSec; $i++) {
  Start-Sleep -Seconds 1
  if (-not (Get-Process AutoShop -ErrorAction SilentlyContinue)) { $gone = $true; break }
}
if (-not $gone) {
  Write-Output ('ABORT: still running after ' + $WaitSec + 's - a modal prompt may be up; dialogs:')
  & $ctl dialogs | ForEach-Object { Write-Output ('   ' + $_) }
  exit 4
}
Write-Output '  process exited'
Start-Sleep -Seconds 2
$after = (Get-Item -LiteralPath $full).Length
Write-Output ('CLOSED CLEAN: hcp ' + $before + ' -> ' + $after + ' B')
if ($after -ne $before) {
  Write-Output 'NOTE: .hcp changed at close (normally just the flush timestamp) - re-open and verify if unexpected'
}
exit 0
