# Register the development tree without staging a second launcher.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'launcher_release.ps1')
Register-ReLiftedGame -Manifest (Join-Path $PSScriptRoot '..\relifted.game.json')
