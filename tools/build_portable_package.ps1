<#
.SYNOPSIS
  Build a ready-to-play portable Windows x64 archive for Driver '76 ReLifted.

.DESCRIPTION
  Produces the standard ReLifted portable folder layout inside
  Driver76-ReLifted-<version>-Windows-x64.zip (+ .sha256):

    Driver 76 ReLifted\
      Driver 76 ReLifted.exe    (opens the shared library or the portable launcher)
      relifted.game.json
      data\
        driver76.exe            (DirectX 12 native game runtime - Europe ULES-00740)
        driver76_usa.exe        (DirectX 12 native game runtime - USA ULUS-10235, when built)
        PSPNative.ini
        ProperShaders.ini
        gamecontrollerdb.txt
        avcodec/avformat/avutil/swresample/swscale/SDL3 + MSVC CRT DLLs
        profiles\ULES00740.json
        profiles\ULUS10235.json
        THIRD_PARTY_NOTICES.md, COPYING.LGPLv2.1, SDL3-LICENSE.txt, CLOUDWORKS_ATTRIBUTION.md

  Zero copyrighted disc files, movies, audio tracks, saves, or batch scripts are
  included: players launch Driver 76 ReLifted.exe and select their own supported
  PSP ISO (Europe ULES-00740 or USA ULUS-10235 v1.01) on first launch.
#>
param(
    [string]$RepoRoot = '',
    [string]$OutputDir = '',
    [string]$Version = '0.2.2',
    [switch]$StageOnly,
    [switch]$GameOnly
)

$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) {
    $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
}
if (-not $OutputDir) {
    $OutputDir = Join-Path $RepoRoot 'build\release'
}

function Find-MsvcCrtRedistDir {
    $candidates = New-Object System.Collections.Generic.List[string]
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path -LiteralPath $vswhere) {
        $installs = @(& $vswhere -all -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath)
        foreach ($inst in $installs) {
            if (-not $inst) { continue }
            $redistRoot = Join-Path $inst 'VC\Redist\MSVC'
            if (Test-Path -LiteralPath $redistRoot) {
                $dirs = Get-ChildItem -LiteralPath $redistRoot -Directory -ErrorAction SilentlyContinue |
                        Sort-Object Name -Descending
                foreach ($d in $dirs) {
                    $crt = Get-ChildItem -LiteralPath (Join-Path $d.FullName 'x64') -Directory -Filter 'Microsoft.VC*.CRT' -ErrorAction SilentlyContinue |
                           Sort-Object Name -Descending | Select-Object -First 1
                    if ($crt -and (Test-Path -LiteralPath (Join-Path $crt.FullName 'vcruntime140.dll'))) {
                        $candidates.Add($crt.FullName)
                    }
                }
            }
        }
    }
    foreach ($base in @(
        'C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\VC\Redist\MSVC',
        'C:\Program Files\Microsoft Visual Studio\2022\BuildTools\VC\Redist\MSVC',
        'C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Redist\MSVC'
    )) {
        if (-not (Test-Path -LiteralPath $base)) { continue }
        foreach ($d in (Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
            $crt = Get-ChildItem -LiteralPath (Join-Path $d.FullName 'x64') -Directory -Filter 'Microsoft.VC*.CRT' -ErrorAction SilentlyContinue |
                   Sort-Object Name -Descending | Select-Object -First 1
            if ($crt -and (Test-Path -LiteralPath (Join-Path $crt.FullName 'vcruntime140.dll'))) {
                $candidates.Add($crt.FullName)
            }
        }
    }
    if ($candidates.Count -gt 0) { return $candidates[0] }
    return $null
}

$binSrc      = Join-Path $RepoRoot 'build\native\bin'
$runtimeExe  = Join-Path $binSrc 'PSPNative.exe'
$usaRuntimeExe = Join-Path $RepoRoot 'build\usa\native\bin\PSPNative.exe'
$launcherExe = Join-Path $RepoRoot 'build\launcher\Driver 76 ReLifted.exe'

