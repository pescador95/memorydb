#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

require_cluster
require_deployment
wait_rollout
start_port_forward "service/$SERVICE"
trap cleanup_kubernetes_test EXIT

LIVE_PATH="$(kubectl_cmd get deployment "$DEPLOYMENT" -n "$NAMESPACE" \
    -o jsonpath='{.spec.template.spec.containers[?(@.name=="memorydb")].livenessProbe.httpGet.path}')"
LIVE_PORT="$(kubectl_cmd get deployment "$DEPLOYMENT" -n "$NAMESPACE" \
    -o jsonpath='{.spec.template.spec.containers[?(@.name=="memorydb")].livenessProbe.httpGet.port}')"
RESTARTS="$(kubectl_cmd get pods -n "$NAMESPACE" -l "$POD_SELECTOR" \
    -o jsonpath='{range .items[*]}{.status.containerStatuses[0].restartCount}{"\n"}{end}' |
    awk '{sum += $1} END {print sum+0}')"

[[ "$LIVE_PATH" == "/livez" ]] ||
    fail "Liveness probe configurada com path inesperado: '$LIVE_PATH'."
[[ "$LIVE_PORT" == "health" || "$LIVE_PORT" == "8081" ]] ||
    fail "Liveness probe configurada na porta inesperada: '$LIVE_PORT'."

HTTP_CODE="$(curl --silent --output /dev/null --write-out '%{http_code}' \
    --max-time 3 "http://127.0.0.1:$HEALTH_LOCAL_PORT/livez")"
[[ "$HTTP_CODE" == "200" ]] ||
    fail "/livez deveria retornar HTTP 200, retornou $HTTP_CODE."

echo "[SUCESSO] Probe de liveness aponta para /livez e o endpoint retorna HTTP 200."
echo "Reinicializações acumuladas dos containers atuais: $RESTARTS"
echo "Este teste valida a configuração e a resposta saudável; não injeta falha para provocar restart."
