$ErrorActionPreference = "Stop"
$repository = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $repository
& python3 tools/check_docs.py
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& /opt/rocks/bin/luacheck src spec love-statesync-scm-1.rockspec
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& luarocks lint love-statesync-scm-1.rockspec
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& luajit -e "arg = { [0] = 'busted', 'spec/statesync/core', 'spec/statesync/codec', 'spec/statesync/transport', 'spec/statesync/telemetry', 'spec/statesync/connection', 'spec/statesync/spatial', 'spec/statesync/adapter/SystemClock_spec.lua' }; require('busted.runner')({ standalone = false })"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& pwsh -NoProfile -File spec/verify-runner.ps1 -RocksTree /opt/rocks
exit $LASTEXITCODE
