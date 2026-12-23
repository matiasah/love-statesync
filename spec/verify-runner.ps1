param([string]$RocksTree = (Join-Path $env:LOCALAPPDATA "LuaRocks-love"))

$ErrorActionPreference = "Stop"
$shell = (Get-Process -Id $PID).Path
foreach ($probe in @("None", "AssertionFailure", "StartupFailure", "ArchitectureFailure", "TimeoutFailure")) {
    $timeout = 120
    if ($probe -eq "TimeoutFailure") { $timeout = 2 }
    & $shell -NoProfile -File (Join-Path $PSScriptRoot "run.ps1") -RocksTree $RocksTree -Probe $probe -TimeoutSeconds $timeout
    $actual = $LASTEXITCODE
    if (($probe -eq "None" -and $actual -ne 0) -or ($probe -ne "None" -and $actual -eq 0)) {
        throw "Runner probe $probe returned incorrect exit code $actual."
    }
    Write-Output "Runner probe ${probe}: expected exit classification verified ($actual)."
}
