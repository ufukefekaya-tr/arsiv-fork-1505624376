# autoshop-press-f7.ps1 -- trigger AutoShop's compile-all via the F7 accelerator, POSTED to the
# message queue (no real keyboard, no cursor movement). MFC runs TranslateAccelerator over queued
# WM_KEYDOWN before the focused control sees it, so a posted F7 behaves like the physical key the
# user discovered. Verified 2026-11-26: stprog.o refreshes (success) or gets deleted (failure).
#
# Robustness (the accelerator can be foreground-sensitive):
#   1) force foreground via the AttachThreadInput trick + BringWindowToTop + ShowWindow;
#   2) post VK_F7 down/up through the focus chain: active MDI view -> MDIClient -> child frame -> frame;
#   3) with -VerifySec, poll artifacts; on no movement, re-force + repost (up to -Retries times).
#
# Usage: autoshop-press-f7.ps1 [-ProjectDir <dir>] [-VerifySec 30] [-Retries 2]
# Exit: 0 posted (and verified when ProjectDir+VerifySec) | 3 not verified | 2 no AutoShop
param(
  [string]$ProjectDir = '',
  [int]$VerifySec = 0,
  [int]$Retries = 2
)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false, $false) } catch { }
Add-Type -Namespace F7 -Name U -MemberDefinition @'
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="PostMessageW")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
[DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
[DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
[DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="RealGetWindowClassW")] public static extern uint RGWC(IntPtr h, System.Text.StringBuilder s, uint n);
public delegate bool EnumProc(IntPtr h, IntPtr l);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc cb, IntPtr l);
'@
$WM_KEYDOWN = 0x0100; $WM_KEYUP = 0x0101
$VK_F7 = 0x76
$lDown = [IntPtr]0x00410001
$lUp   = [IntPtr]0xC0410001

$proc = @(Get-Process AutoShop -ErrorAction SilentlyContinue)
if ($proc.Count -eq 0) { Write-Output 'ABORT: AutoShop not running'; exit 2 }
$proc = $proc[0]
$frame = $proc.MainWindowHandle

$script:mdic = [IntPtr]::Zero
$script:child = [IntPtr]::Zero
$cb = [F7.U+EnumProc]{ param($h,$l)
  $s = New-Object Text.StringBuilder 128
  [void][F7.U]::RGWC($h, $s, 128)
  $c = $s.ToString()
  if ($c -eq 'MDIClient') { $script:mdic = $h }
  elseif ($c -like 'AfxFrameOrView*') { $script:child = $h }
  return $true }
[void][F7.U]::EnumChildWindows($frame, $cb, [IntPtr]::Zero)
$active = [IntPtr]::Zero
if ($script:mdic -ne [IntPtr]::Zero) { $active = [F7.U]::SendMessageW($script:mdic, 0x0229, [IntPtr]::Zero, [IntPtr]::Zero) }
Write-Output ('frame=' + $frame + ' mdic=' + $script:mdic + ' activeView=' + $active + ' childFrame=' + $script:child)

$targets = @($active, $script:mdic, $script:child, $frame) | Where-Object { $_ -ne [IntPtr]::Zero } | Select-Object -Unique

function Force-Foreground([IntPtr]$h) {
  # classic anti-foreground-lock: attach our input thread to the current foreground window's thread
  $fg = [F7.U]::GetForegroundWindow()
  $curTid = [F7.U]::GetCurrentThreadId()
  $fgTid = 0
  if ($fg -ne [IntPtr]::Zero) { $fgTid = [F7.U]::GetWindowThreadProcessId($fg, [ref]$fgTid) }
  $attached = $false
  if ($fgTid -ne 0 -and $fgTid -ne $curTid) { $attached = [F7.U]::AttachThreadInput($curTid, $fgTid, $true) }
  [void][F7.U]::BringWindowToTop($h)
  [void][F7.U]::ShowWindow($h, 5)    # SW_SHOW
  [void][F7.U]::SetForegroundWindow($h)
  if ($attached) { [void][F7.U]::AttachThreadInput($curTid, $fgTid, $false) }
}
function Post-F7() {
  foreach ($t in $targets) {
    [void][F7.U]::PostMessageW($t, $WM_KEYDOWN, [IntPtr]$VK_F7, $lDown)
    Start-Sleep -Milliseconds 60
    [void][F7.U]::PostMessageW($t, $WM_KEYUP, [IntPtr]$VK_F7, $lUp)
  }
  Write-Output ('posted F7 down/up to: ' + (($targets | ForEach-Object { [int64]$_ }) -join ', '))
}
function Art-Stamps([string]$proj) {
  $sp = Get-Item -LiteralPath (Join-Path $proj 'Temp\stprog.o') -ErrorAction SilentlyContinue
  $rs = @(Get-ChildItem -LiteralPath (Join-Path $proj 'STTemp') -Filter *.rst -ErrorAction SilentlyContinue | ForEach-Object { $_.Name + ':' + $_.LastWriteTime.Ticks })
  $il = Get-Item -LiteralPath (Join-Path $proj 'il_log.log') -ErrorAction SilentlyContinue
  return (@(
    ('stprog=' + $(if ($sp) { $sp.LastWriteTime.Ticks } else { 'none' })),
    ('il=' + $(if ($il) { $il.LastWriteTime.Ticks } else { 'none' })),
    ('rst=' + ($rs -join ','))
  ) -join '|')
}

$baseStamp = ''
if ($ProjectDir -ne '') { $baseStamp = Art-Stamps $ProjectDir }

$attempts = 1 + $(if ($ProjectDir -ne '' -and $VerifySec -gt 0) { $Retries } else { 0 })
for ($a = 1; $a -le $attempts; $a++) {
  Force-Foreground $frame
  Start-Sleep -Milliseconds 300
  Post-F7
  if (-not ($ProjectDir -ne '' -and $VerifySec -gt 0)) { break }
  $end = (Get-Date).AddSeconds($VerifySec)
  $moved = $false
  while ((Get-Date) -lt $end) {
    Start-Sleep -Milliseconds 1000
    if ((Art-Stamps $ProjectDir) -ne $baseStamp) { $moved = $true; break }
  }
  if ($moved) {
    Write-Output ("VERIFIED on attempt {0}: artifacts moved -- F7 compile ran!" -f $a)
    exit 0
  }
  Write-Output ("attempt {0}: no artifact movement yet{1}" -f $a, $(if ($a -lt $attempts) { ' -- re-forcing foreground and reposting' } else { '' }))
}
if ($ProjectDir -ne '' -and $VerifySec -gt 0) {
  Write-Output 'NOT VERIFIED: artifacts unchanged after all attempts'
  exit 3
}
Write-Output 'posted (no verification requested)'
