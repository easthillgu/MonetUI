<#
.SYNOPSIS
  Deploy MonetUI into the shipping client's Interface\AddOns folder.

.DESCRIPTION
  NAME IS HISTORY: this script is the one and only deploy path, and since
  2026-11-02 its default target is the delivery client -- WOWFOREVER
  (_forever_, Interface 16001).  Renaming the file would break every doc /
  tool hint that already points at it (tools/sync-check.js tells you to run
  exactly this name), so the hint stays and the header says what it does.
  Only pass -Dest by hand when you really want the retired 12.1.5 install.

  Copies the runtime files (toc, Core.lua, Assets, Libs, Utils, Config, Modules)
  into <Dest>\Interface\AddOns\MonetUI, then rewrites the copied toc's
  `## Interface:` line.  Default 16001 = same as the source toc, so for the
  shipping client the patch is a no-op; pass -Interface 120105 only for a
  retail run, where an unpatched 16001 would show "out of date" and need
  "Load out of date AddOns" ticked.

  Re-run after every code change - the copy is mirrored, so deleted files go
  away too.  Only our own MonetUI directory is written: other addons' files are
  never touched.  WTF / SavedVariables are never touched.

  Local TOC gate (2027-01-01): before copying anything the script checks the
  repo MonetUI.toc.  Its '## Version:' must be >= the newest numeric release
  tag in git (archive/bugfix/pre tags do not count); a lower version aborts the
  deploy.  It also requires '## X-Dev-Build: dev' (release or missing aborts),
  and pins the deployed copy to dev so a local install always loads the dev
  surface.  This is how the local install reliably identifies itself as dev.

.PARAMETER Dest
  Client root directory holding Wow.exe.
  Default: the WOWFOREVER install on this machine (_forever_).

.PARAMETER Interface
  Interface number written into the deployed toc.
  16001 = WoW Forever (the shipping target).  12.1.5 retail = 120105 (MMmmpp).

.EXAMPLE
  powershell -File tools/deploy-retail.ps1
  powershell -File tools/deploy-retail.ps1 -Dest "D:\WoW\_retail_" -Interface 120105
