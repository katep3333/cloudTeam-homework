#!/usr/bin/env bash
# Full local E2E: emulators up -> send message -> run worker once (as KEDA would) -> verify blob.
# Requirements: Docker (Compose v2), Python 3.10+.  Run from the repo root:  bash local/run-local-test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

COMPOSE="docker compose -f local/docker-compose.yml"
# Same public dev keys as in docker-compose.yml, but addressed from the host (localhost)
SB_CONN="Endpoint=sb://localhost;SharedAccessKeyName=RootManageSharedAccessKey;SharedAccessKey=SAS_KEY_VALUE;UseDevelopmentEmulator=true;"
ST_CONN="DefaultEndpointsProtocol=http;AccountName=devstoreaccount1;AccountKey=Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==;BlobEndpoint=http://localhost:10000/devstoreaccount1;"

echo "== unit tests"
python3 -m venv .venv-local
. .venv-local/bin/activate
pip install -q -r app/requirements-dev.txt
(cd app && python -m pytest -q)

echo "== starting emulators"
$COMPOSE up -d sqlserver servicebus-emulator azurite
$COMPOSE --profile job build worker
echo "   waiting 30s for the Service Bus emulator to initialise..."
sleep 30

echo "== e2e"
python scripts/e2e_test.py \
  --sb-conn "$SB_CONN" --storage-conn "$ST_CONN" \
  --queue homeworkqueue --container homeworkcon --create-container \
  --timeout 120 \
  --trigger-cmd "$COMPOSE --profile job run --rm worker"

echo "== done. Stop everything with: $COMPOSE down"
