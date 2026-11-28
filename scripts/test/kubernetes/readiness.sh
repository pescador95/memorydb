#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

require_cluster
require_deployment
require_service
wait_rollout
start_port_forward "service/$SERVICE"
trap cleanup_kubernetes_test EXIT

HTTP_CODE="$(curl --silent --output /dev/null --write-out '%{http_code}' \
    --max-time 3 "http://127.0.0.1:$HEALTH_LOCAL_PORT/readyz")"
[[ "$HTTP_CODE" == "200" ]] ||
    fail "/readyz deveria retornar HTTP 200, retornou $HTTP_CODE."

READY_ENDPOINTS="$(kubectl_cmd get endpointslice \
    -n "$NAMESPACE" \
    -l "kubernetes.io/service-name=$SERVICE" \
    -o jsonpath='{range .items[*].endpoints[*]}{.conditions.ready}{"\n"}{end}' |
    awk '$1 == "true" {count++} END {print count+0}')"

[[ "$READY_ENDPOINTS" -ge 1 ]] ||
    fail "Nenhum endpoint pronto foi publicado para o Service $SERVICE."

echo "[SUCESSO] /readyz=200 e $READY_ENDPOINTS endpoint(s) com ready=true."
