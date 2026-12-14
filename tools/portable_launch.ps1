<#
.SYNOPSIS
  Zero-dependency Windows launcher for the Driver '76 ReLifted portable bundle.

.DESCRIPTION
  On first run, prompts the player to select their own European PSP Driver '76
  ISO (ULES-00740 v1.01), verifies SHA-256, extracts the 15 disc files plus
  seekable PMF videos and ATRAC3 audio tracks into local data/ folders, and
  launches PSPNative.exe. Requires no Python, Git, or Visual Studio installation.
#>
param(
    [string]$Iso = '',
    [ValidateSet('en', 'es', 'fr', 'de', 'it')]
    [string]$Language = 'en',
    [string]$ProfileName = 'Player',
    [switch]$PrepareOnly
)

$ErrorActionPreference = 'Stop'
$BundleRoot = (Resolve-Path $PSScriptRoot).Path
$BinDir     = Join-Path $BundleRoot 'bin'
$ExePath    = Join-Path $BinDir 'PSPNative.exe'
$ProfilePath = Join-Path $BundleRoot 'profiles\ULES00740.json'
$DataRoot   = Join-Path $BundleRoot 'data'
$DiscDir    = Join-Path $DataRoot 'disc'
$MoviesDir  = Join-Path $DataRoot 'movies'
$AudioDir   = Join-Path $DataRoot 'audio'

if (-not (Test-Path -LiteralPath $ExePath)) {
    throw "Missing runtime executable: $ExePath"
}
if (-not (Test-Path -LiteralPath $ProfilePath)) {
    throw "Missing disc profile: $ProfilePath"
}

