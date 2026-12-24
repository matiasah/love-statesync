param([ValidateRange(5, 120)][int]$TimeoutSeconds = 20)

$ErrorActionPreference = "Stop"
$repository = Split-Path -Parent $PSScriptRoot
$shell = (Get-Process -Id $PID).Path
$logs = Join-Path ([IO.Path]::GetTempPath()) ("statesync-demo-smoke-" + [guid]::NewGuid())
$processes = @()
New-Item -ItemType Directory -Path $logs | Out-Null

function Start-Demo([string]$name) {
    $script = Join-Path $repository ("demo\" + $name + "\run.ps1")
    $logName = $name.Replace("\", "-")
    $out = Join-Path $logs ($logName + ".out")
    $err = Join-Path $logs ($logName + ".err")
    $process = Start-Process -FilePath $shell -ArgumentList @(
        "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", ('"' + $script + '"'), "-SmokeTest"
    ) -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    $null = $process.Handle
    return @{ Name = $name; Process = $process; Out = $out; Err = $err }
}

function Wait-Demo($demo, [int]$expectedExit = 0, [string]$expectedOutput = "smoke.*PASS") {
    if (-not $demo.Process.WaitForExit($TimeoutSeconds * 1000)) {
        throw "$($demo.Name) exceeded the smoke-test timeout."
    }
    $stdout = Get-Content -LiteralPath $demo.Out -Raw
    $stderr = Get-Content -LiteralPath $demo.Err -Raw
    if ($stdout) { Write-Host $stdout }
    if ($stderr) { Write-Host $stderr }
    if ($demo.Process.ExitCode -ne $expectedExit -or $stdout -notmatch $expectedOutput) {
        throw "$($demo.Name) smoke test failed (exit $($demo.Process.ExitCode))."
    }
}

function Stop-DemoTree([int]$processId) {
    foreach ($child in @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $processId")) {
        Stop-DemoTree ([int]$child.ProcessId)
    }
    if (Get-Process -Id $processId -ErrorAction SilentlyContinue) {
        Stop-Process -Id $processId -Force
    }
}

try {
    foreach ($name in @("memory", "threads", "two-servers")) {
        $demo = Start-Demo $name
        $processes += $demo.Process
        Wait-Demo $demo
    }
    $client = Start-Demo "udp-client"
    $processes += $client.Process
    Wait-Demo $client 1 "smoke: FAIL no server packets"
    $client = Start-Demo "udp-client"
    $processes += $client.Process
    $readyDeadline = [DateTime]::UtcNow.AddSeconds(3)
    while ((Get-Content -LiteralPath $client.Out -Raw) -notmatch "sent HELLO") {
        if ($client.Process.HasExited -or [DateTime]::UtcNow -ge $readyDeadline) {
            throw "UDP client did not start in time."
        }
        Start-Sleep -Milliseconds 50
    }
    $server = Start-Demo "udp-server"
    $processes += $server.Process
    Wait-Demo $client
    Wait-Demo $server

    $clients = Start-Demo "ten-players\clients"
    $processes += $clients.Process
    Wait-Demo $clients 1 "smoke: FAIL only 0/10 complete mirrors"
    $clients = Start-Demo "ten-players\clients"
    $processes += $clients.Process
    $readyDeadline = [DateTime]::UtcNow.AddSeconds(3)
    while ((Get-Content -LiteralPath $clients.Out -Raw) -notmatch "sent HELLO from all 10 clients") {
        if ($clients.Process.HasExited -or [DateTime]::UtcNow -ge $readyDeadline) {
            throw "Ten simulated clients did not start in time."
        }
        Start-Sleep -Milliseconds 50
    }
    $server = Start-Demo "ten-players\server"
    $processes += $server.Process
    Wait-Demo $clients 0 "smoke: PASS 10 clients saw 10 moving players"
    $clients = Start-Demo "ten-players\clients"
    $processes += $clients.Process
    Wait-Demo $clients 0 "smoke: PASS 10 clients saw 10 moving players"
    Wait-Demo $server 0 "smoke: PASS 10 clients and players"
    Write-Host "All demo smoke tests passed."
}
finally {
    foreach ($process in $processes) {
        if (-not $process.HasExited) { Stop-DemoTree $process.Id }
        $process.Dispose()
    }
    Remove-Item -LiteralPath $logs -Recurse -Force
}
