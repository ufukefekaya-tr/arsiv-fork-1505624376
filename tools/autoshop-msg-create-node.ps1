# Message-only CREATE of a project-tree node (subprogram / program) in AutoShop.
# No real mouse, no keystrokes, no foreground steal.
#
# Flow (every step verified):
#   1. the parent folder node (e.g. the program-blocks folder) is located by NAME through MSAA
#   2. its context menu is opened with a POSTED WM_CONTEXTMENU; the popup SIZE must match the
#      measured layout for that folder before anything is clicked
#        measured 2026-09-24: program-blocks -> popup 165x116, the new-item row at + (100, 72)
#   3. the new-item row is clicked with POSTED mouse messages -> the New dialog appears
#   4. the name is written into its Edit with WM_SETTEXT (read back), the language combo is set with
#      CB_SETCURSEL, and OK is pressed with WM_COMMAND
#   5. the new node is verified by an accName sweep, and the id cache is dropped
#
# Only folders whose menu layout has been MEASURED are supported; anything else aborts without
# clicking. KEEP THIS FILE PURE ASCII. No helper may be named 'LP' or 'Cls'.
param(
  [string]$Folder = '',            # '' = pick the folder from -Kind (program folder for a subprogram)
  [Parameter(Mandatory = $true)][string]$Name,
  [ValidateSet('subprogram', 'program', 'struct', 'fb', 'gvl', 'enum')][string]$Kind = 'subprogram',
  [int]$LangIndex = 1,             # 1 = structured text (LiteST), measured
  [switch]$KeepView                # do not close the new view
)
$ErrorActionPreference = 'Stop'
$__ensure = Join-Path $PSScriptRoot 'autoshop-msg-ensure.ps1'
if (Test-Path -LiteralPath $__ensure) { . $__ensure; Ensure-AutoShopWindow }
$__shared = Join-Path $PSScriptRoot 'autoshop-shared.ps1'
if (Test-Path -LiteralPath $__shared) { . $__shared }

if (-not ('MC.U' -as [type])) {
Add-Type -Namespace MC -Name U -MemberDefinition @'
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
[DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);
[DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
[DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="PostMessageW")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageStr(IntPtr h, uint m, IntPtr w, string l);
[DllImport("user32.dll")] public static extern IntPtr SendMessageTimeoutW(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint t, out IntPtr r);
'@
}
if (-not ('MC.A' -as [type])) {
Add-Type -Namespace MC -Name A -MemberDefinition @'
[DllImport("oleacc.dll")] public static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] ref object acc);
'@
}
$WM_MOUSEMOVE = 0x0200; $WM_LBUTTONDOWN = 0x0201; $WM_LBUTTONUP = 0x0202
$WM_CONTEXTMENU = 0x007B; $WM_COMMAND = 0x0111; $WM_SETTEXT = 0x000C; $WM_GETTEXT = 0x000D
$WM_KEYDOWN = 0x0100; $WM_KEYUP = 0x0101; $CB_SETCURSEL = 0x014E; $VK_ESCAPE = 0x1B
# Chinese must be built from [char] codes: this file is BOM-less and PS 5.1 would read a CJK literal
# as ANSI garbage -- that mistake broke this very file on 2026-09-24.
$FOLDER_PROGRAM = ([string][char]0x7A0B + [char]0x5E8F + [char]0x5757)   # 'program blocks' folder

function ClassNameOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 256; [void][MC.U]::GetClassNameW($h, $b, 256); $b.ToString().Trim() }
function TitleOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][MC.U]::GetWindowTextW($h, $b, 512); $b.ToString() }
function RectOf([IntPtr]$h) { $r = New-Object MC.U+RECT; [void][MC.U]::GetWindowRect($h, [ref]$r); return $r }
function MakeLParam([int]$x, [int]$y) { return [IntPtr]((($y -band 0xFFFF) -shl 16) -bor ($x -band 0xFFFF)) }
function Tops {
  $l = New-Object System.Collections.ArrayList
  $cb = [MC.U+EnumProc]{ param($h, $p)
    if ([MC.U]::IsWindowVisible($h)) { $r = RectOf $h
      [void]$l.Add([pscustomobject]@{ Hwnd = $h; Cls = (ClassNameOf $h); Txt = (TitleOf $h); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) }) }
    return $true }
  [void][MC.U]::EnumWindows($cb, [IntPtr]::Zero)
  return $l }
