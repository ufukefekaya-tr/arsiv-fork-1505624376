# autoshop-read-output.ps1 -- read AutoShop's OUTPUT PANE (compile/download messages) WITHOUT screenshots.
#
# HOW IT WORKS (verified 2026-11-26 on AutoShop V4.11.0.5, 32-bit target):
#   The output pane is a comctl32 ListBox whose items are OWNER-DATA: LB_GETTEXT returns not the text
#   but a 4-byte POINTER into the AutoShop process. The reader:
#     1) MUST run under 32-bit PowerShell (SysWOW64) so SendMessage pointers are same-bitness --
#        the script re-launches itself under SysWOW64 automatically when started 64-bit;
#     2) finds the visible ListBox under the main frame (EnumChildWindows, class ListBox);
#     3) for each item: SendMessageW(LB_GETTEXT=0x0189, i, localBuffer) -> read uint32 pointer ->
#        ReadProcessMemory -> decode UTF-16 (GBK fallback);
#     4) prints every line + a verdict parsed from the pane itself ("错误" lines, "统计 - (N)错误").
#
# This covers the case STTemp\*.rst does NOT: errors that fail before block codegen (pre-processor /
# address-assignment stage) appear ONLY in this pane -- never in .rst and never in il_log.log.
#
# Usage:
#   powershell -File autoshop-read-output.ps1 [-Wait] [-TimeoutSec 90] [-Raw]
# Exit: 0 clean | 4 pane has 错误 lines | 3 no pane / wait timeout
param(
  [switch]$Wait,          # poll until a compile run starts (开始编译) and then finishes (完成编译), then read
  [int]$TimeoutSec = 90,
  [switch]$Raw
)
$ErrorActionPreference = 'Stop'
# --- re-arm under 32-bit PowerShell (SendMessage pointer marshaling must be same-bitness as target)
if ([Environment]::Is64BitProcess) {
  # decode the child's UTF-8 console output correctly: the PARENT must set its own output codepage
  try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false, $false) } catch { }
  try { [Console]::InputEncoding  = [Console]::OutputEncoding } catch { }
  $ps32 = Join-Path $env:SystemRoot 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
  if (-not (Test-Path -LiteralPath $ps32)) { Write-Output 'ABORT: SysWOW64 powershell missing'; exit 3 }
  $argList = @('-STA', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
  if ($Wait) { $argList += '-Wait' }
  if ($Raw) { $argList += '-Raw' }
  $argList += @('-TimeoutSec', $TimeoutSec)
  $out = & $ps32 $argList 2>&1
  $out | ForEach-Object { Write-Output ([string]$_) }
  exit $LASTEXITCODE
}
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$errW  = [string]([char]0x9519 + [string][char]0x8BEF)   # 错误
$warnW = [string]([char]0x8B66 + [string][char]0x544A)   # 警告
$startW = [string]([char]0x5F00 + [string][char]0x59CB + [string][char]0x7F16 + [string][char]0x8BD1)  # 开始编译
$doneW  = [string]([char]0x5B8C + [string][char]0x6210 + [string][char]0x7F16 + [string][char]0x8BD1)  # 完成编译

