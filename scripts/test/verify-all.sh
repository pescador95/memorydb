#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

run() {
    echo
    echo "=================================================="
    echo "Executando: $*"
    echo "=================================================="
    "$@"
}

run bash scripts/test/local.sh
run bash scripts/test/kubernetes.sh

run bash scripts/codegen/protobuf/go.sh

run bash scripts/build/windows.sh

echo
echo "=================================================="
echo "TODOS OS SCRIPTS EXECUTADOS COM SUCESSO"
echo "=================================================="