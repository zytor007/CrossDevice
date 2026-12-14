#Requires -Version 7.3
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Push-Location "$PSScriptRoot/.."
try {
    & "$PSScriptRoot/build.ps1"
    cargo test --locked --release -p cd-sync --test quic_process --target x86_64-pc-windows-msvc
    dotnet run -c Release --project windows/Tests -- target/windows/cd-peer.exe
    $app = Start-Process -FilePath 'target/windows/CrossDevice.exe' -ArgumentList '--smoke-test' -PassThru
    if (-not $app.WaitForExit(60000)) {
        $app.Kill($true)
        throw 'WPF smoke test timed out'
    }
    if ($app.ExitCode -ne 0) { throw "WPF smoke test exited $($app.ExitCode)" }
    Write-Host 'WPF two profiles, reopen, pages, DPI, resize, shutdown and UDP rebind passed'
}
finally { Pop-Location }
