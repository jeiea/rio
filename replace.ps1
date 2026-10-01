param(
    [Parameter(Mandatory)][string]$Release,
    [switch]$Update,
    [switch]$Detached,
    [string]$ReplaceOnly
)
$ErrorActionPreference = 'Stop'

function Close-Rio($Path) {
    $running = Get-Process -Name rio -ErrorAction SilentlyContinue | Where-Object Path -eq $Path
    foreach ($process in $running) {
        if (!$Update) { throw "Close Rio before replacing $Path." }
        if (!$process.CloseMainWindow() -or !$process.WaitForExit(30000)) {
            throw "Rio is still running. Close all windows of $Path and retry."
        }
    }
}

function Request-RioReplacement($Path) {
    $arguments = @(
        '-NoProfile', '-NonInteractive', '-File', ('"{0}"' -f $PSCommandPath),
        '-Release', ('"{0}"' -f $Release), '-ReplaceOnly', ('"{0}"' -f $Path)
    )
    if ($Update) { $arguments += '-Update' }
    $worker = Start-Process -FilePath "$PSHOME/pwsh.exe" -ArgumentList $arguments -Verb RunAs -Wait -PassThru
    if ($worker.ExitCode -ne 0) {
        throw "Failed to replace $Path as administrator (exit $($worker.ExitCode))."
    }
}

function Set-RioExecutable($Installed) {
    $staged = Join-Path $Installed.DirectoryName ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::Copy($Release, $staged)
    } catch [UnauthorizedAccessException] {
        if ($ReplaceOnly) { throw }
        Request-RioReplacement $Installed.FullName
        return
    }

    try {
        Close-Rio $Installed.FullName
        [IO.File]::Replace($staged, $Installed.FullName, "$($Installed.FullName).bak")
    } finally {
        [IO.File]::Delete($staged)
    }
}

try {
    if ($ReplaceOnly) {
        Set-RioExecutable (Get-Item -LiteralPath $ReplaceOnly)
        return
    }

    $installed = Get-Item -LiteralPath $env:RIO_INSTALL_PATH
    Set-RioExecutable $installed
    Write-Output "Backup: $($installed.FullName).bak"
    $version = (Get-Item -LiteralPath $installed.FullName).VersionInfo.ProductVersion
    Write-Output "Installed Rio $version -> $($installed.FullName)"
    if ($Update) {
        $environment = @{}
        foreach ($name in ($env:RIO_RESTART_UNSET -split '\s+')) {
            if ($name) { $environment[$name] = $null }
        }
        Start-Process -FilePath $installed.FullName -WindowStyle Normal -Environment $environment
    }
} catch {
    if ($Detached) { (New-Object -ComObject WScript.Shell).Popup($_.Exception.Message, 0, 'Rio', 16) }
    throw
}