if (-not (Test-Path -LiteralPath $runtimeExe)) {
    throw "Missing compiled game runtime: $runtimeExe. Run build.cmd first."
}
if (-not (Test-Path -LiteralPath $launcherExe)) {
    throw "Missing compiled GUI launcher: $launcherExe. Run build.cmd first."
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$stageRoot = Join-Path $OutputDir "stage-portable-$Version"
$appRoot   = Join-Path $stageRoot 'Driver 76 ReLifted'
$dataDir   = Join-Path $appRoot 'data'
$profDir   = Join-Path $dataDir 'profiles'
$zipName   = "Driver76-ReLifted-$Version-Windows-x64.zip"
$zipPath   = Join-Path $OutputDir $zipName

if (Test-Path -LiteralPath $stageRoot) { Remove-Item -LiteralPath $stageRoot -Recurse -Force }
if (-not $StageOnly -and (Test-Path -LiteralPath $zipPath)) { Remove-Item -LiteralPath $zipPath -Force }
New-Item -ItemType Directory -Path $profDir -Force | Out-Null

# 1. Top-level GUI Launcher executable (the ONLY file next to data\).
Copy-Item -LiteralPath $launcherExe -Destination (Join-Path $appRoot 'Driver 76 ReLifted.exe') -Force

# 2. Core game runtime + open-source DLLs, configs, and notices inside data\.
Copy-Item -LiteralPath $runtimeExe -Destination (Join-Path $dataDir 'driver76.exe') -Force
if (Test-Path -LiteralPath $usaRuntimeExe) {
    Copy-Item -LiteralPath $usaRuntimeExe -Destination (Join-Path $dataDir 'driver76_usa.exe') -Force
}

$dataCopyPatterns = @(
    'PSPNative.ini',
    'ProperShaders.ini',
    'gamecontrollerdb.txt',
    '*.dll',
    '*LICENSE*',
    '*ATTRIBUTION*',
    'COPYING*'
)
foreach ($pat in $dataCopyPatterns) {
    foreach ($file in (Get-ChildItem -LiteralPath $binSrc -File -Filter $pat -ErrorAction SilentlyContinue)) {
        Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $dataDir $file.Name) -Force
    }
}
# Disable GTA VCS CloudWorks volumetric cloud injection by default for Driver '76.
$stagedProperShaders = Join-Path $dataDir 'ProperShaders.ini'
if (Test-Path -LiteralPath $stagedProperShaders) {
    $psText = Get-Content -LiteralPath $stagedProperShaders -Raw
    $psText = $psText -replace '(?m)^Enabled=true\b', 'Enabled=false'
    [System.IO.File]::WriteAllText($stagedProperShaders, $psText, [System.Text.UTF8Encoding]::new($false))
}
# Set defaults for new installs independently of local build settings.
$stagedIni = Join-Path $dataDir 'PSPNative.ini'
if (Test-Path -LiteralPath $stagedIni) {
    $iniText = Get-Content -LiteralPath $stagedIni -Raw
    $iniText = $iniText -replace '(?m)^AnisotropicFiltering=1\b', 'AnisotropicFiltering=16'
    $iniText = $iniText -replace '(?m)^FrameRate=\d+\b', 'FrameRate=0'
    $iniText = [regex]::Replace($iniText, '(?ims)^[ \t]*\[Audio\][^\r\n]*\r?\n.*?(?=^[ \t]*\[|\z)', {
        param($audioSection)
        $section = $audioSection.Value -replace '(?m)^[ \t]*Enabled[ \t]*=[^\r\n]*', 'Enabled=true'
        $section -replace '(?m)^[ \t]*Volume[ \t]*=[^\r\n]*', 'Volume=100'
    })
    [System.IO.File]::WriteAllText($stagedIni, $iniText, [System.Text.UTF8Encoding]::new($false))
}

# 3. Bundle MSVC x64 CRT redistributable DLLs inside data\ so driver76.exe runs on clean Windows PCs.
$crtDir = Find-MsvcCrtRedistDir
if ($crtDir) {
    foreach ($dll in (Get-ChildItem -LiteralPath $crtDir -File -Filter '*.dll')) {
        Copy-Item -LiteralPath $dll.FullName -Destination (Join-Path $dataDir $dll.Name) -Force
    }
} else {
    Write-Warning 'MSVC CRT redistributable folder was not found; target PCs may need the VC++ x64 Redistributable.'
}

foreach ($prof in (Get-ChildItem -LiteralPath (Join-Path $RepoRoot 'profiles') -File -Filter '*.json')) {
    Copy-Item -LiteralPath $prof.FullName -Destination (Join-Path $profDir $prof.Name) -Force
}
Copy-Item -LiteralPath (Join-Path $RepoRoot 'LICENSE') -Destination (Join-Path $dataDir 'LICENSE') -Force
Copy-Item -LiteralPath (Join-Path $RepoRoot 'THIRD_PARTY_NOTICES.md') -Destination (Join-Path $dataDir 'THIRD_PARTY_NOTICES.md') -Force

. (Join-Path $PSScriptRoot 'launcher_release.ps1')
if (!$GameOnly) { Copy-ReLiftedLauncher -Destination $dataDir -Installer:$StageOnly }
foreach ($asset in 'driver76-logo.png', 'driver76.ico') {
    Copy-Item -LiteralPath (Join-Path $RepoRoot "assets\$asset") -Destination $dataDir -Force
}
$manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'driver76.manifest.json') -Raw | ConvertFrom-Json
$manifest.packageVersion = $Version
[IO.File]::WriteAllText((Join-Path $appRoot 'relifted.game.json'), ($manifest | ConvertTo-Json -Depth 10))

# Verify the staged layout and reject private files.
$topItems = @(Get-ChildItem -LiteralPath $appRoot | Select-Object -ExpandProperty Name | Sort-Object)
if (($topItems -join ',') -ne 'data,Driver 76 ReLifted.exe,relifted.game.json') {
    throw "Unexpected top-level portable layout: $($topItems -join ', ')"
}

$forbidden = @('.iso', '.cso', '.bin', '.prx', '.psp', '.pmf', '.at3', '.sav', '.log', '.bat', '.cmd', '.ps1', '.pdb')
foreach ($f in @(Get-ChildItem -LiteralPath $appRoot -Recurse -File)) {
    if ($forbidden -contains $f.Extension.ToLowerInvariant()) {
        throw "Refusing to package forbidden file in portable bundle: $($f.FullName)"
    }
}

if ($StageOnly -or $GameOnly) {
    Write-Output "Staged portable tree at: $appRoot"
    return
}

Compress-Archive -Path $appRoot -DestinationPath $zipPath -CompressionLevel Optimal
$zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
$zipSize = (Get-Item -LiteralPath $zipPath).Length

Remove-Item -LiteralPath $stageRoot -Recurse -Force
"$zipHash  $zipName" | Set-Content -LiteralPath ($zipPath + '.sha256') -Encoding UTF8

Write-Output ("Portable Windows package created: {0} ({1:N1} MiB, SHA256={2})" -f $zipName, ($zipSize / 1MB), $zipHash)
