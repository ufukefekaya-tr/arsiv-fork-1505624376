# autoshop-btn.ps1 -- dot-source me: press a dialog button with an ESCALATION LADDER.
#
# WHY (2026-09-25):
#   * On some AutoShop prompts the buttons have a real control id and `WM_COMMAND(id, hwnd)` presses
#     them; on others (the "confirm save as" box: a Vista task dialog -- #32770 + DirectUIHWND, its
#     Buttons nested inside CtrlNotifySink) GetDlgCtrlID() returns 0 and WM_COMMAND(0) is a no-op.
#   * So: try WM_COMMAND (only when the id is usable), then BM_CLICK, then a posted mouse click at the
#     button centre. Never a real mouse event; the log always says which rung worked.
#
# ★★ EVERY RUNG IS **POSTED** (PostMessage), NEVER `SendMessage`:
#   measured the hard way on 2026-09-25 -- a synchronous SendMessage/B(M_CLICK) to a window owned by
#   another thread BLOCKS FOREVER when that thread is busy (the DirectUI task dialog's thread is), and
#   the caller then times out with a zombie script and stacked dialogs on screen. Posted messages return
#   immediately; the function polls for the box to disappear and gives up after a deadline.
#
# USAGE (after dot-sourcing):
#   $r = Press-DialogButton -Dialog $dlgHwnd -Button $btnHwnd -Id $ctrlId
#   $r.Ok / $r.Rung -> 'wm_command' | 'bm_click' | 'posted_mouse' | 'none'
#
# KEEP THIS FILE PURE ASCII.
if (-not ('BU.U' -as [type])) {
Add-Type -Namespace BU -Name U -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
[StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="PostMessageW")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
[DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
'@
}

function Test-DialogGone([IntPtr]$Dialog, [IntPtr]$Button) {
  # The prompt counts as dismissed when its button (or the dialog itself) is gone or hidden.
  if ($Button -ne [IntPtr]::Zero -and -not [BU.U]::IsWindow($Button)) { return $true }
  if ($Button -ne [IntPtr]::Zero -and -not [BU.U]::IsWindowVisible($Button)) { return $true }
  if (-not [BU.U]::IsWindow($Dialog)) { return $true }
  if (-not [BU.U]::IsWindowVisible($Dialog)) { return $true }
  return $false
}

function Wait-DialogGone([IntPtr]$Dialog, [IntPtr]$Button, [int]$Ms) {
  $deadline = (Get-Date).AddMilliseconds($Ms)
  while ((Get-Date) -lt $deadline) {
    if (Test-DialogGone $Dialog $Button) { return $true }
    Start-Sleep -Milliseconds 100 }
  return (Test-DialogGone $Dialog $Button)
}

function Press-DialogButton {
  param(
    [Parameter(Mandatory=$true)][IntPtr]$Dialog,
    [Parameter(Mandatory=$true)][IntPtr]$Button,
    [int]$Id = 0,            # 0 or negative = not usable -> skip straight to BM_CLICK
    [int]$RungMs = 2500,     # per-rung budget (posted messages return instantly; we poll)
    [switch]$Quiet
  )
  $WM_COMMAND = 0x0111; $BM_CLICK = 0x00F5
  $WM_MOUSEMOVE = 0x0200; $WM_LBUTTONDOWN = 0x0201; $WM_LBUTTONUP = 0x0202
  $WM_KEYDOWN = 0x0100; $WM_KEYUP = 0x0101; $VK_RETURN = 0x0D
  $rung = 'none'
  if ($Id -gt 0) {
    [void][BU.U]::PostMessageW($Dialog, $WM_COMMAND, [IntPtr]$Id, $Button)
    if (Wait-DialogGone $Dialog $Button $RungMs) { $rung = 'wm_command' } }
  if ($rung -eq 'none') {
    [void][BU.U]::PostMessageW($Button, $BM_CLICK, [IntPtr]::Zero, [IntPtr]::Zero)
    if (Wait-DialogGone $Dialog $Button $RungMs) { $rung = 'bm_click' } }
  if ($rung -eq 'none') {
    # ★ the lParam of a mouse message is in the target window's CLIENT coordinates: converting the
    #   screen centre with ScreenToClient is REQUIRED (posting the screen coords, as the first version
    #   did, lands far outside a small button and does nothing -- found 2026-09-25).
    $r = New-Object BU.U+RECT
    if ([BU.U]::GetWindowRect($Button, [ref]$r)) {
      $pt = New-Object BU.U+POINT
      $pt.X = [int](($r.L + $r.R) / 2); $pt.Y = [int](($r.T + $r.B) / 2)
      [void][BU.U]::ScreenToClient($Button, [ref]$pt)
      $lp = [IntPtr](((($pt.Y -band 0xFFFF) -shl 16) -bor ($pt.X -band 0xFFFF)))
      [void][BU.U]::PostMessageW($Button, $WM_MOUSEMOVE, [IntPtr]::Zero, $lp)
      Start-Sleep -Milliseconds 80
      [void][BU.U]::PostMessageW($Button, $WM_LBUTTONDOWN, [IntPtr]1, $lp)
      Start-Sleep -Milliseconds 80
      [void][BU.U]::PostMessageW($Button, $WM_LBUTTONUP, [IntPtr]::Zero, $lp)
      if (Wait-DialogGone $Dialog $Button $RungMs) { $rung = 'posted_mouse_client' } } }
  if ($rung -eq 'none') {
    # last resort, still message-only: Enter activates the dialog's default button (= usually 是/确定)
    [void][BU.U]::PostMessageW($Dialog, $WM_KEYDOWN, [IntPtr]$VK_RETURN, [IntPtr]::Zero)
    [void][BU.U]::PostMessageW($Dialog, $WM_KEYUP, [IntPtr]$VK_RETURN, [IntPtr]::Zero)
    if (Wait-DialogGone $Dialog $Button $RungMs) { $rung = 'posted_enter' } }
  if (-not $Quiet) {
    if ($rung -eq 'none') { Write-Output '  button press FAILED (posted wm_command, bm_click, posted_mouse_client, posted_enter all had no effect)' }
    else { Write-Output ('  button pressed via ' + $rung) } }
  return [pscustomobject]@{ Ok = ($rung -ne 'none'); Rung = $rung }
}
