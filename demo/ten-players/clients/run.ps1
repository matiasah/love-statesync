param([switch]$SmokeTest)

$demoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
& (Join-Path $demoRoot "run.ps1") -DemoPath $PSScriptRoot -SmokeTest:$SmokeTest
exit $LASTEXITCODE
