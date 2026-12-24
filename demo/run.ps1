param(
    [switch]$SmokeTest
)

$ErrorActionPreference = "Stop"
$love = Get-Command lovec -ErrorAction SilentlyContinue
if (-not $love) { $love = Get-Command love -ErrorAction Stop }
$repository = Split-Path -Parent $PSScriptRoot
$application = Join-Path ([System.IO.Path]::GetTempPath()) ("love-statesync-l3-demo-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $application | Out-Null
try {
    Copy-Item -Path (Join-Path $repository "src\*") -Destination $application -Recurse
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "main.lua") -Destination (Join-Path $application "main.lua")
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "conf.lua") -Destination $application
    $arguments = @($application)
    if ($SmokeTest) { $arguments += "--smoke-test" }
    & $love.Source @arguments
    exit $LASTEXITCODE
}
finally {
    Remove-Item -LiteralPath $application -Recurse -Force
}
