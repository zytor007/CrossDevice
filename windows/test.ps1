#Requires -Version 7.3
param([switch] $InteractivePickers)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Push-Location "$PSScriptRoot/.."
try {
    & "$PSScriptRoot/build.ps1"
    cargo test --locked --release -p cd-sync --test quic_process --target x86_64-pc-windows-msvc
    dotnet run -c Release --project windows/Tests -- target/windows/cd-peer.exe
    $arguments = @('--smoke-test')
    if ($InteractivePickers) { $arguments += '--pickers' }
    $timeout = if ($InteractivePickers) { 210000 } else { 70000 }
    $app = Start-Process -FilePath 'target/windows/CrossDevice.exe' -ArgumentList $arguments -PassThru -RedirectStandardError 'target/windows/smoke-error.log'
    if (-not $app.WaitForExit($timeout)) {
        $app.Kill($true)
        throw 'WPF smoke test timed out'
    }
    if ($app.ExitCode -ne 0) {
        Get-Content -LiteralPath 'target/windows/smoke-error.log'
        throw "WPF smoke test exited $($app.ExitCode)"
    }
    if ($InteractivePickers) { Write-Host 'Native file and folder selections passed' }
    Write-Host 'WPF two profiles, reopen, pages, DPI, resize, tray hide/restore, shutdown and UDP rebind passed'
}
finally { Pop-Location }
