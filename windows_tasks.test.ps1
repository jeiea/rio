$ErrorActionPreference = 'Stop'
function Assert($Condition, $Message) {
    if (!$Condition) { throw $Message }
}

$root = [IO.Directory]::CreateTempSubdirectory().FullName
$previousPath = $env:RIO_INSTALL_PATH
$previousUnset = $env:RIO_RESTART_UNSET
$release = Join-Path $root 'new rio.exe'
$calls = [Collections.Generic.List[string]]::new()
function cargo {
    $calls.Add('build')
    $global:LASTEXITCODE = [int]($failure -eq 'build')
    @{reason='compiler-artifact'; target=@{name='rio'}; executable=$release} | ConvertTo-Json -Compress
}
function Get-Process {
    [pscustomobject]@{Path='D:\another\rio.exe'}
    if ($running) { $running }
}
function Start-Process($FilePath, $ArgumentList, $WindowStyle, $Environment, $Verb, [switch]$Wait, [switch]$PassThru) {
    if ($Verb -eq 'RunAs') {
        $calls.Add('approve')
        if ($failure -eq 'cancel') { throw [ComponentModel.Win32Exception]::new(1223) }
        if ($failure -eq 'worker') { return [pscustomobject]@{ExitCode=1} }

        Set-Acl -LiteralPath $folder -AclObject $writable
        return Microsoft.PowerShell.Management\Start-Process -FilePath $FilePath -ArgumentList $ArgumentList `
            -Environment @{RIO_INSTALL_PATH=$null} -WindowStyle Hidden -Wait:$Wait -PassThru:$PassThru
    }
    if ($WindowStyle -eq 'Hidden') {
        Assert ("$ArgumentList" -like "*-NoProfile*replace.ps1*""$release""*") 'Hand off the built executable to an independent shell'
        $calls.Add('detach')
        return
    }
    Assert ($FilePath -eq $env:RIO_INSTALL_PATH -and $Environment.ContainsKey('HERDR_ENV') -and !$Environment.HERDR_ENV) 'Launch the installed Rio outside the old session'
    $calls.Add('open')
}

try {
    $folder = [IO.Directory]::CreateDirectory("$root/Program Files").FullName
    $env:RIO_INSTALL_PATH = Join-Path $folder 'rio.exe'
    $env:RIO_RESTART_UNSET = 'HERDR_ENV HERDR_SOCKET_PATH'
    [IO.File]::WriteAllText($env:RIO_INSTALL_PATH, 'old')
    [IO.File]::WriteAllText($release, 'new')
    & "$PSScriptRoot/build.ps1"
    Assert ([IO.File]::ReadAllText($env:RIO_INSTALL_PATH) -eq 'old') 'Build must not install'
    $calls.Clear()
    & "$PSScriptRoot/install.ps1" -WhatIf
    & "$PSScriptRoot/install.ps1" -Update -WhatIf
    Assert (!$calls.Count) 'Preview must have no effects'
    $failure = 'build'
    $caught = $false
    try { & "$PSScriptRoot/install.ps1" -Update } catch { $caught = $true }
    Assert ($caught -and ($calls -join '|') -eq 'build' -and [IO.File]::ReadAllText($env:RIO_INSTALL_PATH) -eq 'old') 'Build failure preserves the installation'
    $failure = ''
    $calls.Clear()
    & "$PSScriptRoot/install.ps1"
    Assert (($calls -join '|') -eq 'build' -and [IO.File]::ReadAllText($env:RIO_INSTALL_PATH) -eq 'new' -and [IO.File]::ReadAllText("$env:RIO_INSTALL_PATH.bak") -eq 'old') 'Install backs up without launching Rio'

    $running = [pscustomobject]@{Path=$env:RIO_INSTALL_PATH}
    $running | Add-Member ScriptMethod CloseMainWindow { $calls.Add('close'); return $true }
    $running | Add-Member ScriptMethod WaitForExit { return $false }
    $calls.Clear()
    $caught = $false
    try { & "$PSScriptRoot/install.ps1" } catch { $caught = $true }
    Assert ($caught -and !$calls.Contains('close')) 'Install refuses to close a running target'
    $calls.Clear()
    & "$PSScriptRoot/install.ps1" -Update
    Assert (($calls -join '|') -eq 'build|detach') 'Restart survives closing the caller'
    $calls.Clear()
    $caught = $false
    try { & "$PSScriptRoot/replace.ps1" -Release "$root/missing.exe" -Update } catch { $caught = $true }
    Assert ($caught -and !$calls.Count) 'Stage the new executable successfully before closing any window'
    [IO.File]::WriteAllText($release, 'updated')
    $caught = $false
    try { & "$PSScriptRoot/replace.ps1" -Release $release -Update } catch { $caught = $true }
    Assert ($caught -and ($calls -join '|') -eq 'close' -and [IO.File]::ReadAllText($env:RIO_INSTALL_PATH) -eq 'new') 'An unclosed window prevents replacement and relaunch'
    $running | Add-Member -Force ScriptMethod WaitForExit { return $true }
    $calls.Clear()
    & "$PSScriptRoot/replace.ps1" -Release $release -Update
    Assert (($calls -join '|') -eq 'close|open' -and [IO.File]::ReadAllText($env:RIO_INSTALL_PATH) -eq 'updated') 'Close only the configured Rio and reopen after replacement'

    $writable = Get-Acl -LiteralPath $folder
    $protected = Get-Acl -LiteralPath $folder
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $protected.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($user, 'CreateFiles', 'None', 'None', 'Deny'))
    Set-Acl -LiteralPath $folder -AclObject $protected
    [IO.File]::WriteAllText($release, 'approved')
    foreach ($failure in 'cancel', 'worker') {
        $calls.Clear()
        $caught = $false
        try { & "$PSScriptRoot/replace.ps1" -Release $release -Update } catch { $caught = $true }
        Assert ($caught -and ($calls -join '|') -eq 'approve' -and
            [IO.File]::ReadAllText($env:RIO_INSTALL_PATH) -eq 'updated') "Cancellation or worker failure must not trigger a restart ($failure)"
    }

    $failure = ''
    $calls.Clear()
    & "$PSScriptRoot/replace.ps1" -Release $release -Update
    Assert (($calls -join '|') -eq 'approve|open' -and
        [IO.File]::ReadAllText($env:RIO_INSTALL_PATH) -eq 'approved' -and
        [IO.File]::ReadAllText("$env:RIO_INSTALL_PATH.bak") -eq 'updated') 'The original shell reopens Rio after approval, replacement and backup'
    Write-Output 'PASS: Rio Windows build, install and restart'
} finally {
    $env:RIO_INSTALL_PATH = $previousPath
    $env:RIO_RESTART_UNSET = $previousUnset
    Assert ($root.StartsWith([IO.Path]::GetTempPath(), [StringComparison]::OrdinalIgnoreCase)) 'Check the temporary directory'
    Remove-Item -LiteralPath $root -Recurse -Force
}
