<#
.SYNOPSIS
  Build a standalone Windows x64 GUI Setup installer (.exe) for Driver '76 ReLifted.

.DESCRIPTION
  Stages the portable Driver '76 ReLifted tree (Driver 76 ReLifted.exe + data\*),
  compiles a static-CRT native Uninstall.exe, compresses everything into an LZX:21
  CAB archive, and embeds it into Driver76-ReLifted-<version>-Setup.exe (+ .sha256)
  with zero external DLL dependencies. Output is written to gitignored build\release\.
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

$installerSrcDir = Join-Path $RepoRoot 'tools\installer'
$assetsDir       = Join-Path $RepoRoot 'assets'

function Find-VsDevCmd {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path -LiteralPath $vswhere) {
        $vs = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null).Trim()
        if ($vs) {
            $cmd = Join-Path $vs 'Common7\Tools\VsDevCmd.bat'
            if (Test-Path -LiteralPath $cmd) { return $cmd }
        }
    }
    foreach ($candidate in @(
        'C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\Common7\Tools\VsDevCmd.bat',
        'C:\Program Files\Microsoft Visual Studio\2022\BuildTools\Common7\Tools\VsDevCmd.bat',
        'C:\Program Files\Microsoft Visual Studio\2022\Community\Common7\Tools\VsDevCmd.bat'
    )) {
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    throw 'Visual Studio x64 C++ Build Tools (VsDevCmd.bat) not found.'
}

$vsDevCmd = Find-VsDevCmd
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

$workDir = Join-Path $OutputDir "installer-work-$Version"
if (Test-Path -LiteralPath $workDir) { Remove-Item -LiteralPath $workDir -Recurse -Force }
New-Item -ItemType Directory -Path $workDir -Force | Out-Null

# 1. Reuse the portable staging script to produce the exact verified app tree.
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'tools\build_portable_package.ps1') `
    -RepoRoot $RepoRoot -OutputDir $workDir -Version $Version -StageOnly
if ($LASTEXITCODE -ne 0) { throw "Portable staging failed (exit $LASTEXITCODE)" }

$stageApp = Join-Path $workDir "stage-portable-$Version\Driver 76 ReLifted"
if (-not (Test-Path -LiteralPath (Join-Path $stageApp 'Driver 76 ReLifted.exe'))) {
    throw "Staged launcher missing at $stageApp"
}

$stagedFiles = @(Get-ChildItem -LiteralPath $stageApp -Recurse -File | Sort-Object FullName)
$totalBytes = ($stagedFiles | Measure-Object -Property Length -Sum).Sum
$uncompressedMb = [Math]::Max(1, [int][Math]::Ceiling($totalBytes / 1MB))

# 2. Generate version header and exact installed-file manifest for Uninstall.exe.
$verClean = ($Version -replace '-.*$', '')
$verParts = @($verClean.Split('.'))
while ($verParts.Count -lt 4) { $verParts += '0' }
$verCsv = ($verParts[0..3] -join ',')

@"
#pragma once
#define RELIFTED_VER_CSV $verCsv
#define RELIFTED_VER_STR "$Version"
#define RELIFTED_UNCOMPRESSED_MB $uncompressedMb
"@ | Set-Content -LiteralPath (Join-Path $workDir 'installer_version.h') -Encoding ASCII

# Uninstall.exe deletes installed binaries/DLLs/profiles/docs while preserving user PSPNative.ini, SAVEDATA, and disc files.
$uninstallList = New-Object System.Collections.Generic.List[string]
foreach ($f in $stagedFiles) {
    $rel = $f.FullName.Substring($stageApp.Length + 1)
    if ($rel -ieq 'data\PSPNative.ini') { continue }
    $escaped = $rel.Replace('\', '\\')
    $uninstallList.Add("    L`"$escaped`",")
}
$installedFilesHeader = @(
    '#pragma once'
    'static constexpr const wchar_t* kInstalledFiles[] = {'
) + $uninstallList + @(
    '    nullptr'
    '};'
)
$installedFilesHeader | Set-Content -LiteralPath (Join-Path $workDir 'installed_files.h') -Encoding ASCII

Copy-Item -LiteralPath (Join-Path $installerSrcDir 'setup.manifest') -Destination (Join-Path $workDir 'setup.manifest') -Force

# 3. Compile native static-CRT Uninstall.exe directly into the staged app root.
$uninstallExe = Join-Path $stageApp 'Uninstall.exe'
$uninstallRes = Join-Path $workDir 'uninstall.res'
$uninstallBat = Join-Path $workDir 'build_uninstall.cmd'
@"
@echo off
setlocal
call "$vsDevCmd" -arch=x64 -host_arch=x64 -no_logo >nul
if errorlevel 1 exit /b 10
rc /nologo /i "$workDir" /i "$assetsDir" /fo "$uninstallRes" "$installerSrcDir\uninstall.rc"
if errorlevel 1 exit /b 11
cl /nologo /std:c++20 /O2 /MT /EHsc /DUNICODE /D_UNICODE /I"$workDir" "$installerSrcDir\uninstall_main.cpp" /Fo"$workDir\uninstall_main.obj" /Fe"$uninstallExe" "$uninstallRes" /link /SUBSYSTEM:WINDOWS /MANIFEST:NO shell32.lib ole32.lib advapi32.lib user32.lib
if errorlevel 1 exit /b 12
"@ | Set-Content -LiteralPath $uninstallBat -Encoding ASCII

Write-Host '>> Compiling Uninstall.exe (static /MT)...' -ForegroundColor Cyan
& cmd.exe /c $uninstallBat
if ($LASTEXITCODE -ne 0) { throw "Failed to compile Uninstall.exe (exit $LASTEXITCODE)" }

