# Run a list of AutoShop tool calls from one UTF-8 JSON step file, ONE tool per process.
#
# WHY one process per step: every tool script defines the same .NET helper types (W.U / MC.U ...), and a
# second Add-Type in the same process silently skips its own definition and then dies on a missing
# method. So each step is handed to mcp-invoke.ps1 exactly the way the MCP server would do it, with all
# arguments travelling in a UTF-8 JSON file (Chinese never touches a command line).
#
# PURE ASCII: every Chinese string is read from the step file.
param(
  [Parameter(Mandatory=$true)][string]$Steps,
  [int]$DelayMs = 400
)
$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$utf8 = New-Object System.Text.UTF8Encoding($false)
$spec = [System.IO.File]::ReadAllText($Steps, $utf8) | ConvertFrom-Json
$pack = [string]$spec.pack
$tools = Join-Path $pack 'tools'
# 2026-09-27 FIX: this used to be 'mcp\mcp-invoke.ps1', which does not exist in this checkout --
# every step died as "The argument '<path>' to the -File parameter does not exist" (exit -196608)
# while the batch still printed "STEPS DONE". The real home is mcp-autoshop\. Try both, and fail
# LOUDLY here (before running anything) rather than per step.
$invoke = Join-Path $pack 'mcp-autoshop\mcp-invoke.ps1'
if (-not (Test-Path -LiteralPath $invoke)) { $invoke = Join-Path $pack 'mcp\mcp-invoke.ps1' }
if (-not (Test-Path -LiteralPath $invoke)) { throw ('mcp-invoke.ps1 not found under ' + $pack + ' (tried mcp-autoshop\ and mcp\)') }
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

$n = 0; $fail = 0
foreach ($s in $spec.steps) {
  $n++
  $tool = [string]$s.tool
  $one = @{ script = $tool; params = $s.params }
  $tmp = Join-Path $env:TEMP ('as-step-' + $n + '.json')
  [System.IO.File]::WriteAllText($tmp, ($one | ConvertTo-Json -Depth 8 -Compress), $utf8)
  Write-Output ("===== step {0}/{1} : {2} =====" -f $n, @($spec.steps).Count, $tool)
  & $ps -STA -NoProfile -ExecutionPolicy Bypass -File $invoke -SpecFile $tmp -ScriptDir $tools 2>&1 |
    ForEach-Object { Write-Output $_ }
  if ($LASTEXITCODE -ne 0) { $fail++; Write-Output ("*** step {0} exit={1}" -f $n, $LASTEXITCODE) }

  # *** 2026-09-25 COMPLIANCE GATE -- added because I broke two iron rules by hand on 2026-09-25:
  #   1. IRON-RULES II.5 "save after every finished item": is a POINT-IN-TIME requirement, not a final
  #      state. Writing tools now save by themselves (write_block gained it; import/create always had
  #      it) and this gate re-checks, so a batch can never pile up unsaved edits again (the failure
  #      left 'MAIN *' dirty).
  #   2. IRON-RULES II.7 "more than 5 windows => close them ALL": checked after EVERY step, never at the
  #      end of the batch -- deferring it is exactly how 6-8 views piled up and the pre-flight said
  #      FAIL. autoshop-msg-close-all.ps1 -Max 5 saves each view before closing and is a no-op at <=5.
  $gateSave = & $ps -STA -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tools 'autoshop-msg-press-save.ps1') -All 2>&1
  foreach ($s in @($gateSave | Where-Object { $_ -match '->|RESULT:' })) { Write-Output ('  [GATE save ] ' + $s.Trim()) }
  $gateClose = & $ps -STA -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tools 'autoshop-msg-close-all.ps1') -Max 5 2>&1
  foreach ($c in @($gateClose | Where-Object { $_ -match 'open windows:|views left|closing' })) { Write-Output ('  [GATE close] ' + $c.Trim()) }
  Start-Sleep -Milliseconds $DelayMs
}
Write-Output ("STEPS DONE: {0} step(s), failures={1}" -f $n, $fail)
