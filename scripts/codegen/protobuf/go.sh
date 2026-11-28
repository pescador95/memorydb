#!/usr/bin/env bash

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"

PROTO_DIR="$ROOT_DIR/protocol/proto"
OUTPUT_DIR="$ROOT_DIR/protocol/generated/go"
GO_MODULE="github.com/pescador95/memorydb/protocol/generated/go"
PROTO_FILE="$PROTO_DIR/memorydb/v1/memorydb.proto"

require_command() {
    if ! command -v "$1" >/dev/null 2>&1; then
        printf 'ERRO: comando obrigatório não encontrado: %s\n' "$1" >&2
        exit 1
    fi
}

require_command protoc

if ! command -v protoc-gen-go >/dev/null 2>&1 &&
    ! command -v protoc-gen-go.exe >/dev/null 2>&1; then
    printf 'ERRO: protoc-gen-go não encontrado no PATH.\n' >&2
    exit 1
fi

if [[ ! -f "$PROTO_FILE" ]]; then
    printf 'ERRO: schema Protobuf não encontrado: %s\n' "$PROTO_FILE" >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR"

protoc \
    --proto_path="$PROTO_DIR" \
    --go_out="$OUTPUT_DIR" \
    --go_opt="module=$GO_MODULE" \
    "$PROTO_FILE"

echo "Bindings Go gerados com sucesso."
