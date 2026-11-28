#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAGE_DIR="$SCRIPT_DIR/kubernetes"

usage() {
    cat <<'EOF'
Uso:
  bash scripts/test/kubernetes.sh [etapa]

Etapas:
  preflight   Verifica ferramentas, contexto, Deployment e Service.
  cluster     Verifica API Kubernetes, nodes e pods de sistema.
  image       Constrói a imagem e carrega no cluster Kind.
  deploy      Aplica manifests e aguarda o rollout.
  smoke       Executa health checks e PING/SET/GET/DELETE pelo driver Go.
  readiness   Verifica /readyz e endpoints prontos do Service.
  liveness    Verifica a configuração da livenessProbe e /livez.
  shutdown    Testa retirada de readiness e shutdown com conexão TCP ativa.
  resilience  Exclui um Pod e verifica a autorrecuperação do Deployment.
  all         Executa todas as etapas na sequência (padrão).
  help        Exibe esta ajuda.

Variáveis úteis:
  KUBE_CONTEXT, NAMESPACE, DEPLOYMENT, POD_SELECTOR, SERVICE,
  IMAGE, KIND_CLUSTER, TCP_LOCAL_PORT, HEALTH_LOCAL_PORT, ROLLOUT_TIMEOUT.

A etapa 'all' inclui operações disruptivas de exclusão/substituição de Pod
(shutdown e resilience). Execute em um cluster de teste.
EOF
}

run_stage() {
    local stage="$1"
    printf '\n========================================\n'
    printf ' KUBERNETES: %s\n' "$stage"
    printf '========================================\n\n'
    bash "$STAGE_DIR/$stage.sh"
    printf '\nETAPA CONCLUÍDA: %s\n' "$stage"
}

run_all() {
    local stage
    local stages=(preflight cluster image deploy smoke readiness liveness shutdown resilience)
    for stage in "${stages[@]}"; do
        run_stage "$stage"
    done
    printf '\nPIPELINE KUBERNETES CONCLUÍDA COM SUCESSO\n'
}

main() {
    local stage="${1:-all}"
    if [[ $# -gt 1 ]]; then
        usage
        return 1
    fi

    case "$stage" in
        preflight|cluster|image|deploy|smoke|readiness|liveness|shutdown|resilience)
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
