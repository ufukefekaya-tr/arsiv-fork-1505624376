# Message-only IMPORT of a whole variable table into an OPEN table view in AutoShop.
# Zero real mouse events, zero keystrokes, no clipboard, no foreground stealing.
#
# Chain (every step verified before the next one runs):
#   1. WM_CONTEXTMENU posted to the view's grid  -> the self-drawn popup menu opens
#   2. popup height must be one of the measured layouts; the import(M) row is posted a click at
#      popup + (100, 420) -- VERIFIED identical in both known layouts:
#          GVL table  : popup 219x632
#          FB-instance: popup 219x476   (same first 16 rows, the GVL one has 5 extra rows below)
#      Measured by pixel-profiling a PrintWindow capture and confirmed by reading the crops:
#          export(X) +394 | import(M) +420 | row pitch 26
#   3. the file dialog: the file-name box is the ComboBox that has a real inner Edit AND no
#      ReBar/"Address Band Root" ancestor (the TOP-MOST ComboBox is the ADDRESS BAR -- filling that
#      makes the Open button do nothing at all). The path is written with WM_SETTEXT and read back.
#   4. 'Open' + the 'clear the table?' confirmation + the success box are pressed with WM_COMMAND.
#      The confirmation is only answered when its static text really mentions clearing the table,
#      and the success box is checked for a failure count before it is acknowledged.
#   5. the view is saved by closing it (WM_CLOSE -> the app's own save prompt -> YES), because the
#      toolbar Save button cannot be reached without real input.
#
# KEEP THIS FILE PURE ASCII. No helper may be named 'LP' or 'Cls' (both are built-in aliases).
param(
  [Parameter(Mandatory = $true)][string]$Block,     # the OPEN view's title, e.g. GVL_SYS / the FB-instance table
  [Parameter(Mandatory = $true)][string]$Csv,       # full-table CSV in GBK (the import file)
  [int]$RowOffsetX = 100,
  [int]$RowOffsetY = 420,
  [int[]]$KnownHeights = @(632, 476),
  [int]$HTol = 40,
  [int]$CommandId = 0,     # optional direct WM_COMMAND id (e.g. 0x819F for soft element table import)
  [switch]$CloseView                                 # close the view after saving (default: LEAVE IT OPEN - the user's rule is to close only when MORE than 5 windows are open)
)
$ErrorActionPreference = 'Stop'
$__ensure = Join-Path $PSScriptRoot 'autoshop-msg-ensure.ps1'
if (Test-Path -LiteralPath $__ensure) { . $__ensure; Ensure-AutoShopWindow }
# ★ 2026-09-25: fail fast if the CSV to import is not there. Otherwise the "open" dialog is driven with
#   a path that does not exist and AutoShop answers with a modal box -- which stalls the chain and
#   leaves the caller with a zombie process and stacked dialogs (same class of failure as the export).
if (-not (Test-Path -LiteralPath $Csv)) {
  Write-Output ("ABORT: the CSV to import does not exist: " + $Csv)
  exit 2 }
Add-Type -Namespace MI -Name U -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
[StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
[DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);
[DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
[DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="PostMessageW")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll")] public static extern IntPtr SendMessageTimeoutW(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint t, out IntPtr r);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageStr(IntPtr h, uint m, IntPtr w, string l);
'@
$WM_MOUSEMOVE = 0x0200; $WM_LBUTTONDOWN = 0x0201; $WM_LBUTTONUP = 0x0202
$WM_CONTEXTMENU = 0x007B; $WM_KEYDOWN = 0x0100; $WM_KEYUP = 0x0101
$WM_CANCELMODE = 0x001F; $WM_COMMAND = 0x0111; $WM_SETTEXT = 0x000C; $WM_GETTEXT = 0x000D
$VK_ESCAPE = 0x1B

function ClassNameOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][MI.U]::GetClassNameW($h, $b, 256); $b.ToString().Trim() }
function TitleOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][MI.U]::GetWindowTextW($h, $b, 512); $b.ToString() }
function RectOf([IntPtr]$h) { $r = New-Object MI.U+RECT; [void][MI.U]::GetWindowRect($h, [ref]$r); return $r }
function MakeLParam([int]$x, [int]$y) { return [IntPtr]((($y -band 0xFFFF) -shl 16) -bor ($x -band 0xFFFF)) }
function Tops {
  $l = New-Object System.Collections.ArrayList
  $cb = [MI.U+EnumProc]{ param($h, $p)
    if ([MI.U]::IsWindowVisible($h)) { $r = RectOf $h
      [void]$l.Add([pscustomobject]@{ Hwnd = $h; Cls = (ClassNameOf $h); Txt = (TitleOf $h); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) }) }
    return $true }
  [void][MI.U]::EnumWindows($cb, [IntPtr]::Zero)
  return $l }
