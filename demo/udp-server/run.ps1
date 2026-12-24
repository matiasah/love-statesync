param([switch]$SmokeTest)

& (Join-Path (Split-Path -Parent $PSScriptRoot) "run.ps1") -DemoPath $PSScriptRoot -SmokeTest:$SmokeTest
exit $LASTEXITCODE
