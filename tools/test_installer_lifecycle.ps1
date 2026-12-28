<#
.SYNOPSIS
  End-to-end automated install, upgrade, and uninstall lifecycle test for
  Driver76-ReLifted-<version>-Setup.exe.

.DESCRIPTION
  Runs silent installation into a disposable temporary folder (no shortcuts, no
  auto-launch), verifies the installed tree and Add/Remove Programs registry
  registration, tests that an in-place upgrade preserves user saves and
  PSPNative.ini, runs silent Uninstall.exe, and verifies all program binaries
  and registry keys are cleanly removed while saves and settings survive.
#>
param(
    [string]$SetupExe = ''
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $SetupExe) {
    $found = Get-ChildItem -LiteralPath (Join-Path $repoRoot 'build\release') -Filter 'Driver76-ReLifted-*-Setup.exe' -ErrorAction SilentlyContinue |
             Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $found) { throw 'No Driver76-ReLifted-*-Setup.exe found in build\release\. Run tools\build_release.ps1 first.' }
    $SetupExe = $found.FullName
}
if (-not (Test-Path -LiteralPath $SetupExe)) {
    throw "Setup executable not found: $SetupExe"
}

# The common installer and the original native installer use different silent flags.
if ((Get-Item -LiteralPath $SetupExe).VersionInfo.ProductName.Trim() -eq 'Driver 76 ReLifted') {
    & (Join-Path $PSScriptRoot 'test-game-release.ps1') -SetupPath $SetupExe
    return
}

$regPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Driver76ReLifted'
$testDir = Join-Path ([System.IO.Path]::GetTempPath()) ("driver76-install-test-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))

try {
    # 1. Clean silent install.
    Write-Output "Testing silent install -> $testDir"
    $proc = Start-Process -FilePath $SetupExe -ArgumentList @('--silent', '--no-launch', '--no-shortcuts', '--dir', $testDir) -PassThru -Wait
    if ($proc.ExitCode -ne 0) { throw "Setup.exe exited with code $($proc.ExitCode)" }

    $expected = @(
        'Driver 76 ReLifted.exe',
        'relifted.game.json',
        'data\driver76-logo.png',
        'data\driver76.ico',
        'Uninstall.exe',
        'data\driver76.exe',
        'data\PSPNative.ini',
        'data\ProperShaders.ini',
        'data\SDL3.dll',
        'data\avcodec-61.dll',
        'data\vcruntime140.dll',
        'data\profiles\ULES00740.json',
        'data\profiles\ULUS10235.json',
        'data\THIRD_PARTY_NOTICES.md'
    )
    foreach ($rel in $expected) {
        $p = Join-Path $testDir $rel
        if (-not (Test-Path -LiteralPath $p)) { throw "Missing installed file: $rel" }
    }
    if (-not (Test-Path -LiteralPath $regPath)) {
        throw "Uninstall registry entry was not created at $regPath"
    }
    $regProps = Get-ItemProperty -LiteralPath $regPath
    if ($regProps.InstallLocation -ne $testDir) {
        throw "Registry InstallLocation mismatch: $($regProps.InstallLocation)"
    }

    # 2. Verify in-place upgrade preserves user saves and custom PSPNative.ini.
    $saveDir = Join-Path $testDir 'data\SAVEDATA\ULES00740001'
    New-Item -ItemType Directory -Path $saveDir -Force | Out-Null
    $saveFile = Join-Path $saveDir '00000000.000'
    'SENTINEL_SAVE_DATA' | Set-Content -LiteralPath $saveFile -Encoding ASCII

    $iniFile = Join-Path $testDir 'data\PSPNative.ini'
    Add-Content -LiteralPath $iniFile -Value '; USER_CUSTOM_MARKER_76'

    Write-Output 'Testing in-place upgrade preservation...'
    $proc2 = Start-Process -FilePath $SetupExe -ArgumentList @('--silent', '--no-launch', '--no-shortcuts', '--dir', $testDir) -PassThru -Wait
    if ($proc2.ExitCode -ne 0) { throw "Upgrade Setup.exe exited with code $($proc2.ExitCode)" }
    if ((Get-Content -LiteralPath $saveFile -Raw).Trim() -ne 'SENTINEL_SAVE_DATA') {
        throw 'Upgrade modified or deleted user save data!'
    }
    if (-not ((Get-Content -LiteralPath $iniFile -Raw) -match 'USER_CUSTOM_MARKER_76')) {
        throw 'Upgrade overwrote existing data\PSPNative.ini!'
    }

    # 3. Verify silent uninstall removes binaries + registry while preserving saves & PSPNative.ini.
    Write-Output 'Testing silent uninstall...'
    $uninst = Join-Path $testDir 'Uninstall.exe'
    $proc3 = Start-Process -FilePath $uninst -ArgumentList @('--silent') -PassThru -Wait
    if ($proc3.ExitCode -ne 0) { throw "Uninstall.exe exited with code $($proc3.ExitCode)" }

    # Wait briefly for Uninstall.exe's detached cmd.exe self-cleanup.
    for ($i = 0; $i -lt 20; $i++) {
        if (-not (Test-Path -LiteralPath $uninst)) { break }
        Start-Sleep -Milliseconds 250
    }

    foreach ($removed in @('relifted.game.json', 'data\driver76-logo.png', 'data\driver76.ico', 'Driver 76 ReLifted.exe', 'Uninstall.exe', 'data\driver76.exe', 'data\SDL3.dll', 'data\profiles\ULES00740.json', 'data\profiles\ULUS10235.json')) {
        $p = Join-Path $testDir $removed
        if (Test-Path -LiteralPath $p) { throw "Uninstall left behind file: $removed" }
    }
    if (Test-Path -LiteralPath $regPath) {
        throw "Uninstall did not remove registry key $regPath"
    }
    if (-not (Test-Path -LiteralPath $saveFile)) {
        throw 'Uninstall deleted user save data!'
    }
    if (-not (Test-Path -LiteralPath $iniFile)) {
        throw 'Uninstall deleted user PSPNative.ini!'
    }

    Write-Output 'Installer lifecycle test passed: install, upgrade preservation, and clean uninstall verified.'
} finally {
    if (Test-Path -LiteralPath $testDir) {
        Remove-Item -LiteralPath $testDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