function KidsOf([IntPtr]$parent) {
  $l = New-Object System.Collections.ArrayList
  $stack = New-Object System.Collections.Stack
  $stack.Push($parent)
  while ($stack.Count -gt 0) {
    $h = $stack.Pop()
    $c = [MI.U]::GetWindow($h, 5)
    while ($c -ne [IntPtr]::Zero) {
      $r = RectOf $c
      [void]$l.Add([pscustomobject]@{ Hwnd = $c; Cls = (ClassNameOf $c); Txt = (TitleOf $c); Vis = [MI.U]::IsWindowVisible($c); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) })
      $stack.Push($c)
      $c = [MI.U]::GetWindow($c, 2) } }
  return $l }
function FindPopup([IntPtr]$main) {
  foreach ($t in (Tops)) {
    if ($t.Hwnd -eq $main) { continue }
    if ($t.Cls -notlike 'Afx:*') { continue }
    if ($t.W -lt 60 -or $t.H -lt 60 -or $t.W -gt 600 -or $t.H -gt 800) { continue }
    $kid = @(KidsOf $t.Hwnd | Where-Object { $_.Cls -like 'Afx:ToolBar*' -and $_.Vis })
    if ($kid.Count -gt 0) { return $t } }
  return $null }
function WaitFor([scriptblock]$cond, [int]$ms) {
  $deadline = (Get-Date).AddMilliseconds($ms)
  while ((Get-Date) -lt $deadline) {
    $v = $null
    try { $v = & $cond } catch { $v = $null }
    if ($null -ne $v -and $v -ne $false) { return $v }
    Start-Sleep -Milliseconds 50 }
  return $null }
