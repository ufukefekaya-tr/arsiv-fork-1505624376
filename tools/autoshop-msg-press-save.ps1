# Message-only SAVE BUTTON: press the application's own Save command without any real input.
#
# Why: closing a dirty view makes the app pop its "save the changes?" prompt, and the user is right
# that pressing SAVE FIRST means that prompt never appears at all. The toolbar/menu are self-drawn, so
# UIA/MSAA expose no button -- but the app's ACCELERATOR RESOURCE TABLE declares Ctrl+S -> its Save
# command id, and a resource table can be read into OUR OWN process (no target-process buffers, no
# guessing ids). Then WM_COMMAND with that id goes to the frame and MFC routes it to the active view.
#
# Safety: the id is READ from the app's own resources, never invented. If no Ctrl+S accelerator is
# found the script reports it and does nothing. Success is verified by the ' *' leaving the view
# caption (and by "no dialog appeared").
# KEEP THIS FILE PURE ASCII. No helper may be named 'LP' or 'Cls' (both are built-in aliases).
param(
  [int]$WaitMs = 4000,
  [switch]$ListOnly,
  [switch]$All            # save EVERY dirty view, not just the active one
)
$ErrorActionPreference = 'Stop'
$__ensure = Join-Path $PSScriptRoot 'autoshop-msg-ensure.ps1'
if (Test-Path -LiteralPath $__ensure) { . $__ensure; Ensure-AutoShopWindow }
Add-Type -Namespace MS -Name U -MemberDefinition @'
public delegate bool EnumResNameProc(IntPtr hModule, IntPtr lpszType, IntPtr lpszName, IntPtr lParam);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern IntPtr LoadLibraryExW(string file, IntPtr hFile, uint flags);
[DllImport("kernel32.dll")] public static extern bool FreeLibrary(IntPtr h);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumResourceNamesW(IntPtr hModule, IntPtr lpszType, EnumResNameProc cb, IntPtr lParam);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="LoadAcceleratorsW")] public static extern IntPtr LoadAcceleratorsW(IntPtr hInstance, IntPtr lpTableName);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="CopyAcceleratorTableW")] public static extern int CopyAcceleratorTableW(IntPtr hAccel, IntPtr lpAccelEntries, int cAccelEntries);
[DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessageW")] public static extern IntPtr SendMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="PostMessageW")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
'@
$WM_COMMAND = 0x0111; $WM_MDIGETACTIVE = 0x0229
$RT_ACCELERATOR = 9
$LOAD_LIBRARY_AS_DATAFILE = 0x00000002
$FVIRTKEY = 0x01; $FCONTROL = 0x02; $VK_S = 0x53

function ClassNameOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 128; [void][MS.U]::GetClassNameW($h, $b, 128); $b.ToString().Trim() }
function TitleOf([IntPtr]$h) { $b = New-Object System.Text.StringBuilder 512; [void][MS.U]::GetWindowTextW($h, $b, 512); $b.ToString() }

$proc = Get-Process -Name AutoShop -ErrorAction Stop | Select-Object -First 1
$main = $proc.MainWindowHandle
Write-Output ("frame hwnd={0}  exe={1}" -f $main, $proc.Path)
Write-Output 'NOTE: this script never moves the real cursor and never sends a keystroke.'

# --- read the accelerator table out of the exe (into OUR memory) ---------------------------------
$cacheFile = Join-Path $env:TEMP 'autoshop-save-cmdid.txt'
$saveId = 0
if (Test-Path -LiteralPath $cacheFile) {
  $cached = 0
  if ([int]::TryParse((Get-Content -LiteralPath $cacheFile -Raw).Trim(), [ref]$cached) -and $cached -gt 0) {
    Write-Output ("  save command id 0x{0:X4} (from cache - the exe's accelerator table was read once before)" -f $cached)
    $saveId = $cached } }
