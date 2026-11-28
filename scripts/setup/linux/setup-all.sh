#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSIONS_FILE="$(cd "$SCRIPT_DIR/../common" && pwd)/versions.env"

STEPS=()
SUCCESS_COUNT=0
FAILED_COUNT=0

log() {
    printf '\n[memorydb-setup] %s\n' "$*"
}

fail() {
    printf '[memorydb-setup] ERROR: %s\n' "$*" >&2
    exit 1
}

require_command() {
    if ! command -v "$1" >/dev/null 2>&1; then
        fail "Required command not found: $1."
    fi
}

load_versions() {
    if [[ ! -f "$VERSIONS_FILE" ]]; then
        fail "Versions file not found: $VERSIONS_FILE"
    fi

    # shellcheck disable=SC1090
    source "$VERSIONS_FILE"

    : "${GO_VERSION:?GO_VERSION is not defined}"
    : "${PROTOC_VERSION:?PROTOC_VERSION is not defined}"
    : "${PROTOC_GEN_GO_VERSION:?PROTOC_GEN_GO_VERSION is not defined}"
    : "${KIND_VERSION:?KIND_VERSION is not defined}"
    : "${KIND_NODE_IMAGE:?KIND_NODE_IMAGE is not defined}"
    : "${KUBECTL_VERSION:?KUBECTL_VERSION is not defined}"
}

validate_os() {
    if [[ ! -f /etc/os-release ]]; then
        fail "Unable to identify Linux distribution."
    fi

    # shellcheck disable=SC1091
    source /etc/os-release

    case "${ID:-}" in
        ubuntu|debian)
            log "Distribution: ${PRETTY_NAME:-$ID}"
            ;;
        *)
            fail "Unsupported distribution: ${PRETTY_NAME:-${ID:-unknown}}."
            ;;
    esac
}

validate_architecture() {
    case "$(uname -m)" in
        x86_64|amd64|aarch64|arm64)
            ;;
        *)
            fail "Unsupported architecture: $(uname -m)."
            ;;
    esac
}

add_result() {
    local name="$1"
    local status="$2"

    STEPS+=("$status|$name")

    if [[ "$status" == "SUCCESS" ]]; then
        SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
        FAILED_COUNT=$((FAILED_COUNT + 1))
    fi
}

show_summary() {
    printf '\n'
    printf '%s\n' "=================================================="
    printf '%s\n' " MEMORYDB SETUP PIPELINE SUMMARY"
    printf '%s\n' "=================================================="

    local entry
    local status
    local name

    for entry in "${STEPS[@]}"; do
        status="${entry%%|*}"
        name="${entry#*|}"

        printf '[%s] %s\n' "$status" "$name"
    done

    printf '\n'
    printf 'Successful: %s\n' "$SUCCESS_COUNT"
    printf 'Failed: %s\n' "$FAILED_COUNT"
}

run_step() {
    local name="$1"
    shift

    log "Starting: $name"

    if "$@"; then
        add_result "$name" "SUCCESS"
        log "Completed: $name"
    else
        add_result "$name" "FAILED"
        show_summary
        fail "Pipeline interrupted at: $name"
    fi
}

validate_go() {
    local output

    output="$(/usr/local/go/bin/go version 2>&1)" ||
        fail "Unable to execute Go."

    [[ "$output" == *"go${GO_VERSION}"* ]] ||
        fail "Go version mismatch. Expected: ${GO_VERSION}. Obtained: $output"

    log "Go validated: $output"
}

validate_protobuf() {
    local protoc_executable
    local plugin_executable
    local go_bin
    local go_path
    local protoc_output
    local plugin_output

    protoc_executable="${HOME}/.local/opt/protobuf/${PROTOC_VERSION}/bin/protoc"

    go_bin="$(/usr/local/go/bin/go env GOBIN)"

    if [[ -z "$go_bin" ]]; then
        go_path="$(/usr/local/go/bin/go env GOPATH)"
        go_bin="${go_path%%:*}/bin"
    fi

    plugin_executable="${go_bin}/protoc-gen-go"

    [[ -x "$protoc_executable" ]] ||
        fail "protoc executable not found: $protoc_executable"

    [[ -x "$plugin_executable" ]] ||
        fail "protoc-gen-go executable not found: $plugin_executable"

    protoc_output="$("$protoc_executable" --version 2>&1)" ||
        fail "Unable to execute protoc."

    plugin_output="$("$plugin_executable" --version 2>&1)" ||
        fail "Unable to execute protoc-gen-go."

    [[ "$protoc_output" == "libprotoc ${PROTOC_VERSION}" ]] ||
        fail "protoc version mismatch. Expected: ${PROTOC_VERSION}. Obtained: $protoc_output"

    [[ "$plugin_output" == "protoc-gen-go ${PROTOC_GEN_GO_VERSION}" ]] ||
        fail "protoc-gen-go version mismatch. Expected: ${PROTOC_GEN_GO_VERSION}. Obtained: $plugin_output"

    log "protoc validated: $protoc_output"
    log "protoc-gen-go validated: $plugin_output"
}

