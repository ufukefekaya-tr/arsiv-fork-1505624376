# Message-only EXPORT of a whole variable table from an OPEN table view in AutoShop.
# Zero real mouse events, zero keystrokes, no clipboard, no foreground stealing.
#
# Chain (every step verified before the next one runs):
#   1. WM_CONTEXTMENU posted to the view's grid -> the self-drawn popup opens
#   2. popup height must be one of the measured layouts, then the export(X) row gets a posted click
#      at popup + (100, 394)   -- MEASURED, identical in both known layouts:
#          GVL table 219x632 and FB-instance table 219x476  (row pitch 26, import is +420)
#   3. the Save-As dialog: the file-name box is the ComboBox with a real inner Edit and NO
#      ReBar/"Address Band Root" ancestor; the path goes in with WM_SETTEXT and is read back
#   4. the Save button (id 1), the optional overwrite prompt (title = confirm-save-as, Yes button) and
#      the result box are all pressed with WM_COMMAND; the result text is checked for success/failure
#   5. the written file is verified on disk (existence + size + timestamp)
#
# ★ Only for CALIBRATION exports (see the rules): those go to a probe folder, never into the mirror.
# KEEP THIS FILE PURE ASCII. No helper may be named 'LP' or 'Cls' (both are built-in aliases).
param(
  [Parameter(Mandatory = $true)][string]$Block,     # the OPEN view's title, e.g. GVL_SYS
  [Parameter(Mandatory = $true)][string]$Csv,       # target file (full path)
  [int]$RowOffsetX = 100,
  [int]$RowOffsetY = 394,
  [int[]]$KnownHeights = @(632, 476),
  [int]$HTol = 12,
  [int]$CommandId = 0,     # optional direct WM_COMMAND id (e.g. 0x819E for soft element table export)
  [switch]$KeepTarget      # TEST ONLY: keep an existing target so the overwrite prompt really appears
)
$ErrorActionPreference = 'Stop'
$__ensure = Join-Path $PSScriptRoot 'autoshop-msg-ensure.ps1'
if (Test-Path -LiteralPath $__ensure) { . $__ensure; Ensure-AutoShopWindow }
# ★ 2026-09-25 (live, found by the user asking "why is the dialog showing a path that does not exist"):
#   AutoShop's "save as" REFUSES a path whose parent folder is missing -- it pops a modal
#   "path does not exist" box, the chain stalls, the MCP call times out and the caller is left with a
#   zombie process plus two stacked dialogs. Create the folder ourselves BEFORE touching the menu.
$csvDir = Split-Path -Parent $Csv
if ($csvDir -and -not (Test-Path -LiteralPath $csvDir)) {
  try {
    [void](New-Item -ItemType Directory -Force -Path $csvDir)
    Write-Output ("  created the target directory: " + $csvDir) }
  catch {
    Write-Output ("ABORT: cannot create the target directory: " + $csvDir + " -- " + $_.Exception.Message)
    exit 2 } }
# ★ 2026-09-25 (user's rule: "if the same path already has a file with the same name, the prompt is
#   GUARANTEED to appear"): do not fight that prompt -- REMOVE the collision first. The old file is
#   RENAMED (never deleted) and the path is printed, so the save-as has nothing to overwrite and the
#   prompt cannot appear at all. `-KeepTarget` skips this, only to exercise the prompt path in tests.
if ((Test-Path -LiteralPath $Csv) -and -not $KeepTarget) {
  $stash = $Csv + '.prev-' + (Get-Date).ToString('HHmmss')
  try {
    Move-Item -LiteralPath $Csv -Destination $stash -Force
    Write-Output ("  moved the existing target aside -> " + $stash + "   (no overwrite prompt can appear)") }
  catch {
    Write-Output ("ABORT: cannot move the existing target aside: " + $_.Exception.Message)
    exit 2 } }
Add-Type -Namespace ME -Name U -MemberDefinition @'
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
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageStr(IntPtr h, uint m, IntPtr w, string l);
'@
$WM_MOUSEMOVE = 0x0200; $WM_LBUTTONDOWN = 0x0201; $WM_LBUTTONUP = 0x0202
$WM_CONTEXTMENU = 0x007B; $WM_KEYDOWN = 0x0100; $WM_KEYUP = 0x0101
$script:StartedAt = Get-Date   # step 6b looks for exports written after this moment
$WM_COMMAND = 0x0111; $WM_SETTEXT = 0x000C; $WM_GETTEXT = 0x000D; $VK_ESCAPE = 0x1B

function ClassNameOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][ME.U]::GetClassNameW($h, $b, 256); $b.ToString().Trim() }
function TitleOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][ME.U]::GetWindowTextW($h, $b, 512); $b.ToString() }
function RectOf([IntPtr]$h) { $r = New-Object ME.U+RECT; [void][ME.U]::GetWindowRect($h, [ref]$r); return $r }
function MakeLParam([int]$x, [int]$y) { return [IntPtr]((($y -band 0xFFFF) -shl 16) -bor ($x -band 0xFFFF)) }
function Tops {
  $l = New-Object System.Collections.ArrayList
  $cb = [ME.U+EnumProc]{ param($h, $p)
    if ([ME.U]::IsWindowVisible($h)) { $r = RectOf $h
      [void]$l.Add([pscustomobject]@{ Hwnd = $h; Cls = (ClassNameOf $h); Txt = (TitleOf $h); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) }) }
    return $true }
  [void][ME.U]::EnumWindows($cb, [IntPtr]::Zero)
  return $l }
function KidsOf([IntPtr]$parent) {
  $l = New-Object System.Collections.ArrayList
  $stack = New-Object System.Collections.Stack
  $stack.Push($parent)
  while ($stack.Count -gt 0) {
    $h = $stack.Pop()
    $c = [ME.U]::GetWindow($h, 5)
    while ($c -ne [IntPtr]::Zero) {
      $r = RectOf $c
      [void]$l.Add([pscustomobject]@{ Hwnd = $c; Cls = (ClassNameOf $c); Txt = (TitleOf $c); Vis = [ME.U]::IsWindowVisible($c); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) })
      $stack.Push($c)
      $c = [ME.U]::GetWindow($c, 2) } }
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
  $pt = New-Object ME.U+POINT; $pt.X = $sx; $pt.Y = $sy
  $hwnd = [ME.U]::WindowFromPoint($pt)
  if ($hwnd -eq [IntPtr]::Zero) { Write-Output ("  ABORT: WindowFromPoint({0},{1}) found nothing" -f $sx, $sy); return $false }
  $cls = ClassNameOf $hwnd
  Write-Output ("  WindowFromPoint({0},{1}) -> hwnd={2} class='{3}'" -f $sx, $sy, $hwnd, $cls)
  if ($cls -notlike 'Afx:*') { Write-Output '  ABORT: not inside an Afx popup'; return $false }
  $c = New-Object ME.U+POINT; $c.X = $sx; $c.Y = $sy
  [void][ME.U]::ScreenToClient($hwnd, [ref]$c)
  [void][ME.U]::PostMessageW($hwnd, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 140
  [void][ME.U]::PostMessageW($hwnd, $WM_LBUTTONDOWN, [IntPtr]1, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 90
  [void][ME.U]::PostMessageW($hwnd, $WM_LBUTTONUP, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  return $true }
function StaticsOf([IntPtr]$dlg) { return ((@(KidsOf $dlg | Where-Object { $_.Cls -eq 'Static' -and $_.Txt -ne '' } | ForEach-Object { $_.Txt })) -join ' | ') }
function RealButtons([IntPtr]$dlg) { return @(KidsOf $dlg | Where-Object { $_.Cls -eq 'Button' -and $_.Vis -and $_.W -gt 0 -and $_.H -gt 0 }) }
function PressByCaption([IntPtr]$dlg, [string]$want) {
  $btnFile = Join-Path $PSScriptRoot 'autoshop-btn.ps1'
  foreach ($b in (RealButtons $dlg)) {
    if ($b.Txt -like ('*' + $want + '*')) {
      # ★ 2026-09-25 (first-time caller on AutoShop 4.12): the overwrite prompt's buttons report
      #   GetDlgCtrlID() == 0, so WM_COMMAND(0) was a no-op and the box stayed on screen while the
      #   script printed success -- the caller then saw a bogus "target file does not exist".
      #   Press-DialogButton escalates WM_COMMAND -> BM_CLICK -> posted mouse and says which rung won.
      if (Test-Path -LiteralPath $btnFile) {
        . $btnFile
        $r = Press-DialogButton -Dialog $dlg -Button $b.Hwnd -Id ([ME.U]::GetDlgCtrlID($b.Hwnd))
        Write-Output ("  pressed '{0}' (id={1}) via {2}" -f $b.Txt, [ME.U]::GetDlgCtrlID($b.Hwnd), $r.Rung)
        return $r.Ok }
      [void][ME.U]::PostMessageW($dlg, $WM_COMMAND, [IntPtr][ME.U]::GetDlgCtrlID($b.Hwnd), $b.Hwnd)
      Start-Sleep -Milliseconds 400
      Write-Output ("  pressed '{0}' (id={1}) with posted WM_COMMAND" -f $b.Txt, [ME.U]::GetDlgCtrlID($b.Hwnd))
      return (-not [ME.U]::IsWindowVisible($dlg)) } }
  return $false }

$S_SAVE = ([string][char]0x4FDD + [char]0x5B58)                                                    # save
$S_SAVEAS = ([string][char]0x53E6 + [char]0x5B58 + [char]0x4E3A)                                   # save-as (title of the file dialog)
$S_CONFIRM = ([string][char]0x786E + [char]0x8BA4 + [char]0x53E6 + [char]0x5B58 + [char]0x4E3A)     # confirm save-as (overwrite prompt)
$S_YES = ([string][char]0x662F)                                                                    # yes
$S_OK = ([string][char]0x786E + [char]0x5B9A)                                                      # OK
$S_SUCCESS = ([string][char]0x5BFC + [char]0x51FA + [char]0x6570 + [char]0x636E + [char]0x6210 + [char]0x529F)   # export-succeeded
$S_FAIL = ([string][char]0x5931 + [char]0x8D25)                                                    # failed

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = $proc.MainWindowHandle
Write-Output ("frame hwnd={0}  title='{1}'" -f $main, $proc.MainWindowTitle)
Write-Output 'NOTE: no real input is used anywhere in this script.'

$script:hit = [IntPtr]::Zero
$cb = [ME.U+EnumProc]{ param($h, $p) if ((TitleOf $h) -eq $Block) { $script:hit = $h; return $false }; return $true }
[void][ME.U]::EnumChildWindows($main, $cb, [IntPtr]::Zero)
if ($script:hit -eq [IntPtr]::Zero) { Write-Output ("ABORT: no open view titled '{0}'" -f $Block); exit 1 }
$grid = $null
foreach ($k in (KidsOf $script:hit)) { if ($k.Cls -like 'VSFlexGrid*' -and $k.Vis -and $k.W -gt 50) { $grid = $k; break } }
if ($null -eq $grid) { Write-Output ("ABORT: no visible grid inside '{0}'" -f $Block); exit 1 }
Write-Output ("view '{0}' hwnd={1};  grid hwnd={2} rect=[{3},{4} {5}x{6}]" -f $Block, $script:hit, $grid.Hwnd, $grid.X, $grid.Y, $grid.W, $grid.H)
if (Test-Path -LiteralPath $Csv) { Write-Output ("  note: the target already exists ({0} B) - the overwrite prompt is expected" -f (Get-Item -LiteralPath $Csv).Length) }

if ($CommandId -gt 0) {
  Write-Output ''
  Write-Output ("--- 1) posting WM_COMMAND 0x{0:X4} to main frame ---" -f $CommandId)
  [void][ME.U]::PostMessageW($main, $WM_COMMAND, [IntPtr]$CommandId, [IntPtr]::Zero)
} else {
  $gx = $grid.X + [int]($grid.W / 2)
  $gy = $grid.Y + 60
  if ($gy -gt ($grid.Y + $grid.H - 10)) { $gy = $grid.Y + [int]($grid.H / 2) }
  Write-Output ''
  Write-Output ("--- 1) posting WM_CONTEXTMENU to the grid at ({0},{1}) ---" -f $gx, $gy)
  [void][ME.U]::PostMessageW($grid.Hwnd, $WM_CONTEXTMENU, $grid.Hwnd, (MakeLParam $gx $gy))
  $pop = WaitFor { FindPopup $main } 2500
  if ($null -eq $pop) { Write-Output 'ABORT: the popup did not open'; exit 3 }
  Write-Output ("  popup hwnd={0} size={1}x{2} at {3},{4}" -f $pop.Hwnd, $pop.W, $pop.H, $pop.X, $pop.Y)
  $ok = $false
  # ★ per-layout table, CLOSEST match (2026-09-25, measured live on V4.11.0.5 / test111):
  #   a SHORTER table's menu has fewer rows ABOVE the export/import pair, so one flat +394 is WRONG for
  #   it. Live proof: on the struct-editor menu (219x442) the old flat +394 landed on the IMPORT row and
  #   opened the "open" dialog instead of "save as". The import tool has had this table for a while; the
  #   export tool did not. Row = import row - 26 (row pitch 26, verified):
  #     632 (GVL)         export +394  (import +420)   <- measured, many successful exports
  #     476 (FB instance) export +394  (import +420)   <- same top rows as the GVL menu
  #     442 (struct)      export +360  (import +386)   <- from the import tool's closest-match table
  #     512 (FB/FC vars)  export +430  (import +456)   <- old real-input tool: MenuOffsetY 430 @ 512
  $layouts = @(
    [pscustomobject]@{ H = 632; Row = 394 },
    [pscustomobject]@{ H = 476; Row = 394 },
    [pscustomobject]@{ H = 442; Row = 360 },
    [pscustomobject]@{ H = 512; Row = 430 })
  $best = $null; $bestD = [int]::MaxValue
  foreach ($l in $layouts) {
    $d = [Math]::Abs($pop.H - $l.H)
    if ($d -lt $bestD) { $bestD = $d; $best = $l } }
  if ($null -ne $best -and $bestD -le $HTol) {
    $ok = $true
    $RowOffsetY = $best.Row
    Write-Output ("  layout {0} -> export row at +{1}  (closest of {2} known layouts)" -f $pop.H, $RowOffsetY, $layouts.Count) }
  if (-not $ok) {
    Write-Output ("  layout height {0} is not in the measured set [{1}] -> cancelling, nothing clicked" -f $pop.H, ($KnownHeights -join ','))
    for ($i = 0; $i -lt 3; $i++) {
      [void][ME.U]::PostMessageW($pop.Hwnd, $WM_KEYDOWN, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
      [void][ME.U]::PostMessageW($pop.Hwnd, $WM_KEYUP, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
      Start-Sleep -Milliseconds 200
      if (-not [ME.U]::IsWindowVisible($pop.Hwnd)) { break } }
    exit 3 }
  Write-Output ("  layout accepted ({0}px); clicking the export row at popup + ({1},{2})" -f $pop.H, $RowOffsetX, $RowOffsetY)
  if (-not (PostClickAt ($pop.X + $RowOffsetX) ($pop.Y + $RowOffsetY))) { exit 1 }
}

$dlg = WaitFor { @((Tops) | Where-Object { $_.Cls -eq '#32770' -and $_.Txt -eq $S_SAVEAS } | Select-Object -First 1)[0] } 5000
if ($null -eq $dlg) {
  $titles = @((Tops) | Where-Object { $_.Cls -eq '#32770' } | ForEach-Object { $_.Txt }) -join '/'
  Write-Output ("ABORT: expected the save-as dialog, got [{0}] - the wrong menu row was probably clicked" -f $titles)
  exit 3 }
Write-Output ''
Write-Output ("--- 2) save-as dialog hwnd={0} ---" -f $dlg.Hwnd)

# the file-name box: a ComboBox with a real inner Edit and no address-bar ancestor
$used = [IntPtr]::Zero
foreach ($c in (KidsOf $dlg.Hwnd | Where-Object { $_.Cls -eq 'ComboBox' } | Sort-Object Y)) {
  $ie = [IntPtr]::Zero
  $q = [ME.U]::GetWindow($c.Hwnd, 5)
  while ($q -ne [IntPtr]::Zero) { if ((ClassNameOf $q) -eq 'Edit') { $ie = $q; break }; $q = [ME.U]::GetWindow($q, 2) }
  $addr = $false; $p = [ME.U]::GetParent($c.Hwnd)
  while ($p -ne [IntPtr]::Zero) { $cl = ClassNameOf $p; if ($cl -eq 'ReBarWindow32' -or $cl -eq 'Address Band Root' -or $cl -eq 'ToolbarWindow32') { $addr = $true; break }; $p = [ME.U]::GetParent($p) }
  Write-Output ("  ComboBox hwnd={0} y={1} innerEdit={2} addressBar={3}" -f $c.Hwnd, $c.Y, $ie, $addr)
  if ($ie -ne [IntPtr]::Zero -and -not $addr -and $used -eq [IntPtr]::Zero) { $used = $ie } }
if ($used -eq [IntPtr]::Zero) { Write-Output 'ABORT: no file-name box found'; exit 1 }
[void][ME.U]::SendMessageStr($used, $WM_SETTEXT, [IntPtr]::Zero, $Csv)
Start-Sleep -Milliseconds 250
$buf = [System.Runtime.InteropServices.Marshal]::AllocHGlobal(4096)
$read = ''
try { [void][ME.U]::SendMessageW($used, $WM_GETTEXT, [IntPtr]2048, $buf); $read = [System.Runtime.InteropServices.Marshal]::PtrToStringUni($buf) }
finally { [System.Runtime.InteropServices.Marshal]::FreeHGlobal($buf) }
Write-Output ("  file-name read-back: '{0}'" -f $read)
if ($read -ne $Csv) { Write-Output 'ABORT: the path did not take - not pressing Save'; exit 1 }

Write-Output ''
Write-Output '--- 3) pressing save ---'
if (-not (PressByCaption $dlg.Hwnd $S_SAVE)) {
  $b = @(RealButtons $dlg.Hwnd | Where-Object { [ME.U]::GetDlgCtrlID($_.Hwnd) -eq 1 })
  if ($b.Count -gt 0) { [void][ME.U]::PostMessageW($dlg.Hwnd, $WM_COMMAND, [IntPtr]1, $b[0].Hwnd); Write-Output '  pressed id=1 with posted WM_COMMAND' }
  else { Write-Output 'ABORT: no Save button'; exit 1 } }
Start-Sleep -Milliseconds 700

# --- 4) after pressing save: answer EVERY dialog that shows up, until nothing new appears --------
# ★ user's rule (2026-09-25): do NOT hunt for one particular title. The overwrite prompt and the
#   result box can even share a title, and the prompt is a Vista task dialog (DirectUI buttons with
#   control id 0), so a title match is unreliable. Instead: WATCH FOR NEW DIALOGS and answer each by
#   what it actually is:
#     * result box      -> has Static text 导出数据成功！/失败 -> press 确定
#     * overwrite prompt-> title 确认另存为 and NO Static text  -> press 是   (user-authorised)
#     * anything else   -> leave it alone, report it, keep going (never guess)
#   Every press goes through autoshop-btn.ps1 = posted messages only, so nothing can block.
$seen = @{}
$saveAs = $dlg.Hwnd
$resultText = ''
$deadline = (Get-Date).AddMilliseconds(25000)
while ((Get-Date) -lt $deadline) {
  $dlgs = @((Tops) | Where-Object { $_.Cls -eq '#32770' })
  $new = @($dlgs | Where-Object { $_.Hwnd -ne $saveAs -and -not $seen.ContainsKey([string]$_.Hwnd) })
  if ($new.Count -eq 0) {
    if (-not [ME.U]::IsWindowVisible($saveAs)) { break }     # save-as is gone and nothing new showed up
    Start-Sleep -Milliseconds 250
    continue }
  foreach ($d in $new) {
    $seen[[string]$d.Hwnd] = $true
    $st = StaticsOf $d.Hwnd
    $isResult = ($st -like ('*' + $S_SUCCESS + '*')) -or ($st -like ('*' + $S_FAIL + '*'))
    if ($isResult) {
      Write-Output ''
      Write-Output ("--- result box '{0}' statics='{1}' ---" -f $d.Txt, $st)
      if ($st -like ('*' + $S_FAIL + '*')) { Write-Output '  *** THE EXPORT REPORTED FAILURES ***' }
      $resultText = $st
      [void](PressByCaption $d.Hwnd $S_OK) }
    elseif ($d.Txt -eq $S_CONFIRM) {
      Write-Output ''
      Write-Output ("--- overwrite prompt '{0}' (statics='{1}') -> pressing the YES button ---" -f $d.Txt, $st)
      if (-not (PressByCaption $d.Hwnd $S_YES)) { Write-Output '  WARNING: could not press YES on the overwrite prompt - it may still be on screen' } }
    else {
      Write-Output ''
      Write-Output ("--- dialog '{0}' statics='{1}' -> NOT recognised, left alone ---" -f $d.Txt, $st) } }
}
if ($resultText -ne '') { Write-Output ("  result text: {0}" -f $resultText) }

# --- 6) verify on disk ----------------------------------------------------------------------------
Write-Output ''
$left = @((Tops) | Where-Object { $_.Cls -eq '#32770' })
if ($left.Count -gt 0) { Write-Output ("  WARNING: {0} dialog(s) still open: {1}" -f $left.Count, (($left | ForEach-Object { $_.Txt }) -join '/')) }
if (Test-Path -LiteralPath $Csv) {
  $fi = Get-Item -LiteralPath $Csv
  # ★ 2026-09-25: mere existence is NOT proof -- with a stale file at the target the old code reported
  #   success while nothing had been written (the overwrite prompt was still on screen). Demand a FRESH
  #   write: the file must be newer than the moment this script started.
  if ($fi.LastWriteTime -lt $script:StartedAt.AddSeconds(-2)) {
    Write-Output ("  NOTE: the target exists but was NOT (re)written: {0}  {1} B  {2} -- looking for a fresh export elsewhere" -f $fi.Name, $fi.Length, $fi.LastWriteTime.ToString('HH:mm:ss')) }
  else {
    Write-Output ("RESULT: wrote '{0}'  {1} B  {2}" -f $fi.Name, $fi.Length, $fi.LastWriteTime.ToString('HH:mm:ss'))
    exit 0 } }

# --- 6b) NOT THERE? then the file went somewhere else ---------------------------------------------
# AutoShop 4.12 IGNORES the path typed into "save as": the export lands in the directory AutoShop used
# last, named after the TABLE, and it also drops a <table>_new.csv (UTF-16LE + TAB) next to it.
# So "target file does not exist" is NOT proof of failure (measured by the 4.12 caller). Search the
# candidate roots for a FRESH <view>*.csv and bring it to the requested path (converting UTF-16LE).
$viewLeaf = ($Block -split '[\\/]')[-1]
$roots = New-Object System.Collections.ArrayList
foreach ($r in @((Split-Path -Parent $Csv), (Join-Path $env:TEMP 'as-tmp'), (Join-Path $env:TEMP 'as-tmp\tbl'),
                 $env:TEMP, [Environment]::GetFolderPath('Desktop'),
                 (Join-Path ([Environment]::GetFolderPath('UserProfile')) 'halness'),
                 (Split-Path -Parent (Split-Path -Parent $Csv)))) {
  if ($r -and (Test-Path -LiteralPath $r) -and -not ($roots -contains $r)) { [void]$roots.Add($r) } }
$since = $script:StartedAt
if (-not $since) { $since = (Get-Date).AddMinutes(-10) }
$found = @()
foreach ($r in $roots) {
  $found += @(Get-ChildItem -LiteralPath $r -Recurse -Depth 2 -File -Filter ($viewLeaf + '*.csv') -ErrorAction SilentlyContinue |
              Where-Object { $_.LastWriteTime -ge $since -and $_.FullName -ne $Csv }) }
if ($found.Count -gt 0) {
  $pick = ($found | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
  Write-Output ("  NOTE: the tool did not write '{0}' - found a FRESH export instead: {1} ({2} B)" -f $Csv, $pick.FullName, $pick.Length)
  foreach ($f in $found) { Write-Output ("        candidate: {0}  {1} B  {2}" -f $f.FullName, $f.Length, $f.LastWriteTime.ToString('HH:mm:ss')) }
  $all = [System.IO.File]::ReadAllBytes($pick.FullName)
  $isUtf16 = ($all.Length -ge 2 -and $all[0] -eq 0xFF -and $all[1] -eq 0xFE)
  $txt = if ($isUtf16) { [System.IO.File]::ReadAllText($pick.FullName, [System.Text.Encoding]::Unicode) }
         else { [System.IO.File]::ReadAllText($pick.FullName, (New-Object System.Text.UTF8Encoding($false, $false))) }
  if (-not $isUtf16) {
    # GBK (or already UTF-8): re-read as GBK to be safe, then always write the mirror format (GBK+comma)
    try { $txt = [System.IO.File]::ReadAllText($pick.FullName, [System.Text.Encoding]::GetEncoding(936)) } catch { } }
  if ($isUtf16) { $txt = $txt -replace "`t", ',' }   # the _new.csv variant is TAB separated
  [System.IO.File]::WriteAllBytes($Csv, ([System.Text.Encoding]::GetEncoding(936)).GetBytes($txt))
  $fi = Get-Item -LiteralPath $Csv
  Write-Output ("RESULT: recovered from the AutoShop-remembered directory -> wrote '{0}'  {1} B  ({2} source)" -f $fi.Name, $fi.Length, $(if ($isUtf16) { 'UTF-16LE/>_new.csv' } else { 'as-is' }))
  exit 0 }
Write-Output ("RESULT: the target file does not exist: {0}" -f $Csv)
exit 3
