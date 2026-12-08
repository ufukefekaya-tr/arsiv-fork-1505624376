# create-nodes.ps1 -- batch-create AutoShop nodes (the only step that needs the app open).
#
# Verified 2026-12-02 on a disposable copy: 6 nodes (struct/enum/gvl/fb/sbr/fc) in ~40 s.
#   struct|enum|gvl|fb|subprogram -> Autoshop_MCP_v3.00\tools\autoshop-msg-create-node.ps1
#   fc                            -> autoshopctl.exe newfc   (needs the FC group selected first,
#                                   otherwise the .FC file is created BUT not registered = orphan)
#
# Known quirks (measured, do not "fix" them):
#   * subprogram auto-prefixes "SBR_":  -Name Call  ->  node SBR_Call
#   * gvl works by RENAMING the default GVL table: usable once per project; if no default table
#     exists the call cannot create a second table (create it in the UI instead)
#   * every create renumbers tree ids, so the tool always re-resolves by NAME (never id)
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File create-nodes.ps1 -ProjectDir <dir> -SpecJson <file-or-inline>
# Spec JSON: [{"kind":"struct","name":"st_Motor"},{"kind":"fc","name":"FC_Min"},{"kind":"subprogram","name":"Call"}]
# Exit: 0 all created | 2 spec error | 5 one or more failed (names printed)
param(
  [Parameter(Mandatory=$true)][string]$ProjectDir,
  [Parameter(Mandatory=$true)][string]$SpecJson
)
$ErrorActionPreference = 'Stop'
$TOOLS = $PSScriptRoot
$ROOT = Split-Path -Parent $TOOLS
$CTL = Join-Path $ROOT 'bin\autoshopctl.exe'
$SEL = Join-Path $TOOLS 'SelectNode.ps1'
$FCGROUP = -join ([char]0x51FD,[char]0x6570,[char]0x0028,[char]0x0046,[char]0x0043,[char]0x0029)

if (Test-Path -LiteralPath $SpecJson) { $spec = Get-Content -LiteralPath $SpecJson -Raw | ConvertFrom-Json }
else { $spec = $SpecJson | ConvertFrom-Json }
if (-not $spec) { Write-Output 'ABORT: empty spec'; exit 2 }
if (-not (Get-Process AutoShop -ErrorAction SilentlyContinue)) { Write-Output 'ABORT: AutoShop is not running'; exit 2 }

$failed = @()
foreach ($n in $spec) {
  $kind = $n.kind; $name = $n.name
  $lang = if ($null -ne $n.lang) { [int]$n.lang } else { 1 }
  Write-Output ("--- {0} / {1}" -f $kind, $name)
  if ($kind -eq 'fc') {
    # select the FC group first, otherwise newfc leaves an unregistered .FC file
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $TOOLS 'autoshop-msg-open-node.ps1') -Node $FCGROUP -SelectOnly *> $null
    Start-Sleep -Milliseconds 600
    $o = & $CTL newfc $name st 2>&1
    $o | Select-Object -Last 1 | ForEach-Object { "    $_" }
  } else {
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $TOOLS 'autoshop-msg-create-node.ps1') -Kind $kind -Name $name -LangIndex $lang 2>&1
    $line = ($o | Where-Object { $_ -match 'RESULT|ABORT|ERROR' } | Select-Object -First 1)
    "    $line"
  }
  # verify the container file landed
  $ext = @{ struct='.stru'; enum='.enum'; gvl='.gvt'; fb='.FB'; fc='.FC'; subprogram='.ST'; program='.ST' }[$kind]
  $want = if ($kind -eq 'subprogram' -and $name -notmatch '^SBR_') { "SBR_$name" } else { $name }
  $file = Join-Path $ProjectDir ($want + $ext)
  if (Test-Path -LiteralPath $file) { "    file OK: $(Split-Path -Leaf $file)" }
  else { "    FILE MISSING: $(Split-Path -Leaf $file)"; $failed += $name }
  Start-Sleep -Milliseconds 1200
}
if ($failed.Count -gt 0) { Write-Output ("FAILED: " + ($failed -join ', ')); exit 5 }
Write-Output 'ALL NODES CREATED (save the project to persist the registry: msg-press-save.ps1 -All)'
exit 0
