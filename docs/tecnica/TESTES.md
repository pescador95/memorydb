# Guia de Testes do MemoryDB

## 1. Objetivo

Este documento descreve as verificações automatizadas do MemoryDB: validações Go executadas localmente e testes de integração em um cluster Kubernetes local (Kind).

O workspace contém sete módulos Go independentes. As etapas Go percorrem cada módulo individualmente, respeitando seu próprio `go.mod`. A pipeline Kubernetes constrói e executa a aplicação em containers e valida sua integração com Deployment, Service, probes, EndpointSlice e ciclo de vida dos Pods.

Os pontos de entrada oficiais são:

```bash
bash scripts/test/local.sh [etapa]
bash scripts/test/kubernetes.sh [etapa]
```

A documentação completa de setup, codegen e build está em [`scripts/README.md`](../../scripts/README.md).

## 2. Pré-requisitos

### 2.1. Testes locais

- Go compatível com a versão do projeto e disponível no `PATH`;
- Bash;
- `gofmt` e `go tool cover`, fornecidos pela instalação Go;
- utilitários Unix utilizados pelos scripts, como `find`, `xargs`, `awk`, `sort`, `tail`, `mktemp` e `rm`.

No Windows, utilize Git Bash ou outro ambiente Bash compatível.

### 2.2. Testes Kubernetes

- Cluster Kubernetes acessível pelo contexto selecionado;
- Kind e Docker, quando for construir/carregar a imagem local;
- kubectl com suporte a `apply -k`, `port-forward`, `rollout`, `EndpointSlice` e consultas JSONPath;
- Go para executar o cliente de demonstração;
- curl;
- manifests em `deploy/kubernetes/`.

O padrão é o cluster Kind `memorydb`, contexto `kind-memorydb`, namespace `default`, Deployment `memorydb` e Service `memorydb`.

A pipeline de testes não instala ferramentas nem cria automaticamente o cluster. Utilize os scripts de `scripts/setup/` para preparar o ambiente.

## 3. Organização dos módulos Go

| Módulo | Diretório |
|---|---|
| API | `api/` |
| Driver Go | `drivers/go/` |
| Protobuf gerado | `protocol/generated/go/` |
| Servidor | `server/` |
| Shared | `shared/` |
| Transporte TCP | `transport/tcp/go/` |
| Storage | `storage/go/` |

O schema está em `protocol/proto/memorydb/v1/memorydb.proto`. O schema não é um módulo Go; os bindings gerados são validados pelo módulo `protocol/generated/go/`.

A lista de módulos é centralizada em `scripts/test/local/common.sh`.

## 4. Pipeline local

### 4.1. Uso

```bash
bash scripts/test/local.sh
bash scripts/test/local.sh all
bash scripts/test/local.sh format
bash scripts/test/local.sh vet
bash scripts/test/local.sh unit
bash scripts/test/local.sh race
bash scripts/test/local.sh build
bash scripts/test/local.sh coverage
bash scripts/test/local.sh uncovered
bash scripts/test/local.sh help
```

Sem argumento, a etapa `all` é executada. A pipeline interrompe a execução quando uma etapa falha.

### 4.2. Etapas

| Etapa | Comando/efeito |
|---|---|
| `format` | Executa `gofmt -l` em todos os arquivos Go fora de `.git`; não altera arquivos |
| `vet` | Executa `go vet ./...` em cada módulo |
| `unit` | Executa `go test -count=1 ./...` em cada módulo |
| `race` | Executa `go test -race -count=1 ./...` em cada módulo |
| `build` | Executa `go build ./...` em cada módulo |
| `coverage` | Executa testes com `-coverprofile`, apresenta cobertura por arquivo e gera HTML |
| `uncovered` | Lê os perfis existentes e apresenta arquivos sem cobertura e blocos não executados |

A ordem de `all` é `format`, `vet`, `unit`, `race`, `build`, `coverage` e `uncovered`.

### 4.3. Cobertura

Os artefatos são gravados em `coverage/`, na raiz do repositório. Cada módulo recebe um perfil `.out`, um relatório HTML e uma entrada em `index.html`.

