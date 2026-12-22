param(
    [string]$Configuration = "Release",
    [string]$Runtime = "win-x64"
)

$ErrorActionPreference = "Stop"
$WinDir = Split-Path -Parent $PSScriptRoot
$RootDir = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $WinDir))

Write-Host "==> 1. Verifying 10-language catalogs..."
python "$RootDir\scripts\sync_i18n.py" --check
if ($LASTEXITCODE -ne 0) { throw "sync_i18n.py failed with exit code $LASTEXITCODE" }

Write-Host "==> 2. Publishing Tally Meeting WPF app ($Runtime, zero openuu/Node Pi)..."
$PublishDir = Join-Path $WinDir "build\publish-meeting-$Runtime"
dotnet publish (Join-Path $WinDir "TallyMeeting.csproj") -c $Configuration -r $Runtime --self-contained true -o $PublishDir
if ($LASTEXITCODE -ne 0) { throw "dotnet publish TallyMeeting failed with exit code $LASTEXITCODE" }

foreach ($required in @("TallyMeeting.exe", "network\default_endpoints.json", "network\tally-origin.crt")) {
    $path = Join-Path $PublishDir $required
    if (-not (Test-Path $path)) {
        throw "Required component missing from Tally Meeting publish output: $path"
    }
}
foreach ($forbidden in @("dingpin_transport.dll", "dingpin_win_media.dll", "tally-hook.exe", "Pi\node.exe")) {
    $path = Join-Path $PublishDir $forbidden
    if (Test-Path $path) {
        throw "Forbidden component leaked into Tally Meeting publish output: $path"
    }
}

Write-Host "==> Done: $PublishDir"
