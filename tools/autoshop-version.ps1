# autoshop-version.ps1 -- WHICH AutoShop is on this machine, and WHAT THAT CHANGES.
#
# WHY (2026-09-25): this toolkit was calibrated on AutoShop V4.11.0.5. A first-time caller ran the same
# package against V4.12.0.2 and hit three differences that are NOT about coordinates:
#   1) the grid "export (X)" writes TWO files: <table>.csv (GBK, comma) AND <table>_new.csv (UTF-16LE,
#      TAB) -- the caller must pick the GBK one, so the parser has to sniff the BOM;
#   2) "save as" IGNORES the path/name typed by the caller: the file always lands in the directory
#      AutoShop last used, named after the TABLE. A second export of the same table therefore collides
#      and raises the overwrite prompt, and "target file does not exist" is NOT proof of failure;
#   3) the overwrite prompt's buttons report GetDlgCtrlID() == 0, so WM_COMMAND(id) cannot press them
#      (BM_CLICK can). On 4.11 the ids are real and WM_COMMAND works.
# Menu sizes / row offsets / row pitch measured on 4.12 are IDENTICAL to 4.11, so no second layout
# table is needed -- only the three items above (plus the screen-fit geometry, which matters on the
# 1718x1046 test screen: the 1287x1144 default does not fit there).
#
# USAGE
#   powershell -File autoshop-version.ps1            # human readable
#   powershell -File autoshop-version.ps1 -Json      # one JSON line (for machine use)
#   . autoshop-version.ps1                           # dot-source -> Get-AutoShopProfile / Get-AutoShopBaseline
#
# KEEP THIS FILE PURE ASCII.
param([switch]$Json, [switch]$Quiet)

$script:ASVerCache = $null

function Get-AutoShopUninstallInfo {
  foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
                      'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
                      'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')) {
    if (-not (Test-Path -LiteralPath $root)) { continue }
    foreach ($sub in (Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
      $v = Get-ItemProperty -LiteralPath $sub.PSPath -ErrorAction SilentlyContinue
      if ($v -and $v.DisplayName -like '*AutoShop*') {
        $exe = ''
        if ($v.InstallLocation) {
          $cand = Join-Path ($v.InstallLocation.TrimEnd('\')) 'AutoShop.exe'
          if (Test-Path -LiteralPath $cand) { $exe = $cand }
        }
        return [pscustomobject]@{ Exe = $exe; DisplayVersion = [string]$v.DisplayVersion; DisplayName = [string]$v.DisplayName }
      }
    }
  }
  return $null
}

function Get-AutoShopExePath {
  $cands = New-Object System.Collections.ArrayList
  # 1) running AutoShop process
  $p = Get-Process -Name AutoShop -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($p) { try { if ($p.Path) { [void]$cands.Add($p.Path) } } catch { } }
  # 2) optional environment overrides
  if ($env:AUTOSHOP_EXE) { [void]$cands.Add($env:AUTOSHOP_EXE) }
  if ($env:AUTOSHOP_HOME) { [void]$cands.Add((Join-Path $env:AUTOSHOP_HOME 'AutoShop.exe')) }
  # 3) Windows .hcp file association (works regardless of drive letter or install directory)
  try {
    $progId = (Get-ItemProperty -LiteralPath 'Registry::HKEY_CLASSES_ROOT\.hcp' -ErrorAction SilentlyContinue).'(default)'
    if ($progId) {
      $cmd = (Get-ItemProperty -LiteralPath ('Registry::HKEY_CLASSES_ROOT\' + $progId + '\shell\open\command') -ErrorAction SilentlyContinue).'(default)'
      if ($cmd -match '"([^"]+AutoShop\.exe)"') { [void]$cands.Add($Matches[1]) }
      elseif ($cmd -match '([^\s"]+AutoShop\.exe)') { [void]$cands.Add($Matches[1]) }
    }
  } catch { }
  # 4) Windows Uninstall registry
  $u = Get-AutoShopUninstallInfo
  if ($u -and $u.Exe) { [void]$cands.Add($u.Exe) }
  # 5) common install directories fallback
  foreach ($r in @('C:\Inovance Control\AutoShop', 'D:\Inovance Control\AutoShop',
                   'C:\Program Files\Inovance Control\AutoShop', 'C:\Program Files (x86)\Inovance Control\AutoShop',
                   'D:\Program Files\Inovance Control\AutoShop')) {
    $e = Join-Path $r 'AutoShop.exe'
    if (Test-Path -LiteralPath $e) { [void]$cands.Add($e) }
  }
  foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath $c)) { return $c } }
  return ''
}

function Get-AutoShopBaseline {
  # Screen-fit version of preflight's geometry rule (2026-09-20): clamp 1287x1144 to the work area.
  $b = [pscustomobject]@{ X = 0; Y = 1; W = 1287; H = 1144; Source = 'default 1287x1144'; Screen = '' }
  try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
    $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $b.Screen = ('{0}x{1} at {2},{3}' -f $wa.Width, $wa.Height, $wa.X, $wa.Y)
    if ($b.W -gt ($wa.Width - 8)) { $b.W = $wa.Width - 8 }
    if ($b.H -gt ($wa.Height - 8)) { $b.H = $wa.Height - 8 }
    if ($b.X + $b.W -gt $wa.Right) { $b.X = [Math]::Max(0, $wa.Right - $b.W) }
    if ($b.Y + $b.H -gt $wa.Bottom) { $b.Y = [Math]::Max(0, $wa.Bottom - $b.H) }
    $b.Source = 'screen-fit'
  } catch { }
  return $b
}