function KidsOf([IntPtr]$parent) {
  $l = New-Object System.Collections.ArrayList
  $stack = New-Object System.Collections.Stack
  $stack.Push($parent)
  while ($stack.Count -gt 0) {
    $h = $stack.Pop()
    $c = [MC.U]::GetWindow($h, 5)
    while ($c -ne [IntPtr]::Zero) {
      $r = RectOf $c
      [void]$l.Add([pscustomobject]@{ Hwnd = $c; Cls = (ClassNameOf $c); Txt = (TitleOf $c); Vis = [MC.U]::IsWindowVisible($c); X = $r.L; Y = $r.T; W = ($r.R - $r.L); H = ($r.B - $r.T) })
      $stack.Push($c)
      $c = [MC.U]::GetWindow($c, 2) } }
  return $l }
function FindPopup([IntPtr]$main) {
  foreach ($t in (Tops)) {
    if ($t.Hwnd -eq $main) { continue }
    if ($t.Cls -notlike 'Afx:*') { continue }
    if ($t.W -lt 60 -or $t.H -lt 60 -or $t.W -gt 600 -or $t.H -gt 800) { continue }
    $kid = @(KidsOf $t.Hwnd | Where-Object { $_.Cls -like 'Afx:ToolBar*' -and $_.Vis })
    if ($kid.Count -gt 0) { return $t } }
  return $null }
