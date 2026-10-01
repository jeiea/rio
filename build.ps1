$ErrorActionPreference = 'Stop'

$release = cargo build -p rioterm --release --message-format=json-render-diagnostics |
    ConvertFrom-Json |
    Where-Object { $_.reason -eq 'compiler-artifact' -and $_.target.name -eq 'rio' -and $_.executable } |
    Select-Object -ExpandProperty executable -Last 1
if ($LASTEXITCODE -ne 0) { throw "Cargo build failed ($LASTEXITCODE)." }
if (!$release) { throw 'Cargo did not report a Rio executable.' }
$release
