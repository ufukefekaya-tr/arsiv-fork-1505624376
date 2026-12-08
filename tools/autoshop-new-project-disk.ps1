# autoshop-new-project-disk.ps1
#
# Create a NEW AutoShop project directory PURELY ON DISK by unpacking a .hcpp project
# archive (PPCH container: 36-byte header + zlib stream; entries =
# [u32LE recLen][u32LE nameLen][name UTF-8][u32LE dataLen][data]).
#
# Verified 2026-11-26: unpacking the empty-config snapshot (e.g. XTZ-<kongpeizhi>.hcpp) into a new
# directory, with the master renamed, opens in AutoShop V4.11.0.5 as a fresh Easy522
# project (tree = MAIN + FB_TON/FB_TRIG + system tables) with ZERO UI automation.
#
# The archive stores the project MASTER (.hcp). Blocks (.ST/.FB) and tables (.gvt/.stru)
# live as loose files next to it; .hcp owns the node registration -- so to ADD nodes:
# either use one UI create_node (once), or edit this directory with
# autoshop-write-table-disk.ps1 after the node is registered.
#
# PURE ASCII SOURCE. Requires .NET 4.5 (DeflateStream). AutoShop must NOT have the source
# project open only insofar as the template FILE must be readable (it always is).
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File autoshop-new-project-disk.ps1 `
#     -TemplateHcpp <path.hcpp> -OutDir <new project dir> [-HcpName <name>] [-Force]
# Exit: 0 ok | 2 bad args | 3 not a PPCH | 4 dir exists / other
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$TemplateHcpp,
  [Parameter(Mandatory = $true)][string]$OutDir,
  [string]$HcpName = '',
  [switch]$Force
)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
if (-not (Test-Path -LiteralPath $TemplateHcpp)) { Write-Output "ABORT: no template: $TemplateHcpp"; exit 2 }
if (Test-Path -LiteralPath $OutDir) {
  $left = @(Get-ChildItem -LiteralPath $OutDir -File -ErrorAction SilentlyContinue)
  if ($left.Count -gt 0 -and -not $Force) { Write-Output "ABORT: OutDir not empty (pass -Force to write anyway): $OutDir"; exit 4 }
}
$b = [System.IO.File]::ReadAllBytes($TemplateHcpp)
if ([System.Text.Encoding]::ASCII.GetString($b, 0, 4) -ne 'PPCH') { Write-Output 'ABORT: not a PPCH archive'; exit 3 }
# zlib stream starts at 0x24 (magic 78 xx); DeflateStream needs the raw deflate payload (skip 2-byte zlib header)
if ($b[0x24] -ne 0x78) { Write-Output ("ABORT: no zlib stream at 0x24 (got 0x{0:X2}) - unexpected PPCH layout" -f $b[0x24]); exit 3 }
$skip = 0x26
$payLen = $b.Length - $skip
$ms = New-Object System.IO.MemoryStream -ArgumentList $b, $skip, $payLen
$ds = New-Object System.IO.Compression.DeflateStream($ms, [System.IO.Compression.CompressionMode]::Decompress)
$all = New-Object System.IO.MemoryStream
$buf = New-Object byte[] 65536
while (($n = $ds.Read($buf, 0, $buf.Length)) -gt 0) { $all.Write($buf, 0, $n) }
$ds.Dispose(); $ms.Dispose()
$d = $all.ToArray()
Write-Output ("inflated payload: {0} bytes" -f $d.Length)

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$U8 = New-Object System.Text.UTF8Encoding($false, $false)
$p = 0
$made = 0
while ($p + 12 -le $d.Length) {
  $rec = [BitConverter]::ToUInt32($d, $p)
  $nl  = [BitConverter]::ToUInt32($d, $p + 4)
  if ($nl -lt 1 -or $nl -gt 300 -or ($p + 8 + $nl + 4) -gt $d.Length) { Write-Output ("stop: bad entry @ {0}" -f $p); break }
  $name = $U8.GetString($d, $p + 8, $nl)
  $q = $p + 8 + $nl
  $dl = [BitConverter]::ToUInt32($d, $q)
  if (($q + 4 + $dl) -gt $d.Length) { Write-Output ("stop: data past EOF for {0}" -f $name); break }
  $data = New-Object byte[] $dl
  [Array]::Copy($d, $q + 4, $data, 0, $dl)
  # sanitize the ENTRY NAME only (defensive), never the joined path
  $leaf = ($name -replace '[\\/:*?"<>|]', '_')
  if ($name -match '\.hcp$' -and $HcpName -ne '') { $leaf = ($HcpName + '.hcp') }
  $safe = Join-Path $OutDir $leaf
  [System.IO.File]::WriteAllBytes($safe, $data)
  $made++
  Write-Output ("EXTRACT {0}  {1} B -> {2}" -f $name, $dl, (Split-Path $safe -Leaf))
  $p = $q + 4 + $dl
}
Write-Output ("RESULT: created project dir {0}  ({1} files)" -f $OutDir, $made)
Write-Output ("NEXT: open with  autoshop-open-project.ps1 -ProjectHcp <hcp file>")
