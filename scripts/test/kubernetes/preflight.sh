#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

echo "MemoryDB Kubernetes test - preflight"
for command in kubectl docker kind go curl; do
    require_command "$command"
done

require_cluster
kubectl_cmd get namespace "$NAMESPACE" >/dev/null 2>&1 ||
    fail "Namespace '$NAMESPACE' não existe no contexto '$KUBE_CONTEXT'."

docker info >/dev/null 2>&1 ||
    fail "Docker daemon indisponível para o usuário atual."

MANIFEST_DIR="${MANIFEST_DIR:-$ROOT_DIR/deploy/kubernetes}"
[[ -f "$MANIFEST_DIR/kustomization.yaml" ]] ||
    fail "kustomization.yaml não encontrado em $MANIFEST_DIR"

echo "Contexto Kubernetes: $KUBE_CONTEXT"
kubectl_cmd get nodes -o wide
echo
echo "[SUCESSO] Ferramentas, Docker, contexto e manifests disponíveis."