Add-Type -Namespace RO -Name U -MemberDefinition @'
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="RealGetWindowClassW")] public static extern uint RGWC(IntPtr h, System.Text.StringBuilder s, uint n);
public delegate bool EnumProc(IntPtr h, IntPtr l);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc cb, IntPtr l);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(uint a, bool i, uint pid);
[DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
[DllImport("kernel32.dll")] public static extern bool ReadProcessMemory(IntPtr p, IntPtr basep, byte[] buf, int size, out IntPtr written);
'@
function Get-Pane() {
  $proc = @(Get-Process AutoShop -ErrorAction SilentlyContinue)
  if ($proc.Count -eq 0) { return $null }
  $script:found = @()
  $cb = [RO.U+EnumProc]{ param($h,$l)
    if ([RO.U]::IsWindowVisible($h)) {
      $s = New-Object Text.StringBuilder 128
      [void][RO.U]::RGWC($h, $s, 128)
      if ($s.ToString() -eq 'ListBox') { $script:found += $h }
    }
    return $true }
  [void][RO.U]::EnumChildWindows($proc[0].MainWindowHandle, $cb, [IntPtr]::Zero)
  # pick the listbox with the most lines (output pane); others are combo dropdowns (usually 0 visible)
  $best = $null; $bestN = -1
  foreach ($h in $script:found) {
    $n = [int][RO.U]::SendMessageW($h, 0x018B, [IntPtr]::Zero, [IntPtr]::Zero)
    if ($n -gt $bestN) { $bestN = $n; $best = $h }
  }
  return @{ proc = $proc[0]; lb = $best; count = $bestN }
}
function Read-Lines($pane) {
  $hP = [RO.U]::OpenProcess(0x0038, $false, [uint32]$pane.proc.Id)
  $scratch = [System.Runtime.InteropServices.Marshal]::AllocHGlobal(16)
  $GBK = [System.Text.Encoding]::GetEncoding(936)
  $lines = @()
  for ($i = 0; $i -lt $pane.count; $i++) {
    for ($k = 0; $k -lt 16; $k++) { [System.Runtime.InteropServices.Marshal]::WriteByte($scratch, $k, 0) }
    [void][RO.U]::SendMessageW($pane.lb, 0x0189, [IntPtr]$i, $scratch)
    $bytes = New-Object byte[] 4
    [System.Runtime.InteropServices.Marshal]::Copy($scratch, $bytes, 0, 4)
    $val = [BitConverter]::ToUInt32($bytes, 0)
    $txt = $null
    if ($val -gt 0x00010000 -and $val -lt 0x7FFF0000) {
      $buf = New-Object byte[] 1024
      $w = [IntPtr]::Zero
      if ([RO.U]::ReadProcessMemory($hP, [IntPtr]$val, $buf, 1024, [ref]$w) -and [int]$w -gt 0) {
        $raw = $buf[0..([int]$w - 1)]
        $u = [System.Text.Encoding]::Unicode.GetString($raw)
        $z = $u.IndexOf([char]0); if ($z -ge 0) { $u = $u.Substring(0, $z) }
        $ctrl = @($u.ToCharArray() | Where-Object { ([int]$_) -lt 32 -and ([int]$_) -ne 9 }).Count
        if ($u.Length -ge 1 -and $ctrl -le 1) { $txt = $u }
        else {
          $g = $GBK.GetString($raw)
          $z = $g.IndexOf([char]0); if ($z -ge 0) { $g = $g.Substring(0, $z) }
          if ($g.Length -ge 1) { $txt = $g }
        }
      }
    }
    if ($null -eq $txt) { $txt = '' }
    $lines += $txt
  }
  [System.Runtime.InteropServices.Marshal]::FreeHGlobal($scratch)
  [void][RO.U]::CloseHandle($hP)
  return $lines
}

if ($Wait) {
  # Detect a NEW compile run: the pane prints timestamps like "2026-11-26 13:12:21  开始编译".
  # Baseline = the timestamp currently attached to the 开始编译 line (if any). A new run shows a
  # DIFFERENT timestamp there (or the pane empties first). Only then wait for the done line.
  $end = (Get-Date).AddSeconds($TimeoutSec)
  $baseTs = ''
  $p0 = Get-Pane
  if ($p0 -and $p0.count -gt 0) {
    $ls0 = Read-Lines $p0
    $m0 = [regex]::Match((($ls0 | Where-Object { $_.Contains($startW) } | Select-Object -First 1) + ''), '(\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})')
    if ($m0.Success) { $baseTs = $m0.Groups[1].Value }
  }
  Write-Output ("baseline start-timestamp: '" + $baseTs + "'")
  $newTs = $false; $seenDone = $false
  while ((Get-Date) -lt $end) {
    $pane = Get-Pane
    if ($pane -and $pane.count -gt 0) {
      $ls = Read-Lines $pane
      $sLine = ($ls | Where-Object { $_.Contains($startW) } | Select-Object -First 1)
      if ($null -ne $sLine) {
        $m = [regex]::Match($sLine, '(\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})')
        if ($m.Success -and $m.Groups[1].Value -ne $baseTs) { $newTs = $true }
      }
      if ($newTs -and (@($ls | Where-Object { $_.Contains($doneW) -and $_ -ne '' }).Count -gt 0)) { $seenDone = $true; break }
    }
    Start-Sleep -Milliseconds 800
  }
  if (-not $seenDone) { Write-Output 'TIMEOUT: no NEW compile run detected in the pane (timestamp unchanged)'; exit 3 }
}
$pane = Get-Pane
if (-not $pane -or $pane.count -le 0) { Write-Output 'ABORT: output pane ListBox not found/empty'; exit 3 }
$lines = Read-Lines $pane
Write-Output ("PANE lines=" + $lines.Count)
foreach ($l in $lines) {
  if ($l.Trim() -ne '') { Write-Output ('  ' + $l) }
  elseif (-not $Raw) { }
  else { Write-Output '  (blank)' }
}
# authoritative count: the pane prints "统计 - (N)错误" when done; fall back to lines that START
# with the 错误 keyword (report lines look like "错误  MAIN, 【行号:1】,..."). The statistics line
# itself contains 错误 too -- never count it.
$statLine = $lines | Where-Object { $_ -match [regex]::Escape($errW) -and $_ -match '\((\d+)\)' } | Select-Object -Last 1
$errN = -1
if ($null -ne $statLine) {
  # no non-ASCII literals (iron rule 5.1): fullwidth parens via regex escapes
  $pat = '[(\uFF08]?(\d+)[)\uFF09]?\s*' + [regex]::Escape($errW)
  $m = [regex]::Match($statLine, $pat)
  if ($m.Success) { $errN = [int]$m.Groups[1].Value }
}
$errLines = @($lines | Where-Object { $_.TrimStart().StartsWith($errW) })
$warnLines = @($lines | Where-Object { $_.TrimStart().StartsWith($warnW) })
Write-Output ('errors=' + $(if ($errN -ge 0) { $errN } else { $errLines.Count }) + ' warnings=' + $warnLines.Count + $(if ($errN -ge 0) { ' [source: statistics line]' } else { ' [source: report lines]' }))
if ($errN -gt 0 -or ($errN -lt 0 -and $errLines.Count -gt 0)) { Write-Output 'VERDICT: OUTPUT-HAS-ERRORS'; exit 4 }
Write-Output 'VERDICT: OUTPUT-CLEAN'
exit 0
