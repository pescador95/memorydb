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
- Go para compilar e executar os clientes de integração;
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

A cobertura é calculada por instruções Go. O percentual agregado de um módulo inclui todos os pacotes e executáveis que fazem parte dele, inclusive comandos auxiliares sem testes próprios.

Por isso, o percentual agregado não representa necessariamente a cobertura isolada da biblioteca principal do módulo. Código gerado e executáveis auxiliares também podem reduzir o percentual agregado sem indicar ausência de testes dos componentes centrais.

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
| `cluster` | API acessível, nodes Ready e listagem dos Pods em `kube-system` |
| `image` | Build da imagem Docker e carregamento no cluster Kind |
| `deploy` | `kubectl apply -k deploy/kubernetes/` e conclusão do rollout |
| `smoke` | `/livez` e `/readyz` retornam HTTP 200; cliente Go executa PING, SET, GET e DELETE via Service |
| `readiness` | `/readyz` retorna HTTP 200 e o Service publica pelo menos um endpoint com `ready=true` |
| `liveness` | A livenessProbe do Deployment aponta para `/livez` na porta health e o endpoint retorna HTTP 200 |
| `shutdown` | Mantém uma conexão TCP estabelecida antes da exclusão do Pod, observa `/readyz` HTTP 503 e EndpointSlice com `ready=false`, executa PING pela conexão existente durante a drenagem e valida o encerramento do servidor |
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
| `SHUTDOWN_OBSERVATION_TIMEOUT` | `6` | Janela para observar o início do shutdown, em segundos |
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

### 5.5. Teste de shutdown

O teste `shutdown` utiliza o cliente auxiliar `drivers/go/cmd/k8s-shutdown-client`, compilado durante a execução do script.

O procedimento é:

1. Seleciona um Pod pronto do Deployment.
2. Abre port-forward diretamente para o Pod selecionado, expondo as portas TCP e HTTP.
3. Confirma que `/readyz` retorna HTTP 200 antes do shutdown.
4. Inicia a captura dos logs do Pod.
5. Estabelece uma conexão TCP persistente com o servidor usando o driver Go.
6. Solicita a exclusão do Pod sem aguardar sua conclusão.
7. Observa a transição de readiness para HTTP 503 e a condição `ready=false` no EndpointSlice.
8. Executa `PING` pela conexão TCP estabelecida antes da exclusão e espera a resposta `PONG`.
9. Fecha a conexão, aguarda a recuperação do Deployment e verifica os logs do Pod encerrado.

O teste exige a observação de HTTP 503 e `ready=false`. A condição `terminating=true` é registrada quando observada, mas não é requisito obrigatório, pois seu estado pode variar durante a terminação.

A janela padrão para observar o início do shutdown é de seis segundos (`SHUTDOWN_OBSERVATION_TIMEOUT`). Esse valor não representa o prazo global de encerramento do servidor nem substitui o `terminationGracePeriodSeconds` do Pod.

O resultado esperado confirma que uma conexão TCP preexistente continua sendo atendida durante a drenagem e que o servidor registra o recebimento do sinal de shutdown e o encerramento limpo.

Esse teste não é um teste de carga nem valida o comportamento de múltiplas conexões simultâneas durante a terminação.

#### 5.5.1. Cliente auxiliar `k8s-shutdown-client`

O executável está localizado em:

```text
drivers/go/cmd/k8s-shutdown-client/
```

Esse cliente foi desenvolvido especificamente para auxiliar os testes de shutdown do servidor, permitindo estabelecer e manter uma conexão TCP persistente e enviar comandos enquanto o servidor está em processo de encerramento.

Não é uma CLI geral do MemoryDB e não substitui o driver Go.

**O endereço TCP do servidor é obrigatório** e deve ser informado pela flag `--address`, no formato `host:porta`.

Exemplo de execução local, considerando o servidor disponível em `127.0.0.1:6380`:

```bash
cd drivers/go/cmd/k8s-shutdown-client

go run . --address 127.0.0.1:6380
```

Também é possível executar o binário compilado:

```bash
go build -o k8s-shutdown-client .

./k8s-shutdown-client --address 127.0.0.1:6380
```

Quando a conexão TCP é estabelecida, o cliente apresenta:

```text
CONNECTED
```

Em seguida, permanece aguardando comandos pela entrada padrão (`stdin`).

Os comandos aceitos são:

| Comando | Comportamento | Resposta esperada |
|---|---|---|
| `PING` | Envia uma operação PING ao servidor | `PONG` |
| `CLOSE` | Fecha a conexão TCP e encerra o cliente | `CLOSED` |

Exemplo de sessão interativa:

```text
CONNECTED
PING
PONG
CLOSE
CLOSED
```

Também é possível enviar os comandos pela entrada padrão:

```bash
printf 'PING\nCLOSE\n' | go run . --address 127.0.0.1:6380
```

A flag `--address` não deve ser omitida. Sem ela, o cliente encerra a execução informando que o endereço TCP do MemoryDB é obrigatório.

O endereço informado precisa ser acessível a partir do ambiente em que o cliente está sendo executado. Na execução local, pode ser utilizado `127.0.0.1:6380`, desde que o servidor esteja escutando nesse endereço e porta. No Kubernetes, o script configura o port-forward e utiliza o endereço local correspondente.

