# Pre-check for the mirror question: decides whether the user should be ASKED "mirror the project now?"
#
# Two conditions (user's rule, 2026-09-23):
#   1. the local mirror is EMPTY (nothing mirrored yet)                       -> ask
#   2. the PROJECT PATH is wrong, i.e. the project this run is about is not
#      the project AutoShop actually has open (or the path is not a project)  -> ask
# When neither holds, no question is raised.
#
# The "AutoShop has open" side is read from the MAIN WINDOW TITLE -- measured title format:
#   'AutoShop V4.11.0.5  <project path> - [GVL_Main]'
# so the project path sits between the version and ' - ['. No UI automation is involved.
#
# Output: 'VERDICT: ASK|NOASK' + the reasons, one per line. Exit code 0 = NOASK, 3 = ASK, 1 = problem.
# Pure ASCII (a BOM-less .ps1 with Chinese literals is read as ANSI and breaks the parser); the Chinese
# directory names are built from char codes.
param(
  [string]$ProjectDir = '',          # '' = take the project AutoShop has open, from its window title
  [string]$MirrorDir = '',           # '' = derive <MirrorRoot>\<project name>
  [string]$MirrorRoot = '',          # '' = the default root (built from char codes below)
  # optional: the project path we EXPECT AutoShop to have open; defaults to a normalised $ProjectDir
  [string]$ExpectedProject = ''
)
$ErrorActionPreference = 'Stop'

$DirProg = [string][char]0x7A0B + [string][char]0x5E8F                          # program dir
$DirTbl  = [string][char]0x53D8 + [string][char]0x91CF + [string][char]0x8868   # variable-table dir
$DirSt   = [string][char]0x7ED3 + [string][char]0x6784 + [string][char]0x4F53   # struct dir
# default mirror root (user's convention 2026-09-23): one root folder on C:, one subfolder per project
if ($MirrorRoot -eq '') { $MirrorRoot = 'C:\AutoShop' + [string][char]0x955C + [string][char]0x50CF }

if (-not ('W.D' -as [type])) {
Add-Type -Namespace W -Name D -MemberDefinition @'
public delegate bool EnumProc(IntPtr h, IntPtr p);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetWindowTextW")] public static extern int GetWindowTextW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="GetClassNameW")] public static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
'@
}

