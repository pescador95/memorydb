#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

POLL_INTERVAL="${POLL_INTERVAL:-0.3}"
SHUTDOWN_OBSERVATION_TIMEOUT="${SHUTDOWN_OBSERVATION_TIMEOUT:-6}"

POD=""
LOG_PID=""
CLIENT_PID=""
CLIENT_READ_FD=""
CLIENT_WRITE_FD=""
CLIENT_RESPONSE=""

POD_LOG_FILE="$(mktemp "${TMPDIR:-/tmp}/memorydb-k8s-pod-log.XXXXXX")"
HELPER_DIR="$(mktemp -d "${TMPDIR:-/tmp}/memorydb-k8s-client.XXXXXX")"
HELPER_BIN="$HELPER_DIR/k8s-shutdown-client"

cleanup() {
    if [[ -n "$CLIENT_PID" ]]; then
        kill "$CLIENT_PID" 2>/dev/null || true
        wait "$CLIENT_PID" 2>/dev/null || true
        CLIENT_PID=""
    fi

    if [[ -n "$CLIENT_READ_FD" ]]; then
        exec {CLIENT_READ_FD}<&- 2>/dev/null || true
        CLIENT_READ_FD=""
    fi

    if [[ -n "$CLIENT_WRITE_FD" ]]; then
        exec {CLIENT_WRITE_FD}>&- 2>/dev/null || true
        CLIENT_WRITE_FD=""
    fi

    if [[ -n "$LOG_PID" ]]; then
        kill "$LOG_PID" 2>/dev/null || true
        wait "$LOG_PID" 2>/dev/null || true
        LOG_PID=""
    fi

    cleanup_kubernetes_test

    rm -f "$POD_LOG_FILE"
    rm -rf "$HELPER_DIR"
}
trap cleanup EXIT

require_cluster
require_deployment
require_service
require_command curl
require_command grep
require_command go

build_shutdown_client() {
    log "Compilando o cliente de integração Go."

    (
        cd "$ROOT_DIR/drivers/go"
        go build -o "$HELPER_BIN" ./cmd/k8s-shutdown-client
    ) || fail "Não foi possível compilar o cliente de integração Go."

    [[ -x "$HELPER_BIN" ]] ||
        fail "O executável do cliente de integração não foi encontrado."
}

start_shutdown_client() {
    log "Abrindo conexão com o MemoryDB pelo driver Go."

    coproc SHUTDOWN_CLIENT {
        "$HELPER_BIN" -address "127.0.0.1:$TCP_LOCAL_PORT"
    }

    CLIENT_PID="$SHUTDOWN_CLIENT_PID"
    CLIENT_READ_FD="${SHUTDOWN_CLIENT[0]}"
    CLIENT_WRITE_FD="${SHUTDOWN_CLIENT[1]}"

    if ! IFS= read -r -t 15 -u "$CLIENT_READ_FD" CLIENT_RESPONSE; then
        fail "Timeout aguardando o cliente Go estabelecer a conexão."
    fi

    [[ "$CLIENT_RESPONSE" == "CONNECTED" ]] ||
        fail "Resposta inesperada ao estabelecer conexão: $CLIENT_RESPONSE"

    echo "Cliente Go conectado ao MemoryDB."
}

send_client_command() {
    local command="$1"
    local expected="$2"

    printf '%s\n' "$command" >&"$CLIENT_WRITE_FD" ||
        fail "Não foi possível enviar o comando $command ao cliente Go."

    if ! IFS= read -r -t 15 -u "$CLIENT_READ_FD" CLIENT_RESPONSE; then
        fail "Timeout aguardando resposta ao comando $command."
    fi

    [[ "$CLIENT_RESPONSE" == "$expected" ]] ||
        fail "Resposta inesperada ao comando $command: $CLIENT_RESPONSE"

    echo "Cliente Go respondeu: $CLIENT_RESPONSE"
}

close_shutdown_client() {
    send_client_command "CLOSE" "CLOSED"

    if ! wait "$CLIENT_PID"; then
        fail "O cliente Go terminou com erro."
    fi
    CLIENT_PID=""

    exec {CLIENT_READ_FD}<&-
    CLIENT_READ_FD=""

    exec {CLIENT_WRITE_FD}>&-
    CLIENT_WRITE_FD=""
}

build_shutdown_client

require_cluster
require_deployment
require_service

POD="$(get_ready_pod)"
[[ -n "$POD" ]] || fail "Nenhum Pod pronto encontrado."

echo "[1/8] Pod selecionado: $POD"
kubectl_cmd get pod "$POD" -n "$NAMESPACE"

echo
echo "[2/8] Iniciando port-forward diretamente para o Pod."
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
echo "[4/8] Estabelecendo conexão TCP persistente pelo driver Go."
start_shutdown_client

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
        --request-timeout=2s \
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

if [[ "$READY_503" -ne 1 ]]; then
    fail "A readiness não retornou HTTP 503 durante o shutdown."
fi

if [[ "$ENDPOINT_NOT_READY" -ne 1 ]]; then
    fail "O EndpointSlice não foi observado com ready=false."
fi

echo
echo "Executando PING pela conexão estabelecida antes do shutdown."
send_client_command "PING" "PONG"

echo
echo "Fechando a conexão TCP após a resposta do servidor."
close_shutdown_client

stop_port_forward

echo
echo "[7/8] Aguardando o Deployment recuperar."
wait_rollout
kubectl_cmd get pods -n "$NAMESPACE" -l "$POD_SELECTOR" -o wide

echo
echo "[8/8] Aguardando o encerramento da captura de logs."
if [[ -n "$LOG_PID" ]]; then
    wait "$LOG_PID" 2>/dev/null || true
    LOG_PID=""
fi

echo
echo "Logs do Pod encerrado:"
cat "$POD_LOG_FILE"

echo
echo "Validando resultado do shutdown."

if ! grep -Fq -- "Shutdown signal received" "$POD_LOG_FILE"; then
    fail "O log não confirmou o recebimento do sinal de shutdown."
fi

if ! grep -Fq -- "MemoryDB stopped" "$POD_LOG_FILE"; then
    fail "O log não confirmou o encerramento limpo do MemoryDB."
fi

echo
echo "[SUCESSO] A conexão TCP preexistente executou PING durante a drenagem, foi encerrada corretamente e o MemoryDB concluiu o shutdown limpo."