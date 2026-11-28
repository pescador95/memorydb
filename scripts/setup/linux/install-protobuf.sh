#!/usr/bin/env bash

set -Eeuo pipefail

readonly SCRIPT_NAME="protobuf-setup"
readonly PROTOC_GEN_GO_VERSION="v1.36.12"

log() {
    printf '[%s] %s\n' "$SCRIPT_NAME" "$1"
}

error() {
    printf '[%s] ERRO: %s\n' "$SCRIPT_NAME" "$1" >&2
    exit 1
}

# ---------------------------------------------------------------------------
# Verificações iniciais
# ---------------------------------------------------------------------------

if [[ "${EUID}" -eq 0 ]]; then
    error "Execute como usuário normal. O script utilizará sudo quando necessário."
fi

if ! command -v apt-get >/dev/null 2>&1; then
    error "Este instalador requer uma distribuição baseada em Debian/Ubuntu com apt-get."
fi

if ! command -v sudo >/dev/null 2>&1; then
    error "sudo não encontrado."
fi

if ! command -v go >/dev/null 2>&1; then
    error "Go não encontrado. Instale o Go antes de executar este script."
fi

# ---------------------------------------------------------------------------
# Instalação do compilador Protocol Buffers
# ---------------------------------------------------------------------------

log "Atualizando a lista de pacotes..."

sudo apt-get update

log "Instalando protobuf-compiler..."

sudo apt-get install -y protobuf-compiler

# ---------------------------------------------------------------------------
# Instalação do gerador Go
# ---------------------------------------------------------------------------

log "Identificando o diretório de instalação dos binários Go..."

GO_BIN="$(go env GOBIN)"

if [[ -z "$GO_BIN" ]]; then
    GOPATH="$(go env GOPATH)"
    GO_BIN="${GOPATH%%:*}/bin"
fi

mkdir -p "$GO_BIN"

log "Instalando protoc-gen-go ${PROTOC_GEN_GO_VERSION}..."

GOBIN="$GO_BIN" go install \
    "google.golang.org/protobuf/cmd/protoc-gen-go@${PROTOC_GEN_GO_VERSION}"

# ---------------------------------------------------------------------------
# Configuração do PATH
# ---------------------------------------------------------------------------

PROFILE_FILE="${HOME}/.bashrc"
PATH_LINE="export PATH=\"\$PATH:${GO_BIN}\""

if ! grep -Fqx "$PATH_LINE" "$PROFILE_FILE" 2>/dev/null; then
    printf '\n# MemoryDB - Protocol Buffers\n%s\n' "$PATH_LINE" >> "$PROFILE_FILE"
fi

export PATH="${PATH}:${GO_BIN}"

# ---------------------------------------------------------------------------
# Validação
# ---------------------------------------------------------------------------

if ! command -v protoc >/dev/null 2>&1; then
    error "protoc não foi encontrado após a instalação."
fi

if ! command -v protoc-gen-go >/dev/null 2>&1; then
    error "protoc-gen-go não foi encontrado após a instalação."
fi

PROTOC_VERSION="$(protoc --version)"
PLUGIN_VERSION="$(protoc-gen-go --version)"

log "Instalação concluída."
printf '\n'
printf 'protoc:        %s\n' "$PROTOC_VERSION"
printf 'protoc-gen-go: %s\n' "$PLUGIN_VERSION"
printf 'Go bin:        %s\n' "$GO_BIN"
printf '\n'
log "Para atualizar o PATH em outros terminais, execute: source ~/.bashrc"