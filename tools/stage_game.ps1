$gameName = 'Driver 76 ReLifted'
$gameSlug = 'Driver76'

function New-GamePayload {
    param($Root, $Stage, $Version, $RuntimeDir, $Edition)
    $workspace = Split-Path -Parent $Stage
    & (Join-Path $PSScriptRoot 'build_portable_package.ps1') -RepoRoot $Root -OutputDir $workspace -Version $Version -GameOnly
    $source = Join-Path $workspace "stage-portable-$Version\$gameName"
    Copy-Item -Path "$source\*" -Destination $Stage -Recurse -Force
}
