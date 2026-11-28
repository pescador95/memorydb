#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

require_cluster
require_deployment
require_service
wait_rollout

OLD_POD="$(get_ready_pod)"
[[ -n "$OLD_POD" ]] || fail "Não há Pod pronto antes do teste."

log "Pod atual: $OLD_POD"
log "Excluindo o Pod para verificar a autorrecuperação do Deployment."
kubectl_cmd delete pod "$OLD_POD" -n "$NAMESPACE" --wait=false

NEW_POD=""
START_TIME=$SECONDS
TIMEOUT_SECONDS="${RESILIENCE_TIMEOUT_SECONDS:-180}"

while (( SECONDS - START_TIME < TIMEOUT_SECONDS )); do
    NEW_POD="$(kubectl_cmd get pods -n "$NAMESPACE" \
        -l "$POD_SELECTOR" \
        --field-selector=status.phase=Running \
        -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.containerStatuses[0].ready}{"\n"}{end}' |
        awk -v old="$OLD_POD" '$1 != old && $2 == "true" {print $1; exit}')"

    if [[ -n "$NEW_POD" ]]; then
        break
    fi

    sleep 1
done

[[ -n "$NEW_POD" ]] ||
    fail "Nenhum Pod substituto ficou Ready em ${TIMEOUT_SECONDS}s."

wait_rollout

start_port_forward "service/$SERVICE"
trap cleanup_kubernetes_test EXIT

HTTP_CODE="$(curl --silent --output /dev/null --write-out '%{http_code}' \
    --max-time 3 "http://127.0.0.1:$HEALTH_LOCAL_PORT/readyz")"
[[ "$HTTP_CODE" == "200" ]] ||
    fail "Readiness não foi recuperada após a substituição do Pod: HTTP $HTTP_CODE."

echo "[SUCESSO] Deployment substituiu $OLD_POD por $NEW_POD e recuperou readiness."
