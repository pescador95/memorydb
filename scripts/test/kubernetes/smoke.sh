#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

require_cluster
require_deployment
require_service
wait_rollout
start_port_forward "service/$SERVICE"

cleanup() {
    cleanup_kubernetes_test
}
trap cleanup EXIT

HTTP_CODE="$(curl --silent --output /dev/null --write-out '%{http_code}' \
    --max-time 3 "http://127.0.0.1:$HEALTH_LOCAL_PORT/livez")"
[[ "$HTTP_CODE" == "200" ]] ||
    fail "Endpoint /livez retornou HTTP $HTTP_CODE."

HTTP_CODE="$(curl --silent --output /dev/null --write-out '%{http_code}' \
    --max-time 3 "http://127.0.0.1:$HEALTH_LOCAL_PORT/readyz")"
[[ "$HTTP_CODE" == "200" ]] ||
    fail "Endpoint /readyz retornou HTTP $HTTP_CODE."

log "Executando cliente de demonstração contra o Service Kubernetes."
(
    cd "$ROOT_DIR/api"
    MEMORYDB_CLIENT_ADDR="127.0.0.1:$TCP_LOCAL_PORT" \
    MEMORYDB_DIAL_TIMEOUT="${DIAL_TIMEOUT:-5s}" \
        go run ./client
)

echo
echo "[SUCESSO] PING, SET, GET e DELETE executados pelo cliente Go."
