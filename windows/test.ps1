#Requires -Version 7.3
param([switch] $InteractivePickers, [switch] $CaptureWindows)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Push-Location "$PSScriptRoot/.."
try {
    & "$PSScriptRoot/build.ps1"
    cargo test --locked --release -p cd-sync --test quic_process --target x86_64-pc-windows-msvc
    dotnet run -c Release --project windows/Tests -- target/windows/cd-peer.exe
    $arguments = @('--smoke-test')
    if ($InteractivePickers) { $arguments += '--pickers' }
    $timeout = if ($InteractivePickers) { 210000 } elseif ($CaptureWindows) { 135000 } else { 70000 }
    $environment = @{ CROSSDEVICE_SMOKE_SNAPSHOTS = $null }
    if ($CaptureWindows) {
        $shots = New-Item -ItemType Directory -Path "target/windows/snapshots-$([guid]::NewGuid())"
        $environment.CROSSDEVICE_SMOKE_SNAPSHOTS = $shots.FullName
    }
    $start = @{
        FilePath = 'target/windows/CrossDevice.exe'
        ArgumentList = $arguments
        PassThru = $true
        RedirectStandardError = 'target/windows/smoke-error.log'
    }
    if ($CaptureWindows) {
        if ($PSVersionTable.PSVersion -lt [version]'7.4') { throw 'Capture requires PowerShell 7.4+' }
        $start.Environment = $environment
    }
    $app = Start-Process @start
    if (-not $app.WaitForExit($timeout)) {
        $app.Kill($true)
        throw 'WPF smoke test timed out'
    }
    if ($app.ExitCode -ne 0) {
        Get-Content -LiteralPath 'target/windows/smoke-error.log'
        throw "WPF smoke test exited $($app.ExitCode)"
    }
    if ($CaptureWindows) {
        $images = @(Get-ChildItem -LiteralPath $shots.FullName -Filter '*.png' -File)
        if ($images.Count -ne 12 -or ($images | Where-Object Length -eq 0)) { throw 'Incomplete window captures' }
        Write-Host "WPF client snapshots saved in $($shots.FullName)"
    }
    if ($InteractivePickers) { Write-Host 'Native file and folder selections passed' }
    Write-Host 'WPF two profiles, reopen, pages, DPI, resize, tray hide/restore, shutdown and UDP rebind passed'
}
finally { Pop-Location }
