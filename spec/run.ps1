param(
    [string[]]$Spec = @("spec\statesync", "spec\love"),
    [ValidateSet("Local")][string]$Suite = "Local",
    [string]$RocksTree = (Join-Path $env:LOCALAPPDATA "LuaRocks-love"),
    [string]$Love,
    [ValidateSet("None", "AssertionFailure", "StartupFailure", "ArchitectureFailure", "TimeoutFailure")]
    [string]$Probe = "None",
    [switch]$Verbose,
    [ValidateRange(1, 3600)][int]$TimeoutSeconds = 120
)

$ErrorActionPreference = "Stop"
$repository = Split-Path -Parent $PSScriptRoot
if (-not $Love) {
    $candidate = Get-Command lovec -ErrorAction SilentlyContinue
    if (-not $candidate) { $candidate = Get-Command love -ErrorAction SilentlyContinue }
    if ($candidate) { $Love = $candidate.Source }
    elseif (Test-Path -LiteralPath "C:\Program Files\love-11.5-win64\lovec.exe") {
        $Love = "C:\Program Files\love-11.5-win64\lovec.exe"
    }
    else { throw "LÖVE 11.5 was not found. Supply -Love with its executable." }
}
$Love = (Resolve-Path -LiteralPath $Love).Path
$RocksTree = (Resolve-Path -LiteralPath $RocksTree).Path
foreach ($module in @("share\lua\5.1\busted\runner.lua")) {
    if (-not (Test-Path -LiteralPath (Join-Path $RocksTree $module) -PathType Leaf)) {
        throw "Missing $module in $RocksTree; see docs\Testing.md."
    }
}
foreach ($selector in $Spec) {
    $resolved = (Resolve-Path -LiteralPath (Join-Path $repository $selector)).Path
    $prefix = $repository.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if (-not $resolved.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Spec selectors must stay inside the repository."
    }
}
$application = Join-Path ([IO.Path]::GetTempPath()) ("statesync-tests-" + [guid]::NewGuid())
$identity = "statesync-tests-" + [guid]::NewGuid()
if ($env:APPDATA) {
    $saveDirectory = Join-Path $env:APPDATA ("LOVE\" + $identity)
}
elseif ($env:XDG_DATA_HOME) {
    $saveDirectory = Join-Path $env:XDG_DATA_HOME ("love/" + $identity)
}
else {
    $saveDirectory = Join-Path $HOME (".local/share/love/" + $identity)
}
$keys = @("LUA_PATH", "LUA_CPATH", "STATESYNC_TEST_IDENTITY", "STATESYNC_RUNNER_PROBE", "STATESYNC_TEST_VERBOSE")
$previous = @{}
foreach ($key in $keys) { $previous[$key] = [Environment]::GetEnvironmentVariable($key) }
$process = $null
$created = $false
$started = $false
$exitCode = 1
try {
    New-Item -ItemType Directory -Path $application | Out-Null
    $created = $true
    Copy-Item -Path (Join-Path $repository "src\*") -Destination $application -Recurse
    Copy-Item -LiteralPath $PSScriptRoot -Destination (Join-Path $application "spec") -Recurse
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "busted-love\main.lua") -Destination (Join-Path $application "main.lua")
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "love\conf.lua") -Destination (Join-Path $application "conf.lua")
    $env:LUA_PATH = @(
        (Join-Path $RocksTree "share\lua\5.1\?.lua"),
        (Join-Path $RocksTree "share\lua\5.1\?\init.lua"), "", ""
    ) -join ";"
    $env:LUA_CPATH = @(
        (Join-Path $RocksTree "lib\lua\5.1\?.dll"),
        (Join-Path $RocksTree "lib\lua\5.1\?.so"), "", ""
    ) -join ";"
    $env:STATESYNC_TEST_IDENTITY = $identity
    $env:STATESYNC_RUNNER_PROBE = $Probe
    $env:STATESYNC_TEST_VERBOSE = if ($Verbose) { "1" } else { "0" }
    if ($Probe -eq "AssertionFailure") {
        Set-Content -LiteralPath (Join-Path $application "probe_spec.lua") -Encoding ASCII -Value 'describe("intentional failure", function() it("fails", function() assert.equals(1, 2) end) end)'
        $Spec = @("probe_spec.lua")
    }
    if ($Probe -eq "ArchitectureFailure") {
        Set-Content -LiteralPath (Join-Path $application "statesync\core\Invalid.lua") -Encoding ASCII -Value 'return require("statesync.world.World")'
        $Spec = @("spec\statesync\LayerDependencies_spec.lua")
    }
    $arguments = @('"' + $application + '"')
    foreach ($selector in $Spec) { $arguments += '"' + $selector + '"' }
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo.FileName = $Love
    $process.StartInfo.Arguments = $arguments -join " "
    $process.StartInfo.WorkingDirectory = $application
    $process.StartInfo.UseShellExecute = $false
    if (-not $process.Start()) { throw "Could not start the test host." }
    $started = $true
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        Stop-Process -Id $process.Id -Force
        $process.WaitForExit()
        throw "Test host exceeded its timeout and was stopped."
    }
    $exitCode = $process.ExitCode
}
finally {
    if ($started -and -not $process.HasExited) {
        Stop-Process -Id $process.Id -Force
        $process.WaitForExit()
    }
    if ($process) { $process.Dispose() }
    foreach ($key in $keys) { [Environment]::SetEnvironmentVariable($key, $previous[$key]) }
    if ($created -and (Test-Path -LiteralPath $application)) {
        Remove-Item -LiteralPath $application -Recurse -Force
    }
    if ($created -and (Test-Path -LiteralPath $saveDirectory)) {
        Remove-Item -LiteralPath $saveDirectory -Recurse -Force
    }
}
exit $exitCode