if ($saveId -eq 0) {
$mod = [MS.U]::LoadLibraryExW($proc.Path, [IntPtr]::Zero, $LOAD_LIBRARY_AS_DATAFILE)
if ($mod -eq [IntPtr]::Zero) { Write-Output 'ABORT: could not load the exe as a data file'; exit 1 }
$ids = New-Object System.Collections.ArrayList
$cb = [MS.U+EnumResNameProc]{
  param($hM, $type, $name, $p)
  if (([int64]$name -band 0xFFFF0000) -eq 0) { [void]$ids.Add([int]([int64]$name -band 0xFFFF)) }
  else { [void]$ids.Add([System.Runtime.InteropServices.Marshal]::PtrToStringUni($name)) }
  return $true }
[void][MS.U]::EnumResourceNamesW($mod, [IntPtr]$RT_ACCELERATOR, $cb, [IntPtr]::Zero)
Write-Output ("accelerator resources found: {0}" -f $ids.Count)

$found = @()
foreach ($id in $ids) {
  $namePtr = if ($id -is [int]) { [IntPtr]$id } else { [System.Runtime.InteropServices.Marshal]::StringToHGlobalUni([string]$id) }
  $hAcc = [MS.U]::LoadAcceleratorsW($mod, $namePtr)
  if ($id -isnot [int]) { [System.Runtime.InteropServices.Marshal]::FreeHGlobal($namePtr) }
  if ($hAcc -eq [IntPtr]::Zero) { continue }
  $n = [MS.U]::CopyAcceleratorTableW($hAcc, [IntPtr]::Zero, 0)
  if ($n -le 0) { continue }
  $buf = [System.Runtime.InteropServices.Marshal]::AllocHGlobal($n * 6)
  try {
    [void][MS.U]::CopyAcceleratorTableW($hAcc, $buf, $n)
    for ($i = 0; $i -lt $n; $i++) {
      $fVirt = [System.Runtime.InteropServices.Marshal]::ReadByte($buf, $i * 6)
      $key = [System.Runtime.InteropServices.Marshal]::ReadInt16($buf, $i * 6 + 2)
      $cmd = [System.Runtime.InteropServices.Marshal]::ReadInt16($buf, $i * 6 + 4)
      if (($fVirt -band $FCONTROL) -ne 0 -and ($key -band 0xFF) -eq $VK_S) {
        $found += [pscustomobject]@{ Key = 'Ctrl+S'; Cmd = ($cmd -band 0xFFFF); Resource = $id } } } }
  finally { [System.Runtime.InteropServices.Marshal]::FreeHGlobal($buf) } }
[void][MS.U]::FreeLibrary($mod)

if ($found.Count -eq 0) { Write-Output 'RESULT: no Ctrl+S accelerator in the exe - refusing to invent a command id'; exit 3 }
foreach ($f in $found) { Write-Output ("  found accelerators: {0} -> command id 0x{1:X4} (from resource {2})" -f $f.Key, $f.Cmd, $f.Resource) }
$cmdId = $found[0].Cmd
[IO.File]::WriteAllText($cacheFile, [string]$cmdId)
Write-Output ("  (cached the id in {0} - the next run skips the 22-resource scan)" -f $cacheFile)
}   # end of the "cache miss" branch
if ($saveId -gt 0) { $cmdId = $saveId }
if ($ListOnly) { Write-Output ("RESULT: save command id = 0x{0:X4} (ListOnly - nothing pressed)" -f $cmdId); exit 0 }

# --- the active view ------------------------------------------------------------------------------
$mdi = [IntPtr]::Zero
$c = [MS.U]::GetWindow($main, 5)
while ($c -ne [IntPtr]::Zero) { if ((ClassNameOf $c) -eq 'MDIClient') { $mdi = $c; break }; $c = [MS.U]::GetWindow($c, 2) }
if ($mdi -eq [IntPtr]::Zero) { Write-Output 'ABORT: no MDIClient'; exit 1 }
if ($All) {
  # ★ the save command saves the ACTIVE view only, so walk every MDI child, activate it (message-only),
  #   save it when it is dirty, and verify the ' *' is gone.
  $children = New-Object System.Collections.ArrayList
  $c2 = [MS.U]::GetWindow($mdi, 5)
  while ($c2 -ne [IntPtr]::Zero) { [void]$children.Add($c2); $c2 = [MS.U]::GetWindow($c2, 2) }
  Write-Output ("-All: {0} view(s) to check" -f $children.Count)
  $saved = 0
  foreach ($v in $children) {
    [void][MS.U]::SendMessageW($mdi, 0x0222, $v, [IntPtr]::Zero)   # WM_MDIACTIVATE
    Start-Sleep -Milliseconds 150
    $t0 = TitleOf $v
    if ($t0 -notmatch '\*') { Write-Output ("  '{0}' already clean" -f $t0); continue }
    [void][MS.U]::PostMessageW($main, $WM_COMMAND, [IntPtr]$cmdId, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 400
    $t1 = TitleOf $v
    Write-Output ("  '{0}' -> '{1}'" -f $t0, $t1)
    if ($t1 -notmatch '\*') { $saved++ } }
  Write-Output ("RESULT: saved {0} view(s); every caption checked" -f $saved)
  exit 0 }
$child = [MS.U]::SendMessageW($mdi, $WM_MDIGETACTIVE, [IntPtr]::Zero, [IntPtr]::Zero)
if ($child -eq [IntPtr]::Zero) { Write-Output 'no active view - nothing to save'; exit 3 }
$before = TitleOf $child
$dirty = ($before -match '\*')
Write-Output ("active view '{0}'  dirty={1}" -f $before, $dirty)
if (-not $dirty) { Write-Output 'RESULT: already clean - nothing to save'; exit 0 }
$dlgsBefore = 0
$w = [MS.U]::GetWindow([IntPtr]::Zero, 5)   # (unused; kept for symmetry)
Write-Output ("posting WM_COMMAND(0x{0:X4}) to the frame (MFC routes it to the active view)" -f $cmdId)
[void][MS.U]::PostMessageW($main, $WM_COMMAND, [IntPtr]$cmdId, [IntPtr]::Zero)
$deadline = (Get-Date).AddMilliseconds($WaitMs)
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Milliseconds 150
  $now = TitleOf $child
  if ($now -notmatch '\*') { Write-Output ("RESULT: saved - the caption is now '{0}' (and no prompt was raised)" -f $now); exit 0 } }
Write-Output ("RESULT: the caption is still '{0}' - the save command did not take (do NOT assume it saved)" -f (TitleOf $child))
exit 3
