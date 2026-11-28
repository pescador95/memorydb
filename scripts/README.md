# Scripts do MemoryDB

Este diretório reúne os scripts de preparação do ambiente, geração de código, build e validação local/Kubernetes.

Execute os comandos a partir da raiz do repositório. Os scripts Bash calculam a raiz do projeto a partir de sua própria localização; não dependem do diretório corrente para localizar os arquivos do projeto.

## Estrutura

```text
scripts/
├── README.md
├── build/
│   └── windows.sh
├── codegen/
│   └── protobuf/
│       ├── go.sh
│       └── java.sh
├── setup/
│   ├── common/
│   │   └── versions.env
│   ├── linux/
│   │   ├── install-docker.sh
│   │   ├── install-go.sh
│   │   ├── setup-all.sh
│   │   ├── setup-kind.sh
│   │   └── setup-kubectl.sh
│   └── windows/
│       ├── install-docker.ps1
│       ├── install-go.ps1
│       ├── setup-all.ps1
│       ├── setup-kind.ps1
│       ├── setup-kubectl.ps1
│       └── ...
└── test/
    ├── verify-all.sh
    ├── local.sh
    ├── kubernetes.sh
    ├── local/
    │   ├── common.sh
    │   ├── format.sh
    │   ├── vet.sh
    │   ├── unit.sh
    │   ├── race.sh
    │   ├── build.sh
    │   ├── coverage.sh
    │   └── uncovered.sh
    └── kubernetes/
        ├── common.sh
        ├── preflight.sh
        ├── cluster.sh
        ├── image.sh
        ├── deploy.sh
        ├── smoke.sh
        ├── readiness.sh
        ├── liveness.sh
        ├── shutdown.sh
        └── resilience.sh
```

## 1. Setup do ambiente

As versões de Go, Kind, kubectl e da imagem de node Kubernetes são centralizadas em `setup/common/versions.env`.

| Ferramenta | Versão configurada |
|---|---:|
| Go | 1.27.4 |
| Kind | 0.33.0 |
| Kubernetes node image | `kindest/node:v1.37.0` |
| kubectl | 1.37.2 |

O arquivo também contém os checksums SHA-256 dos instaladores Go para as plataformas suportadas.

### Linux / WSL2

Ambientes suportados pelos instaladores: Ubuntu e Debian, com arquiteturas AMD64 e ARM64 para Go, Kind e kubectl. O Docker Engine é instalado pelo repositório oficial do Docker.

Preparação completa:

```bash
bash scripts/setup/linux/setup-all.sh
```

Instalação individual:

```bash
bash scripts/setup/linux/install-go.sh
sudo bash scripts/setup/linux/install-docker.sh
bash scripts/setup/linux/setup-kind.sh
bash scripts/setup/linux/setup-kubectl.sh
```

O setup completo instala/valida Go, Docker Engine, Kind e kubectl, cria ou reutiliza o cluster Kind `memorydb` e aguarda os nodes ficarem Ready. A validação de nodes não garante que todos os pods de sistema estejam saudáveis; consulte os pods e eventos quando necessário.

O Docker Engine requer acesso ao daemon. Em WSL2, a inicialização como serviço depende do systemd habilitado.

### Windows

Os scripts PowerShell preparam Go nativo no Windows e ferramentas/cluster Kubernetes dentro de uma distribuição Linux WSL2. A preparação completa requer PowerShell como Administrador:

```powershell
.\scripts\setup\windows\setup-all.ps1
```

Parâmetros:

```powershell
.\scripts\setup\windows\setup-all.ps1 -Distribution Ubuntu
.\scripts\setup\windows\setup-all.ps1 -SkipWindowsGo
.\scripts\setup\windows\setup-all.ps1 -Distribution Ubuntu -SkipWindowsGo
```

Instaladores individuais:

```powershell
.\scripts\setup\windows\install-go.ps1
.\scripts\setup\windows\install-docker.ps1 -Distribution Ubuntu
.\scripts\setup\windows\setup-kind.ps1 -Distribution Ubuntu
.\scripts\setup\windows\setup-kubectl.ps1 -Distribution Ubuntu
```

Os instaladores de Docker, Kind e kubectl recebem a distribuição WSL explicitamente. O instalador Docker configura systemd e instala Docker Engine dentro da distribuição.

## 2. Geração de código Protobuf

Schema de origem:

```text
protocol/proto/memorydb/v1/memorydb.proto
```

Bindings Go:

```bash
bash scripts/codegen/protobuf/go.sh
```

