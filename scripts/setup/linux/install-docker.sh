#!/usr/bin/env bash

set -Eeuo pipefail

readonly DOCKER_PACKAGES=(
    docker-ce
    docker-ce-cli
    containerd.io
    docker-buildx-plugin
    docker-compose-plugin
)

readonly CONFLICTING_PACKAGES=(
    docker.io
    docker-compose
    docker-doc
    docker-buildx
    podman-docker
    containerd
    runc
)

TEMP_DIR=""

log() {
    printf '[docker-setup] %s\n' "$*"
}

error() {
    printf '[docker-setup] ERROR: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    if [[ -n "${TEMP_DIR}" && -d "${TEMP_DIR}" ]]; then
        rm -rf -- "${TEMP_DIR}"
    fi
}

trap cleanup EXIT

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        error "Execute com sudo: sudo bash $0"
    fi
}

require_commands() {
    local command

    for command in apt-get dpkg-query dpkg curl install mktemp ps tr; do
        if ! command -v "${command}" >/dev/null 2>&1; then
            error "Comando obrigatório não encontrado: ${command}"
        fi
    done
}

load_distribution() {
    if [[ ! -r /etc/os-release ]]; then
        error "Não foi possível identificar a distribuição: /etc/os-release ausente."
    fi

    # shellcheck disable=SC1091
    source /etc/os-release

    case "${ID:-}" in
        ubuntu)
            DISTRIBUTION="ubuntu"
            DISTRIBUTION_CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
            ;;
        debian)
            DISTRIBUTION="debian"
            DISTRIBUTION_CODENAME="${VERSION_CODENAME:-}"
            ;;
        *)
            error "Distribuição não suportada: ${ID:-desconhecida}. Suportados: Ubuntu e Debian."
            ;;
    esac

    if [[ -z "${DISTRIBUTION_CODENAME}" ]]; then
        error "Não foi possível identificar o codename da distribuição."
    fi

    readonly DISTRIBUTION
    readonly DISTRIBUTION_CODENAME

    log "Distribuição: ${PRETTY_NAME:-${DISTRIBUTION}}"
    log "Codename: ${DISTRIBUTION_CODENAME}"
}

validate_architecture() {
    local architecture

    architecture="$(dpkg --print-architecture)"

    case "${DISTRIBUTION}:${architecture}" in
        ubuntu:amd64|ubuntu:armhf|ubuntu:arm64|ubuntu:s390x)
            ;;
        debian:amd64|debian:armhf|debian:arm64|debian:ppc64el)
            ;;
        *)
            error "Arquitetura não suportada pelo instalador: ${DISTRIBUTION}/${architecture}"
            ;;
    esac

    readonly DOCKER_ARCHITECTURE="${architecture}"

    log "Arquitetura: ${DOCKER_ARCHITECTURE}"
}

package_is_installed() {
    local package="$1"
    local status

    status="$(dpkg-query -W -f='${db:Status-Status}' "${package}" 2>/dev/null || true)"

    [[ "${status}" == "installed" ]]
}

check_conflicting_packages() {
    local package
    local conflicts=()

    for package in "${CONFLICTING_PACKAGES[@]}"; do
        if package_is_installed "${package}"; then
            conflicts+=("${package}")
        fi
    done

    if ((${#conflicts[@]} > 0)); then
        printf '[docker-setup] Foram encontrados pacotes potencialmente conflitantes:\n' >&2
        printf '  - %s\n' "${conflicts[@]}" >&2

        error "Revise os pacotes conflitantes antes de continuar. Nenhum pacote foi removido automaticamente."
    fi
}

configure_repository() {
    local repository_url
    local gpg_url
    local keyring_path="/etc/apt/keyrings/docker.asc"
    local sources_path="/etc/apt/sources.list.d/docker.sources"
    local temporary_key
    local temporary_sources

    repository_url="https://download.docker.com/linux/${DISTRIBUTION}"
    gpg_url="${repository_url}/gpg"

    log "Atualizando índices APT e instalando dependências."

    apt-get update
    apt-get install -y ca-certificates curl

    install -m 0755 -d /etc/apt/keyrings

    TEMP_DIR="$(mktemp -d)"

    temporary_key="${TEMP_DIR}/docker.asc"
    temporary_sources="${TEMP_DIR}/docker.sources"

    log "Baixando chave GPG oficial do Docker."

    curl -fsSL "${gpg_url}" -o "${temporary_key}"
    install -m 0644 "${temporary_key}" "${keyring_path}"

    cat > "${temporary_sources}" <<EOF
Types: deb
URIs: ${repository_url}
Suites: ${DISTRIBUTION_CODENAME}
Components: stable
Architectures: ${DOCKER_ARCHITECTURE}
Signed-By: ${keyring_path}
EOF

    install -m 0644 "${temporary_sources}" "${sources_path}"

    log "Repositório configurado: ${repository_url}"
    log "Atualizando índices com o repositório oficial."

    apt-get update
}

install_docker() {
    log "Instalando pacotes do Docker Engine."

    apt-get install -y "${DOCKER_PACKAGES[@]}"
}

is_systemd_active() {
    command -v systemctl >/dev/null 2>&1 &&
        [[ "$(ps -p 1 -o comm= 2>/dev/null | tr -d '[:space:]')" == "systemd" ]]
}

start_docker_service() {
    if is_systemd_active; then
        log "Habilitando e iniciando o serviço Docker."

        systemctl enable --now docker

        if ! systemctl is-active --quiet docker; then
            error "O serviço Docker não ficou ativo. Consulte: systemctl status docker"
        fi

        log "Serviço Docker ativo."
        return
    fi

    log "systemd não está ativo nesta distribuição."
    log "Os pacotes foram instalados, mas o serviço não foi iniciado automaticamente."
    log "Em WSL, configure systemd em /etc/wsl.conf e reinicie a distribuição."
}

verify_installation() {
    log "Verificando versões instaladas."

    docker --version
    containerd --version
    docker buildx version
    docker compose version

    if is_systemd_active; then
        if ! systemctl is-active --quiet docker; then
            error "Docker não está ativo."
        fi

        docker info --format 'Docker Engine ativo: {{.ServerVersion}}'
    else
        log "Verificação de comunicação com o daemon adiada: systemd não está ativo."
    fi
}

main() {
    require_root
    require_commands
    load_distribution
    validate_architecture
    check_conflicting_packages
    configure_repository
    install_docker
    start_docker_service
    verify_installation

    log "Instalação do Docker concluída."
}

main "$@"
