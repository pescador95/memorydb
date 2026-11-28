#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAGE_DIR="$SCRIPT_DIR/local"

usage() {
    cat <<'EOF'
Uso:
  bash scripts/test/local.sh [etapa]

Etapas:
  format      Verifica a formatação Go.
  vet         Executa go vet em todos os módulos.
  unit        Executa os testes unitários.
  race        Executa os testes com o detector de condições de corrida.
  build       Compila todos os módulos.
  coverage    Gera perfis e relatórios HTML de cobertura.
  uncovered   Lista arquivos e blocos sem cobertura completa.
  all         Executa todas as etapas (padrão).
  help        Exibe esta ajuda.

Exemplos:
  bash scripts/test/local.sh
  bash scripts/test/local.sh unit
  bash scripts/test/local.sh coverage
EOF
}

run_stage() {
    local stage="$1"
    printf '\n========================================\n'
    printf ' INICIANDO ETAPA: %s\n' "$stage"
    printf '========================================\n\n'
    bash "$STAGE_DIR/$stage.sh"
    printf '\nETAPA CONCLUÍDA: %s\n' "$stage"
}

run_all() {
    local stage
    local stages=(format vet unit race build coverage uncovered)
    for stage in "${stages[@]}"; do
        run_stage "$stage"
    done
    printf '\nPIPELINE LOCAL CONCLUÍDA COM SUCESSO\n'
}

main() {
    local stage="${1:-all}"
    if [[ $# -gt 1 ]]; then
        usage
        return 1
    fi

    case "$stage" in
        format|vet|unit|race|build|coverage|uncovered)
            run_stage "$stage"
            ;;
        all)
            run_all
            ;;
        help|-h|--help)
            usage
            ;;
        *)
            printf 'ERRO: etapa desconhecida: %s\n\n' "$stage" >&2
            usage
            return 1
            ;;
    esac
}

main "$@"