Pré-requisitos: `protoc` e `protoc-gen-go` disponíveis no `PATH`.

Destino: `protocol/generated/go/`.

Bindings Java:

```bash
bash scripts/codegen/protobuf/java.sh
```

Pré-requisito: `protoc` e o suporte Java incluído na instalação do compilador.

Destino: `protocol/generated/java/`.

Os arquivos gerados não devem ser editados manualmente. Execute a geração correspondente após alterar o schema.

## 3. Build para Windows

O script `build/windows.sh` realiza compilação cruzada do executável do servidor para Windows AMD64:

```bash
bash scripts/build/windows.sh
```

Configuração usada: `GOOS=windows`, `GOARCH=amd64`, `CGO_ENABLED=0`, `-trimpath` e `-ldflags="-s -w"`.

Saída: `dist/memorydb.exe`.

Requer Go disponível no `PATH`. Não é necessário executar o script no Windows; basta um ambiente Bash com Go.

## 4. Pipeline de testes locais

Ponto de entrada:

```bash
bash scripts/test/local.sh [etapa]
```

Sem argumento, executa `all`.

| Etapa | Ação |
|---|---|
| `format` | Verifica os arquivos Go com `gofmt -l`; não os modifica |
| `vet` | Executa `go vet ./...` em cada módulo |
| `unit` | Executa `go test -count=1 ./...` |
| `race` | Executa `go test -race -count=1 ./...` |
| `build` | Executa `go build ./...` |
| `coverage` | Gera perfis e relatórios HTML por módulo |
| `uncovered` | Analisa os perfis e lista arquivos/blocos sem cobertura completa |
| `all` | Executa as etapas acima na ordem apresentada |

Exemplos:

```bash
bash scripts/test/local.sh
bash scripts/test/local.sh unit
bash scripts/test/local.sh race
bash scripts/test/local.sh coverage
bash scripts/test/local.sh uncovered
bash scripts/test/local.sh help
```

`uncovered` depende dos perfis produzidos por `coverage`. Os artefatos ficam em `coverage/`, que é saída gerada e não deve ser versionada.

Os sete módulos validados são `api`, `drivers/go`, `protocol/generated/go`, `server`, `shared`, `transport/tcp/go` e `storage/go`.

## 5. Pipeline de testes Kubernetes

Ponto de entrada:

```bash
bash scripts/test/kubernetes.sh [etapa]
```

O alvo padrão é `all`. A pipeline pressupõe um cluster de teste Kind chamado `memorydb`, a imagem local `memorydb:local`, os manifests em `deploy/kubernetes/` e as ferramentas Docker, Kind, kubectl, Go e curl.

| Etapa | Responsabilidade |
|---|---|
| `preflight` | Verifica ferramentas, contexto, Deployment e Service |
| `cluster` | Verifica acesso à API, nodes Ready e lista pods de sistema |
| `image` | Constrói a imagem Docker e carrega a imagem no Kind |
| `deploy` | Aplica os manifests com Kustomize e aguarda o rollout |
| `smoke` | Testa `/livez`, `/readyz` e executa o cliente Go (PING, SET, GET e DELETE) pelo Service |
| `readiness` | Verifica `/readyz` e a publicação de pelo menos um endpoint `ready=true` |
| `liveness` | Verifica se a livenessProbe aponta para `/livez` e se o endpoint responde HTTP 200 |
| `shutdown` | Mantém uma conexão TCP com frame incompleto, solicita a exclusão do Pod e observa a retirada de readiness/EndpointSlice |
| `resilience` | Exclui um Pod e verifica se o Deployment cria outro Pod pronto e recupera readiness |
| `all` | Executa todas as etapas na ordem acima |

Execução:

```bash
bash scripts/test/kubernetes.sh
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

**Atenção:** `shutdown` e `resilience` excluem Pods e provocam sua substituição. A etapa `image` constrói e carrega uma imagem no cluster; `deploy` aplica os manifests. A execução `all` é, portanto, uma pipeline de integração em cluster de teste, não uma verificação somente leitura. Não a execute em um ambiente compartilhado ou de produção.

### Variáveis de configuração

| Variável | Padrão | Uso |
|---|---|---|
| `KUBE_CONTEXT` | `kind-memorydb` | Contexto kubectl |
| `NAMESPACE` | `default` | Namespace da aplicação |
| `DEPLOYMENT` | `memorydb` | Nome do Deployment |
| `POD_SELECTOR` | `app.kubernetes.io/name=memorydb` | Seletor dos Pods |
| `SERVICE` | `memorydb` | Service Kubernetes |
| `IMAGE` | `memorydb:local` | Imagem construída/carregada |
| `KIND_CLUSTER` | `memorydb` | Cluster Kind usado no load |
| `TCP_LOCAL_PORT` | `16380` | Porta local do port-forward TCP |
| `HEALTH_LOCAL_PORT` | `18081` | Porta local do port-forward HTTP |
| `ROLLOUT_TIMEOUT` | `180s` | Prazo de rollout |
| `CLUSTER_TIMEOUT` | `180s` | Prazo para nodes Ready |
| `GO_VERSION` | `1.27.4` | Build arg da imagem |
| `SHUTDOWN_OBSERVATION_TIMEOUT` | `8` | Janela de observação do shutdown, em segundos |
| `POLL_INTERVAL` | `0.3` | Intervalo de observação, em segundos |
| `RESILIENCE_TIMEOUT_SECONDS` | `180` | Prazo para aguardar um Pod substituto ficar Ready, em segundos |

Exemplo:

```bash
KUBE_CONTEXT=kind-memorydb \
NAMESPACE=default \
ROLLOUT_TIMEOUT=240s \
bash scripts/test/kubernetes.sh all
```

### O que os testes verificam — e o que não verificam

- `readiness` verifica o estado saudável e a publicação de endpoints prontos. O teste de shutdown observa a transição para não pronto durante a terminação.
- `liveness` valida a configuração da probe e a resposta saudável de `/livez`. Não injeta falha artificial nem comprova um restart causado por falha de liveness.
- `shutdown` observa a retirada de readiness e o estado do EndpointSlice enquanto o Pod termina com uma conexão TCP incompleta. A etapa também aguarda o Deployment recuperar.
- `resilience` verifica a autorrecuperação do Deployment após exclusão voluntária de um Pod. Não é um teste de falha de node, perda de rede ou indisponibilidade do control plane.
- `smoke` utiliza o cliente de demonstração real, mas não é um teste de carga ou benchmark.
- Nenhuma dessas etapas comprova persistência: os dados do MemoryDB são voláteis e são perdidos quando o processo reinicia.

## 6. Validação abrangente do repositório

O script `test/verify-all.sh` é o ponto de entrada para executar uma sequência abrangente de validação dos scripts e artefatos do projeto.

Execução:

```bash
bash scripts/test/verify-all.sh
```

A sequência atual é:

1. Executa a pipeline completa de testes locais (`test/local.sh`).
2. Executa a pipeline completa de testes Kubernetes (`test/kubernetes.sh`).
3. Gera os bindings Protobuf para Go.
4. Gera os bindings Protobuf para Java.
5. Executa o build do servidor para Windows AMD64.

O script interrompe a execução assim que uma etapa retorna erro. A mensagem final de sucesso só é exibida quando todas as etapas são concluídas.

**Atenção aos efeitos da execução:**

- A pipeline local executa testes, análise estática, build e geração de relatórios de cobertura.
- A pipeline Kubernetes constrói/carrega a imagem, aplica manifests e executa testes que podem excluir e substituir Pods.
- Os scripts de codegen podem atualizar arquivos gerados no repositório. Revise o diff após a execução.
- O build Windows gera `dist/memorydb.exe`.
- Os scripts de setup não são executados pelo `verify-all.sh`, pois podem instalar ferramentas, alterar configurações do sistema ou criar recursos no ambiente.

Esse script é indicado para auditorias abrangentes após alterações na organização dos scripts, mudanças nas pipelines ou antes de uma revisão geral do projeto. Para o desenvolvimento cotidiano, prefira executar diretamente a pipeline necessária.

## 7. Organização e manutenção

- `setup/` instala e prepara ferramentas; as pipelines de teste não instalam dependências.
- `codegen/` gera artefatos a partir do contrato Protobuf.
- `build/` contém builds de distribuição.
- `test/local/` contém as etapas Go e seu helper compartilhado.
- `test/kubernetes/` contém as etapas de integração Kubernetes e seu helper compartilhado.
- `test/local.sh` e `test/kubernetes.sh` são os pontos de entrada das respectivas pipelines.
- `test/verify-all.sh` coordena a execução abrangente das pipelines, codegen e build.

Ao adicionar uma etapa, crie um script com responsabilidade única no diretório correspondente, adicione-a ao `case` e à sequência `all` do ponto de entrada e atualize este documento e `docs/tecnica/TESTES.md`.
