#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

require_cluster

echo "Verificando nodes do cluster '$KUBE_CONTEXT'."
kubectl_cmd wait --for=condition=Ready node --all --timeout="${CLUSTER_TIMEOUT:-180s}"
kubectl_cmd get nodes -o wide

echo
echo "Pods dos namespaces de sistema:"
kubectl_cmd get pods -n kube-system

NOT_READY="$(kubectl_cmd get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' | awk '$2 != "True" {print}')"
[[ -z "$NOT_READY" ]] || fail "Há nodes que não estão Ready: $NOT_READY"

echo
echo "[SUCESSO] Cluster acessível e todos os nodes Ready."
