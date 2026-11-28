#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEST_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPTS_DIR="$(cd "$TEST_DIR/.." && pwd)"
ROOT_DIR="$(cd "$SCRIPTS_DIR/.." && pwd)"

KUBE_CONTEXT="${KUBE_CONTEXT:-kind-memorydb}"
NAMESPACE="${NAMESPACE:-default}"
DEPLOYMENT="${DEPLOYMENT:-memorydb}"
POD_SELECTOR="${POD_SELECTOR:-app.kubernetes.io/name=memorydb}"
SERVICE="${SERVICE:-memorydb}"
TCP_LOCAL_PORT="${TCP_LOCAL_PORT:-16380}"
HEALTH_LOCAL_PORT="${HEALTH_LOCAL_PORT:-18081}"
ROLLOUT_TIMEOUT="${ROLLOUT_TIMEOUT:-180s}"

PORT_FORWARD_PID=""
PORT_FORWARD_LOG=""
PORT_FORWARD_TARGET=""

log() {
    printf '\n[memorydb-k8s-test] %s\n' "$*"
}

fail() {
    printf '\n[memorydb-k8s-test] ERRO: %s\n' "$*" >&2
    exit 1
}

require_command() {
    command -v "$1" >/dev/null 2>&1 ||
        fail "Comando obrigatório não encontrado: $1"
}

kubectl_cmd() {
    kubectl --context "$KUBE_CONTEXT" "$@"
}

require_cluster() {
    require_command kubectl
    kubectl_cmd cluster-info >/dev/null 2>&1 ||
        fail "Não foi possível acessar o contexto Kubernetes '$KUBE_CONTEXT'."
}

require_deployment() {
    kubectl_cmd get deployment "$DEPLOYMENT" -n "$NAMESPACE" >/dev/null 2>&1 ||
        fail "Deployment '$DEPLOYMENT' não encontrado no namespace '$NAMESPACE'."
}

require_service() {
    kubectl_cmd get service "$SERVICE" -n "$NAMESPACE" >/dev/null 2>&1 ||
        fail "Service '$SERVICE' não encontrado no namespace '$NAMESPACE'."
}

wait_rollout() {
    log "Aguardando rollout de deployment/$DEPLOYMENT."
    kubectl_cmd rollout status "deployment/$DEPLOYMENT" \
        -n "$NAMESPACE" \
        --timeout="$ROLLOUT_TIMEOUT"
}

get_ready_pod() {
    kubectl_cmd get pods -n "$NAMESPACE" \
        -l "$POD_SELECTOR" \
        --field-selector=status.phase=Running \
        -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.containerStatuses[0].ready}{"\n"}{end}' |
        awk '$2 == "true" {print $1; exit}'
}

start_port_forward() {
    local target="${1:-service/$SERVICE}"
    local tcp_port="${2:-$TCP_LOCAL_PORT}"
    local health_port="${3:-$HEALTH_LOCAL_PORT}"

    require_command curl
    [[ -z "$PORT_FORWARD_PID" ]] || fail "Já existe um port-forward ativo neste processo."

    PORT_FORWARD_LOG="$(mktemp "${TMPDIR:-/tmp}/memorydb-k8s-port-forward.XXXXXX")"
    PORT_FORWARD_TARGET="$target"

    kubectl_cmd port-forward \
        -n "$NAMESPACE" \
        "$target" \
        "$tcp_port:6380" \
        "$health_port:8081" \
        >"$PORT_FORWARD_LOG" 2>&1 &
    PORT_FORWARD_PID=$!

    local attempt
    for attempt in $(seq 1 50); do
        if ! kill -0 "$PORT_FORWARD_PID" 2>/dev/null; then
            cat "$PORT_FORWARD_LOG" >&2
            stop_port_forward
            fail "port-forward encerrou antes de ficar disponível."
        fi

        if curl --silent --fail --max-time 1 \
            "http://127.0.0.1:$health_port/livez" >/dev/null 2>&1; then
            log "Port-forward ativo para $target (TCP $tcp_port, HTTP $health_port)."
            return 0
        fi
        sleep 0.2
    done

    cat "$PORT_FORWARD_LOG" >&2
    stop_port_forward
    fail "Timeout aguardando port-forward para $target."
}

stop_port_forward() {
    if [[ -n "$PORT_FORWARD_PID" ]]; then
        kill "$PORT_FORWARD_PID" 2>/dev/null || true
        wait "$PORT_FORWARD_PID" 2>/dev/null || true
        PORT_FORWARD_PID=""
    fi

    if [[ -n "$PORT_FORWARD_LOG" ]]; then
        rm -f "$PORT_FORWARD_LOG"
        PORT_FORWARD_LOG=""
    fi
}

cleanup_kubernetes_test() {
    stop_port_forward
}
