param(
    [string]$Configuration = "Release",
    [string]$Runtime = "win-x64"
)

$ErrorActionPreference = "Stop"
$WinDir = Split-Path -Parent $PSScriptRoot
$RootDir = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $WinDir))
$NativeOut = Join-Path $WinDir "native\out"
New-Item -ItemType Directory -Force -Path $NativeOut | Out-Null

Write-Host "==> 1. Verifying 10-language catalogs..."
python "$RootDir\scripts\sync_i18n.py" --check
if ($LASTEXITCODE -ne 0) { throw "sync_i18n.py failed with exit code $LASTEXITCODE" }

Write-Host "==> 2. Building Rust transport DLL -> dingpin_transport.dll..."
cargo rustc --manifest-path "$RootDir\third_party\openuu\Cargo.toml" -p openuu-core --lib --release --crate-type cdylib
if ($LASTEXITCODE -ne 0) { throw "cargo rustc failed with exit code $LASTEXITCODE" }
$SrcDll = Join-Path $RootDir "third_party\openuu\target\release\openuu_core.dll"
if (-not (Test-Path $SrcDll)) {
    throw "Expected Rust transport DLL not found: $SrcDll"
}
Copy-Item $SrcDll (Join-Path $NativeOut "dingpin_transport.dll") -Force

Write-Host "==> 3. Building C++17 native media DLL & tally-hook.exe..."
$NativeBuild = Join-Path $WinDir "native\build"
cmake -S (Join-Path $WinDir "native") -B $NativeBuild -A x64
if ($LASTEXITCODE -ne 0) { throw "cmake configure failed with exit code $LASTEXITCODE" }
cmake --build $NativeBuild --config $Configuration
if ($LASTEXITCODE -ne 0) { throw "cmake build failed with exit code $LASTEXITCODE" }

$WinMediaDll = Join-Path $NativeOut "dingpin_win_media.dll"
$TransportDll = Join-Path $NativeOut "dingpin_transport.dll"
if (-not (Test-Path $WinMediaDll)) {
    throw "Expected C++ media DLL not found: $WinMediaDll"
}
if (-not (Test-Path $TransportDll)) {
    throw "Expected transport DLL not found: $TransportDll"
}

Write-Host "==> 4. Publishing Tally Agent WPF Desktop Host ($Runtime)..."
$PublishDir = Join-Path $WinDir "build\publish-$Runtime"
foreach ($file in @("DingPin.exe", "DingPin.dll", "DingPin.deps.json", "DingPin.runtimeconfig.json", "DingPin.pdb")) {
    $oldHost = Join-Path $PublishDir $file
    if (Test-Path $oldHost) { Remove-Item $oldHost -Force }
}
dotnet publish (Join-Path $WinDir "DingPin.csproj") -c $Configuration -r $Runtime --self-contained true -o $PublishDir
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE" }

foreach ($dll in @("Tally.exe", "dingpin_transport.dll", "dingpin_win_media.dll", "tally-hook.exe")) {
    $pubDll = Join-Path $PublishDir $dll
    if (-not (Test-Path $pubDll)) {
        throw "Required component missing from publish output: $pubDll"
    }
}

Write-Host "==> Done: $PublishDir"
