# autoshop-check-compile.ps1 -- run a compile and judge it from FILES, not from the log window.
#
# WHY THIS EXISTS (measured 2026-10-17 on AutoShop V4.11.0.5):
#   * the run-time output window is useless as a machine-readable verdict:
#       - "完成编译" is printed even when the block has errors (a deliberately broken FB_TON
#         still printed it)  -> it is NOT a pass criterion
#       - the "统计 - (N)错误" line belongs to ONE file (the last one listed), not the project
#       - the list box (class ListBox) exposes 0 readable names through MSAA, and LB_GETTEXT
#         needs a buffer in the target process (32-bit app vs 64-bit caller)
#   * what IS reliable:
#       1) <project>\il_log.log   -- rewritten on every successful compile, contains the
#          generated instruction list (e.g. "MC_POWER Axis_0 FBAXIS1.STATUS.POWERED ...")
#       2) <project>\Temp\stprog.o -- the program object, mtime advances on every compile
#       3) presence of "错误" INSIDE il_log.log / a fresh il_log.log that did NOT grow
#
# COMPILE COMMAND IDS (parsed from AutoShop.exe's MENU resource, NOT guessed):
#   32992 = 编译(C)        编译当前文档
#   32993 = 全部编译(A)    编译当前工程中的所有文档
#   33604 = 清理编译信息(E)
#
# USAGE
#   powershell -STA -NoProfile -ExecutionPolicy Bypass -File autoshop-check-compile.ps1 -ProjectDir "C:\...\test-dsh"
#   ... -All to compile the whole project (default) or -Current for just the open document
#   ... -TimeoutSec 90
#
# EXIT CODES:  0 = compile ran and the artifacts refreshed, no error marker
#              2 = compile command could not be posted (AutoShop not running / no frame)
#              3 = artifacts did NOT refresh within the timeout  (compile did not run)
#              4 = an error marker was found in il_log.log
# PURE ASCII on purpose (all Chinese text is read from files, never written here).
param(
  [Parameter(Mandatory = $true)][string]$ProjectDir,
  [ValidateSet('All', 'Current')][string]$Mode = 'All',
  [ValidateSet('F7', 'WmCommand', 'None')][string]$Method = 'F7',
  [int]$TimeoutSec = 90,
  [switch]$KeepLogTail                       # echo the last lines of il_log.log
)
# F7 IS THE TRIGGER (2026-11-26, user-discovered + verified): AutoShop maps F7 to compile-all via an
# app-level accelerator; posted WM_KEYDOWN/UP reach it through the thread's PreTranslateMessage loop.
# The old WM_COMMAND(32992/32993) posting never actually ran a compile (owner-drawn menus).
# Method None = judge artifacts only, do not trigger (use after the user pressed compile).
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

if (-not (Test-Path -LiteralPath $ProjectDir)) { Write-Output ("ABORT: no such project dir: " + $ProjectDir); exit 2 }
$proj = (Resolve-Path -LiteralPath $ProjectDir).Path

if (-not ('CC' -as [type])) {
Add-Type -Namespace CC -Name U -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="PostMessageW")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="RealGetWindowClassW")] public static extern uint RGWC(IntPtr h, System.Text.StringBuilder s, uint n);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetActiveWindow();
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc cb, IntPtr l);
'@
}
function GetClsName([IntPtr]$h) { $b = New-Object Text.StringBuilder 256; [void][CC.U]::GetClassNameW($h, $b, 256); $b.ToString().Trim() }
function GetWinTxt([IntPtr]$h) { $b = New-Object Text.StringBuilder 512; [void][CC.U]::GetWindowTextW($h, $b, 512); $b.ToString() }

# ---------------------------------------------------------------- 1) find the frame
$proc = Get-Process -Name AutoShop -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $proc) { Write-Output 'ABORT: AutoShop is not running'; exit 2 }
$script:pid0 = [int]$proc.Id
$script:frame = [IntPtr]::Zero
$cb = [CC.U+EnumProc]{ param($h, $x)
  if (-not [CC.U]::IsWindowVisible($h)) { return $true }
  $q = 0; [void][CC.U]::GetWindowThreadProcessId($h, [ref]$q)
  if ([int]$q -eq $script:pid0 -and (GetClsName $h) -like 'Afx:*' -and (GetWinTxt $h) -like '*AutoShop*') {
    $script:frame = $h; return $false }
  return $true }
[void][CC.U]::EnumWindows($cb, [IntPtr]::Zero)
$frame = $script:frame
if ($frame -eq [IntPtr]::Zero) { Write-Output 'ABORT: no AutoShop main frame'; exit 2 }

