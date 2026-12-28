<#
.SYNOPSIS
  1-click setup and build assistant for Driver '76 ReLifted on Windows 10/11 x64.

.DESCRIPTION
  Checks for (or installs via winget) Git, Python 3.10+, and Visual Studio x64
  C++ Build Tools (with CMake and Ninja), prompts for your PSP Driver '76 ISO
  (Europe ULES-00740 v1.01 or USA ULUS-10235 v1.01) if not already in
  game-files/, verifies the disc image read-only, compiles the native DirectX 12
  Windows x64 executable, and launches the game.
#>
param(
    [string]$Iso = '',
    [int]$Jobs = 0,
    [ValidateSet('en', 'es', 'fr', 'de', 'it')]
    [string]$Language = 'en',
    [string]$ProfileName = 'Player',
    [switch]$NoAutoInstall,
    [switch]$NoLaunch,
    [switch]$CheckToolsOnly
)

$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

function Write-Step([string]$Msg) {
    Write-Host ""
    Write-Host ">> $Msg" -ForegroundColor Cyan
}

function Write-Ok([string]$Msg) {
    Write-Host "   [OK] $Msg" -ForegroundColor Green
}

function Write-Warn([string]$Msg) {
    Write-Host "   [!] $Msg" -ForegroundColor Yellow
}

function Refresh-ProcessPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @()
    foreach ($p in ($machine, $user, $env:Path)) {
        if ($p) {
            foreach ($seg in ($p -split ';')) {
                $t = $seg.Trim()
                if ($t -and ($parts -notcontains $t)) { $parts += $t }
            }
        }
    }
    $env:Path = $parts -join ';'
}

function Test-RealPython([string]$Exe) {
    if (-not $Exe -or -not (Test-Path -LiteralPath $Exe)) { return $false }
    if ($Exe -match 'WindowsApps\\python') { return $false }
    try {
        $ver = & $Exe -c "import sys; print(f'{sys.version_info[0]}.{sys.version_info[1]}')" 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $ver) { return $false }
        return ([version]$ver.Trim() -ge [version]'3.10')
    } catch {
        return $false
    }
}

function Find-Python {
    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($cmd in @('python', 'python3')) {
        foreach ($c in (Get-Command $cmd -All -ErrorAction SilentlyContinue)) {
            if ($c.Source) { $candidates.Add($c.Source) }
        }
    }
    $pyLauncher = Get-Command 'py' -ErrorAction SilentlyContinue
    if ($pyLauncher) {
        try {
            $resolved = & $pyLauncher.Source -3 -c "import sys; print(sys.executable)" 2>$null
            if ($LASTEXITCODE -eq 0 -and $resolved) { $candidates.Add($resolved.Trim()) }
        } catch {}
    }
    foreach ($root in @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Python'),
        'C:\Program Files',
        'C:\'
    )) {
        if (Test-Path -LiteralPath $root) {
            foreach ($dir in (Get-ChildItem -LiteralPath $root -Directory -Filter 'Python3*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
                $candidates.Add((Join-Path $dir.FullName 'python.exe'))
            }
        }
    }
    foreach ($cand in $candidates) {
        if (Test-RealPython $cand) { return (Resolve-Path -LiteralPath $cand).Path }
    }
    return $null
}

function Find-Git {
    $cmd = Get-Command 'git' -ErrorAction SilentlyContinue
    if ($cmd -and (Test-Path -LiteralPath $cmd.Source)) { return $cmd.Source }
    foreach ($p in @(
        'C:\Program Files\Git\cmd\git.exe',
        'C:\Program Files (x86)\Git\cmd\git.exe',
        (Join-Path $env:LOCALAPPDATA 'Programs\Git\cmd\git.exe')
    )) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}

function Find-VsBuildTools {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path -LiteralPath $vswhere) {
        $found = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
        if ($found) {
            $dir = $found.Trim()
            if (Test-Path -LiteralPath (Join-Path $dir 'Common7\Tools\VsDevCmd.bat')) { return $dir }
        }
    }
    return $null
}

function Install-ViaWinget([string]$Id, [string]$Label, [string[]]$ExtraArgs = @()) {
    $winget = Get-Command 'winget' -ErrorAction SilentlyContinue
    if (-not $winget) {
        throw "Missing $Label and winget is unavailable. Install $Label manually and re-run Build-ReLifted.bat."
    }
    Write-Warn "Installing $Label via winget ($Id)..."
    $argsList = @('install', '--id', $Id, '-e', '--accept-package-agreements', '--accept-source-agreements') + $ExtraArgs
    & $winget.Source @argsList
    if ($LASTEXITCODE -ne 0) {
        throw "winget failed to install $Label (exit code $LASTEXITCODE)."
    }
    Refresh-ProcessPath
}

