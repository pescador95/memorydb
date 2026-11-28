#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSIONS_FILE="$(cd "$SCRIPT_DIR/../common" && pwd)/versions.env"

INSTALL_PATH="/usr/local/bin/kubectl"

TMP_DIR=""
KUBECTL_ARCH=""
SUDO=()

log() {
    printf '[kubectl-setup] %s\n' "$*"
}

fail() {
    printf '[kubectl-setup] ERROR: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}

trap cleanup EXIT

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

    : "${KUBECTL_VERSION:?KUBECTL_VERSION is not defined}"
}

validate_version() {
    if [[ ! "$KUBECTL_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        fail "Invalid KUBECTL_VERSION: $KUBECTL_VERSION"
    fi
}

validate_os() {
    if [[ ! -f /etc/os-release ]]; then
        fail "Unable to identify the Linux distribution."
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

detect_architecture() {
    case "$(uname -m)" in
        x86_64|amd64)
            KUBECTL_ARCH="amd64"
            ;;
        aarch64|arm64)
            KUBECTL_ARCH="arm64"
            ;;
        *)
            fail "Unsupported architecture: $(uname -m)."
            ;;
    esac
}

configure_privileges() {
    if [[ "$EUID" -eq 0 ]]; then
        SUDO=()
        return
    fi

    require_command sudo
    SUDO=(sudo)
}

get_binary_version() {
    local binary="$1"
    local output

    output="$("$binary" version --client --output=yaml 2>&1)" || return 1

    if [[ "$output" =~ gitVersion:[[:space:]]*v([0-9]+\.[0-9]+\.[0-9]+) ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    fi

    return 1
}

is_target_version_installed() {
    local installed_version

    [[ -x "$INSTALL_PATH" ]] || return 1

    installed_version="$(get_binary_version "$INSTALL_PATH")" || return 1

    [[ "$installed_version" == "$KUBECTL_VERSION" ]]
}

install_kubectl() {
    local base_url
    local temporary_binary
    local checksum_file
    local expected_checksum
    local installed_version

    TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/memorydb-kubectl.XXXXXX")"

    temporary_binary="$TMP_DIR/kubectl"
    checksum_file="$TMP_DIR/kubectl.sha256"

    base_url="https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/${KUBECTL_ARCH}"

    log "Downloading kubectl ${KUBECTL_VERSION} for Linux ${KUBECTL_ARCH}."

    curl \
        --fail \
        --location \
        --silent \
        --show-error \
        "${base_url}/kubectl" \
        --output "$temporary_binary"

    curl \
        --fail \
        --location \
        --silent \
        --show-error \
        "${base_url}/kubectl.sha256" \
        --output "$checksum_file"

    expected_checksum="$(tr -d '[:space:]' < "$checksum_file")"

    if [[ ! "$expected_checksum" =~ ^[a-fA-F0-9]{64}$ ]]; then
        fail "Invalid SHA-256 checksum received from the official Kubernetes download server."
    fi

    log "Validating downloaded binary."

    printf '%s  %s\n' "$expected_checksum" "$temporary_binary" |
        sha256sum --check --status ||
        fail "SHA-256 checksum validation failed."

    chmod 0755 "$temporary_binary"

    installed_version="$(get_binary_version "$temporary_binary")" ||
        fail "Unable to determine the downloaded kubectl version."

    if [[ "$installed_version" != "$KUBECTL_VERSION" ]]; then
        fail "Downloaded version mismatch. Expected: ${KUBECTL_VERSION}. Obtained: ${installed_version}"
    fi

    log "Installing kubectl in $INSTALL_PATH."

    "${SUDO[@]}" install -m 0755 "$temporary_binary" "$INSTALL_PATH"
}

main() {
    local installed_version

    load_versions
    validate_version
    validate_os
    detect_architecture

    require_command curl
    require_command sha256sum
    require_command tr
    require_command mktemp
    require_command install
    require_command chmod

    configure_privileges

    if is_target_version_installed; then
        log "kubectl ${KUBECTL_VERSION} is already installed."
    else
        install_kubectl
    fi

    installed_version="$(get_binary_version "$INSTALL_PATH")" ||
        fail "Unable to validate the installed kubectl binary."

    if [[ "$installed_version" != "$KUBECTL_VERSION" ]]; then
        fail "Final version validation failed. Expected: ${KUBECTL_VERSION}. Obtained: ${installed_version}"
    fi

    printf '\n'
    log "Version: v${installed_version}"
    log "Binary: $INSTALL_PATH"
    log "Installation completed successfully."
}

main "$@"
