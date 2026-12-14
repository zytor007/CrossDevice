#Requires -Version 7.3
# PowerShell 7, .NET 10 SDK, stable Rust MSVC and Windows SDK.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Push-Location "$PSScriptRoot/.."
try {
    $triple = 'x86_64-pc-windows-msvc'
    $out = Join-Path $PWD 'target/windows'
    $version = (cargo metadata --no-deps --format-version 1 --locked | ConvertFrom-Json).packages |
        Where-Object name -eq 'cd-sync' | Select-Object -ExpandProperty version
    if (-not $version) { throw 'Missing cd-sync version' }
    cargo build --locked --release --target $triple -p cd-sync --bin cd-peer
    dotnet publish windows/App -c Release -r win-x64 --self-contained true `
        -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true `
        -p:DebugType=None -p:DebugSymbols=false "-p:Version=$version" -o $out
    Copy-Item "target/$triple/release/cd-peer.exe" "$out/cd-peer.exe" -Force
    Write-Host "$out/CrossDevice.exe"
}
finally { Pop-Location }
