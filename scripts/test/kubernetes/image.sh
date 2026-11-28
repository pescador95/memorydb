#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

require_command docker
require_command kind
require_cluster

IMAGE="${IMAGE:-memorydb:local}"
DOCKERFILE="${DOCKERFILE:-$ROOT_DIR/Dockerfile}"
BUILD_GO_VERSION="${GO_VERSION:-1.27.4}"

[[ -f "$DOCKERFILE" ]] || fail "Dockerfile não encontrado: $DOCKERFILE"

log "Construindo imagem $IMAGE."
docker build \
    --build-arg "GO_VERSION=$BUILD_GO_VERSION" \
    --tag "$IMAGE" \
    --file "$DOCKERFILE" \
    "$ROOT_DIR"

log "Carregando imagem no cluster Kind."
kind load docker-image "$IMAGE" --name "${KIND_CLUSTER:-memorydb}"

log "Validando imagem carregada no node."
IMAGE_REPOSITORY="${IMAGE%:*}"
IMAGE_TAG="${IMAGE##*:}"

kind get nodes --name "${KIND_CLUSTER:-memorydb}" |
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue
        docker exec "$node" crictl images |
            grep -F "$IMAGE_REPOSITORY" |
            grep -F "$IMAGE_TAG" >/dev/null ||
            fail "Imagem $IMAGE não encontrada no node $node."
    done

echo
echo "[SUCESSO] Imagem $IMAGE construída e carregada no Kind."
