# Message-only CLOSE-ALL: obey the user's rule "more than 5 views open => close them ALL".
# Up to -Max views are left alone (a normal small batch does not touch anything).
#
# For each view: WM_MDIACTIVATE (message-only) -> posted WM_COMMAND(Ctrl+S id) to SAVE it -> then
# WM_MDIACTIVATE + posted WM_CLOSE. Because every view is saved FIRST, the close is silent -- the
# "save the changes?" prompt never appears at all (the user's point: press Save and the box is gone).
#
# The save command id is READ from AutoShop.exe's own accelerator table (Ctrl+S), never invented.
# KEEP THIS FILE PURE ASCII. No helper may be named 'LP' or 'Cls' (both are built-in aliases).
param(
  [int]$Max = 5,
  [switch]$Force,          # close everything even when the count is within -Max
  [switch]$ListOnly
)
$ErrorActionPreference = 'Stop'
$__ensure = Join-Path $PSScriptRoot 'autoshop-msg-ensure.ps1'
if (Test-Path -LiteralPath $__ensure) { . $__ensure; Ensure-AutoShopWindow }
if (-not ('CA.U' -as [type])) {
Add-Type -Namespace CA -Name U -MemberDefinition @'
public delegate bool EnumResNameProc(IntPtr hModule, IntPtr lpszType, IntPtr lpszName, IntPtr lParam);
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern IntPtr LoadLibraryExW(string file, IntPtr hFile, uint flags);
[DllImport("kernel32.dll")] public static extern bool FreeLibrary(IntPtr h);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumResourceNamesW(IntPtr hModule, IntPtr lpszType, EnumResNameProc cb, IntPtr lParam);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="LoadAcceleratorsW")] public static extern IntPtr LoadAcceleratorsW(IntPtr hInstance, IntPtr lpTableName);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="CopyAcceleratorTableW")] public static extern int CopyAcceleratorTableW(IntPtr hAccel, IntPtr lpAccelEntries, int cAccelEntries);
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="PostMessageW")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
'@
}
$WM_COMMAND = 0x0111; $WM_CLOSE = 0x0010; $WM_MDIGETACTIVE = 0x0229; $WM_MDIACTIVATE = 0x0222
$RT_ACCELERATOR = 9; $LOAD_LIBRARY_AS_DATAFILE = 2; $FCONTROL = 0x02; $VK_S = 0x53

function ClassNameOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 128; [void][CA.U]::GetClassNameW($h, $b, 128); $b.ToString().Trim() }
function TitleOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][CA.U]::GetWindowTextW($h, $b, 512); $b.ToString() }
function Views([IntPtr]$mdi) {
  $l = New-Object System.Collections.ArrayList
  $c = [CA.U]::GetWindow($mdi, 5)
  while ($c -ne [IntPtr]::Zero) { [void]$l.Add($c); $c = [CA.U]::GetWindow($c, 2) }
  return $l }

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = $proc.MainWindowHandle
$mdi = [IntPtr]::Zero
$c = [CA.U]::GetWindow($main, 5)
while ($c -ne [IntPtr]::Zero) { if ((ClassNameOf $c) -eq 'MDIClient') { $mdi = $c; break }; $c = [CA.U]::GetWindow($c, 2) }
if ($mdi -eq [IntPtr]::Zero) { Write-Output 'ABORT: no MDIClient'; exit 1 }

$vs = @(Views $mdi)
# ★ the user's rule counts EVERY window type (FB / FC / struct / program / variable table ...).
#   MDI children cover all of those; visible top-level windows of the process (the frame excluded) are
#   added on top so nothing of that kind is missed.
$tops = @()
$cbT = [CA.U+EnumProc]{ param($h, $p)
  if ([CA.U]::IsWindowVisible($h)) {
    $wpid = 0
    [void][CA.U]::GetWindowThreadProcessId($h, [ref]$wpid)
    if ($wpid -eq $proc.Id -and $h -ne $main) {
      # skip the IME / tooltip / helper windows that live inside the app process but are not views
      $cn = (ClassNameOf $h)
      if ($cn -notmatch '^SoPY_|^tooltips_class32$|^MSCTFIME|^IME$|^ComboLBox$|^#32770$') { $script:tl += @($h) } } }
  return $true }