# the project we were told to expect must be the one open (guard against driving the wrong project)
$title = GetWinTxt $frame
Write-Output ("frame hwnd={0}" -f $frame)
Write-Output ("title      : {0}" -f $title)
if ($title -notlike ('*' + $proj + '*')) {
  Write-Output ("ABORT: the open project does not match -ProjectDir")
  Write-Output ("        expected: " + $proj)
  exit 2
}

# ---------------------------------------------------------------- 2) baseline the artifacts
$ilLog = Join-Path $proj 'il_log.log'
$objFile = Join-Path $proj 'Temp\stprog.o'
function Get-Stamp([string]$p) {
  if (Test-Path -LiteralPath $p) { return (Get-Item -LiteralPath $p).LastWriteTimeUtc.Ticks } else { return 0 }
}
$ilBefore = Get-Stamp $ilLog
$objBefore = Get-Stamp $objFile
$ilBTxt = '(missing)'
if ($ilBefore -ne 0) { $ilBTxt = [datetime]::new($ilBefore).ToString('HH:mm:ss') }
$objBTxt = '(missing)'
if ($objBefore -ne 0) { $objBTxt = [datetime]::new($objBefore).ToString('HH:mm:ss') }
Write-Output ("il_log.log  before : {0}" -f $ilBTxt)
Write-Output ("stprog.o    before : {0}" -f $objBTxt)

# ---------------------------------------------------------------- 3) trigger the compile
if ($Method -eq 'F7') {
  # find MDIClient + active view, then post F7 down/up through the focus chain (verified working)
  $script:mdic = [IntPtr]::Zero
  $script:child = [IntPtr]::Zero
  $cbF = [CC.U+EnumProc]{ param($h, $x)
    $b = New-Object Text.StringBuilder 128
    [void][CC.U]::RGWC($h, $b, 128)
    $c = $b.ToString()
    if ($c -eq 'MDIClient') { $script:mdic = $h }
    elseif ($c -like 'AfxFrameOrView*') { $script:child = $h }
    return $true }
  [void][CC.U]::EnumChildWindows($frame, $cbF, [IntPtr]::Zero)
  $active = [IntPtr]::Zero
  if ($script:mdic -ne [IntPtr]::Zero) { $active = [CC.U]::SendMessageW($script:mdic, 0x0229, [IntPtr]::Zero, [IntPtr]::Zero) }
  [void][CC.U]::SetForegroundWindow($frame)
  Start-Sleep -Milliseconds 250
  $lD = [IntPtr]0x00410001; $lU = [IntPtr]0xC0410001   # VK_F7=0x76 scancode 0x41
  $tg = @($active, $script:mdic, $script:child, $frame) | Where-Object { $_ -ne [IntPtr]::Zero } | Select-Object -Unique
  foreach ($t in $tg) {
    [void][CC.U]::PostMessageW($t, 0x0100, [IntPtr]0x76, $lD)
    Start-Sleep -Milliseconds 60
    [void][CC.U]::PostMessageW($t, 0x0101, [IntPtr]0x76, $lU)
  }
  Write-Output ('posted F7 (compile accelerator) to: ' + (($tg | ForEach-Object { [int64]$_ }) -join ', '))
}
elseif ($Method -eq 'WmCommand') {
  $cmdId = if ($Mode -eq 'Current') { 32992 } else { 32993 }
  Write-Output ("posting WM_COMMAND(0x{0:X4}) -- KNOWN INEFFECTIVE on 4.11.0.5, kept for forensics" -f $cmdId)
  [void][CC.U]::PostMessageW($frame, 0x0111, [IntPtr]$cmdId, [IntPtr]::Zero)
}
else { Write-Output 'Method=None: judging artifacts only (compile should have been triggered by the user)' }

# ---------------------------------------------------------------- 4) wait for the artifacts to move
$deadline = (Get-Date).AddSeconds($TimeoutSec)
$ilAfter = $ilBefore
$objAfter = $objBefore
$sw = [Diagnostics.Stopwatch]::StartNew()
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Milliseconds 400
  $ilAfter = Get-Stamp $ilLog
  $objAfter = Get-Stamp $objFile
  if ($ilAfter -gt $ilBefore -or $objAfter -ne $objBefore) {
    # any artifact movement = the compile RAN (failure path DELETES stprog.o: objAfter becomes 0)
    Start-Sleep -Milliseconds 700
    break
  }
}
$sw.Stop()
Write-Output ("waited {0} ms" -f $sw.ElapsedMilliseconds)