validate_docker() {
    require_command docker

    if ! docker info >/dev/null 2>&1; then
        fail "Docker daemon is unavailable to the current user."
    fi

    docker --version
    docker compose version
    docker buildx version

    log "Docker daemon is accessible."
}

validate_kind() {
    local output

    require_command kind

    output="$(kind version 2>&1)" ||
        fail "Unable to execute Kind."

    [[ "$output" == "kind v${KIND_VERSION}"* ]] ||
        fail "Kind version mismatch. Expected: ${KIND_VERSION}. Obtained: $output"

    log "Kind validated: $output"
}

validate_kubectl() {
    local output

    require_command kubectl

    output="$(kubectl version --client 2>&1)" ||
        fail "Unable to execute kubectl."

    [[ "$output" == *"Client Version: v${KUBECTL_VERSION}"* ]] ||
        fail "kubectl version mismatch. Expected: ${KUBECTL_VERSION}. Obtained: $output"

    log "kubectl validated: v${KUBECTL_VERSION}"
}

setup_cluster() {
    local clusters

    require_command kind
    require_command kubectl

    log "Checking existing Kind clusters."

    clusters="$(kind get clusters)" ||
        fail "Unable to list Kind clusters."

    if grep -Fxq "memorydb" <<< "$clusters"; then
        log "Cluster memorydb already exists. Reusing it."
    else
        log "Creating Kind cluster memorydb."

        kind create cluster \
            --name memorydb \
            --image "$KIND_NODE_IMAGE" \
            --wait 120s
    fi

    log "Waiting for Kubernetes nodes."

    kubectl \
        --context kind-memorydb \
        wait \
        --for=condition=Ready \
        node \
        --all \
        --timeout=120s

    log "Checking Kubernetes API."

    kubectl --context kind-memorydb cluster-info

    log "Checking nodes."

    kubectl --context kind-memorydb get nodes -o wide

    log "Waiting for CoreDNS deployment."

    kubectl \
        --context kind-memorydb \
        --namespace kube-system \
        rollout status deployment/coredns \
        --timeout=180s

    log "Checking pods."

    kubectl --context kind-memorydb get pods -A

    log "Cluster validation completed."
}

main() {
    load_versions
    validate_os
    validate_architecture

    require_command bash
    require_command sudo

    printf '\n'
    log "MemoryDB development environment setup"
    log "Go: ${GO_VERSION}"
    log "Protoc: ${PROTOC_VERSION}"
    log "protoc-gen-go: ${PROTOC_GEN_GO_VERSION}"
    log "Kind: ${KIND_VERSION}"
    log "kubectl: ${KUBECTL_VERSION}"
    log "Node image: ${KIND_NODE_IMAGE}"

    run_step "Go installation" \
        bash "$SCRIPT_DIR/install-go.sh"

    run_step "Go validation" \
        validate_go

    run_step "Protocol Buffers installation" \
        env "PATH=/usr/local/go/bin:$PATH" \
        bash "$SCRIPT_DIR/install-protobuf.sh"

    run_step "Protocol Buffers validation" \
        validate_protobuf

    run_step "Docker Engine installation" \
        sudo bash "$SCRIPT_DIR/install-docker.sh"

    run_step "Docker validation" \
        validate_docker

    run_step "Kind installation" \
        bash "$SCRIPT_DIR/setup-kind.sh"

    run_step "Kind validation" \
        validate_kind

    run_step "kubectl installation" \
        bash "$SCRIPT_DIR/setup-kubectl.sh"

    run_step "kubectl validation" \
        validate_kubectl

    run_step "Kubernetes cluster" \
        setup_cluster

    show_summary

    log "MemoryDB development environment is ready."
}

main "$@"