$script:tl = @()
[void][CA.U]::EnumWindows($cbT, [IntPtr]::Zero)
$tops = @($script:tl)
Write-Output ("open windows: {0} views (MDI) + {1} other top-level = {2}  (rule: close them ALL when MORE than {3})" -f $vs.Count, $tops.Count, ($vs.Count + $tops.Count), $Max)
foreach ($x in $tops) { Write-Output ("  other top-level window: '{0}' ({1})" -f (TitleOf $x), (ClassNameOf $x)) }
$i = 0
foreach ($v in $vs) { $i++; Write-Output ("  [{0}] '{1}'" -f $i, (TitleOf $v)) }
if ($ListOnly) { exit 0 }
if ($vs.Count -le $Max -and -not $Force) { Write-Output '  SKIP - within the limit, nothing closed'; exit 0 }
if ($vs.Count -eq 0) { Write-Output '  nothing open'; exit 0 }

# --- the save command id, read from the exe's accelerator table -----------------------------------
$mod = [CA.U]::LoadLibraryExW($proc.Path, [IntPtr]::Zero, $LOAD_LIBRARY_AS_DATAFILE)
if ($mod -eq [IntPtr]::Zero) { Write-Output 'ABORT: cannot read the exe resources'; exit 1 }
$ids = New-Object System.Collections.ArrayList
$cb = [CA.U+EnumResNameProc]{ param($hM, $type, $name, $p)
  if (([int64]$name -band 0xFFFF0000) -eq 0) { [void]$ids.Add([int]([int64]$name -band 0xFFFF)) }
  return $true }
[void][CA.U]::EnumResourceNamesW($mod, [IntPtr]$RT_ACCELERATOR, $cb, [IntPtr]::Zero)
$saveId = 0
foreach ($id in $ids) {
  $hAcc = [CA.U]::LoadAcceleratorsW($mod, [IntPtr]$id)
  if ($hAcc -eq [IntPtr]::Zero) { continue }
  $n = [CA.U]::CopyAcceleratorTableW($hAcc, [IntPtr]::Zero, 0)
  if ($n -le 0) { continue }
  $buf = [System.Runtime.InteropServices.Marshal]::AllocHGlobal($n * 6)
  try {
    [void][CA.U]::CopyAcceleratorTableW($hAcc, $buf, $n)
    for ($k = 0; $k -lt $n; $k++) {
      $fVirt = [System.Runtime.InteropServices.Marshal]::ReadByte($buf, $k * 6)
      $key = [System.Runtime.InteropServices.Marshal]::ReadInt16($buf, $k * 6 + 2)
      $cmd = [System.Runtime.InteropServices.Marshal]::ReadInt16($buf, $k * 6 + 4)
      if (($fVirt -band $FCONTROL) -ne 0 -and ($key -band 0xFF) -eq $VK_S) {
        $cand = ($cmd -band 0xFFFF)
        if ($cand -eq 0xE103) { $saveId = $cand }        # prefer the standard MFC ID_FILE_SAVE
        elseif ($saveId -eq 0) { $saveId = $cand } } } }
  finally { [System.Runtime.InteropServices.Marshal]::FreeHGlobal($buf) } }
[void][CA.U]::FreeLibrary($mod)
if ($saveId -eq 0) { Write-Output 'ABORT: no Ctrl+S accelerator found - refusing to invent an id'; exit 3 }
Write-Output ("  save command id = 0x{0:X4} (read from the exe's accelerator table)" -f $saveId)

# --- save every view, then close them (clean closes are silent) -----------------------------------
Write-Output '--- saving each view first (so no prompt can appear) ---'
foreach ($v in $vs) {
  [void][CA.U]::SendMessageW($mdi, $WM_MDIACTIVATE, $v, [IntPtr]::Zero)
  Start-Sleep -Milliseconds 120
  $before = TitleOf $v
  if ($before -match '\*') {
    [void][CA.U]::PostMessageW($main, $WM_COMMAND, [IntPtr]$saveId, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 350 }
  Write-Output ("  '{0}' -> '{1}'" -f $before, (TitleOf $v)) }
Write-Output '--- closing ---'
foreach ($v in $vs) {
  [void][CA.U]::SendMessageW($mdi, $WM_MDIACTIVATE, $v, [IntPtr]::Zero)
  Start-Sleep -Milliseconds 100
  [void][CA.U]::PostMessageW($v, $WM_CLOSE, [IntPtr]::Zero, [IntPtr]::Zero)
  Start-Sleep -Milliseconds 250 }
Start-Sleep -Milliseconds 500
$left = @(Views $mdi)
Write-Output ("views left: {0}" -f $left.Count)
foreach ($v in $left) { Write-Output ("  STILL OPEN: '{0}'" -f (TitleOf $v)) }
if ($left.Count -eq 0) { exit 0 }
exit 3