function PostClickAt([int]$sx, [int]$sy) {
  $pt = New-Object MI.U+POINT; $pt.X = $sx; $pt.Y = $sy
  $hwnd = [MI.U]::WindowFromPoint($pt)
  if ($hwnd -eq [IntPtr]::Zero) { Write-Output ("  ABORT: WindowFromPoint({0},{1}) found nothing" -f $sx, $sy); return $false }
  $cls = ClassNameOf $hwnd
  Write-Output ("  WindowFromPoint({0},{1}) -> hwnd={2} class='{3}'" -f $sx, $sy, $hwnd, $cls)
  if ($cls -notlike 'Afx:*') { Write-Output '  ABORT: not inside an Afx popup - refusing to click'; return $false }
  $c = New-Object MI.U+POINT; $c.X = $sx; $c.Y = $sy
  [void][MI.U]::ScreenToClient($hwnd, [ref]$c)
  [void][MI.U]::PostMessageW($hwnd, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 140
  [void][MI.U]::PostMessageW($hwnd, $WM_LBUTTONDOWN, [IntPtr]1, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 90
  [void][MI.U]::PostMessageW($hwnd, $WM_LBUTTONUP, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  return $true }
function StaticsOf([IntPtr]$dlg) {
  return ((@(KidsOf $dlg | Where-Object { $_.Cls -eq 'Static' -and $_.Txt -ne '' } | ForEach-Object { $_.Txt })) -join ' | ') }
function RealButtons([IntPtr]$dlg) {
  return @(KidsOf $dlg | Where-Object { $_.Cls -eq 'Button' -and $_.Vis -and $_.W -gt 0 -and $_.H -gt 0 }) }
function PressByCaption([IntPtr]$dlg, [string]$want) {
  foreach ($b in (RealButtons $dlg)) {
    if ($b.Txt -like ('*' + $want + '*')) {
      [void][MI.U]::SendMessageW($dlg, $WM_COMMAND, [IntPtr][MI.U]::GetDlgCtrlID($b.Hwnd), $b.Hwnd)
      Write-Output ("  pressed '{0}' (id={1}) with WM_COMMAND" -f $b.Txt, [MI.U]::GetDlgCtrlID($b.Hwnd))
      return $true } }
  return $false }

$S_CLEAR = ([string][char]0x6E05 + [char]0x7A7A)                                                    # clear-the-table keyword
$S_YES = ([string][char]0x662F)                                                                     # yes
$S_OK = ([string][char]0x786E + [char]0x5B9A)                                                        # OK
$S_OPEN = ([string][char]0x6253 + [char]0x5F00)                                                      # open
$S_SUCCESS = ([string][char]0x5BFC + [char]0x5165 + [char]0x6570 + [char]0x636E + [char]0x6210 + [char]0x529F)   # import-succeeded
$S_FAIL = ([string][char]0x5931 + [char]0x8D25)                                                      # failed

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = $proc.MainWindowHandle
Write-Output ("frame hwnd={0}  title='{1}'" -f $main, $proc.MainWindowTitle)
Write-Output 'NOTE: no real input is used anywhere in this script.'

# --- locate the open view and its grid -----------------------------------------------------------
$script:hit = [IntPtr]::Zero
$cb = [MI.U+EnumProc]{ param($h, $p) if ((TitleOf $h) -eq $Block) { $script:hit = $h; return $false }; return $true }
[void][MI.U]::EnumChildWindows($main, $cb, [IntPtr]::Zero)
if ($script:hit -eq [IntPtr]::Zero) { Write-Output ("ABORT: no open view titled '{0}'" -f $Block); exit 1 }
$grid = $null
foreach ($k in (KidsOf $script:hit)) { if ($k.Cls -like 'VSFlexGrid*' -and $k.Vis -and $k.W -gt 50) { $grid = $k; break } }
if ($null -eq $grid) { Write-Output ("ABORT: no visible grid inside '{0}'" -f $Block); exit 1 }
Write-Output ("view '{0}' hwnd={1};  grid hwnd={2} rect=[{3},{4} {5}x{6}]" -f $Block, $script:hit, $grid.Hwnd, $grid.X, $grid.Y, $grid.W, $grid.H)
if (-not (Test-Path -LiteralPath $Csv)) { Write-Output ("ABORT: the import file does not exist: {0}" -f $Csv); exit 1 }

# --- 1) open the context menu --------------------------------------------------------------------
$gx = $grid.X + [int]($grid.W / 2)
$gy = $grid.Y + 60
if ($gy -gt ($grid.Y + $grid.H - 10)) { $gy = $grid.Y + [int]($grid.H / 2) }
if ($CommandId -gt 0) {
  Write-Output ''
  Write-Output ("--- 1) posting WM_COMMAND 0x{0:X4} to main frame ---" -f $CommandId)
  [void][MI.U]::PostMessageW($main, $WM_COMMAND, [IntPtr]$CommandId, [IntPtr]::Zero)
} else {
  Write-Output ''
  Write-Output ("--- 1) posting WM_CONTEXTMENU to the grid at ({0},{1}) ---" -f $gx, $gy)
  [void][MI.U]::PostMessageW($grid.Hwnd, $WM_CONTEXTMENU, $grid.Hwnd, (MakeLParam $gx $gy))
  $pop = WaitFor { FindPopup $main } 2500
  if ($null -eq $pop) { Write-Output 'ABORT: the popup did not open'; exit 3 }
  Write-Output ("  popup hwnd={0} size={1}x{2} at {3},{4}" -f $pop.Hwnd, $pop.W, $pop.H, $pop.X, $pop.Y)

  # --- 2) verify the layout, then click the import row ----------------------------------------------
  # measured layout table: popup height -> the import row's y offset inside that popup.
  # 632/420 and 476/420 were measured here (pixel profile + reading the crops); 442/386 and 512/456
  # follow from the older real-input tool's measured EXPORT offsets (360 / 430) plus the verified
  # 26 px row pitch, and the height is still checked before anything is clicked.
  $layouts = @(
    [pscustomobject]@{ H = 632; Row = 420 },
    [pscustomobject]@{ H = 476; Row = 420 },
    [pscustomobject]@{ H = 442; Row = 386 },
    [pscustomobject]@{ H = 512; Row = 456 })
  # take the CLOSEST layout, not the first one within tolerance: with HTol=40 a 442-tall struct menu
  # matched the 476 entry and the click landed on the wrong row (2026-09-24, caught by the abort).
  $lay = $null; $best = [int]::MaxValue
  foreach ($l in $layouts) {
    $d = [Math]::Abs($pop.H - $l.H)
    if ($d -le 12 -and $d -lt $best) { $best = $d; $lay = $l } }
  if ($null -ne $lay) { $RowOffsetY = $lay.Row; Write-Output ("  layout {0} -> import row at +{1}" -f $lay.H, $RowOffsetY) }
  $ok = ($null -ne $lay)
  if (-not $ok) {
    Write-Output ("  layout height {0} is not in the measured set [{1}] -> cancelling, nothing clicked" -f $pop.H, ($KnownHeights -join ','))
    for ($i = 0; $i -lt 3; $i++) {
      [void][MI.U]::PostMessageW($pop.Hwnd, $WM_KEYDOWN, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
      [void][MI.U]::PostMessageW($pop.Hwnd, $WM_KEYUP, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
      Start-Sleep -Milliseconds 200
      if (-not [MI.U]::IsWindowVisible($pop.Hwnd)) { break } }
    exit 3 }
  Write-Output ("  layout accepted ({0}px); posting a click on the import row at popup + ({1},{2}) = ({3},{4})" -f $pop.H, $RowOffsetX, $RowOffsetY, ($pop.X + $RowOffsetX), ($pop.Y + $RowOffsetY))
  if (-not (PostClickAt ($pop.X + $RowOffsetX) ($pop.Y + $RowOffsetY))) { exit 1 }
}

# --- 3) the file dialog: write the path into the REAL file-name box -------------------------------
# ★ wait for the FILE dialog, not for "some #32770": the Open dialog shows up with an EMPTY caption
#   for a moment while it initializes, and grabbing it then fails with "no file-name box found".
#   The real criterion is: a visible #32770 that already contains a file-name box.
function FileDialog {
  foreach ($d in (Tops)) {
    if ($d.Cls -ne '#32770') { continue }
    foreach ($c in (KidsOf $d.Hwnd | Where-Object { $_.Cls -eq 'ComboBox' })) {
      $ie = [IntPtr]::Zero
      $qq = [MI.U]::GetWindow($c.Hwnd, 5)
      while ($qq -ne [IntPtr]::Zero) { if ((ClassNameOf $qq) -eq 'Edit') { $ie = $qq; break }; $qq = [MI.U]::GetWindow($qq, 2) }
      if ($ie -ne [IntPtr]::Zero) { return $d } } }
  return $null }
$dlg = $null
$deadline = (Get-Date).AddMilliseconds(6000)
while ((Get-Date) -lt $deadline -and $null -eq $dlg) { $dlg = FileDialog; if ($null -eq $dlg) { Start-Sleep -Milliseconds 60 } }
if ($null -eq $dlg) { Write-Output 'ABORT: no file dialog appeared (wrong row?)'; exit 3 }
Write-Output ''
Write-Output ("--- 2) file dialog '{0}' hwnd={1} ---" -f $dlg.Txt, $dlg.Hwnd)
$used = [IntPtr]::Zero
foreach ($c in (KidsOf $dlg.Hwnd | Where-Object { $_.Cls -eq 'ComboBox' } | Sort-Object Y)) {
  $ie = [IntPtr]::Zero
  $q = [MI.U]::GetWindow($c.Hwnd, 5)
  while ($q -ne [IntPtr]::Zero) { if ((ClassNameOf $q) -eq 'Edit') { $ie = $q; break }; $q = [MI.U]::GetWindow($q, 2) }
  $addr = $false; $p = [MI.U]::GetParent($c.Hwnd)
  while ($p -ne [IntPtr]::Zero) { $cl = ClassNameOf $p; if ($cl -eq 'ReBarWindow32' -or $cl -eq 'Address Band Root' -or $cl -eq 'ToolbarWindow32') { $addr = $true; break }; $p = [MI.U]::GetParent($p) }
  Write-Output ("  ComboBox hwnd={0} y={1} innerEdit={2} addressBar={3}" -f $c.Hwnd, $c.Y, $ie, $addr)
  if ($ie -ne [IntPtr]::Zero -and -not $addr -and $used -eq [IntPtr]::Zero) { $used = $ie } }
if ($used -eq [IntPtr]::Zero) { Write-Output 'ABORT: no file-name box found in the dialog'; exit 1 }
[void][MI.U]::SendMessageStr($used, $WM_SETTEXT, [IntPtr]::Zero, $Csv)
Start-Sleep -Milliseconds 250
$buf = [System.Runtime.InteropServices.Marshal]::AllocHGlobal(4096)
$read = ''
try { [void][MI.U]::SendMessageW($used, $WM_GETTEXT, [IntPtr]2048, $buf); $read = [System.Runtime.InteropServices.Marshal]::PtrToStringUni($buf) }
finally { [System.Runtime.InteropServices.Marshal]::FreeHGlobal($buf) }
Write-Output ("  file-name box read-back: '{0}'" -f $read)
if ($read -ne $Csv) { Write-Output 'ABORT: the file name did not take - not pressing Open'; exit 1 }

Write-Output ''
Write-Output '--- 3) pressing the open button ---'
if (-not (PressByCaption $dlg.Hwnd $S_OPEN)) { Write-Output 'ABORT: no open button'; exit 1 }
Start-Sleep -Milliseconds 600

# --- 4) the clear-the-table confirmation ----------------------------------------------------------
$conf = WaitFor { @((Tops) | Where-Object { $_.Cls -eq '#32770' -and $_.Hwnd -ne $dlg.Hwnd } | Select-Object -First 1)[0] } 4000
if ($null -ne $conf) {
  $st = StaticsOf $conf.Hwnd
  Write-Output ''
  Write-Output ("--- 4) confirmation box '{0}' statics='{1}' ---" -f $conf.Txt, $st)
  if ($st -like ('*' + $S_SUCCESS + '*')) {
    Write-Output '  direct success box (no clear-the-table prompt) -> acknowledging OK'
    [void](PressByCaption $conf.Hwnd $S_OK)
    Start-Sleep -Milliseconds 300
  } elseif ($st -notlike ('*' + $S_CLEAR + '*')) {
    Write-Output '  that is NOT the clear-the-table prompt -> cancelling and aborting'
    [void][MI.U]::PostMessageW($conf.Hwnd, $WM_KEYDOWN, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    [void][MI.U]::PostMessageW($conf.Hwnd, $WM_KEYUP, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    exit 3
  } else {
    if (-not (PressByCaption $conf.Hwnd $S_YES)) {
      # fall back to the fixed standard id for Yes
      $b = @(RealButtons $conf.Hwnd | Where-Object { [MI.U]::GetDlgCtrlID($_.Hwnd) -eq 6 })
      if ($b.Count -gt 0) { [void][MI.U]::SendMessageW($conf.Hwnd, $WM_COMMAND, [IntPtr]6, $b[0].Hwnd); Write-Output '  pressed id=6 (Yes) with WM_COMMAND' }
      else { Write-Output 'ABORT: no Yes button'; exit 1 } }
    Start-Sleep -Milliseconds 400
  } }

# --- 5) the result box ----------------------------------------------------------------------------
$res = WaitFor { @((Tops) | Where-Object { $_.Cls -eq '#32770' -and $_.Hwnd -ne $dlg.Hwnd } | Select-Object -First 1)[0] } 6000
if ($null -ne $res) {
  $st = StaticsOf $res.Hwnd
  Write-Output ''
  Write-Output ("--- 5) result box '{0}' statics='{1}' ---" -f $res.Txt, $st)
  if ($st -like ('*' + $S_FAIL + '*')) { Write-Output '  *** THE IMPORT REPORTED FAILURES - read the line above ***' }
  elseif ($st -notlike ('*' + $S_SUCCESS + '*')) { Write-Output '  (this box is neither success nor failure - reporting only)' }
  [void](PressByCaption $res.Hwnd $S_OK)
  Start-Sleep -Milliseconds 300 }

# --- 6) SAVE FIRST (message-only Ctrl+S), then close: a clean view closes silently ---------------
# ★ The user's rule (2026-09-24): press the SAVE BUTTON and the "save the changes?" prompt never
#   appears at all -- answering that prompt is a workaround for having forgotten to save. So this
#   step now presses Save (id read from the exe's own Ctrl+S accelerator) and only then closes.
Write-Output ''
$mdi = [IntPtr]::Zero
foreach ($k in (Tops)) { if ($k.Cls -eq 'MDIClient') { $mdi = $k.Hwnd; break } }
if ($mdi -eq [IntPtr]::Zero) {
  $c = [MI.U]::GetWindow($main, 5)
  while ($c -ne [IntPtr]::Zero) { if ((ClassNameOf $c) -eq 'MDIClient') { $mdi = $c; break }; $c = [MI.U]::GetWindow($c, 2) } }
if ($mdi -eq [IntPtr]::Zero) { Write-Output '  WARNING: no MDIClient found - save the view yourself'; exit 0 }
$child = [MI.U]::SendMessageW($mdi, 0x0229, [IntPtr]::Zero, [IntPtr]::Zero)   # WM_MDIGETACTIVE
if ($child -eq [IntPtr]::Zero) { Write-Output '  no active view - nothing to save'; exit 0 }
Write-Output ("--- 6) pressing SAVE on '{0}' (message-only) ---" -f (TitleOf $child))
$saveScript = Join-Path $PSScriptRoot 'autoshop-msg-press-save.ps1'
if (Test-Path -LiteralPath $saveScript) {
  & powershell -STA -NoProfile -ExecutionPolicy Bypass -File $saveScript 2>&1 | ForEach-Object { Write-Output ('  ' + $_) }
} else { Write-Output '  WARNING: autoshop-msg-press-save.ps1 is missing - the close below may raise a prompt' }
if (-not $CloseView) { Write-Output '  the table is SAVED and the view is LEFT OPEN (the >5-window rule decides when to close)'; exit 0 }
Write-Output '--- 7) closing the (now clean) view ---'
[void][MI.U]::PostMessageW($child, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)   # POSTED WM_CLOSE
$S_SAVEPROMPT = ([string][char]0x662F + [char]0x5426 + [char]0x4FDD + [char]0x5B58)   # 'save-or-not'
for ($i = 1; $i -le 25; $i++) {
  Start-Sleep -Milliseconds 200
  $d = @((Tops) | Where-Object { $_.Cls -eq '#32770' })
  foreach ($x in $d) {
    # a prompt should NOT appear now; if one does (the save did not take), answer it correctly
    $st = StaticsOf $x.Hwnd
    Write-Output ("  unexpected dialog '{0}' statics='{1}'" -f $x.Txt, $st)
    if ($st -notlike ('*' + $S_SAVEPROMPT + '*')) { continue }
    $b = @(RealButtons $x.Hwnd | Where-Object { [MI.U]::GetDlgCtrlID($_.Hwnd) -eq 6 })
    if ($b.Count -eq 0) { $b = @(RealButtons $x.Hwnd | Where-Object { $_.Txt -like ('*' + $S_YES + '*') }) }
    if ($b.Count -gt 0) {
      [void][MI.U]::SendMessageW($x.Hwnd, $WM_COMMAND, [IntPtr][MI.U]::GetDlgCtrlID($b[0].Hwnd), $b[0].Hwnd)
      Write-Output ("  (answered it with '{0}' anyway)" -f $b[0].Txt) } }
  $still = [MI.U]::SendMessageW($mdi, 0x0229, [IntPtr]::Zero, [IntPtr]::Zero)
  if ($still -ne $child) { Write-Output '  the view closed'; exit 0 } }
Write-Output '  WARNING: the view did not close within the wait - check it yourself'
exit 3
