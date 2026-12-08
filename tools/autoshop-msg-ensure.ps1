# Dot-source me: in-process window self-check + normalisation, so every message-only tool does the
# "check the window before acting" step WITHOUT spawning a second PowerShell process.
# (Measured 2026-09-25: a bare `powershell -STA -NoProfile -Command "exit 0"` costs 0.90-1.07 s, so the
#  separate autoshop-window-status.ps1 spawn was ~1.6 s of pure overhead per MCP step.)
#
# It prints the SAME judgement line the server used to produce:
#   ### [window] ok  x=0 y=1 1287x1144  pane=345px  pid=10040  project=...
#   ### [window] OUT OF SPEC (geometry ... | pane ...) -> fixed in-process
# Geometry can be fixed in-process (ShowWindow + SetWindowPos are plain Win32 calls).
# The dock splitter CANNOT be moved in-process (it reads the real cursor, see the skill) -- in that
# case it prints a WARN and the caller/server may fall back to the full preflight.
# KEEP THIS FILE PURE ASCII.
if (-not ('WU.U' -as [type])) {
Add-Type -Namespace WU -Name U -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
'@
}
function Ensure-AutoShopWindow {
  param(
    [int]$BaseX = -1, [int]$BaseY = -1, [int]$BaseW = -1, [int]$BaseH = -1,
    [int]$MinPane = 300, [int]$MaxPane = 400
  )
  # ---- version + screen-fit baseline (2026-09-25) ------------------------------------------------
  # Two first-time-caller problems this fixes:
  #   1) 1287x1144 was calibrated on ONE screen; it does not fit a 1718x1046 test screen, and forcing
  #      it there pushes the window off-screen. autoshop-version.ps1 clamps it to the work area.
  #   2) a version line in EVERY tool output makes "which AutoShop am I driving" obvious in the log.
  $verTag = ''; $profModern = $false
  $verFile = Join-Path $PSScriptRoot 'autoshop-version.ps1'
  if (Test-Path -LiteralPath $verFile) {
    try {
      . $verFile
      $pr = Get-AutoShopProfile
      $bl = Get-AutoShopBaseline
      if ($pr.Ver -ne 'unknown') { $verTag = (' ver=' + $pr.Ver) }
      $profModern = [bool]$pr.Modern
      if ($BaseW -le 0) { $BaseX = $bl.X; $BaseY = $bl.Y; $BaseW = $bl.W; $BaseH = $bl.H }
    } catch { }
  }
  if ($BaseW -le 0) { $BaseX = 0; $BaseY = 1; $BaseW = 1287; $BaseH = 1144 }
  $proc = Get-Process -Name AutoShop -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($null -eq $proc) { Write-Output '### [window] AutoShop is not running'; return $null }
  $main = $proc.MainWindowHandle
  $SW_RESTORE = 9; $SWP_NOZORDER = 0x0004; $SWP_NOACTIVATE = 0x0010
  $r = New-Object WU.U+RECT
  [void][WU.U]::GetWindowRect($main, [ref]$r)
  $zoom = [WU.U]::IsZoomed($main)
  $geoBad = ($r.L -ne $BaseX) -or ($r.T -ne $BaseY) -or (($r.R - $r.L) -ne $BaseW) -or (($r.B - $r.T) -ne $BaseH)
  $fixed = @()
  if ($geoBad) {
    if ($zoom) { [void][WU.U]::ShowWindow($main, $SW_RESTORE) }
    [void][WU.U]::SetWindowPos($main, [IntPtr]::Zero, $BaseX, $BaseY, $BaseW, $BaseH, ($SWP_NOZORDER -bor $SWP_NOACTIVATE))
    Start-Sleep -Milliseconds 250
    [void][WU.U]::GetWindowRect($main, [ref]$r)
    $fixed += 'geometry' }
  # FOREGROUND. User iron rule (2026-09-25): "when you need to operate, the app MUST be in front --
  # that is fine". A window that is not in front can be COVERED by another window, and the grid-menu
  # click resolves its target with WindowFromPoint (covered -> the guard refuses: "not inside an Afx
  # popup"). Raising the window is allowed; moving the REAL cursor is not. So: activate it, and if the
  # OS refuses the activation (a background process has no foreground rights), raise it without
  # activating (topmost toggle) -- that alone defeats occlusion. Never fatal: wrapped in try/catch.
  $fgNote = ''
  try {
    if ([WU.U]::GetForegroundWindow() -ne $main) {
      [void][WU.U]::SetForegroundWindow($main)
      Start-Sleep -Milliseconds 150
      if ([WU.U]::GetForegroundWindow() -eq $main) { $fgNote = '### [window] foreground: raised (SetForegroundWindow)' }
      else {
        $NOMOVE = 0x0002; $NOSIZE = 0x0001
        [void][WU.U]::SetWindowPos($main, [IntPtr](-1), 0, 0, 0, 0, ($NOMOVE -bor $NOSIZE -bor $SWP_NOACTIVATE))
        [void][WU.U]::SetWindowPos($main, [IntPtr](-2), 0, 0, 0, 0, ($NOMOVE -bor $NOSIZE -bor $SWP_NOACTIVATE))
        Start-Sleep -Milliseconds 100
        $fgNote = '### [window] foreground: activation refused -> raised WITHOUT activation (topmost toggle); occlusion defeated, keyboard focus untouched' } } }
  catch { $fgNote = '### [window] foreground: raise failed (ignored): ' + $_.Exception.Message }
  # the project-tree pane = the leftmost visible SysTreeView32's width
  $pane = -1
  $trees = New-Object System.Collections.ArrayList
  $cb = [WU.U+EnumProc]{ param($h, $p)
    $b = New-Object System.Text.StringBuilder 64; [void][WU.U]::GetClassNameW($h, $b, 64)
    if ($b.ToString().Trim() -eq 'SysTreeView32' -and [WU.U]::IsWindowVisible($h)) {
      $rr = New-Object WU.U+RECT; [void][WU.U]::GetWindowRect($h, [ref]$rr)
      [void]$trees.Add([pscustomobject]@{ L = $rr.L; W = ($rr.R - $rr.L) }) }
    return $true }
  [void][WU.U]::EnumChildWindows($main, $cb, [IntPtr]::Zero)
  if ($trees.Count -gt 0) { $pane = ($trees | Sort-Object L | Select-Object -First 1).W }
  $proj = ''
  $m = [regex]::Match($proc.MainWindowTitle, '^AutoShop[^\\/]*([A-Za-z]:\\[^\[\]]+?)(\s+-\s+\[.*\])?$')
  if ($m.Success) { $proj = $m.Groups[1].Value.Trim() }
  $paneTxt = if ($pane -ge 0) { "$($pane)px" } else { 'n/a' }
  $ok = (-not $geoBad) -and ($pane -ge $MinPane) -and ($pane -le $MaxPane)
  if ($ok -and $fixed.Count -eq 0) {
    Write-Output ("### [window] ok{0}  x={1} y={2} {3}x{4}  pane={5}  pid={6}  project={7}" -f $verTag, $r.L, $r.T, ($r.R - $r.L), ($r.B - $r.T), $paneTxt, $proc.Id, $proj) }
  elseif ($ok) {
    Write-Output ("### [window] OUT OF SPEC -> fixed in-process ({0}){1}   now x={2} y={3} {4}x{5}  pane={5}" -f ($fixed -join ','), $verTag, $r.L, $r.T, ($r.R - $r.L), ($r.B - $r.T), $paneTxt) }
  else {
    Write-Output ("### [window] WARN{0} pane={1} is outside {2}..{3} (the dock splitter reads the REAL cursor, so it cannot be fixed by messages - run autoshop-set-pane.ps1)" -f $verTag, $paneTxt, $MinPane, $MaxPane) }
  if ($fgNote -ne '') { Write-Output $fgNote }
  return
}
