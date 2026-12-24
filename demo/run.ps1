param(
    [switch]$SmokeTest,
    [ValidateSet("Threads", "Memory", "Server", "Client")][string]$Role = "Threads",
    [string]$DemoPath
)

$ErrorActionPreference = "Stop"
$love = Get-Command lovec -ErrorAction SilentlyContinue
if (-not $love) { $love = Get-Command love -ErrorAction Stop }
$repository = Split-Path -Parent $PSScriptRoot
$folder = switch ($Role) {
    "Memory" { "memory" }
    "Server" { "udp-server" }
    "Client" { "udp-client" }
    default { "threads" }
}
if (-not $DemoPath) { $DemoPath = Join-Path $PSScriptRoot $folder }
$DemoPath = (Resolve-Path -LiteralPath $DemoPath).Path
if (-not (Test-Path -LiteralPath (Join-Path $DemoPath "main.lua") -PathType Leaf)) {
    throw "Demo has no main.lua: $DemoPath"
}
$application = Join-Path ([System.IO.Path]::GetTempPath()) ("love-statesync-demo-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $application | Out-Null
try {
    Copy-Item -Path (Join-Path $repository "src\*") -Destination $application -Recurse
    foreach ($item in Get-ChildItem -LiteralPath $DemoPath -Force) {
        if ($item.Name -ne "run.ps1") {
            Copy-Item -LiteralPath $item.FullName -Destination $application -Recurse
        }
    }
    $arguments = @($application)
    if ($SmokeTest) { $arguments += "--smoke-test" }
    & $love.Source @arguments
    exit $LASTEXITCODE
}
finally {
    Remove-Item -LiteralPath $application -Recurse -Force
}