function Norm([string]$p) {
  if ([string]::IsNullOrWhiteSpace($p)) { return '' }
  return $p.Trim().TrimEnd('\').ToLowerInvariant()
}
function Get-AutoShopTitle {
  $found = ''
  $cb = [W.D+EnumProc]{ param($h,$x)
    if (-not [W.D]::IsWindowVisible($h)) { return $true }
    $sb = New-Object System.Text.StringBuilder 512
    [void][W.D]::GetWindowTextW($h, $sb, 512)
    $t = $sb.ToString()
    if ($t -like 'AutoShop*') { $script:found = $t; return $false }
    return $true }
  $script:found = ''
  [void][W.D]::EnumWindows($cb, [IntPtr]::Zero)
  return $script:found
}

$verdict = 'NOASK'
$reasons = New-Object System.Collections.ArrayList

# ---------------- 0. resolve the project and the mirror path (convention: <root>\<project name>)
$titleForPath = Get-AutoShopTitle
$openPath = ''
if ($titleForPath -ne '') {
  $m0 = [regex]::Match($titleForPath, '^\s*AutoShop\s+\S+\s+(?<p>.+?)(\s+-\s+\[.*\])?\s*$')
  if ($m0.Success) { $openPath = $m0.Groups['p'].Value.Trim() }
}
if ($ProjectDir -eq '') {
  if ($openPath -ne '') { $ProjectDir = $openPath; [void]$reasons.Add('project taken from the AutoShop window title: ' + $ProjectDir) }
  else { Write-Output 'VERDICT: ASK'; Write-Output '  - no project path given and AutoShop is not running'; exit 3 }
}
if ($MirrorDir -eq '') {
  $MirrorDir = Join-Path $MirrorRoot (Split-Path -Leaf $ProjectDir)
  [void]$reasons.Add('mirror derived from the convention: ' + $MirrorDir)
}

# ---------------- condition 1: is the mirror empty (or missing the expected pieces)?
$mirrorEmpty = $true
if (Test-Path -LiteralPath $MirrorDir) {
  $any = Get-ChildItem -LiteralPath $MirrorDir -Recurse -File -ErrorAction SilentlyContinue
  if ($any -and @($any).Count -gt 0) { $mirrorEmpty = $false }
} else { $mirrorEmpty = $true }
if ($mirrorEmpty) {
  $verdict = 'ASK'
  [void]$reasons.Add('mirror is EMPTY (nothing mirrored yet): ' + $MirrorDir)
} else {
  # a mirror with files but without any block body still counts as "not really mirrored"
  $md = @(Get-ChildItem -LiteralPath $MirrorDir -Recurse -File -Filter *.md -ErrorAction SilentlyContinue)
  $csv = @(Get-ChildItem -LiteralPath $MirrorDir -Recurse -File -Filter *.csv -ErrorAction SilentlyContinue)
  if ($md.Count -eq 0 -and $csv.Count -eq 0) {
    $verdict = 'ASK'
    [void]$reasons.Add(('mirror has {0} file(s) but no .md/.csv content: {1}' -f @($any).Count, $MirrorDir))
  }
}

# ---------------- condition 2: does the project path match what AutoShop has open?
$exp = $ExpectedProject; if ($exp -eq '') { $exp = $ProjectDir }
$expN = Norm $exp
$projExists = Test-Path -LiteralPath $ProjectDir
$looksLikeProject = $false
if ($projExists) {
  $hc = @(Get-ChildItem -LiteralPath $ProjectDir -File -Filter *.hcp -ErrorAction SilentlyContinue).Count
  $blk = @(Get-ChildItem -LiteralPath $ProjectDir -File -Include *.ST, *.FB, *.FC -ErrorAction SilentlyContinue).Count
  if ($hc -gt 0 -or $blk -gt 0) { $looksLikeProject = $true }
}
if (-not $projExists) {
  $verdict = 'ASK'
  [void]$reasons.Add('project path does not exist: ' + $ProjectDir)
} elseif (-not $looksLikeProject) {
  $verdict = 'ASK'
  [void]$reasons.Add('project path has no .hcp/.ST/.FB/.FC - not an AutoShop project: ' + $ProjectDir)
} else {
  $title = Get-AutoShopTitle
  if ($title -eq '') {
    $verdict = 'ASK'
    [void]$reasons.Add('AutoShop is not running (cannot tell which project is open) - is it the right project?')
  } else {
    $open = ''
    # the project path is whatever follows the version token; the ' - [block]' suffix is optional
    # (measured: with no block open the title is just 'AutoShop V4.11.0.5  <path>')
    $m = [regex]::Match($title, '^\s*AutoShop\s+\S+\s+(?<p>.+?)(\s+-\s+\[.*\])?\s*$')
    if ($m.Success) { $open = $m.Groups['p'].Value }
    if ($open -eq '') {
      $verdict = 'ASK'
      [void]$reasons.Add('AutoShop title does not carry a project path: ' + $title)
    } elseif ((Norm $open) -ne $expN) {
      $verdict = 'ASK'
      [void]$reasons.Add('WRONG PROJECT open: AutoShop has "' + $open + '" but this run is about "' + $exp + '"')
    } else {
      [void]$reasons.Add('AutoShop has the expected project open: ' + $open)
    }
  }
}

# ---------------- mirror <-> project pairing (only meaningful when the mirror is not empty)
if (-not $mirrorEmpty -and $projExists) {
  $state = Join-Path $MirrorDir '_mirror-state.json'
  if (Test-Path -LiteralPath $state) {
    try {
      $j = [System.IO.File]::ReadAllText($state)
      $m2 = [regex]::Match($j, '"project"\s*:\s*"([^"]+)"')
      if ($m2.Success -and (Norm $m2.Groups[1].Value) -ne $expN) {
        $verdict = 'ASK'
        [void]$reasons.Add('mirror was made from another project: "' + $m2.Groups[1].Value + '"')
      }
    } catch { }
  }
  # name overlap: the mirror should know at least a few of this project's blocks
  $projNames = @(Get-ChildItem -LiteralPath $ProjectDir -File -Include *.ST, *.FB, *.FC -ErrorAction SilentlyContinue |
                 ForEach-Object { $_.BaseName })
  $mirNames = @(Get-ChildItem -LiteralPath $MirrorDir -Recurse -File -Filter *.md -ErrorAction SilentlyContinue |
                ForEach-Object { $_.BaseName })
  if ($projNames.Count -gt 0 -and $mirNames.Count -gt 0) {
    $hit = 0
    foreach ($n in $projNames) { if ($mirNames -contains $n) { $hit++ } }
    if ($hit -eq 0) {
      $verdict = 'ASK'
      [void]$reasons.Add(('mirror shares no block name with this project ({0} blocks vs {1} mirrored) - wrong pairing?' -f $projNames.Count, $mirNames.Count))
    }
  }
}

Write-Output ('VERDICT: ' + $verdict)
foreach ($r in $reasons) { Write-Output ('  - ' + $r) }
Write-Output ('  mirror: ' + $MirrorDir + '   empty=' + $mirrorEmpty)
if ($verdict -eq 'ASK') { exit 3 } else { exit 0 }