function Get-AutoShopProfile {
  if ($script:ASVerCache) { return $script:ASVerCache }
  $exe = Get-AutoShopExePath
  $raw = ''
  if ($exe -ne '') {
    try { $raw = (Get-Item -LiteralPath $exe).VersionInfo.FileVersion } catch { $raw = '' }
    if ($raw) { $raw = ($raw -replace '\s', '') }
  }
  $u = Get-AutoShopUninstallInfo
  if ($u -and $u.DisplayVersion -match '(\d+\.\d+\.\d+\.\d+)') {
    $regVer = $Matches[1]
    if (-not $raw -or $raw -match '^[0-9]+[,.][0-9]+[,.]0[,.]0$') { $raw = $regVer }
  }
  if (-not $raw) {
    $p = Get-Process -Name AutoShop -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p -and $p.MainWindowTitle -match 'V?(\d+\.\d+\.\d+\.\d+)') { $raw = $Matches[1] }
  }
  $maj = 0; $min = 0; $dot = ''
  # FileVersion can be "4, 11, 0, 0" (commas) or "4.12.0.2" (dots) -- take the numbers, not a pattern.
  $nums = @([regex]::Matches($raw, '\d+') | ForEach-Object { $_.Value })
  if ($nums.Count -ge 2) { $maj = [int]$nums[0]; $min = [int]$nums[1]; $dot = ($nums -join '.') }
  if ($dot) { $raw = $dot }
  $modern = (($maj -gt 4) -or (($maj -eq 4) -and ($min -ge 12)))
  $ver = if ($maj -gt 0) { '{0}.{1}' -f $maj, $min } else { 'unknown' }
  $prof = if ($maj -eq 0) { 'unknown' } elseif ($modern) { 'modern(4.12+)' } else { 'legacy(4.11)' }
  $o = [pscustomobject]@{
    Ver                = $ver
    Raw                = $(if ($raw) { $raw } else { 'unknown' })
    Profile            = $prof
    Modern             = $modern
    Exe                = $exe
    SaveAsUsesTableName = $modern     # 4.12: path typed by the caller is ignored
    ExtraNewCsv         = $modern     # 4.12: also writes <table>_new.csv (UTF-16LE + TAB)
    ConfirmButtonIdZero = $modern     # 4.12: overwrite-prompt buttons report id 0 -> use BM_CLICK
  }
  $script:ASVerCache = $o
  return $o
}

if ($MyInvocation.InvocationName -ne '.') {
  $p = Get-AutoShopProfile
  $b = Get-AutoShopBaseline
  if ($Json) {
    Write-Output (([pscustomobject]@{
      ver = $p.Ver; raw = $p.Raw; profile = $p.Profile; modern = $p.Modern; exe = $p.Exe;
      saveas_uses_table_name = $p.SaveAsUsesTableName; extra_new_csv = $p.ExtraNewCsv;
      confirm_button_id_zero = $p.ConfirmButtonIdZero;
      screen = $b.Screen; baseline = ('{0},{1} {2}x{3}' -f $b.X, $b.Y, $b.W, $b.H); baseline_source = $b.Source
    }) | ConvertTo-Json -Compress)
  }
  elseif (-not $Quiet) {
    Write-Output ('VER={0}  RAW={1}  PROFILE={2}' -f $p.Ver, $p.Raw, $p.Profile)
    Write-Output ('EXE={0}' -f $(if ($p.Exe) { $p.Exe } else { '(not found)' }))
    Write-Output ('SCREEN={0}' -f $b.Screen)
    Write-Output ('BASELINE={0},{1} {2}x{3}  ({4})' -f $b.X, $b.Y, $b.W, $b.H, $b.Source)
    Write-Output ('  saveas_uses_table_name  = {0}   (4.12: the path you type is IGNORED)' -f $p.SaveAsUsesTableName)
    Write-Output ('  extra_new_csv           = {0}   (4.12: also writes <table>_new.csv = UTF-16LE + TAB)' -f $p.ExtraNewCsv)
    Write-Output ('  confirm_button_id_zero  = {0}   (4.12: WM_COMMAND(id) cannot press it -> BM_CLICK)' -f $p.ConfirmButtonIdZero)
    if ($p.Exe -eq '') { Write-Output '  NOTE: no AutoShop exe found in the usual install roots -- is AutoShop installed here?' }
  }
}
