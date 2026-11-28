#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

require_cluster
require_command kubectl

MANIFEST_DIR="${MANIFEST_DIR:-$ROOT_DIR/deploy/kubernetes}"
[[ -f "$MANIFEST_DIR/kustomization.yaml" ]] ||
    fail "kustomization.yaml não encontrado em $MANIFEST_DIR"

log "Aplicando manifests Kubernetes."
kubectl_cmd apply -k "$MANIFEST_DIR" -n "$NAMESPACE"

wait_rollout

kubectl_cmd get deployment "$DEPLOYMENT" -n "$NAMESPACE"
kubectl_cmd get pods -n "$NAMESPACE" -l "$POD_SELECTOR" -o wide
kubectl_cmd get service "$SERVICE" -n "$NAMESPACE"

echo
echo "[SUCESSO] MemoryDB implantado e rollout concluído."