A etapa `uncovered` depende dos perfis gerados anteriormente por `coverage`; se eles não existirem, execute primeiro:

```bash
bash scripts/test/local.sh coverage
bash scripts/test/local.sh uncovered
```

O diretório `coverage/` é saída gerada e não deve ser versionado.

## 5. Pipeline Kubernetes

### 5.1. Uso

```bash
bash scripts/test/kubernetes.sh
bash scripts/test/kubernetes.sh all
bash scripts/test/kubernetes.sh preflight
bash scripts/test/kubernetes.sh cluster
bash scripts/test/kubernetes.sh image
bash scripts/test/kubernetes.sh deploy
bash scripts/test/kubernetes.sh smoke
bash scripts/test/kubernetes.sh readiness
bash scripts/test/kubernetes.sh liveness
bash scripts/test/kubernetes.sh shutdown
bash scripts/test/kubernetes.sh resilience
```

Sem argumento, executa `all`, na ordem: `preflight`, `cluster`, `image`, `deploy`, `smoke`, `readiness`, `liveness`, `shutdown` e `resilience`.

A pipeline `all` altera o cluster: constrói/carrega a imagem, aplica manifests e exclui Pods nas etapas de shutdown e resiliência. Execute somente em um cluster de teste.

### 5.2. Etapas e critérios

| Etapa | Verificações |
|---|---|
| `preflight` | Ferramentas requeridas, acesso ao contexto, existência do Deployment e Service |
| `cluster` | API acessível, todos os nodes Ready e listagem dos pods em `kube-system` |
| `image` | Build da imagem Docker e carregamento no cluster Kind |
| `deploy` | `kubectl apply -k deploy/kubernetes/` e conclusão do rollout |
| `smoke` | `/livez` e `/readyz` retornam HTTP 200; cliente Go executa PING, SET, GET e DELETE via Service |
| `readiness` | `/readyz` retorna HTTP 200 e o Service publica pelo menos um endpoint com `ready=true` |
| `liveness` | A livenessProbe do Deployment aponta para `/livez` na porta health e o endpoint retorna HTTP 200 |
| `shutdown` | Mantém conexão TCP com frame incompleto, solicita exclusão do Pod e observa HTTP 503 em `/readyz` e endpoint `ready=false`; depois aguarda a recuperação do Deployment |
| `resilience` | Exclui um Pod pronto, aguarda sua substituição por outro Pod pronto e verifica a recuperação de `/readyz` |

Os helpers e scripts ficam em `scripts/test/kubernetes/`. A configuração compartilhada de contexto, namespace, nomes e port-forward fica em `common.sh`.

### 5.3. Configuração

| Variável | Padrão | Descrição |
|---|---|---|
| `KUBE_CONTEXT` | `kind-memorydb` | Contexto Kubernetes |
| `NAMESPACE` | `default` | Namespace |
| `DEPLOYMENT` | `memorydb` | Deployment |
| `POD_SELECTOR` | `app.kubernetes.io/name=memorydb` | Seletor de Pods |
| `SERVICE` | `memorydb` | Service |
| `IMAGE` | `memorydb:local` | Imagem Docker |
| `KIND_CLUSTER` | `memorydb` | Nome do cluster Kind |
| `TCP_LOCAL_PORT` | `16380` | Porta local para encaminhamento TCP |
| `HEALTH_LOCAL_PORT` | `18081` | Porta local para encaminhamento HTTP |
| `ROLLOUT_TIMEOUT` | `180s` | Prazo para rollout |
| `CLUSTER_TIMEOUT` | `180s` | Prazo para nodes Ready |
| `GO_VERSION` | `1.27.4` | Build arg usado no Dockerfile |
| `SHUTDOWN_OBSERVATION_TIMEOUT` | `8` | Janela para observar shutdown, em segundos |
| `POLL_INTERVAL` | `0.3` | Intervalo de polling, em segundos |

Exemplo:

```bash
KUBE_CONTEXT=kind-memorydb \
ROLLOUT_TIMEOUT=240s \
bash scripts/test/kubernetes.sh deploy
```

