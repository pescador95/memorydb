#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSIONS_FILE="$(cd "$SCRIPT_DIR/../common" && pwd)/versions.env"

INSTALL_PATH="/usr/local/bin/kind"

TMP_DIR=""
KIND_ARCH=""
SUDO=()

log() {
    printf '[kind-setup] %s\n' "$*"
}

fail() {
    printf '[kind-setup] ERROR: %s\n' "$*" >&2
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

    : "${KIND_VERSION:?KIND_VERSION is not defined}"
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
            KIND_ARCH="amd64"
            ;;
        aarch64|arm64)
            KIND_ARCH="arm64"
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

validate_docker() {
    require_command docker

    log "Checking Docker daemon access."

    if ! docker info >/dev/null 2>&1; then
        fail "Docker daemon is unavailable to the current user. Verify the service and socket permissions."
    fi

    log "Docker daemon is accessible."
}

is_target_version_installed() {
    local output

    [[ -x "$INSTALL_PATH" ]] || return 1

    output="$("$INSTALL_PATH" version 2>&1)" || return 1

    [[ "$output" == "kind v${KIND_VERSION}"* ]]
}

install_kind() {
    local download_url
    local temporary_binary
    local output

    TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/memorydb-kind.XXXXXX")"
    temporary_binary="$TMP_DIR/kind"

    download_url="https://kind.sigs.k8s.io/dl/v${KIND_VERSION}/kind-linux-${KIND_ARCH}"

    log "Downloading Kind ${KIND_VERSION} for Linux ${KIND_ARCH}."

    curl \
        --fail \
        --location \
        --silent \
        --show-error \
        "$download_url" \
        --output "$temporary_binary"

    chmod 0755 "$temporary_binary"

    output="$("$temporary_binary" version 2>&1)" ||
        fail "Unable to execute the downloaded Kind binary."

    if [[ "$output" != "kind v${KIND_VERSION}"* ]]; then
        fail "Downloaded binary version mismatch. Expected: kind v${KIND_VERSION}. Obtained: $output"
    fi

    log "Installing Kind in $INSTALL_PATH."

    "${SUDO[@]}" install -m 0755 "$temporary_binary" "$INSTALL_PATH"
}

main() {
    local installed_version

    load_versions
    validate_os
    detect_architecture

    require_command curl
    require_command install
    require_command mktemp
    require_command chmod

    configure_privileges
    validate_docker

    if is_target_version_installed; then
        log "Kind ${KIND_VERSION} is already installed."
    else
        install_kind
    fi

    installed_version="$("$INSTALL_PATH" version 2>&1)" ||
        fail "Unable to execute the installed Kind binary."

    if [[ "$installed_version" != "kind v${KIND_VERSION}"* ]]; then
        fail "Final version validation failed. Expected: kind v${KIND_VERSION}. Obtained: $installed_version"
    fi

    printf '\n'
    log "Version: $installed_version"
    log "Binary: $INSTALL_PATH"
    log "Installation completed successfully."
}

main "$@"