function PostClickAt([int]$sx, [int]$sy) {
  $pt = New-Object MC.U+POINT; $pt.X = $sx; $pt.Y = $sy
  $hwnd = [MC.U]::WindowFromPoint($pt)
  if ($hwnd -eq [IntPtr]::Zero) { Write-Output ("  ABORT: WindowFromPoint({0},{1}) found nothing" -f $sx, $sy); return $false }
  $cls = ClassNameOf $hwnd
  Write-Output ("  WindowFromPoint({0},{1}) -> hwnd={2} class='{3}'" -f $sx, $sy, $hwnd, $cls)
  if ($cls -notlike 'Afx:*') { Write-Output '  ABORT: not inside an Afx popup'; return $false }
  $c = New-Object MC.U+POINT; $c.X = $sx; $c.Y = $sy
  [void][MC.U]::ScreenToClient($hwnd, [ref]$c)
  [void][MC.U]::PostMessageW($hwnd, $WM_MOUSEMOVE, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 140
  [void][MC.U]::PostMessageW($hwnd, $WM_LBUTTONDOWN, [IntPtr]1, (MakeLParam $c.X $c.Y))
  Start-Sleep -Milliseconds 90
  [void][MC.U]::PostMessageW($hwnd, $WM_LBUTTONUP, [IntPtr]::Zero, (MakeLParam $c.X $c.Y))
  return $true }
function StaticsOf([IntPtr]$dlg) { return ((@(KidsOf $dlg | Where-Object { $_.Cls -eq 'Static' -and $_.Txt -ne '' } | ForEach-Object { $_.Txt })) -join ' | ') }
function RealButtons([IntPtr]$dlg) { return @(KidsOf $dlg | Where-Object { $_.Cls -eq 'Button' -and $_.Vis -and $_.W -gt 0 -and $_.H -gt 0 }) }

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = (Get-AutoShopMainWindow $proc)
Write-Output ("main hwnd={0}  title='{1}'" -f $main, (TitleOf $main))
Write-Output 'NOTE: no real input is used anywhere in this script.'

if ($Folder -eq '') { $Folder = $FOLDER_PROGRAM }     # the measured folder ('program blocks')
# only folders with a MEASURED menu layout may be used. W = 0 means "do not check the width".
# The program-blocks folder was measured by this tool; the FB-folder and struct-folder entries come from the older
# real-input tool's measured table (CREATE_PRESET in mcp-autoshop\server.mjs: 168/18 and 64/18).
# The popup height is still verified before anything is clicked, so a stale entry can only refuse,
# never mis-click.
$FOLDER_FB = [string]([char]0x529F + [char]0x80FD + [char]0x5757 + '(' + 'FB' + ')')
$FOLDER_ST = [string]([char]0x7ED3 + [char]0x6784 + [char]0x4F53)
# 2026-10-21 (measured on V4.11.0.5, same build as the rest of this table):
#   '全局变量' menu   = 154x64, 2 rows, '新建全局变量表' is row 1 -> center y = 14
#   '枚举'     menu   = 141x64, 2 rows, '新建枚举结构'   is row 1 -> center y = 14
#   both were photographed with autoshop-tree-menu-probe.ps1 -Shot and pixel-profiled
#   (text bands 9..20 and 36..46 => centers 14 / 41). Row pitch is the usual 26 px.
$FOLDER_GVL = [string]([char]0x5168 + [char]0x5C40 + [char]0x53D8 + [char]0x91CF)
$FOLDER_ENUM = [string]([char]0x679A + [char]0x4E3E)
$layouts = @(
  [pscustomobject]@{ Folder = $FOLDER_PROGRAM; W = 165; H = 116; NewY = 72 },
  [pscustomobject]@{ Folder = $FOLDER_FB;      W = 0;   H = 168; NewY = 18 },
  [pscustomobject]@{ Folder = $FOLDER_ST;      W = 0;   H = 64;  NewY = 18 },
  [pscustomobject]@{ Folder = $FOLDER_GVL;     W = 154; H = 64;  NewY = 14 },
  [pscustomobject]@{ Folder = $FOLDER_ENUM;    W = 141; H = 64;  NewY = 14 })
$lay = $null
# ★ 2026-09-25 (returned 4.12 report, bug 2): -Kind was NEVER used to pick the folder -- 'struct' and 'fb'
#   were both created inside the PROGRAM folder, and AutoShop then added the SBR_ prefix to the name
#   (evidence: "folder '程序块' id=5" + "created 'SBR_ST_T2'"). The mapping must sit AFTER the folder
#   constants above (they are defined further down than the $Folder default on line 118).
if ($Kind -eq 'struct') { $Folder = $FOLDER_ST }
elseif ($Kind -eq 'fb') { $Folder = $FOLDER_FB }
elseif ($Kind -eq 'gvl') { $Folder = $FOLDER_GVL }
elseif ($Kind -eq 'enum') { $Folder = $FOLDER_ENUM }
else { $Folder = $FOLDER_PROGRAM }
Write-Output ("  kind '{0}' -> folder '{1}'" -f $Kind, $Folder)
foreach ($l in $layouts) { if ($l.Folder -eq $Folder) { $lay = $l; break } }
if ($null -eq $lay) {
  Write-Output ("ABORT: no measured menu layout for folder '{0}'. Measure it first (open its menu with a posted WM_CONTEXTMENU, PrintWindow it and pixel-profile the rows)." -f $Folder)
  exit 3 }

# --- find the project tree (leftmost SysTreeView32) ----------------------------------------------
$trees = New-Object System.Collections.ArrayList
$cbT = [MC.U+EnumProc]{ param($h, $p)
  if ((ClassNameOf $h) -eq 'SysTreeView32') { $r = RectOf $h; [void]$trees.Add([pscustomobject]@{ hwnd = $h; rect = $r }) }
  return $true }
[void][MC.U]::EnumChildWindows($main, $cbT, [IntPtr]::Zero)
$treeInfo = $trees | Sort-Object { $_.rect.L } | Select-Object -First 1
$tree = $treeInfo.hwnd
Write-Output ("tree hwnd={0} rect=[{1},{2} {3}x{4}]" -f $tree, $treeInfo.rect.L, $treeInfo.rect.T, ($treeInfo.rect.R - $treeInfo.rect.L), ($treeInfo.rect.B - $treeInfo.rect.T))

$iid = [Guid]'618736E0-3C3D-11CF-810C-00AA00389B71'; $o = $null
$hr = [MC.A]::AccessibleObjectFromWindow($tree, [uint32]4294967292, [ref]$iid, [ref]$o)
if ($hr -ne 0) { Write-Output ("ABORT: AccessibleObjectFromWindow hr=0x{0:X}" -f $hr); exit 1 }
$acc = $o
$maxId = [int]$acc.accChildCount + 3000
function NodeRect([int]$nid) {
  try { $l = 0; $t = 0; $w = 0; $h = 0; $acc.accLocation([ref]$l, [ref]$t, [ref]$w, [ref]$h, $nid); return [pscustomobject]@{ L = [int]$l; T = [int]$t; W = [int]$w; H = [int]$h } }
  catch { return $null } }
function CountName([int]$mx) { $n = 0; for ($i = 1; $i -le $mx; $i++) { try { if ([string]$acc.accName($i) -eq $args[0]) { $n++ } } catch { } }; return $n }

$fid = 0
for ($i = 1; $i -le $maxId; $i++) { try { if ([string]$acc.accName($i) -eq $Folder) { $fid = $i; break } } catch { } }
if ($fid -eq 0) { Write-Output ("ABORT: no folder node named '{0}'" -f $Folder); exit 1 }
$fr = NodeRect $fid
Write-Output ("folder '{0}' -> id={1} rect=[{2},{3} {4}x{5}]" -f $Folder, $fid, $fr.L, $fr.T, $fr.W, $fr.H)
# ★ 2026-09-25 (回流 bug 3): the folder row can sit ABOVE/BELOW the visible pane when the tree is
#   scrolled, and a plain "outside -> ABORT" made struct/FB creation impossible after any scrolling
#   (live: folder '结构体' id=4 rect=[104,108 40x20] vs pane top 148 -> ABORT). MSAA accSelect scrolls
#   the node into view, so try it, wait, RE-MEASURE, and only then judge.
if (-not (($fr.T -ge $treeInfo.rect.T) -and (($fr.T + $fr.H) -le $treeInfo.rect.B))) {
  Write-Output ("  row y={0} (h={1}) is outside the pane {2}..{3} -> accSelect to scroll it in" -f $fr.T, $fr.H, $treeInfo.rect.T, $treeInfo.rect.B)
  try { [void]$acc.accSelect(3, $fid) } catch { Write-Output ("  accSelect threw (non-fatal): " + $_.Exception.Message) }
  Start-Sleep -Milliseconds 700
  $fr = NodeRect $fid
  Write-Output ("  after accSelect: rect=[{0},{1} {2}x{3}]" -f $fr.L, $fr.T, $fr.W, $fr.H)
}
if (-not (($fr.T -ge $treeInfo.rect.T) -and (($fr.T + $fr.H) -le $treeInfo.rect.B))) { Write-Output 'ABORT: the folder row is STILL outside the pane after scrolling - scroll it into view by hand'; exit 1 }

# --- 1) open the folder menu with a message ------------------------------------------------------
# A GVL table is created with a DEFAULT name ('变量表', '变量表_1', ...) because 新建全局变量表 has no
# name dialog (measured 2026-10-21: the 全局变量 menu is 154x64 with just two items). So remember the
# names that exist BEFORE the click, to find the one that appears afterwards.
$namesBefore = @{}
if ($Kind -eq 'gvl') {
  $maxId0 = [int]$acc.accChildCount + 3000
  for ($i = 1; $i -le $maxId0; $i++) { try { $nm0 = [string]$acc.accName($i); if ($nm0 -ne '') { $namesBefore[$nm0] = $true } } catch { } } }
$fx = $fr.L + [int]($fr.W / 2)
$fy = $fr.T + [int]($fr.H / 2)
Write-Output ''
Write-Output ("--- 1) posting WM_CONTEXTMENU to the tree at ({0},{1}) ---" -f $fx, $fy)
[void][MC.U]::PostMessageW($tree, $WM_CONTEXTMENU, $tree, (MakeLParam $fx $fy))
$pop = $null
$deadline = (Get-Date).AddMilliseconds(2000)
while ((Get-Date) -lt $deadline) { $pop = FindPopup $main; if ($null -ne $pop) { break }; Start-Sleep -Milliseconds 40 }
if ($null -eq $pop) { Write-Output 'ABORT: the folder menu did not open'; exit 3 }
Write-Output ("  popup {0}x{1} at {2},{3}" -f $pop.W, $pop.H, $pop.X, $pop.Y)
$wBad = ($lay.W -gt 0) -and ([Math]::Abs($pop.W - $lay.W) -gt 25)
if ([Math]::Abs($pop.H - $lay.H) -gt 20 -or $wBad) {
  Write-Output ("  layout is not the measured {0}x{1} -> cancelling, nothing clicked" -f $lay.W, $lay.H)
  for ($i = 0; $i -lt 3; $i++) {
    [void][MC.U]::PostMessageW($pop.Hwnd, $WM_KEYDOWN, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    [void][MC.U]::PostMessageW($pop.Hwnd, $WM_KEYUP, [IntPtr]$VK_ESCAPE, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 200
    if (-not [MC.U]::IsWindowVisible($pop.Hwnd)) { break } }
  exit 3 }
Write-Output ("  layout accepted; clicking the new-item row at popup + (100,{0})" -f $lay.NewY)
if (-not (PostClickAt ($pop.X + 100) ($pop.Y + $lay.NewY))) { exit 1 }

# --- 2) the dialog -------------------------------------------------------------------------------
$dlg = $null
$deadline = (Get-Date).AddMilliseconds(4000)
while ((Get-Date) -lt $deadline) {
  foreach ($d in (Tops)) { if ($d.Cls -eq '#32770') { $dlg = $d; break } }
  if ($null -ne $dlg) { break }
  Start-Sleep -Milliseconds 50 }
if ($null -eq $dlg) {
  if ($Kind -ne 'gvl') { Write-Output 'ABORT: no dialog appeared'; exit 3 }
  # 新建全局变量表 never raises a dialog: the node is already there under a default name.
  Write-Output ''
  Write-Output '--- 2) no dialog (this menu item creates a default-named table) ---' }
else {
Write-Output ''
Write-Output ("--- 2) dialog '{0}' statics='{1}' ---" -f $dlg.Txt, (StaticsOf $dlg.Hwnd))
$kids = @(KidsOf $dlg.Hwnd)
$edit = @($kids | Where-Object { $_.Cls -eq 'Edit' -and $_.Vis }) | Select-Object -First 1
$combo = @($kids | Where-Object { $_.Cls -eq 'ComboBox' -and $_.Vis }) | Select-Object -First 1
if ($null -eq $edit) { Write-Output 'ABORT: the dialog has no Edit for the name'; exit 1 }
Write-Output ("  name Edit hwnd={0}   language ComboBox hwnd={1}" -f $edit.Hwnd, $(if ($combo) { $combo.Hwnd } else { 'none' }))
[void][MC.U]::SendMessageStr($edit.Hwnd, $WM_SETTEXT, [IntPtr]::Zero, $Name)
Start-Sleep -Milliseconds 200
$buf = [System.Runtime.InteropServices.Marshal]::AllocHGlobal(2048)
try { [void][MC.U]::SendMessageW($edit.Hwnd, $WM_GETTEXT, [IntPtr]1024, $buf); $read = [System.Runtime.InteropServices.Marshal]::PtrToStringUni($buf) }
finally { [System.Runtime.InteropServices.Marshal]::FreeHGlobal($buf) }
Write-Output ("  name read-back: '{0}'" -f $read)
if ($read -ne $Name) { Write-Output 'ABORT: the name did not take'; exit 1 }
if ($null -ne $combo) {
  [void][MC.U]::SendMessageW($combo.Hwnd, $CB_SETCURSEL, [IntPtr]$LangIndex, [IntPtr]::Zero)
  Start-Sleep -Milliseconds 150
  $cur = [MC.U]::SendMessageW($combo.Hwnd, 0x0147, [IntPtr]::Zero, [IntPtr]::Zero)   # CB_GETCURSEL
  Write-Output ("  language index set to {0} (CB_GETCURSEL={1})" -f $LangIndex, [int]$cur) }

Write-Output ''
Write-Output '--- 3) pressing OK ---'
$ok = $false
foreach ($b in (RealButtons $dlg.Hwnd)) {
  if ($b.Txt -like ('*' + ([string][char]0x786E + [char]0x5B9A) + '*')) {
    [void][MC.U]::SendMessageW($dlg.Hwnd, $WM_COMMAND, [IntPtr][MC.U]::GetDlgCtrlID($b.Hwnd), $b.Hwnd)
    Write-Output ("  pressed '{0}' (id={1}) with WM_COMMAND" -f $b.Txt, [MC.U]::GetDlgCtrlID($b.Hwnd))
    $ok = $true; break } }
if (-not $ok) {
  $b = @(RealButtons $dlg.Hwnd | Where-Object { [MC.U]::GetDlgCtrlID($_.Hwnd) -eq 1 })
  if ($b.Count -gt 0) { [void][MC.U]::SendMessageW($dlg.Hwnd, $WM_COMMAND, [IntPtr]1, $b[0].Hwnd); Write-Output '  pressed id=1 with WM_COMMAND'; $ok = $true } }
if (-not $ok) { Write-Output 'ABORT: no OK button'; exit 1 }
Start-Sleep -Milliseconds 900
}

# --- 3b) a default-named table: rename it to the requested name -----------------------------------
# The rename is its own script (measured menu row + inline edit + commit by clicking the '全局变量'
# node -- the ONLY commit gesture that works; ENTER and clicking empty space revert the label).
if ($Kind -eq 'gvl') {
  Start-Sleep -Milliseconds 700
  $maxId1 = [int]$acc.accChildCount + 3000
  $fresh = ''
  for ($i = 1; $i -le $maxId1; $i++) {
    try {
      $nm1 = [string]$acc.accName($i)
      if ($nm1 -eq '' -or $namesBefore.ContainsKey($nm1)) { continue }
      if ($nm1 -like ('*' + [string]([char]0x53D8 + [char]0x91CF + [char]0x8868) + '*')) { $fresh = $nm1; break }
    } catch { } }
  if ($fresh -eq '') { Write-Output 'ABORT: the new table was not found in the tree'; exit 3 }
  Write-Output ''
  Write-Output ("--- 3b) created as the DEFAULT name '{0}' -> renaming to '{1}' ---" -f $fresh, $Name)
  $rn = Join-Path $PSScriptRoot 'autoshop-msg-rename-node.ps1'
  if (-not (Test-Path -LiteralPath $rn)) { Write-Output 'ABORT: autoshop-msg-rename-node.ps1 is missing'; exit 3 }
  & powershell -STA -NoProfile -ExecutionPolicy Bypass -File $rn -Node $fresh -NewName $Name -ClickNode $FOLDER_GVL 2>&1 |
    ForEach-Object { Write-Output ('  ' + $_) }
  Start-Sleep -Milliseconds 400 }

# --- 4) verify -----------------------------------------------------------------------------------
# ★ AutoShop prefixes subprograms with SBR_ (and function blocks with FB_), so the node name is NOT
#   the name typed into the dialog. Look for both.
$maxId2 = [int]$acc.accChildCount + 3000
# The GVL rename ran in a child process: re-acquire the accessible object so the sweep below cannot
# read a cached name (a stale read once looked like "renamed" when nothing had changed).
if ($Kind -eq 'gvl') {
  Start-Sleep -Milliseconds 300
  $o2 = $null
  $hr2 = [MC.A]::AccessibleObjectFromWindow($tree, [uint32]4294967292, [ref]$iid, [ref]$o2)
  if ($hr2 -eq 0) { $acc = $o2; $maxId2 = [int]$acc.accChildCount + 3000 } }
$want = @($Name, ('SBR_' + $Name), ('FB_' + $Name))
$found = 0
$newId = 0
$realName = ''
for ($i = 1; $i -le $maxId2; $i++) {
  try { $nm = [string]$acc.accName($i); if ($want -contains $nm) { $found++; if ($newId -eq 0) { $newId = $i; $realName = $nm } } } catch { } }
Write-Output ''
if ($found -eq 0) { Write-Output ("RESULT: '{0}' was NOT created" -f $Name); exit 3 }
Write-Output ("RESULT: created node '{0}' (id={1}, {2} match(es))" -f $realName, $newId, $found)
$cacheFile = Join-Path $env:TEMP 'autoshop-tree-idcache.json'
if (Test-Path -LiteralPath $cacheFile) { Remove-Item -LiteralPath $cacheFile -Force; Write-Output '  id cache dropped (creating renumbers the ids below)' }
if ($KeepView) { exit 0 }
# ★ 2026-09-24 (the user's rule): do the WHOLE job in ONE window. Creating a node auto-opens its
#   view, so instead of closing it here we press SAVE (message-only Ctrl+S: no prompt) and LEAVE IT
#   OPEN for the next step (writing the body / importing its variable table) -- exactly like the
#   user described: "when you create a struct you import into it, not create another one".
# only spawn the save helper when the new view is actually DIRTY (a freshly created block is clean,
# and the extra child process was eating seconds off the MCP call budget).
$mdi = [IntPtr]::Zero
$c2 = [MC.U]::GetWindow($main, 5)
while ($c2 -ne [IntPtr]::Zero) { if ((ClassNameOf $c2) -eq 'MDIClient') { $mdi = $c2; break }; $c2 = [MC.U]::GetWindow($c2, 2) }
$active = [IntPtr]::Zero
if ($mdi -ne [IntPtr]::Zero) { $active = [MC.U]::SendMessageW($mdi, 0x0229, [IntPtr]::Zero, [IntPtr]::Zero) }
if ($active -ne [IntPtr]::Zero -and ((TitleOf $active) -match '\*')) {
  $saveScript = Join-Path $PSScriptRoot 'autoshop-msg-press-save.ps1'
  if (Test-Path -LiteralPath $saveScript) {
    Write-Output '  pressing SAVE (message-only) and leaving the new view open for the next step'
    & powershell -STA -NoProfile -ExecutionPolicy Bypass -File $saveScript 2>&1 | ForEach-Object { Write-Output ('  ' + $_) }
  } else { Write-Output '  (autoshop-msg-press-save.ps1 missing - the new view is left unsaved)' } }
else { Write-Output '  the new view is clean - no save needed; it is left OPEN for the next step' }
exit 0