# a compile ran if artifacts moved at all; a deleted stprog.o (was there, now gone) = compile ran and FAILED
$ran = ($ilAfter -gt $ilBefore) -or ($objAfter -ne $objBefore)
$refreshed = $ran -or ($objBefore -ne 0 -and $objAfter -eq 0)
$compileFailed = ($objBefore -ne 0 -and $objAfter -eq 0)
$ilATxt = '(missing)'
if ($ilAfter -ne 0) { $ilATxt = [datetime]::new($ilAfter).ToString('HH:mm:ss') }
$objATxt = '(missing)'
if ($objAfter -ne 0) { $objATxt = [datetime]::new($objAfter).ToString('HH:mm:ss') }
Write-Output ("il_log.log  after  : {0}   refreshed={1}" -f $ilATxt, ($ilAfter -gt $ilBefore))
Write-Output ("stprog.o    after  : {0}   refreshed={1}" -f $objATxt, ($objAfter -gt $objBefore))

$size = if (Test-Path -LiteralPath $objFile) { (Get-Item -LiteralPath $objFile).Length } else { 0 }
Write-Output ("stprog.o    size   : {0} B" -f $size)

# ---------------------------------------------------------------- 5) read il_log.log
$text = ''
if (Test-Path -LiteralPath $ilLog) {
  $bytes = [System.IO.File]::ReadAllBytes($ilLog)
  if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
    $text = [System.Text.Encoding]::Unicode.GetString($bytes)
  } else {
    $text = [System.Text.Encoding]::GetEncoding(936).GetString($bytes)
  }
}
$lines = @($text -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
$instrs = @($lines | Where-Object { $_ -match '^\s*\d{4}\s+\S' })
$axis_calls = @($lines | Where-Object { $_ -match 'MC_(POWER|RESET|STOP|HOME|MOVEABSOLUTE|MOVERELATIVE|JOG|SETPOSITION)' })
Write-Output ("il_log.log lines   : {0} total, {1} instruction line(s), {2} MC_* line(s)" -f $lines.Count, $instrs.Count, $axis_calls.Count)

# error markers inside the compile log (AutoShop writes Chinese here on failure)
$errMarkers = @($lines | Where-Object { $_ -match ([string][char]0x9519 + [string][char]0x8BEF) })   # 'error' in Chinese
if ($errMarkers.Count -gt 0) {
  Write-Output ("ERROR MARKERS in il_log.log: " + $errMarkers.Count)
  $errMarkers | Select-Object -First 20 | ForEach-Object { Write-Output ('   ' + $_) }
}
if ($KeepLogTail) {
  Write-Output '--- il_log.log tail ---'
  $tail = @($lines | Select-Object -Last 25)
  $tail | ForEach-Object { Write-Output ('   ' + $_) }
}

# ---------------------------------------------------------------- 6) verdict
Write-Output ''
if ($compileFailed -and -not $refreshed) {
  # stprog.o was deleted: the compile RAN and FAILED. Pull the per-block reports.
  $rsts = @(Get-ChildItem -LiteralPath (Join-Path $proj 'STTemp') -Filter *.rst -ErrorAction SilentlyContinue)
  Write-Output 'RESULT: FAIL - compile ran and failed (stprog.o deleted)'
  foreach ($rr in $rsts) {
    $c = @([System.IO.File]::ReadAllLines($rr.FullName, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim() -ne '' })
    if ($c.Count -gt 0 -and $c[0] -notmatch '(?i)^success') {
      Write-Output ('  ' + $rr.Name + ':')
      $c | Select-Object -First 12 | ForEach-Object { Write-Output ('    ' + $_) }
    }
  }
  Write-Output 'HINT  : the full pane (incl pre-processor errors) reads with autoshop-read-output.ps1'
  exit 4
}
if (-not $refreshed) {
  Write-Output 'RESULT: FAIL - no compile artifact moved (compile did not run: modal dialog up, F7 blocked, or Method None with no user press)'
  Write-Output 'HINT  : run autoshop-dialog-answer.ps1 -List ; a leftover file dialog blocks every command'
  exit 3
}
if ($errMarkers.Count -gt 0) {
  Write-Output ('RESULT: FAIL - the compile log contains {0} error marker(s)' -f $errMarkers.Count)
  exit 4
}
Write-Output ('RESULT: PASS - compile ran ({0} instruction(s) generated, {1} axis instruction(s), stprog.o {2} B)' -f $instrs.Count, $axis_calls.Count, $size)
exit 0