### 5.4. Semântica dos health checks

O servidor expõe:

- `GET /livez`: retorna HTTP 200 quando o handler HTTP está atendendo. É usado pela startupProbe e livenessProbe.
- `GET /readyz`: retorna HTTP 200 quando o servidor TCP está pronto para aceitar conexões; retorna HTTP 503 quando não está pronto. É usado pela readinessProbe.

Durante o shutdown, o servidor TCP é encerrado primeiro. A prontidão passa a ser falsa enquanto o servidor HTTP de health permanece disponível durante a drenagem, permitindo que `/readyz` informe HTTP 503 antes do encerramento do endpoint HTTP.

O teste `liveness` não força uma falha da aplicação. Ele verifica a configuração declarada no Deployment e a resposta saudável de `/livez`; não deve ser interpretado como teste de reinicialização após falha de liveness.

### 5.5. Limites dos testes Kubernetes

- `shutdown` valida o comportamento observado em uma exclusão de Pod, com uma conexão TCP que envia apenas um byte de um frame incompleto. Não é um teste de carga.
- `resilience` valida a autorrecuperação do Deployment após exclusão voluntária de Pod. Não simula falha de node, perda de rede, indisponibilidade do control plane ou falha de storage.
- `smoke` valida o caminho básico do cliente real, não latência, throughput ou capacidade máxima.
- Os testes não validam persistência. O Storage e o estado de idempotência são em memória e são perdidos com a reinicialização do processo.
- O estado `serving` ou `terminating` de um EndpointSlice pode variar durante a terminação; o critério automatizado de shutdown exige `/readyz` HTTP 503 e `ready=false`.

## 6. Execução recomendada

Para mudanças de código Go:

```bash
bash scripts/test/local.sh all
```

Para validar a integração no Kind após preparar o cluster:

```bash
bash scripts/test/kubernetes.sh preflight
bash scripts/test/kubernetes.sh image
bash scripts/test/kubernetes.sh deploy
bash scripts/test/kubernetes.sh smoke
bash scripts/test/kubernetes.sh readiness
bash scripts/test/kubernetes.sh liveness
```

Para validar os comportamentos disruptivos, em cluster de teste:

```bash
bash scripts/test/kubernetes.sh shutdown
bash scripts/test/kubernetes.sh resilience
```

A pipeline Kubernetes completa também pode ser executada com:

```bash
bash scripts/test/kubernetes.sh all
```

## 7. Relação com os testes Go

Os testes Go unitários, de integração e de concorrência continuam sendo a principal validação determinística dos componentes internos. Os scripts Kubernetes verificam o comportamento integrado da aplicação no ambiente de execução e não substituem os testes de pacote, `-race`, `go vet` ou cobertura.


## 8. Validação da implementação de logging

Em 05/12/2026, a pipeline local completa foi executada após a implementação do logging operacional estruturado.

O comando utilizado na raiz do workspace foi:

```bash
bash scripts/test/local.sh
```

Todas as etapas foram concluídas com sucesso:

- `format`: todos os arquivos Go estavam formatados;
- `vet`: análise estática dos sete módulos;
- `unit`: testes unitários de todos os módulos;
- `race`: testes com detector de condições de corrida de todos os módulos;
- `build`: compilação de todos os módulos;
- `coverage`: geração dos relatórios de cobertura;
- `uncovered`: análise dos blocos de código não cobertos.

Resultados relevantes para o logging:

| Pacote | Cobertura de instruções |
|---|---:|
| `server/internal/logging` | 100,0% |
| Módulo `server` | 92,6% |

A cobertura de 100% refere-se ao pacote de criação e interpretação do logger, não à cobertura integral de todos os fluxos operacionais. O módulo `server` não possui arquivos sem cobertura na análise por arquivo, embora existam blocos parcialmente cobertos.

A execução também passou pelos testes com `-race` de `server/cmd/memorydb` e `server/internal/transport/tcp`. O resultado comprova a validação local da implementação na data indicada; não substitui a execução da pipeline após alterações futuras.
