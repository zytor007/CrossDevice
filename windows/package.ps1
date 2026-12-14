#Requires -Version 7.3
param(
    [string] $Source = "$PSScriptRoot/../target/windows",
    [string] $Destination = "$PSScriptRoot/../target/dist"
)
$ErrorActionPreference = 'Stop'
$null = New-Item -ItemType Directory -Path $Destination -Force
$archives = [ordered]@{
    'CrossDevice-windows-x86_64.zip' = @('CrossDevice.exe', 'cd-peer.exe')
    'cd-peer-windows-x86_64.zip' = @('cd-peer.exe')
}
$checksums = foreach ($zip in $archives.Keys) {
    $path = Join-Path $Destination $zip
    $files = $archives[$zip] | ForEach-Object { Join-Path $Source $_ }
    Compress-Archive -LiteralPath $files -DestinationPath $path -Force
    $verify = New-Item -ItemType Directory -Path (Join-Path $Destination ([guid]::NewGuid()))
    try {
        Expand-Archive -LiteralPath $path -DestinationPath $verify.FullName
        if (@(Get-ChildItem -Force -LiteralPath $verify.FullName).Count -ne $archives[$zip].Count) {
            throw "Unexpected contents in $zip"
        }
        foreach ($file in $archives[$zip]) {
            $expected = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $Source $file)).Hash
            $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $verify.FullName $file)).Hash
            if ($expected -ne $actual) { throw "Invalid $file in $zip" }
        }
    }
    finally { Remove-Item -LiteralPath $verify.FullName -Recurse -Force }
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
    "$hash  $zip"
}
$checksums | Set-Content -Encoding ascii -LiteralPath (Join-Path $Destination 'SHA256SUMS-windows.txt')
