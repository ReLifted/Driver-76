<#
.SYNOPSIS
  Build a verified public source-and-tools release archive for Driver '76 ReLifted.

.DESCRIPTION
  Packages ONLY allowlisted Git-tracked source, scripts, profiles, and tests into
  Driver76-ReLifted-Source-<version>-<commit>.zip + .sha256, embeds SHA256SUMS.txt
  and PACKAGE_MANIFEST.json, then unpacks and verifies every hash and confirms
  zero game assets or compiled binaries are present.
#>
param(
    [string]$RepoRoot = '',
    [string]$OutputDir = '',
    [string]$Version = '0.2.2'
)

$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) {
    $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
}
if (-not $OutputDir) {
    $OutputDir = Join-Path $RepoRoot 'build\release'
}

$allowlistRoots = @(
    '.gitattributes',
    '.github',
    '.gitignore',
    'Build-ReLifted.bat',
    'CONTRIBUTING.md',
    'LICENSE',
    'README.md',
    'THIRD_PARTY_NOTICES.md',
    'assets',
    'build.cmd',
    'cmake',
    'disc.py',
    'driver76.py',
    'launcher',
    'profiles',
    'relifted.game.json',
    'run.cmd',
    'src',
    'tests',
    'tools'
)

$forbiddenExtensions = @('.iso', '.cso', '.bin', '.prx', '.psp', '.pmf', '.at3', '.elf', '.pbp', '.exe', '.dll', '.pdb', '.sav', '.zip', '.7z')
$forbiddenPathRegex  = '(^|/)(game-files|build|\.local|SAVEDATA|movies|audio|disc)(/|$)'

Push-Location $RepoRoot
try {
    $gitCommit = (git rev-parse --short HEAD).Trim()
    $tracked = @(git ls-files)
} finally {
    Pop-Location
}

$selected = New-Object System.Collections.Generic.List[string]
foreach ($rel in $tracked) {
    $top = ($rel -split '/')[0]
    if ($allowlistRoots -notcontains $top) { continue }
    $ext = [System.IO.Path]::GetExtension($rel).ToLowerInvariant()
    if ($forbiddenExtensions -contains $ext) {
        throw "Refusing to package forbidden binary/asset extension: $rel"
    }
    if ($rel -match $forbiddenPathRegex) {
        throw "Refusing to package forbidden directory entry: $rel"
    }
    $selected.Add($rel)
}

if ($selected.Count -eq 0) { throw 'Allowlist matched 0 tracked files.' }

$OutputDir = (New-Item -ItemType Directory -Path $OutputDir -Force).FullName
$stageDir   = Join-Path $OutputDir "stage-source-$Version"
$inspectDir = Join-Path $OutputDir "inspect-source-$Version"
$zipName    = "Driver76-ReLifted-Source-$Version-$gitCommit.zip"
$zipPath    = Join-Path $OutputDir $zipName

if (Test-Path -LiteralPath $stageDir)   { Remove-Item -LiteralPath $stageDir -Recurse -Force }
if (Test-Path -LiteralPath $inspectDir) { Remove-Item -LiteralPath $inspectDir -Recurse -Force }
if (Test-Path -LiteralPath $zipPath)    { Remove-Item -LiteralPath $zipPath -Force }
New-Item -ItemType Directory -Path $stageDir -Force | Out-Null

$sums = New-Object System.Collections.Generic.List[string]
foreach ($rel in $selected) {
    $srcFile = Join-Path $RepoRoot ($rel -replace '/', '\')
    $dstFile = Join-Path $stageDir ($rel -replace '/', '\')
    $dstParent = Split-Path -Parent $dstFile
    if (-not (Test-Path -LiteralPath $dstParent)) {
        New-Item -ItemType Directory -Path $dstParent -Force | Out-Null
    }
    Copy-Item -LiteralPath $srcFile -Destination $dstFile -Force
    $h = (Get-FileHash -LiteralPath $dstFile -Algorithm SHA256).Hash.ToLowerInvariant()
    $sums.Add("$h  $rel")
}

$sums | Set-Content -LiteralPath (Join-Path $stageDir 'SHA256SUMS.txt') -Encoding UTF8

$manifest = [ordered]@{
    product                    = "Driver '76 ReLifted"
    package_type               = 'public-source-and-tools-only'
    version                    = $Version
    git_commit                 = $gitCommit
    generated_utc              = (Get-Date).ToUniversalTime().ToString('o')
    supported_disc             = 'ULES-00740 v1.01 (Europe), ULUS-10235 v1.01 (USA)'
    third_party_notices        = 'THIRD_PARTY_NOTICES.md'
    file_count                 = $selected.Count
    contains_game_assets       = $false
    contains_compiled_binaries = $false
    toolchain_requirements     = [ordered]@{
        os       = 'Windows 10/11 x64'
        compiler = 'Visual Studio 2022+ C++ Build Tools (x64)'
        build    = 'CMake + Ninja (bundled with VS Build Tools)'
        python   = 'Python 3.10+'
        git      = 'Git for Windows'
    }
}
$manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $stageDir 'PACKAGE_MANIFEST.json') -Encoding UTF8

Compress-Archive -Path (Join-Path $stageDir '*') -DestinationPath $zipPath -CompressionLevel Optimal
$zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
$zipSize = (Get-Item -LiteralPath $zipPath).Length

# Strictly inspect the unpacked ZIP to ensure zero forbidden files leaked.
Expand-Archive -LiteralPath $zipPath -DestinationPath $inspectDir -Force
foreach ($f in @(Get-ChildItem -LiteralPath $inspectDir -Recurse -File)) {
    $rel = $f.FullName.Substring($inspectDir.Length + 1).Replace('\', '/')
    $ext = $f.Extension.ToLowerInvariant()
    if ($forbiddenExtensions -contains $ext) { throw "Unpacked package leaked forbidden extension: $rel" }
    if ($rel -match $forbiddenPathRegex)     { throw "Unpacked package leaked forbidden path: $rel" }
}
foreach ($line in (Get-Content -LiteralPath (Join-Path $inspectDir 'SHA256SUMS.txt') -Encoding UTF8)) {
    if (-not $line.Trim()) { continue }
    $parts = $line -split '  ', 2
    $expected = $parts[0].Trim().ToLowerInvariant()
    $rel = $parts[1].Trim()
    $actual = (Get-FileHash -LiteralPath (Join-Path $inspectDir ($rel -replace '/', '\')) -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) { throw "Checksum mismatch in unpacked package for $rel" }
}

Remove-Item -LiteralPath $stageDir -Recurse -Force
Remove-Item -LiteralPath $inspectDir -Recurse -Force
"$zipHash  $zipName" | Set-Content -LiteralPath ($zipPath + '.sha256') -Encoding UTF8

Write-Output ("Public source package verified OK: {0} ({1} bytes, {2} tracked files, SHA256={3})" -f $zipName, $zipSize, $selected.Count, $zipHash)