function Select-IsoDialog {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = "Select your Driver '76 PSP ISO (Europe ULES-00740 or USA ULUS-10235 v1.01)"
    $dialog.Filter = 'PSP Disc Images (*.iso)|*.iso|All files (*.*)|*.*'
    $dialog.CheckFileExists = $true
    $defaultDir = Join-Path $RepoRoot 'game-files'
    if (Test-Path -LiteralPath $defaultDir) { $dialog.InitialDirectory = $defaultDir }
    $result = $dialog.ShowDialog()
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        return $dialog.FileName
    }
    return ''
}

Write-Step 'Checking Windows x64 build toolchain'

$gitExe = Find-Git
if (-not $gitExe) {
    if ($NoAutoInstall -or $CheckToolsOnly) { throw 'Git is not installed.' }
    Install-ViaWinget 'Git.Git' 'Git'
    $gitExe = Find-Git
    if (-not $gitExe) { throw 'Git was installed but git.exe was not found on PATH. Re-open Build-ReLifted.bat.' }
}
Write-Ok "Git: $gitExe"

$pythonExe = Find-Python
if (-not $pythonExe) {
    if ($NoAutoInstall -or $CheckToolsOnly) { throw 'Python 3.10+ is not installed.' }
    Install-ViaWinget 'Python.Python.3.12' 'Python 3.12'
    $pythonExe = Find-Python
    if (-not $pythonExe) { throw 'Python was installed but python.exe was not found. Re-open Build-ReLifted.bat.' }
}
Write-Ok "Python: $pythonExe"

$vsRoot = Find-VsBuildTools
if (-not $vsRoot) {
    if ($NoAutoInstall -or $CheckToolsOnly) {
        throw 'Visual Studio x64 C++ Build Tools (with CMake and Ninja) are not installed.'
    }
    Install-ViaWinget 'Microsoft.VisualStudio.2022.BuildTools' 'Visual Studio C++ Build Tools' @(
        '--override',
        '--quiet --wait --norestart --add Microsoft.VisualStudio.Workload.VCTools --add Microsoft.VisualStudio.Component.VC.CMake.Project --includeRecommended'
    )
    $vsRoot = Find-VsBuildTools
    if (-not $vsRoot) { throw 'Visual Studio C++ Build Tools were not detected after installation.' }
}
Write-Ok "Visual Studio C++ Tools: $vsRoot"

if ($CheckToolsOnly) {
    Write-Ok 'All required build tools are present.'
    exit 0
}

Write-Step "Locating Driver '76 ISO (Europe ULES-00740 or USA ULUS-10235 v1.01)"
if (-not $Iso) {
    $gameFiles = Join-Path $RepoRoot 'game-files'
    if (Test-Path -LiteralPath $gameFiles) {
        $existing = @(Get-ChildItem -LiteralPath $gameFiles -File -Filter '*.iso' -ErrorAction SilentlyContinue)
        if ($existing.Count -eq 1) {
            $Iso = $existing[0].FullName
            Write-Ok "Found ISO in game-files/: $($existing[0].Name)"
        }
    }
}
if (-not $Iso) {
    Write-Host "   Select your own PSP Driver '76 .iso file in the dialog..." -ForegroundColor White
    $Iso = Select-IsoDialog
    if (-not $Iso) {
        throw "No ISO selected. Place your ULES-00740 or ULUS-10235 .iso in game-files/ or pass -Iso <path>."
    }
}
$Iso = (Resolve-Path -LiteralPath $Iso).Path
Write-Ok "ISO: $Iso"

Write-Step 'Verifying disc image (read-only SHA-256 check)'
& $pythonExe (Join-Path $RepoRoot 'driver76.py') verify --iso $Iso
if ($LASTEXITCODE -ne 0) {
    throw "ISO verification failed (exit code $LASTEXITCODE)."
}

if ($Jobs -le 0) {
    $cores = [Environment]::ProcessorCount
    $Jobs = [Math]::Max(2, [Math]::Min(6, $cores - 2))
}

Write-Step "Building Driver '76 native Windows x64 executable ($Jobs parallel jobs)"
$vsDevCmd = Join-Path $vsRoot 'Common7\Tools\VsDevCmd.bat'
$pyDir = Split-Path -Parent $pythonExe
$gitDir = Split-Path -Parent $gitExe
$cmdLine = "set `"PATH=$pyDir;$gitDir;%PATH%`" && call `"$vsDevCmd`" -arch=x64 -host_arch=x64 -no_logo && `"$pythonExe`" `"$RepoRoot\driver76.py`" build --iso `"$Iso`" --jobs $Jobs"
& cmd.exe /c $cmdLine
if ($LASTEXITCODE -ne 0) {
    throw "Build failed with exit code $LASTEXITCODE."
}
Write-Ok "Build completed successfully."

if (-not $NoLaunch) {
    Write-Step "Launching Driver '76 ReLifted (language=$Language, profile=$ProfileName)"
    & $pythonExe (Join-Path $RepoRoot 'driver76.py') run --language $Language --profile-name $ProfileName
    exit $LASTEXITCODE
}
