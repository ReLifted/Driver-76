<#
.SYNOPSIS
  Build a ready-to-play portable Windows x64 archive for Driver '76 ReLifted.

.DESCRIPTION
  Packages the locally built runtime (build/native/bin/*) together with
  Play-Driver76.bat, portable_launch.ps1, profiles/ULES00740.json, README.md,
  and THIRD_PARTY_NOTICES.md into Driver76-ReLifted-<version>-Windows-x64.zip +
  .sha256 inside build/release/ (gitignored).

  Zero copyrighted disc data, movies, audio tracks, or saves are included: the
  recipient selects their own ULES-00740 ISO on first launch with no compiler
  or Python installation required.
#>
param(
    [string]$RepoRoot = '',
    [string]$OutputDir = '',
    [string]$Version = '0.1.0'
)

$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) {
    $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
}
if (-not $OutputDir) {
    $OutputDir = Join-Path $RepoRoot 'build\release'
}

$binSrc = Join-Path $RepoRoot 'build\native\bin'
$exeSrc = Join-Path $binSrc 'PSPNative.exe'
if (-not (Test-Path -LiteralPath $exeSrc)) {
    throw "Missing compiled runtime: $exeSrc. Run build.cmd first."
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$stageDir = Join-Path $OutputDir "stage-portable-$Version"
$zipName  = "Driver76-ReLifted-$Version-Windows-x64.zip"
$zipPath  = Join-Path $OutputDir $zipName

if (Test-Path -LiteralPath $stageDir) { Remove-Item -LiteralPath $stageDir -Recurse -Force }
if (Test-Path -LiteralPath $zipPath)  { Remove-Item -LiteralPath $zipPath -Force }
New-Item -ItemType Directory -Path (Join-Path $stageDir 'bin') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $stageDir 'profiles') -Force | Out-Null

# Copy compiled runtime and open-source support DLLs/configs (never SAVEDATA or logs).
$allowedBinPatterns = @('PSPNative.exe', 'PSPNative.ini', 'ProperShaders.ini', 'gamecontrollerdb.txt', '*.dll', '*LICENSE*', '*ATTRIBUTION*', 'COPYING*')
foreach ($pat in $allowedBinPatterns) {
    foreach ($file in (Get-ChildItem -LiteralPath $binSrc -File -Filter $pat -ErrorAction SilentlyContinue)) {
        Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $stageDir "bin\$($file.Name)") -Force
    }
}

Copy-Item -LiteralPath (Join-Path $RepoRoot 'profiles\ULES00740.json') -Destination (Join-Path $stageDir 'profiles\ULES00740.json') -Force
Copy-Item -LiteralPath (Join-Path $RepoRoot 'tools\portable_launch.ps1') -Destination (Join-Path $stageDir 'portable_launch.ps1') -Force
Copy-Item -LiteralPath (Join-Path $RepoRoot 'README.md') -Destination (Join-Path $stageDir 'README.md') -Force
Copy-Item -LiteralPath (Join-Path $RepoRoot 'THIRD_PARTY_NOTICES.md') -Destination (Join-Path $stageDir 'THIRD_PARTY_NOTICES.md') -Force

$playBat = @'
@echo off
setlocal
title Driver '76 ReLifted
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0portable_launch.ps1" %*
set "EXIT_CODE=%ERRORLEVEL%"
if not "%EXIT_CODE%"=="0" (
    echo.
    echo Driver '76 exited with code %EXIT_CODE%.
    pause
)
exit /b %EXIT_CODE%
'@
$playBat | Set-Content -LiteralPath (Join-Path $stageDir 'Play-Driver76.bat') -Encoding ASCII

# Verify no copyrighted game data or saves were accidentally staged.
$forbidden = @('.iso', '.cso', '.bin', '.prx', '.psp', '.pmf', '.at3', '.sav', '.log')
foreach ($f in @(Get-ChildItem -LiteralPath $stageDir -Recurse -File)) {
    if ($forbidden -contains $f.Extension.ToLowerInvariant()) {
        throw "Refusing to package forbidden file in portable bundle: $($f.FullName)"
    }
}

Compress-Archive -Path (Join-Path $stageDir '*') -DestinationPath $zipPath -CompressionLevel Optimal
$zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
$zipSize = (Get-Item -LiteralPath $zipPath).Length

Remove-Item -LiteralPath $stageDir -Recurse -Force
"$zipHash  $zipName" | Set-Content -LiteralPath ($zipPath + '.sha256') -Encoding UTF8

Write-Output ("Portable Windows package created: {0} ({1:N1} MiB, SHA256={2})" -f $zipName, ($zipSize / 1MB), $zipHash)