$profile = Get-Content -LiteralPath $ProfilePath -Raw -Encoding UTF8 | ConvertFrom-Json
$bootPath = Join-Path $DiscDir ($profile.boot -replace '/', '\')

function Get-StreamSha256([System.IO.Stream]$Stream, [long]$Offset, [long]$Length) {
    $Stream.Seek($Offset, [System.IO.SeekOrigin]::Begin) | Out-Null
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $buf = New-Object byte[] (4 * 1024 * 1024)
        $remaining = $Length
        while ($remaining -gt 0) {
            $toRead = [int][Math]::Min($buf.Length, $remaining)
            $n = $Stream.Read($buf, 0, $toRead)
            if ($n -le 0) { throw 'Unexpected end of file while hashing.' }
            $sha.TransformBlock($buf, 0, $n, $null, 0) | Out-Null
            $remaining -= $n
        }
        $sha.TransformFinalBlock([byte[]]@(), 0, 0) | Out-Null
        return ([System.BitConverter]::ToString($sha.Hash) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Copy-Extent([System.IO.Stream]$Source, [string]$DestPath, [long]$Offset, [long]$Length, [string]$ExpectedSha = '') {
    $parent = Split-Path -Parent $DestPath
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    if (Test-Path -LiteralPath $DestPath) {
        $existingLen = (Get-Item -LiteralPath $DestPath).Length
        if ($existingLen -eq $Length) {
            if (-not $ExpectedSha) { return $false }
            $actual = (Get-FileHash -LiteralPath $DestPath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($actual -eq $ExpectedSha) { return $false }
        }
    }
    $tmp = "$DestPath.part"
    $Source.Seek($Offset, [System.IO.SeekOrigin]::Begin) | Out-Null
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $out = [System.IO.File]::Open($tmp, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
    try {
        $buf = New-Object byte[] (4 * 1024 * 1024)
        $remaining = $Length
        while ($remaining -gt 0) {
            $toRead = [int][Math]::Min($buf.Length, $remaining)
            $n = $Source.Read($buf, 0, $toRead)
            if ($n -le 0) { throw "Truncated input while extracting $(Split-Path -Leaf $DestPath)" }
            $sha.TransformBlock($buf, 0, $n, $null, 0) | Out-Null
            $out.Write($buf, 0, $n)
            $remaining -= $n
        }
        $sha.TransformFinalBlock([byte[]]@(), 0, 0) | Out-Null
        $actual = ([System.BitConverter]::ToString($sha.Hash) -replace '-', '').ToLowerInvariant()
    } finally {
        $out.Dispose()
        $sha.Dispose()
    }
    if ($ExpectedSha -and $actual -ne $ExpectedSha) {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        throw "Checksum mismatch while extracting $(Split-Path -Leaf $DestPath)"
    }
    if (Test-Path -LiteralPath $DestPath) { Remove-Item -LiteralPath $DestPath -Force }
    Move-Item -LiteralPath $tmp -Destination $DestPath
    return $true
}

function Test-DataReady {
    if (-not (Test-Path -LiteralPath $bootPath)) { return $false }
    foreach ($prop in $profile.files.PSObject.Properties) {
        $p = Join-Path $DiscDir ($prop.Name -replace '/', '\')
        if (-not (Test-Path -LiteralPath $p) -or (Get-Item -LiteralPath $p).Length -ne [long]$prop.Value.size) {
            return $false
        }
    }
    $pmfs = @(Get-ChildItem -LiteralPath $MoviesDir -Filter '*.pmf' -File -ErrorAction SilentlyContinue)
    $at3s = @(Get-ChildItem -LiteralPath $AudioDir -Filter '*.at3' -File -ErrorAction SilentlyContinue)
    return ($pmfs.Count -ge 52 -and $at3s.Count -ge 161)
}

function Select-IsoDialog {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = "Select your Driver '76 PSP European ISO (ULES-00740 v1.01)"
    $dialog.Filter = 'PSP Disc Images (*.iso)|*.iso|All files (*.*)|*.*'
    $dialog.CheckFileExists = $true
    $dialog.InitialDirectory = $BundleRoot
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        return $dialog.FileName
    }
    return ''
}

if (-not (Test-DataReady) -or $Iso) {
    if (-not $Iso) {
        $localIsos = @(Get-ChildItem -LiteralPath $BundleRoot -File -Filter '*.iso' -ErrorAction SilentlyContinue)
        if ($localIsos.Count -eq 1) {
            $Iso = $localIsos[0].FullName
        } else {
            Write-Host "First-time setup: select your Driver '76 European PSP ISO (ULES-00740 v1.01)..." -ForegroundColor Cyan
            $Iso = Select-IsoDialog
            if (-not $Iso) {
                throw "No ISO selected. Place your ULES-00740 .iso next to Play-Driver76.bat or select it when prompted."
            }
        }
    }
    $Iso = (Resolve-Path -LiteralPath $Iso).Path
    $isoLen = (Get-Item -LiteralPath $Iso).Length
    Write-Host "Verifying ISO SHA-256 (read-only)..." -ForegroundColor Cyan
    if ($isoLen -ne [long]$profile.iso_size) {
        throw "ISO size mismatch. Expected $($profile.iso_size) bytes (ULES-00740 v1.01 Europe)."
    }
    $isoHash = (Get-FileHash -LiteralPath $Iso -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($isoHash -ne $profile.iso_sha256) {
        throw "ISO SHA-256 does not match ULES-00740 v1.01 (Europe)."
    }
    Write-Host "   [OK] Driver '76 ULES-00740 v1.01 verified." -ForegroundColor Green

    Write-Host "Extracting disc files to data\disc\..." -ForegroundColor Cyan
    $isoStream = [System.IO.File]::OpenRead($Iso)
    try {
        $copied = 0
        foreach ($prop in $profile.files.PSObject.Properties) {
            $dst = Join-Path $DiscDir ($prop.Name -replace '/', '\')
            if (Copy-Extent $isoStream $dst ([long]$prop.Value.lba * 2048L) ([long]$prop.Value.size) $prop.Value.sha256) {
                $copied++
            }
        }
        Write-Host "   [OK] Disc files ready ($copied extracted)." -ForegroundColor Green
    } finally {
        $isoStream.Dispose()
    }

    Write-Host "Staging movies and ATRAC3 audio tracks from ALL.PSP..." -ForegroundColor Cyan
    $allPsp = Join-Path $DiscDir 'PSP_GAME\USRDIR\ALL.PSP'
    $fs = [System.IO.File]::OpenRead($allPsp)
    try {
        $br = New-Object System.IO.BinaryReader($fs)
        $count = $br.ReadUInt32()
        $c1 = $br.ReadUInt32(); $c2 = $br.ReadUInt32(); $c3 = $br.ReadUInt32()
        if ($c1 -ne $count -or $c2 -ne $count -or $c3 -ne $count) {
            throw 'Invalid ALL.PSP index header.'
        }
        $entries = New-Object System.Collections.Generic.List[object]
        for ($i = 0; $i -lt $count; $i++) {
            $key  = $br.ReadUInt32()
            $off  = [long]$br.ReadUInt32()
            $sz   = [long]$br.ReadUInt32()
            $sz2  = [long]$br.ReadUInt32()
            if ($sz -ne $sz2 -or $sz -le 0) { throw 'Invalid ALL.PSP entry.' }
            $entries.Add([PSCustomObject]@{ Key = $key; Offset = $off; Size = $sz })
        }
        $movies = 0
        $audio  = 0
        $magic  = New-Object byte[] 4
        foreach ($e in $entries) {
            $fs.Seek($e.Offset, [System.IO.SeekOrigin]::Begin) | Out-Null
            if ($fs.Read($magic, 0, 4) -ne 4) { continue }
            $tag = [System.Text.Encoding]::ASCII.GetString($magic)
            if ($tag -eq 'PSMF') {
                [void](Copy-Extent $fs (Join-Path $MoviesDir "$($e.Offset).pmf") $e.Offset $e.Size)
                $movies++
            } elseif ($tag -eq 'RIFF') {
                [void](Copy-Extent $fs (Join-Path $AudioDir "$($e.Offset).at3") $e.Offset $e.Size)
                $audio++
            }
        }
        Write-Host "   [OK] Staged $movies movies and $audio ATRAC3 tracks." -ForegroundColor Green
    } finally {
        $fs.Dispose()
    }
}

if ($PrepareOnly) {
    Write-Host "Data preparation complete." -ForegroundColor Green
    exit 0
}

$env:DRIVER76_LANGUAGE = $Language
$env:DRIVER76_PROFILE_NAME = $ProfileName
Push-Location $BinDir
try {
    & $ExePath $bootPath $DiscDir
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
