[CmdletBinding(SupportsShouldProcess)]
param([switch]$Update)
$ErrorActionPreference = 'Stop'

if (-not $env:RIO_INSTALL_PATH) {
    throw 'Set RIO_INSTALL_PATH in mise.local.toml to the installed rio.exe.'
}
$installed = Get-Item -LiteralPath $env:RIO_INSTALL_PATH
$action = if ($Update) { 'Build, close, replace and reopen Rio' } else { 'Build and replace Rio' }
if (!$PSCmdlet.ShouldProcess($installed.FullName, $action)) { return }

$running = Get-Process -Name rio -ErrorAction SilentlyContinue | Where-Object Path -eq $installed.FullName
if ($running -and !$Update) { throw "Close Rio before replacing $($installed.FullName)." }
$release = & "$PSScriptRoot/build.ps1"
if ($running) {
    Start-Process -FilePath "$PSHOME/pwsh.exe" -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-NonInteractive', '-File', ('"{0}/replace.ps1"' -f $PSScriptRoot),
        '-Release', ('"{0}"' -f $release), '-Update', '-Detached'
    )
    return
}
& "$PSScriptRoot/replace.ps1" -Release $release -Update:$Update
