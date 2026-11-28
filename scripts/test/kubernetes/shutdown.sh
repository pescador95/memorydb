#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

POLL_INTERVAL="${POLL_INTERVAL:-0.3}"
SHUTDOWN_OBSERVATION_TIMEOUT="${SHUTDOWN_OBSERVATION_TIMEOUT:-8}"

POD=""
TCP_OPEN=0
POD_LOG_FILE="$(mktemp "${TMPDIR:-/tmp}/memorydb-k8s-pod-log.XXXXXX")"
LOG_PID=""

cleanup() {
    if [[ "$TCP_OPEN" -eq 1 ]]; then
        exec 3>&-
        TCP_OPEN=0
    fi
    if [[ -n "$LOG_PID" ]]; then
        kill "$LOG_PID" 2>/dev/null || true
        wait "$LOG_PID" 2>/dev/null || true
        LOG_PID=""
    fi
    cleanup_kubernetes_test
    rm -f "$POD_LOG_FILE"
}
trap cleanup EXIT

require_cluster
require_deployment
require_service
require_command curl
require_command grep

POD="$(get_ready_pod)"
[[ -n "$POD" ]] || fail "Nenhum Pod pronto encontrado."

echo "[1/8] Pod selecionado: $POD"
kubectl_cmd get pod "$POD" -n "$NAMESPACE"

echo
echo "[2/8] Abrindo port-forward diretamente para o Pod."
start_port_forward "pod/$POD"

HTTP_INITIAL="$(curl --silent --output /dev/null --write-out '%{http_code}' \
    --max-time 3 "http://127.0.0.1:$HEALTH_LOCAL_PORT/readyz")"
[[ "$HTTP_INITIAL" == "200" ]] ||
    fail "Readiness inicial inesperada: HTTP $HTTP_INITIAL"
echo "Readiness inicial: HTTP $HTTP_INITIAL"

echo
echo "[3/8] Iniciando captura dos logs."
kubectl_cmd logs -f "$POD" -n "$NAMESPACE" >"$POD_LOG_FILE" 2>&1 &
LOG_PID=$!
sleep 1

echo
echo "[4/8] Abrindo conexão TCP e enviando um byte de frame incompleto."
if ! exec 3<>"/dev/tcp/127.0.0.1/$TCP_LOCAL_PORT"; then
    fail "Não foi possível abrir a conexão TCP."
fi
TCP_OPEN=1
printf '\0' >&3 || fail "Não foi possível enviar o byte incompleto."

echo
echo "[5/8] Solicitando a exclusão do Pod."
kubectl_cmd delete pod "$POD" -n "$NAMESPACE" --wait=false

echo
echo "[6/8] Observando readiness e EndpointSlice."
READY_503=0
ENDPOINT_NOT_READY=0
ENDPOINT_TERMINATING=0
START_TIME=$SECONDS

while (( SECONDS - START_TIME < SHUTDOWN_OBSERVATION_TIMEOUT )); do
    HTTP_CODE="$(curl --silent --output /dev/null --write-out '%{http_code}' \
        --max-time 1 "http://127.0.0.1:$HEALTH_LOCAL_PORT/readyz" 2>/dev/null || true)"

    ENDPOINT_STATE="$(kubectl_cmd get endpointslice \
        -n "$NAMESPACE" \
        -l "kubernetes.io/service-name=$SERVICE" \
        -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]}{" ready="}{.conditions.ready}{" serving="}{.conditions.serving}{" terminating="}{.conditions.terminating}{"\n"}{end}' \
        2>/dev/null || true)"

    printf '%s HTTP=%s\n' "$(date +%H:%M:%S)" "${HTTP_CODE:-000}"
    [[ "$HTTP_CODE" == "503" ]] && READY_503=1
    grep -Eq 'ready=false' <<<"$ENDPOINT_STATE" && ENDPOINT_NOT_READY=1 || true
    grep -Eq 'terminating=true' <<<"$ENDPOINT_STATE" && ENDPOINT_TERMINATING=1 || true
    [[ -n "$ENDPOINT_STATE" ]] && printf '%s\n' "$ENDPOINT_STATE"

    if [[ "$READY_503" -eq 1 && "$ENDPOINT_NOT_READY" -eq 1 ]]; then
        break
    fi
    sleep "$POLL_INTERVAL"
done

echo
echo "Readiness HTTP 503: $READY_503"
echo "Endpoint ready=false: $ENDPOINT_NOT_READY"
echo "Endpoint terminating=true: $ENDPOINT_TERMINATING"

echo
echo "[7/8] Fechando a conexão TCP mantida durante o shutdown."
exec 3>&-
TCP_OPEN=0

stop_port_forward

echo
echo "[8/8] Aguardando o Deployment recuperar."
wait_rollout
kubectl_cmd get pods -n "$NAMESPACE" -l "$POD_SELECTOR" -o wide

echo
echo "Logs do Pod encerrado:"
cat "$POD_LOG_FILE"

if [[ "$READY_503" -eq 1 && "$ENDPOINT_NOT_READY" -eq 1 ]]; then
    echo
    echo "[SUCESSO] Readiness retirada e endpoint marcado como não pronto."
else
    fail "Não foram observadas todas as condições esperadas do shutdown."
fi
