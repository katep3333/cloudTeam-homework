# Full local E2E for Windows (PowerShell + Docker Desktop).
# Emulators up -> send message -> run worker once (as KEDA would) -> verify blob.
# Run from the repo root:   powershell -ExecutionPolicy Bypass -File local\run-local-test.ps1
$ErrorActionPreference = "Stop"
Set-Location (Join-Path $PSScriptRoot "..")

$compose = "docker compose -f local/docker-compose.yml"
# Public, well-known emulator/Azurite dev keys addressed from the host (localhost) - not secrets
$sbConn = "Endpoint=sb://localhost;SharedAccessKeyName=RootManageSharedAccessKey;SharedAccessKey=SAS_KEY_VALUE;UseDevelopmentEmulator=true;"
$stConn = "DefaultEndpointsProtocol=http;AccountName=devstoreaccount1;AccountKey=Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==;BlobEndpoint=http://localhost:10000/devstoreaccount1;"

Write-Host "== unit tests"
python -m venv .venv-local
& .\.venv-local\Scripts\python.exe -m pip install -q -r app\requirements-dev.txt
Push-Location app; & ..\.venv-local\Scripts\python.exe -m pytest -q; Pop-Location
if ($LASTEXITCODE -ne 0) { throw "unit tests failed" }

Write-Host "== starting emulators"
Invoke-Expression "$compose up -d sqlserver servicebus-emulator azurite"
Invoke-Expression "$compose --profile job build worker"
Write-Host "   waiting 30s for the Service Bus emulator to initialise..."
Start-Sleep -Seconds 30

Write-Host "== e2e"
& .\.venv-local\Scripts\python.exe scripts\e2e_test.py `
  --sb-conn $sbConn --storage-conn $stConn `
  --queue homeworkqueue --container homeworkcon --create-container `
  --timeout 120 `
  --trigger-cmd "$compose --profile job run --rm worker"
if ($LASTEXITCODE -ne 0) { throw "e2e failed" }

Write-Host "== done. Stop everything with: $compose down"