O utilitário não inicia o servidor, não cria um armazenamento independente e não oferece operações SET, GET ou DELETE como interface de uso geral.

### 5.6. Limites dos testes Kubernetes

- `shutdown` valida o comportamento observado em uma exclusão de Pod, incluindo a drenagem de uma conexão TCP preexistente. Não é um teste de carga.
- `resilience` valida a autorrecuperação do Deployment após exclusão voluntária de Pod. Não simula falha de node, perda de rede, indisponibilidade do control plane ou falha de storage.
- `smoke` valida o caminho básico do cliente real, não latência, throughput ou capacidade máxima.
- Os testes não validam persistência. O Storage e o estado de idempotência são em memória e são perdidos com a reinicialização do processo.
- O estado `serving` ou `terminating` de um EndpointSlice pode variar durante a terminação; o critério automatizado de shutdown exige `/readyz` HTTP 503 e `ready=false`.

## 6. Execução recomendada

O teste do pacote de métricas verifica as famílias Go de memória, goroutines e GC; o teste do executável confirma a exposição de uma métrica Go no listener real, junto com a métrica operacional de Storage.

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

## 8. Validação da pipeline local

Em 09/12/2026, a pipeline local completa foi executada na raiz do workspace:

```bash
bash scripts/test/local.sh all
```

Todas as etapas foram concluídas com sucesso:

- `format`: todos os arquivos Go estavam formatados;
- `vet`: análise estática dos sete módulos;
- `unit`: testes unitários de todos os módulos;
- `race`: testes com detector de condições de corrida de todos os módulos;
- `build`: compilação de todos os módulos;
- `coverage`: geração dos relatórios de cobertura;
- `uncovered`: análise dos arquivos e blocos de código não cobertos.

### 8.1. Cobertura por módulo

| Módulo | Cobertura de instruções |
|---|---:|
| `api` | 96,6% |
| `drivers/go` | 66,1% |
| `protocol/generated/go` | 0,0% |
| `server` | 91,2% |
| `shared` | 100,0% |
| `transport/tcp/go` | 97,8% |
| `storage/go` | 96,9% |

Os percentuais representam a cobertura agregada de cada módulo na execução de 09/12/2026.

O módulo `drivers/go` apresenta 66,1% de cobertura agregada porque o cálculo inclui dois executáveis auxiliares sem testes próprios:

- `cmd/k8s-shutdown-client`;
- `cmd/observability-smoke`.

A biblioteca principal do driver Go apresentou 94,3% de cobertura. Esse percentual deve ser distinguido do resultado agregado do módulo.

O módulo `protocol/generated/go` apresenta 0,0% porque o arquivo gerado `memorydb.pb.go` não possui testes próprios de cobertura direta. Isso não deve ser interpretado isoladamente como ausência de testes dos fluxos que utilizam o protocolo.

No módulo `server`, não foram identificados arquivos inteiros sem cobertura. Existem blocos parcialmente cobertos, incluindo fluxos de inicialização, tratamento de erros, idempotência, métricas, transporte TCP e dimensionamento de recursos.

O pacote `server/internal/logging` apresentou 100,0% de cobertura, assim como `server/internal/codec/protobuf` e `shared/config`.

### 8.2. Interpretação dos resultados

A cobertura de instruções é uma medida de execução de código pelos testes; não representa, isoladamente, qualidade, completude ou ausência de defeitos.

Os percentuais agregados também são influenciados por código gerado e executáveis auxiliares. Por isso, a análise deve considerar os resultados por pacote e arquivo, além do percentual total do módulo.

Os relatórios HTML permitem inspecionar os trechos cobertos e não cobertos:

```text
coverage/index.html
```

A execução registrada comprova que as sete etapas da pipeline local foram concluídas com sucesso em 09/12/2026. Não substitui uma nova execução após alterações futuras.

## 9. Histórico de validação

Em 05/12/2026, a pipeline local completa também foi executada após a implementação do logging operacional estruturado.

Naquela execução, foram registrados:

| Pacote | Cobertura de instruções |
|---|---:|
| `server/internal/logging` | 100,0% |
| Módulo `server` | 92,6% |

Esses percentuais são históricos e foram substituídos pelos resultados mais recentes da seção 8 para representar a cobertura atual registrada.

## 10. Manutenção dos testes

Ao alterar o projeto:

1. Adicione ou atualize testes junto com mudanças de comportamento.
2. Preserve testes de concorrência para componentes que compartilham estado.
3. Atualize os testes de integração quando contratos, transporte ou ciclo de vida forem alterados.
4. Atualize os scripts quando os procedimentos de validação mudarem.
5. Atualize este documento para refletir os comandos, critérios e resultados efetivamente implementados.
6. Registre a data e o resultado das execuções completas, distinguindo resultados atuais de evidências históricas.

Não apresente uma etapa como aprovada se ela não foi executada. Não interprete arquivos auxiliares ou código gerado sem testes próprios como evidência automática de falha nos testes dos componentes principais.

---

**MemoryDB**

Guia de testes automatizados, cobertura e integração Kubernetes.
