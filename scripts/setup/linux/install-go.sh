#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSIONS_FILE="$(cd "$SCRIPT_DIR/../common" && pwd)/versions.env"

INSTALL_PATH="/usr/local/go"
PROFILE_PATH="/etc/profile.d/memorydb-go.sh"

TEMP_DIR=""
GO_ARCH=""
GO_SHA256=""
SUDO=()

log() {
    printf '[go-setup] %s\n' "$*"
}

fail() {
    printf '[go-setup] ERROR: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then
        rm -rf -- "$TEMP_DIR"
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

    : "${GO_VERSION:?GO_VERSION is not defined}"

    if [[ ! "$GO_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        fail "Invalid GO_VERSION: $GO_VERSION"
    fi
}

validate_os() {
    if [[ ! -r /etc/os-release ]]; then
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
    local checksum_variable

    case "$(uname -m)" in
        x86_64|amd64)
            GO_ARCH="amd64"
            checksum_variable="GO_LINUX_AMD64_SHA256"
            ;;
        aarch64|arm64)
            GO_ARCH="arm64"
            checksum_variable="GO_LINUX_ARM64_SHA256"
            ;;
        *)
            fail "Unsupported architecture: $(uname -m)."
            ;;
    esac

    GO_SHA256="${!checksum_variable:-}"

    if [[ ! "$GO_SHA256" =~ ^[a-fA-F0-9]{64}$ ]]; then
        fail "Missing or invalid checksum: $checksum_variable."
    fi

    log "Architecture: Linux ${GO_ARCH}"
}

configure_privileges() {
    if [[ "$EUID" -eq 0 ]]; then
        SUDO=()
        return
    fi

    require_command sudo
    SUDO=(sudo)
}

get_installed_version() {
    local binary="$1"
    local output

    output="$("$binary" version 2>&1)" || return 1

    if [[ "$output" =~ go([0-9]+\.[0-9]+\.[0-9]+) ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    fi

    return 1
}

validate_existing_installation() {
    local installed_version

    if [[ ! -e "$INSTALL_PATH" ]]; then
        return 1
    fi

    if [[ ! -x "$INSTALL_PATH/bin/go" ]]; then
        fail "An existing installation was found at $INSTALL_PATH, but its Go binary is missing or not executable. Review it manually before proceeding."
    fi

    installed_version="$(get_installed_version "$INSTALL_PATH/bin/go")" ||
        fail "Unable to determine the existing Go installation version."

    if [[ "$installed_version" != "$GO_VERSION" ]]; then
        fail "Go ${installed_version} is already installed at $INSTALL_PATH. Expected ${GO_VERSION}. No existing files were changed. Review the installation manually before retrying."
    fi

    log "Go ${GO_VERSION} is already installed."
}

install_go() {
    local archive_name
    local download_url
    local archive_path
    local downloaded_checksum

    TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/memorydb-go.XXXXXX")"

    archive_name="go${GO_VERSION}.linux-${GO_ARCH}.tar.gz"
    download_url="https://go.dev/dl/${archive_name}"
    archive_path="$TEMP_DIR/$archive_name"

    log "Downloading Go ${GO_VERSION} for Linux ${GO_ARCH}."

    curl \
        --fail \
        --location \
        --silent \
        --show-error \
        "$download_url" \
        --output "$archive_path"

    log "Validating SHA-256 checksum."

    downloaded_checksum="$(sha256sum "$archive_path" | awk '{print $1}')"

    if [[ "${downloaded_checksum,,}" != "${GO_SHA256,,}" ]]; then
        fail "SHA-256 checksum validation failed. Expected: ${GO_SHA256}. Obtained: ${downloaded_checksum}"
    fi

    log "Extracting Go archive."

    tar -xzf "$archive_path" -C "$TEMP_DIR"

    if [[ ! -x "$TEMP_DIR/go/bin/go" ]]; then
        fail "The downloaded archive does not contain a valid Go installation."
    fi

    local extracted_version

    extracted_version="$(get_installed_version "$TEMP_DIR/go/bin/go")" ||
        fail "Unable to validate the extracted Go binary."

    if [[ "$extracted_version" != "$GO_VERSION" ]]; then
        fail "Extracted Go version mismatch. Expected: ${GO_VERSION}. Obtained: ${extracted_version}"
    fi

    if [[ -e "$INSTALL_PATH" ]]; then
        fail "Installation path appeared during setup: $INSTALL_PATH. No existing installation was replaced."
    fi

    log "Installing Go in $INSTALL_PATH."

    "${SUDO[@]}" mv "$TEMP_DIR/go" "$INSTALL_PATH"
}

configure_path() {
    local temporary_profile

    temporary_profile="$TEMP_DIR/memorydb-go.sh"

    cat > "$temporary_profile" <<'PROFILE'
export PATH="/usr/local/go/bin:$PATH"
PROFILE

    log "Configuring persistent PATH."

    "${SUDO[@]}" install -d -m 0755 /etc/profile.d
    "${SUDO[@]}" install -m 0644 "$temporary_profile" "$PROFILE_PATH"
}

validate_installation() {
    local installed_version

    installed_version="$(get_installed_version "$INSTALL_PATH/bin/go")" ||
        fail "Unable to execute the installed Go binary."

    if [[ "$installed_version" != "$GO_VERSION" ]]; then
        fail "Final version validation failed. Expected: ${GO_VERSION}. Obtained: ${installed_version}"
    fi

    log "Go validated: $("$INSTALL_PATH/bin/go" version)"
    log "Installation path: $INSTALL_PATH"
    log "PATH configuration: $PROFILE_PATH"
}

main() {
    load_versions
    validate_os
    detect_architecture

    require_command curl
    require_command sha256sum
    require_command awk
    require_command tar
    require_command mktemp
    require_command install

    configure_privileges

    if ! validate_existing_installation; then
        install_go
    fi

    TEMP_DIR="${TEMP_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/memorydb-go.XXXXXX")}"

    configure_path
    validate_installation

    printf '\n'
    log "Installation completed successfully."
    log "Open a new shell or execute: source $PROFILE_PATH"
}

main "$@"
