#!/usr/bin/env bash

set -Eeuo pipefail

readonly SCRIPT_NAME="protobuf-setup"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly VERSIONS_FILE="$(cd "$SCRIPT_DIR/../common" && pwd)/versions.env"

PROTOC_TEMPORARY_DIRECTORY=""
PROTOC_EXECUTABLE=""
GO_BIN=""
PROTOC_VERSION=""
PROTOC_GEN_GO_VERSION=""
PROTOC_SHA256=""
PROTOC_ARCH=""

log() {
    printf '[%s] %s\n' "$SCRIPT_NAME" "$*"
}

error() {
    printf '[%s] ERROR: %s\n' "$SCRIPT_NAME" "$*" >&2
    exit 1
}

cleanup() {
    if [[ -n "${PROTOC_TEMPORARY_DIRECTORY:-}" &&
          -d "$PROTOC_TEMPORARY_DIRECTORY" ]]; then
        rm -rf -- "$PROTOC_TEMPORARY_DIRECTORY"
        PROTOC_TEMPORARY_DIRECTORY=""
    fi
}

trap cleanup EXIT

require_command() {
    if ! command -v "$1" >/dev/null 2>&1; then
        error "Required command not found: $1."
    fi
}

load_versions() {
    [[ -f "$VERSIONS_FILE" ]] ||
        error "Versions file not found: $VERSIONS_FILE"

    # shellcheck disable=SC1090
    source "$VERSIONS_FILE"

    : "${PROTOC_VERSION:?PROTOC_VERSION is not defined}"
    : "${PROTOC_GEN_GO_VERSION:?PROTOC_GEN_GO_VERSION is not defined}"

    if [[ ! "$PROTOC_VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
        error "Invalid PROTOC_VERSION: $PROTOC_VERSION"
    fi

    if [[ ! "$PROTOC_GEN_GO_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        error "Invalid PROTOC_GEN_GO_VERSION: $PROTOC_GEN_GO_VERSION"
    fi
}

install_system_dependencies() {
    local missing=()
    local command_name

    for command_name in curl unzip sha256sum; do
        if ! command -v "$command_name" >/dev/null 2>&1; then
            missing+=("$command_name")
        fi
    done

    if [[ ${#missing[@]} -eq 0 ]]; then
        return
    fi

    [[ "$EUID" -ne 0 ]] ||
        error "Run this installer as a normal user, without sudo."

    require_command sudo
    require_command apt-get

    log "Installing missing system dependencies: ${missing[*]}"

    sudo apt-get update
    sudo apt-get install -y curl unzip coreutils ca-certificates
}

resolve_architecture() {
    case "$(uname -m)" in
        x86_64|amd64)
            PROTOC_ARCH="x86_64"
            PROTOC_SHA256="${PROTOC_LINUX_AMD64_SHA256:-}"
            ;;
        aarch64|arm64)
            PROTOC_ARCH="aarch_64"
            PROTOC_SHA256="${PROTOC_LINUX_ARM64_SHA256:-}"
            ;;
        *)
            error "Unsupported architecture: $(uname -m)"
            ;;
    esac

    if [[ ! "$PROTOC_SHA256" =~ ^[[:xdigit:]]{64}$ ]]; then
        error "Missing or invalid SHA-256 checksum for Linux ${PROTOC_ARCH}."
    fi

    log "Architecture: Linux ${PROTOC_ARCH}"
}

resolve_go_bin() {
    local go_bin
    local go_path

    go_bin="$(go env GOBIN)"

    if [[ -z "$go_bin" ]]; then
        go_path="$(go env GOPATH)"
        go_bin="${go_path%%:*}/bin"
    fi

    [[ -n "$go_bin" ]] ||
        error "Unable to determine the Go binary directory."

    printf '%s\n' "$go_bin"
}

get_protoc_version() {
    local executable="$1"
    local output

    output="$("$executable" --version 2>&1)" || return 1

    if [[ "$output" =~ ^libprotoc[[:space:]]+(.+)$ ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    fi

    return 1
}

validate_existing_protoc() {
    local install_directory="$1"
    local executable="$install_directory/bin/protoc"
    local installed_version

    if [[ ! -x "$executable" || ! -d "$install_directory/include" ]]; then
        error "An incomplete protoc installation exists at $install_directory. Review it manually before retrying."
    fi

    installed_version="$(get_protoc_version "$executable")" ||
        error "Unable to determine the existing protoc version at $executable."

    if [[ "$installed_version" != "$PROTOC_VERSION" ]]; then
        error "protoc ${installed_version} already exists at $install_directory. Expected ${PROTOC_VERSION}. Review the installation manually before retrying."
    fi

    PROTOC_EXECUTABLE="$executable"

    log "protoc ${PROTOC_VERSION} is already installed. Reusing it."
}

install_protoc() {
    local archive_name
    local download_url
    local install_directory
    local archive_path
    local extract_directory
    local staging_directory
    local downloaded_checksum

    install_directory="${HOME}/.local/opt/protobuf/${PROTOC_VERSION}"

    if [[ -e "$install_directory" ]]; then
        validate_existing_protoc "$install_directory"
        return
    fi

    mkdir -p "$(dirname "$install_directory")"

    PROTOC_TEMPORARY_DIRECTORY="$(
        mktemp -d "$(dirname "$install_directory")/.protobuf.XXXXXX"
    )"

    archive_name="protoc-${PROTOC_VERSION}-linux-${PROTOC_ARCH}.zip"
    download_url="https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VERSION}/${archive_name}"

    archive_path="${PROTOC_TEMPORARY_DIRECTORY}/${archive_name}"
    extract_directory="${PROTOC_TEMPORARY_DIRECTORY}/extracted"
    staging_directory="${PROTOC_TEMPORARY_DIRECTORY}/installation"

    log "Downloading protoc ${PROTOC_VERSION}."

    curl \
        --fail \
        --location \
        --silent \
        --show-error \
        "$download_url" \
        --output "$archive_path"

    log "Validating SHA-256 checksum."

    downloaded_checksum="$(sha256sum "$archive_path" | awk '{print $1}')"

    if [[ "${downloaded_checksum,,}" != "${PROTOC_SHA256,,}" ]]; then
        error "SHA-256 validation failed. Expected: ${PROTOC_SHA256}. Obtained: ${downloaded_checksum}"
    fi

    mkdir -p "$extract_directory"
    unzip -q "$archive_path" -d "$extract_directory"

    [[ -x "$extract_directory/bin/protoc" ]] ||
        error "The archive does not contain an executable bin/protoc."

    [[ -d "$extract_directory/include" ]] ||
        error "The archive does not contain the include directory."

    mkdir -p "$staging_directory"

    cp -a "$extract_directory/bin" "$staging_directory/"
    cp -a "$extract_directory/include" "$staging_directory/"

    chmod 0755 "$staging_directory/bin/protoc"

    local extracted_version

    extracted_version="$(get_protoc_version "$staging_directory/bin/protoc")" ||
        error "Unable to validate the extracted protoc executable."

    [[ "$extracted_version" == "$PROTOC_VERSION" ]] ||
        error "Extracted protoc version mismatch. Expected: ${PROTOC_VERSION}. Obtained: ${extracted_version}"

    if [[ -e "$install_directory" ]]; then
        error "Installation directory appeared during setup: $install_directory. No existing installation was replaced."
    fi

    log "Installing protoc into $install_directory."

    mv -T "$staging_directory" "$install_directory"

    PROTOC_EXECUTABLE="${install_directory}/bin/protoc"

    log "protoc installation completed."
}

install_protoc_gen_go() {
    local plugin_executable
    local installed_version=""

    GO_BIN="$(resolve_go_bin)"
    plugin_executable="${GO_BIN}/protoc-gen-go"

    mkdir -p "$GO_BIN"

    if [[ -x "$plugin_executable" ]]; then
        installed_version="$("$plugin_executable" --version 2>/dev/null || true)"

        if [[ "$installed_version" == "protoc-gen-go ${PROTOC_GEN_GO_VERSION}" ]]; then
            log "protoc-gen-go ${PROTOC_GEN_GO_VERSION} is already installed. Reusing it."
            return
        fi

        log "Updating protoc-gen-go to ${PROTOC_GEN_GO_VERSION}."
    else
        log "Installing protoc-gen-go ${PROTOC_GEN_GO_VERSION}."
    fi

    GOBIN="$GO_BIN" go install \
        "google.golang.org/protobuf/cmd/protoc-gen-go@${PROTOC_GEN_GO_VERSION}"

    [[ -x "$plugin_executable" ]] ||
        error "protoc-gen-go was not found at $plugin_executable after installation."
}

configure_path() {
    local profile_file
    local path_directory
    local path_line

    profile_file="${HOME}/.bashrc"

    touch "$profile_file"

    for path_directory in "$(dirname "$PROTOC_EXECUTABLE")" "$GO_BIN"; do
        path_line="export PATH=\"${path_directory}:\$PATH\""

        if ! grep -Fqx "$path_line" "$profile_file"; then
            printf '\n# MemoryDB - Protocol Buffers\n%s\n' \
                "$path_line" >> "$profile_file"
        fi
    done

    export PATH="$(dirname "$PROTOC_EXECUTABLE"):${GO_BIN}:${PATH}"
}

validate_installation() {
    local protoc_output
    local plugin_output
    local expected_protoc
    local expected_plugin

    protoc_output="$("$PROTOC_EXECUTABLE" --version)"
    plugin_output="$("${GO_BIN}/protoc-gen-go" --version)"

    expected_protoc="libprotoc ${PROTOC_VERSION}"
    expected_plugin="protoc-gen-go ${PROTOC_GEN_GO_VERSION}"

    [[ "$protoc_output" == "$expected_protoc" ]] ||
        error "Unexpected protoc version. Expected: $expected_protoc. Obtained: $protoc_output"

    [[ "$plugin_output" == "$expected_plugin" ]] ||
        error "Unexpected protoc-gen-go version. Expected: $expected_plugin. Obtained: $plugin_output"

    log "Installation validated successfully."

    printf '\n'
    printf 'protoc:        %s\n' "$protoc_output"
    printf 'protoc-gen-go: %s\n' "$plugin_output"
    printf 'Go bin:        %s\n' "$GO_BIN"
    printf 'protoc bin:    %s\n' "$(dirname "$PROTOC_EXECUTABLE")"
    printf '\n'

    log "To update PATH in other terminals, execute: source ~/.bashrc"
}

main() {
    [[ "$EUID" -ne 0 ]] ||
        error "Run this installer as a normal user, without sudo."

    trap cleanup EXIT

    load_versions

    require_command go
    require_command awk
    require_command grep
    require_command install
    require_command mktemp
    require_command mv

    install_system_dependencies
    resolve_architecture
    install_protoc
    install_protoc_gen_go
    configure_path
    validate_installation

    printf '\n'
    log "Installation completed successfully."
}

main "$@"