#>
[CmdletBinding()]
# NOTE: this script must stay ASCII-only. Windows PowerShell 5.1 reads BOM-less
# .ps1 files as ANSI, and a non-ASCII byte inside param() breaks parameter
# binding ("cannot bind argument to parameter 'Path' because it is null").
# Default target = the delivery client (WOWFOREVER, Interface 16001).  Until
# 2026-11-02 it pointed at the retired 12.1.5 _retail_ install; a bare run now
# deploys straight into the client that actually ships.
param(
    [string]$Dest = 'C:\Users\EastHillGu\Documents\Blizzards\WOWFOREVER\World of Warcraft\_forever_',
    [int]$Interface = 16001
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot          # repo root
$target = Join-Path $Dest 'Interface\AddOns\MonetUI'

if (-not (Test-Path (Join-Path $Dest 'Wow.exe'))) {
    throw "Not a WoW install (no Wow.exe): $Dest"
}
if (-not (Test-Path (Join-Path $root 'MonetUI.toc'))) {
    throw "Repo root not found at $root"
}

# ---- Local TOC check: version must not trail the newest release, and the
#      copy we ship locally must be identifiable as a DEV build ----------------
# The repo and every local deploy are the dev channel.  The version comes from
# MonetUI.toc; the release version is the newest numeric git tag (e.g. 0.17.0,
# the tags release.yml builds from).  A TOC version lower than that tag means
# the working tree is stale and would pose as an older release, so the deploy
# aborts.  After the version gate passes we insist on '## X-Dev-Build: dev' so
# the client loads the dev surface ([DEV], dev commands) -- never a release copy.

function Get-TocValue {
    param([string]$Text, [string]$Key)
    $m = [regex]::Match($Text, "(?m)^##\s*" + [regex]::Escape($Key) + "\s*:\s*(.+?)\s*$")
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    return $null
}

function Compare-VersionParts {
    param([string]$Left, [string]$Right)
    $pl = $Left.TrimStart('v').Split('.')
    $pr = $Right.TrimStart('v').Split('.')
    $n = [Math]::Max($pl.Count, $pr.Count)
    for ($i = 0; $i -lt $n; $i++) {
        $x = 0
        $y = 0
        if ($i -lt $pl.Count) { $x = [int]$pl[$i] }
        if ($i -lt $pr.Count) { $y = [int]$pr[$i] }
        if ($x -lt $y) { return -1 }
        if ($x -gt $y) { return 1 }
    }
    return 0
}

$srcToc = Join-Path $root 'MonetUI.toc'
$tocSource = [System.IO.File]::ReadAllText($srcToc)
$localVersion = Get-TocValue -Text $tocSource -Key 'Version'
if (-not $localVersion) { throw "MonetUI.toc has no '## Version:' line" }
if ($localVersion -notmatch '^v?\d+(\.\d+)+$') {
    throw "MonetUI.toc Version is not numeric: $localVersion"
}

# Newest release tag.  Only numeric tags count; archive-* / bugfix-* /
# pre-* tags are bookmarks, not releases.
$releaseTag = $null
$releaseVersion = $null
if (Get-Command git -ErrorAction SilentlyContinue) {
    $tags = @()
    try { $tags = @(& git -C $root tag --list 2>$null) } catch { $tags = @() }
    foreach ($rawTag in $tags) {
        $name = ("$rawTag").Trim()
        if ($name -match '^v?(\d+(?:\.\d+)+)$') {
            $candidate = $Matches[1]
            if (-not $releaseVersion -or (Compare-VersionParts -Left $candidate -Right $releaseVersion) -gt 0) {
                $releaseVersion = $candidate
                $releaseTag = $name
            }
        }
    }
}
if ($releaseVersion) {
    $cmp = Compare-VersionParts -Left $localVersion -Right $releaseVersion
    if ($cmp -lt 0) {
        throw ("MonetUI.toc Version $localVersion is lower than the latest release tag $releaseTag." +
               " Bump '## Version:' in MonetUI.toc so the local dev build is not older than the release.")
    }
    if ($cmp -eq 0) {
        Write-Host ("TOC version check: local $localVersion == release $releaseTag (OK)") -ForegroundColor DarkGray
    } else {
        Write-Host ("TOC version check: local $localVersion > release $releaseTag (ahead of release, OK)") -ForegroundColor DarkGray
    }
} else {
    Write-Warning "No numeric release tag found in git; skipping the TOC version check."
}

$devFlag = Get-TocValue -Text $tocSource -Key 'X-Dev-Build'
if ($devFlag -ne 'dev') {
    throw ("MonetUI.toc '## X-Dev-Build:' is '$devFlag', expected 'dev'." +
           " A local deploy must stay the dev channel; restore '## X-Dev-Build: dev'" +
           " (node tools/strip-dev.js --check) and re-run.")
}

Write-Host "MonetUI -> $target" -ForegroundColor Cyan

New-Item -ItemType Directory -Force -Path $target | Out-Null

# Runtime directories, mirrored so stale files do not survive a rename.
foreach ($dir in 'Assets', 'Libs', 'Utils', 'Config', 'Modules') {
    robocopy (Join-Path $root $dir) (Join-Path $target $dir) /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed for $dir (exit $LASTEXITCODE)" }
}

# Init.lua is a root-level runtime file loaded by the TOC before Core.lua; it must
# be shipped or the addon fails to load (TOC points at a file that is not there).
foreach ($file in 'MonetUI.toc', 'Init.lua', 'Core.lua', 'LICENSE', 'THIRD-PARTY-NOTICES.txt') {
    Copy-Item (Join-Path $root $file) (Join-Path $target $file) -Force
}

# Patch the deployed toc only -- the repo's copy stays on 16001.
$toc = Join-Path $target 'MonetUI.toc'
$text = [System.IO.File]::ReadAllText($toc)
$patched = [regex]::Replace($text, '(?m)^## Interface:\s*\d+', "## Interface: $Interface")
# The deployed copy is always the dev build (the repo TOC was verified above);
# pin the marker again on the copy so the client can tell dev from release.
$patched = [regex]::Replace($patched, '(?m)^## X-Dev-Build:\s*\S+', '## X-Dev-Build: dev')
[System.IO.File]::WriteAllText($toc, $patched, (New-Object System.Text.UTF8Encoding($false)))

$line = (Select-String -Path $toc -Pattern '^## Interface:').Line
$meta = (Select-String -Path $toc -Pattern '^## (Version|X-Dev-Build):' | ForEach-Object { $_.Line.Trim() }) -join ' | '
$count = (Get-ChildItem $target -Recurse -File | Measure-Object).Count
Write-Host ("Done: {0} files, {1}, {2}" -f $count, $line, $meta) -ForegroundColor Green
if ($Interface -ne 16001) {
    Write-Host "In game: tick 'Load out of date AddOns' if it still shows out of date." -ForegroundColor DarkGray
} else {
    Write-Host "Deployed to the shipping client (Interface 16001) -- verify with: node tools/sync-check.js" -ForegroundColor DarkGray
}