# 4. Compress staged app tree (including Uninstall.exe) into an LZX:21 CAB archive.
$ddfPath = Join-Path $workDir 'payload.ddf'
$ddfLines = New-Object System.Collections.Generic.List[string]
$ddfLines.Add('.OPTION EXPLICIT')
$ddfLines.Add('.Set CabinetNameTemplate=payload.cab')
$ddfLines.Add(".Set DiskDirectoryTemplate=$workDir")
$ddfLines.Add('.Set Cabinet=on')
$ddfLines.Add('.Set Compress=on')
$ddfLines.Add('.Set CompressionType=LZX')
$ddfLines.Add('.Set CompressionMemory=21')
$ddfLines.Add('.Set MaxDiskSize=0')
$ddfLines.Add('.Set FolderSizeThreshold=500000000')
$ddfLines.Add('.Set UniqueFiles=OFF')

$allFiles = @(Get-ChildItem -LiteralPath $stageApp -Recurse -File | Sort-Object FullName)
$byDir = $allFiles | Group-Object {
    $rel = $_.FullName.Substring($stageApp.Length + 1)
    $parent = Split-Path -Parent $rel
    if (-not $parent) { '' } else { $parent }
} | Sort-Object Name

foreach ($group in $byDir) {
    if ($group.Name) {
        $ddfLines.Add(".Set DestinationDir=$($group.Name)")
    } else {
        $ddfLines.Add('.Set DestinationDir=')
    }
    foreach ($f in ($group.Group | Sort-Object Name)) {
        $ddfLines.Add("`"$($f.FullName)`" `"$($f.Name)`"")
    }
}
$ddfLines | Set-Content -LiteralPath $ddfPath -Encoding ASCII

Write-Host '>> Compressing payload with LZX:21 (makecab.exe)...' -ForegroundColor Cyan
Push-Location $workDir
try {
    & makecab.exe /V1 /F $ddfPath
    if ($LASTEXITCODE -ne 0) { throw "makecab failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
}
$cabPath = Join-Path $workDir 'payload.cab'
if (-not (Test-Path -LiteralPath $cabPath)) { throw 'payload.cab was not generated.' }
$cabSizeMb = [Math]::Round((Get-Item -LiteralPath $cabPath).Length / 1MB, 2)
Write-Host "   [OK] payload.cab created ($cabSizeMb MiB)" -ForegroundColor Green

# 5. Compile standalone Setup.exe embedding payload.cab as RCDATA.
$setupName = "Driver76-ReLifted-$Version-Setup.exe"
$setupExe  = Join-Path $OutputDir $setupName
$setupRes  = Join-Path $workDir 'setup.res'
$setupBat  = Join-Path $workDir 'build_setup.cmd'
if (Test-Path -LiteralPath $setupExe) { Remove-Item -LiteralPath $setupExe -Force }

@"
@echo off
setlocal
call "$vsDevCmd" -arch=x64 -host_arch=x64 -no_logo >nul
if errorlevel 1 exit /b 20
rc /nologo /i "$workDir" /i "$assetsDir" /fo "$setupRes" "$installerSrcDir\setup.rc"
if errorlevel 1 exit /b 21
cl /nologo /std:c++20 /O2 /MT /EHsc /DUNICODE /D_UNICODE /I"$workDir" "$installerSrcDir\setup_main.cpp" /Fo"$workDir\setup_main.obj" /Fe"$setupExe" "$setupRes" /link /SUBSYSTEM:WINDOWS /MANIFEST:NO comctl32.lib cabinet.lib dwmapi.lib ole32.lib shell32.lib advapi32.lib gdi32.lib msimg32.lib user32.lib uuid.lib
if errorlevel 1 exit /b 22
"@ | Set-Content -LiteralPath $setupBat -Encoding ASCII

Write-Host ">> Compiling $setupName (static /MT)..." -ForegroundColor Cyan
& cmd.exe /c $setupBat
if ($LASTEXITCODE -ne 0) { throw "Failed to compile $setupName (exit $LASTEXITCODE)" }

# 6. Verify Setup.exe has ZERO non-system MSVC runtime DLL dependencies.
$dumpBat = Join-Path $workDir 'check_imports.cmd'
@"
@echo off
call "$vsDevCmd" -arch=x64 -host_arch=x64 -no_logo >nul
dumpbin /nologo /dependents "$setupExe"
"@ | Set-Content -LiteralPath $dumpBat -Encoding ASCII

$dumpOut = & cmd.exe /c $dumpBat
$imports = @($dumpOut | Where-Object { $_ -match '^\s+[A-Za-z0-9._-]+\.dll\s*$' } | ForEach-Object { $_.Trim() })
$badImports = @($imports | Where-Object { $_ -match '^(MSVCP|VCRUNTIME|CONCRT)' })
if ($badImports.Count -gt 0) {
    throw "Setup.exe must not depend on MSVC runtime DLLs, found: $($badImports -join ', ')"
}

# 7. Write SHA-256 checksum and clean up temporary build directory.
$hash = (Get-FileHash -LiteralPath $setupExe -Algorithm SHA256).Hash.ToLowerInvariant()
$size = (Get-Item -LiteralPath $setupExe).Length
$shaPath = $setupExe + '.sha256'
"$hash  $setupName" | Set-Content -LiteralPath $shaPath -Encoding UTF8

Remove-Item -LiteralPath $workDir -Recurse -Force

Write-Host ("Installer built and verified OK: {0} ({1:N1} MiB, SHA256={2})" -f $setupName, ($size / 1MB), $hash) -ForegroundColor Green
Write-Host "  Imports: $($imports -join ', ')"
