# autoshop-open-project.ps1
#
# Open an AutoShop project by LAUNCHING THE EXE with the .hcp path as argument -- no menu
# clicking, no dialogs. Verified 2026-11-26: "AutoShop.exe <proj.hcp>" opens that project
# straight to the editor (title = AutoShop V4.11.0.5 <dir> - [MAIN]).
#
# If AutoShop is already running with ANOTHER project, AutoShop opens the new project in
# the existing process (single instance). To be safe this script warns when a different
# project is open; pass -Force to proceed anyway.
#
# PURE ASCII. -Wait polls the main window title until it contains the project dir (or timeout).
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File autoshop-open-project.ps1 `
#     -ProjectHcp <path.hcp> [-Exe <AutoShop.exe>] [-WaitSec 60] [-Force]
# Exit: 0 opened/launched | 2 bad args | 3 busy (different project open)
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$ProjectHcp,
  [string]$Exe = '',
  [int]$WaitSec = 60,
  [switch]$Force,
  [switch]$CloseFirst
)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
if (-not (Test-Path -LiteralPath $ProjectHcp)) { Write-Output "ABORT: no hcp: $ProjectHcp"; exit 2 }
$projDir = (Get-Item -LiteralPath $ProjectHcp).DirectoryName

if ($Exe -eq '') {
  # resolve from the running process first, then the registry uninstall info
  $run = @(Get-Process AutoShop -ErrorAction SilentlyContinue)
  if ($run.Count -gt 0) {
    try { $Exe = $run[0].Path } catch { }
  }
  if (-not $Exe) {
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
                        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
      $hit = @(Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
        $v = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
        if ($v -and $v.DisplayName -like 'AutoShop*' -and $v.InstallLocation -and (Test-Path ($v.InstallLocation.TrimEnd('\') + '\AutoShop.exe'))) { $v.InstallLocation.TrimEnd('\') + '\AutoShop.exe' }
      })
      if ($hit.Count -gt 0) { $Exe = $hit[0]; break }
    }
  }
  if (-not $Exe) {
    foreach ($c in @('D:\Software\Inovance Control\AutoShop\AutoShop.exe',
                     'C:\Program Files (x86)\Inovance\AutoShop\AutoShop.exe',
                     'C:\Program Files\Inovance\AutoShop\AutoShop.exe')) {
      if (Test-Path -LiteralPath $c) { $Exe = $c; break }
    }
  }
}
if (-not $Exe -or -not (Test-Path -LiteralPath $Exe)) { Write-Output 'ABORT: AutoShop.exe not found (pass -Exe)'; exit 2 }
Write-Output ("EXE: $Exe")

$run = @(Get-Process AutoShop -ErrorAction SilentlyContinue)
if ($run.Count -gt 0) {
  $t = ''
  try { $t = $run[0].MainWindowTitle } catch { }
  if ($t -and $t -notlike ('*' + (Split-Path $projDir -Leaf) + '*') -and -not $Force) {
    Write-Output "WARN: AutoShop is running with another project:"
    Write-Output ("      " + $t)
    Write-Output "      AutoShop is single-instance: launching again does NOT switch. Pass -CloseFirst"
    Write-Output "      to close it gracefully first (unsaved work in the open project would prompt)."
    exit 3
  }
  if ($CloseFirst) {
    # Close the OLD instance. A pending second instance (from a previous Force launch) takes
    # over and opens the requested project -- so "old main window is gone" is enough, we do
    # NOT require the process list to be empty.
    $oldPid = @($run | ForEach-Object { $_.Id })
    Write-Output ("  closing current instance(s): " + ($oldPid -join ','))
    foreach ($proc1 in $run) { try { [void]$proc1.CloseMainWindow() } catch { } }
    $end = (Get-Date).AddSeconds(45)
    $oldGone = $false
    while ((Get-Date) -lt $end) {
      Start-Sleep -Milliseconds 800
      $still = @(Get-Process AutoShop -ErrorAction SilentlyContinue | Where-Object { $oldPid -contains $_.Id -and $_.MainWindowHandle -ne [IntPtr]::Zero })
      if ($still.Count -eq 0) { $oldGone = $true; break }
    }
    if (-not $oldGone) { Write-Output 'ABORT: the old instance still shows a main window after 45 s (dialog? check with dialogs tool)'; exit 3 }
    Write-Output '  old instance closed.'
  } else {
    Write-Output ("  current title: " + $t)
  }
}
Start-Process -FilePath $Exe -ArgumentList ('"' + $ProjectHcp + '"')
$deadline = (Get-Date).AddSeconds($WaitSec)
$leaf = Split-Path $projDir -Leaf
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Milliseconds 1000
  $q = @(Get-Process AutoShop -ErrorAction SilentlyContinue)
  if ($q.Count -gt 0) {
    try {
      $t2 = $q[0].MainWindowTitle
      if ($t2 -like ('*' + $leaf + '*')) {
        Write-Output ("OPENED: " + $t2 + "  pid=" + $q[0].Id)
        exit 0
      }
    } catch { }
  }
}
Write-Output 'TIMEOUT: window title never matched the project dir (it may have opened anyway or a dialog appeared - check dialogs)'
exit 3
